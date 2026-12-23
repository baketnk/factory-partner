-- Native Space Age orders. The playerless-character descent shim follows an
-- actual pod and relocates the existing character only on engine touchdown.
-- No platform location/speed writes, instant-flight completion or pack grants.
local M = {}
M.actions={create_space_platform=true,launch_to_platform=true,launch_platform_cargo=true,set_platform_destination=true,drop_to_planet=true}
local function integer(n,label,max)
  if type(n)~='number' or n~=n or n%1~=0 or n<1 or n>(max or 4294967295) then error(label..' must be a positive bounded integer') end
  return n
end
local function text(s,label)
  if type(s)~='string' or not s:find('%S') or #s>200 then error(label..' must contain 1-200 bytes') end
  return s
end
local function symbol(enum,value)
  for name,id in pairs(enum) do if id==value then return name end end
  return tostring(value)
end
local function target(force,id)
  local p=force.platforms[integer(id,'platform')]
  if not p or not p.valid then error('platform not found for this force') end
  if p.scheduled_for_deletion>0 then error('platform is scheduled for deletion') end
  return p
end
local function inventory(p)
  local inv=p.hub and p.hub.valid and p.hub.get_inventory(defines.inventory.hub_main)
  if not inv then return {available=false} end
  local rows=inv.get_contents()
  table.sort(rows,function(a,b) return a.name==b.name and a.quality<b.quality or a.name<b.name end)
  local items={}
  for i=1,math.min(20,#rows) do items[i]=rows[i] end
  return {available=true,items=items,item_types=#rows,truncated=#rows>#items,slots=#inv}
end
function M.describe(p)
  local schedule=p.schedule
  local records={}
  for i,r in ipairs(schedule and schedule.records or {}) do
    if i>16 then break end
    records[#records+1]={station=r.station,temporary=r.temporary}
  end
  local dest=schedule and schedule.records[schedule.current]
  local native_schedule=p.get_schedule()
  local pack=p.starter_pack
  local starter=pack and {name=type(pack.name)=='string' and pack.name or pack.name.name,quality=type(pack.quality)=='string' and pack.quality or pack.quality.name}
  local out={id=p.index,name=p.name,built=p.hub~=nil,state=symbol(defines.space_platform_state,p.state),paused=p.paused,
    speed=p.speed,weight=p.weight,location=p.space_location and p.space_location.name,
    last_visited_location=p.last_visited_space_location and p.last_visited_space_location.name,
    destination=dest and dest.station,schedule={current=schedule and schedule.current,records=records,group=native_schedule.group,interrupt_count=native_schedule.interrupt_count,truncated=schedule and #schedule.records>#records or false},
    surface=p.surface and p.surface.name,starter_pack=starter,scheduled_for_deletion=p.scheduled_for_deletion,
    hub=p.hub and p.hub.valid and {name=p.hub.name,x=p.hub.position.x,y=p.hub.position.y},inventory=inventory(p)}
  if p.space_connection then out.connection={from=p.space_connection.from.name,to=p.space_connection.to.name,length=p.space_connection.length,distance=p.distance} end
  return out
end
function M.layout(force,p)
  local platform=target(force,p.platform)
  if not platform.hub or not platform.hub.valid then error('platform is not built') end
  local center={x=platform.hub.position.x,y=platform.hub.position.y}
  if (p.x==nil)~=(p.y==nil) then error('provide both x and y') end
  if p.x~=nil then center={x=p.x,y=p.y} end
  local radius,limit=p.radius or 32,integer(p.limit or 32,'limit',100)
  if type(radius)~='number' or radius~=radius or radius<1 or radius>128 then error('radius must be 1..128') end
  for _,n in pairs(center) do if type(n)~='number' or n~=n or math.abs(n)>1000000 then error('finite bounded center required') end end
  if (center.x-platform.hub.position.x)^2+(center.y-platform.hub.position.y)^2>256^2 then error('center exceeds 256 tiles from hub') end
  local surface=platform.surface
  local area={{center.x-radius,center.y-radius},{center.x+radius,center.y+radius}}
  local raw=surface.find_entities_filtered{area=area,force=force,limit=1001}
  local scan_truncated=#raw>1000
  if scan_truncated then raw[1001]=nil end
  table.sort(raw,function(a,b)
    local da=(a.position.x-center.x)^2+(a.position.y-center.y)^2
    local db=(b.position.x-center.x)^2+(b.position.y-center.y)^2
    if da~=db then return da<db end
    return (a.unit_number or 0)<(b.unit_number or 0)
  end)
  local entities,needs={},{}
  for _,e in ipairs(raw) do
    if e.valid and e.force==force then
      local ghost=e.type=='entity-ghost' or e.type=='tile-ghost'
      local recipe
      if e.type=='assembling-machine' or e.type=='furnace' or ghost then
        local ok,r=pcall(function() return e.get_recipe() end)
        if ok then recipe=r and r.name end
      end
      local q=e.quality and e.quality.name or 'normal'
      local row={name=e.name,type=e.type,position={x=e.position.x,y=e.position.y},direction=e.direction,quality=q,recipe=recipe,unit_number=e.unit_number}
      if ghost then
        row.ghost_name=e.ghost_name
        local ok,tags=pcall(function() return e.tags end)
        row.planned_recipe=ok and tags and tags.partner_plan and tags.partner_plan.recipe or nil
        local costs=e.ghost_prototype.items_to_place_this
        local cost=costs and costs[1]
        if cost then
          local key=cost.name..'/'..q
          needs[key]=needs[key] or {item=cost.name,quality=q,needed=0}
          needs[key].needed=needs[key].needed+cost.count
        end
      end
      entities[#entities+1]=row
    end
  end
  local hub=platform.hub.get_inventory(defines.inventory.hub_main)
  local materials={}
  for _,cost in pairs(needs) do
    cost.available=hub and hub.get_item_count{name=cost.item,quality=cost.quality} or 0
    cost.shortage=math.max(0,cost.needed-cost.available)
    materials[#materials+1]=cost
  end
  table.sort(materials,function(a,b) return a.item==b.item and a.quality<b.quality or a.item<b.item end)
  local materials_truncated=#materials>64
  while #materials>64 do table.remove(materials) end
  local rows={}
  for i=1,math.min(limit,#entities) do rows[i]=entities[i] end
  local tiles=surface.find_tiles_filtered{area=area,name='space-platform-foundation',limit=limit+1}
  local tile_rows={}
  for i=1,math.min(limit,#tiles) do tile_rows[i]={name=tiles[i].name,position={x=tiles[i].position.x,y=tiles[i].position.y}} end
  return {platform=platform.index,surface=surface.name,center=center,radius=radius,entities=rows,
    returned_count=#rows,matched_count=#entities,truncated=scan_truncated or #entities>#rows,scan_truncated=scan_truncated,
    foundation={tiles=tile_rows,truncated=#tiles>#tile_rows},materials=materials,materials_truncated=materials_truncated,
    material_scope='scanned_ghosts',hub_inventory=inventory(platform)}
end
function M.rocket_cargo(ctx,p)
  for _,key in ipairs{'x','y'} do
    local n=p[key]
    if type(n)~='number' or n~=n or math.abs(n)>1000000 then error('finite silo x/y required') end
  end
  local found=ctx.surface.find_entities_filtered{position={p.x,p.y},radius=1,type='rocket-silo',force=ctx.force,limit=1}[1]
  if not found then error('no same-force rocket silo at coordinates') end
  local quality=p.quality or 'normal'
  if type(quality)~='string' or not prototypes.quality[quality] then error('unknown quality') end
  if p.quality and not p.item then error('quality requires item') end
  local proto=p.item and prototypes.item[text(p.item,'item')]
  if p.item and not proto then error('unknown item') end
  local inv=found.get_inventory(defines.inventory.rocket_silo_rocket)
  local lift=found.prototype.lift_weight
  local capacity=inv and inv.max_weight or lift
  if capacity and lift then capacity=math.min(capacity,lift) end
  local weight=inv and inv.weight or 0
  local contents=inv and inv.get_contents() or {}
  table.sort(contents,function(a,b) return a.name==b.name and a.quality<b.quality or a.name<b.name end)
  local entries={}
  for i=1,math.min(64,#contents) do entries[i]=contents[i] end
  local result={surface=ctx.surface.name,position={x=found.position.x,y=found.position.y},status=symbol(defines.rocket_silo_status,found.rocket_silo_status),
    rocket_ready=found.rocket_silo_status==defines.rocket_silo_status.rocket_ready,rocket_parts=found.rocket_parts,required_rocket_parts=found.prototype.rocket_parts_required,
    cargo_available=inv~=nil,lift_weight=lift,capacity=capacity,weight=weight,weight_remaining=capacity and math.max(0,capacity-weight),
    items=entries,items_truncated=#contents>#entries,slots=inv and #inv,inventory_type=inv and inv.max_weight and 'weight' or 'slots'}
  if proto then
    local itemweight=proto.weight
    if not capacity or itemweight<=0 then error('item or rocket weight capacity unavailable') end
    local byweight=math.floor(capacity/itemweight)
    local byslots=inv and not inv.max_weight and proto.stack_size*#inv or nil
    local insertable=inv and inv.get_insertable_count{name=p.item,quality=quality} or 0
    result.item={name=p.item,quality=quality,weight=itemweight,stack_size=proto.stack_size,
      max_count_by_weight=byweight,max_count_by_slots=byslots,nominal_max_count=byslots and math.min(byweight,byslots) or byweight,
      current_count=inv and inv.get_item_count{name=p.item,quality=quality} or 0,native_insertable_count=insertable,
      remaining_insertable_count=math.min(insertable,math.floor(math.max(0,capacity-weight)/itemweight))}
  end
  return result
end
function M.query(force,params)
  params=params or {}
  local limit=integer(params.limit or 20,'limit',50)
  local all={}
  if params.platform then all[1]=target(force,params.platform)
  else for _,p in pairs(force.platforms) do if p.valid then all[#all+1]=p end end end
  table.sort(all,function(a,b) return a.index<b.index end)
  local rows={}
  for i=1,math.min(limit,#all) do rows[i]=M.describe(all[i]) end
  local locations,connections={},{}
  for name in pairs(prototypes.space_location) do
    if force.is_space_location_unlocked(name) then locations[#locations+1]={name=name,planet=game.planets[name]~=nil} end
  end
  table.sort(locations,function(a,b) return a.name<b.name end)
  for _,c in pairs(prototypes.space_connection) do
    if force.is_space_location_unlocked(c.from.name) and force.is_space_location_unlocked(c.to.name) then
      connections[#connections+1]={from=c.from.name,to=c.to.name,length=c.length}
    end
  end
  table.sort(connections,function(a,b) return a.from==b.from and a.to<b.to or a.from<b.from end)
  local locations_total,connections_total=#locations,#connections
  while #locations>64 do table.remove(locations) end
  while #connections>128 do table.remove(connections) end
  return {platforms=rows,total_count=#all,returned_count=#rows,truncated=#rows<#all,locations=locations,connections=connections,
    locations_truncated=#locations<locations_total,connections_truncated=#connections<connections_total,
    platforms_unlocked=force.is_space_platforms_unlocked(),passenger_travel_unlocked=force.unlock_travel_to_space_platforms}
end
local function silo(c,p,allow_inflight)
  for _,key in ipairs{'x','y'} do
    local n=p[key]
    if type(n)~='number' or n~=n or math.abs(n)>1000000 then error('finite silo x/y coordinates required') end
  end
  local found=c.surface.find_entities_filtered{position={p.x,p.y},radius=1,type='rocket-silo',force=c.force,limit=1}[1]
  if not found then error('no shared-force rocket silo at coordinates') end
  if not c.can_reach_entity(found) then error('silo out of reach; walk closer first') end
  if not allow_inflight and found.rocket_silo_status~=defines.rocket_silo_status.rocket_ready then error('rocket silo is not ready') end
  return found
end
local function aboard(c)
  local p=c.surface.platform
  if not p or p.force~=c.force then error('character is not aboard a shared-force space platform') end
  return target(c.force,p.index)
end
function M.check(c,p)
  local allowed={action=true,observed_tick=true}
  local kind=p.action
  if kind=='create_space_platform' then
    allowed.name=true; allowed.starter_pack=true; allowed.quality=true
  elseif kind=='launch_to_platform' or kind=='launch_platform_cargo' then
    allowed.platform=true; allowed.x=true; allowed.y=true
  elseif kind=='set_platform_destination' then allowed.platform=true; allowed.destination=true
  elseif kind~='drop_to_planet' then error('unknown platform action') end
  for key in pairs(p) do if not allowed[key] then error('unknown platform action field '..tostring(key)) end end
  if M.in_transit(c) then error('wait for cargo pod transit first') end
  if c.vehicle then error('leave the vehicle first') end
  if kind=='create_space_platform' then
    text(p.name,'name')
    local starter=p.starter_pack or 'space-platform-starter-pack'
    local quality=p.quality or 'normal'
    text(starter,'starter_pack'); text(quality,'quality')
    local item=prototypes.item[starter]
    if not item or item.type~='space-platform-starter-pack' then error('item is not a platform starter pack') end
    if not prototypes.quality[quality] or not c.force.is_quality_unlocked(quality) then error('quality is not unlocked') end
    if not c.force.is_space_platforms_unlocked() then error('space platform technology is not unlocked') end
    local planet=c.surface.planet
    if not planet or not c.force.is_space_location_unlocked(planet.name) then error('character must be on a discovered planet') end
    return {planet=planet.name,starter=starter,quality=quality}
  elseif kind=='launch_to_platform' or kind=='launch_platform_cargo' then
    local platform=target(c.force,p.platform)
    local planet=c.surface.planet
    if not planet or not platform.space_location or platform.space_location.name~=planet.name then error('platform must be in the current planet orbit') end
    local pending=kind=='launch_platform_cargo' and platform.state==defines.space_platform_state.starter_pack_on_the_way
    local launch=silo(c,p,pending)
    if pending then return {platform=platform,silo=launch,already_in_transit=true} end
    if kind=='launch_to_platform' then
      if not c.force.unlock_travel_to_space_platforms then error('passenger travel is not unlocked') end
      if not platform.hub then error('platform is not built; deliver its starter pack first') end
      if not c.get_main_inventory().is_empty() then error('empty main inventory before passenger launch') end
      if c.crafting_queue and #c.crafting_queue>0 then error('finish crafting before passenger launch') end
      local cargo=launch.get_inventory(defines.inventory.rocket_silo_rocket)
      if cargo and not cargo.is_empty() then error('unload rocket cargo before passenger launch') end
    else
      local inv=launch.get_inventory(defines.inventory.rocket_silo_rocket)
      if not inv or inv.is_empty() then error('load rocket cargo before launching') end
      if launch.prototype.lift_weight and inv.weight>launch.prototype.lift_weight then error('rocket cargo exceeds native lift weight') end
      if not platform.hub then
        local pack=platform.starter_pack
        if not pack or inv.get_item_count(pack)<1 then error('rocket needs the matching starter pack and quality') end
      end
    end
    return {platform=platform,silo=launch}
  elseif kind=='set_platform_destination' then
    local platform=target(c.force,p.platform)
    local dest=text(p.destination,'destination')
    if not prototypes.space_location[dest] or not c.force.is_space_location_unlocked(dest) then error('destination is not discovered by this force') end
    if not platform.hub then error('platform is not built') end
    if platform.space_connection then error('wait for platform arrival before changing destination') end
    if not platform.space_location then error('platform is not stopped at a location') end
    -- One explicit connected leg, no guessed routing through undiscovered stops.
    local from=platform.space_location.name
    local connected=from==dest
    for _,connection in pairs(prototypes.space_connection) do
      if connection.from.name==from and connection.to.name==dest or connection.to.name==from and connection.from.name==dest then connected=true end
    end
    if not connected then error('destination is not directly connected; choose an intermediate location') end
    -- Do not detach a shared group or silently discard interrupts.
    local schedule=platform.get_schedule()
    if schedule.group and schedule.group~='' then error('platform has a schedule group; edit it in game first') end
    if schedule.interrupt_count>0 then error('platform has schedule interrupts; edit them in game first') end
    return {platform=platform,destination=dest}
  else
    local platform=aboard(c)
    local loc=platform.space_location
    local planet=loc and game.planets[loc.name]
    if not planet then error('platform must be stopped above a planet before dropping') end
    if not c.force.is_space_location_unlocked(planet.name) then error('planet is not discovered by this force') end
    if not platform.hub or not platform.hub.valid then error('platform hub unavailable') end
    return {platform=platform,planet=planet}
  end
end
function M.apply(c,p,request_id)
  local checked=M.check(c,p)
  if p.action=='create_space_platform' then
    local platform=c.force.create_space_platform{name=p.name,planet=checked.planet,starter_pack={name=checked.starter,quality=checked.quality}}
    if not platform then error('engine refused platform creation') end
    return {platform=M.describe(platform),phase='awaiting_starter_pack'}
  elseif p.action=='launch_to_platform' or p.action=='launch_platform_cargo' then
    local platform=checked.platform
    if checked.already_in_transit then return {platform=platform.index,phase='already_in_transit',arrival_verified=false} end
    local destination=platform.hub and {type=defines.cargo_destination.station,station=platform.hub}
      or {type=defines.cargo_destination.space_platform,space_platform=platform}
    if not checked.silo.launch_rocket(destination,p.action=='launch_to_platform' and c or nil) then error('rocket silo refused launch') end
    return {platform=platform.index,phase='launch_ordered',arrival_verified=false}
  elseif p.action=='set_platform_destination' then
    checked.platform.schedule={current=1,records={{station=checked.destination,wait_conditions={{type='time',ticks=4294967295}}}}}
    checked.platform.paused=false
    return {platform=M.describe(checked.platform),phase='travel_ordered',arrival_verified=false}
  else
    -- Hub hatches create real pods; setting a destination starts normal flight.
    local pod=checked.platform.hub.create_cargo_pod()
    if not pod then error('no available cargo hatch; wait before dropping') end
    local ok,err=pcall(function()
      pod.cargo_pod_destination={type=defines.cargo_destination.surface,surface=checked.planet.create_surface()}
    end)
    if not ok then if pod.valid then pod.destroy() end; error(err) end
    -- 2.1.22 set_passenger silently refuses this playerless character. Keep the
    -- actor locked aboard until this exact pod lands; no LuaPlayer is borrowed
    -- or created. The engine still owns the flight, landing site and timing.
    storage.ai_player.space_transfer={id=request_id,character=c,pod=pod,origin=c.surface,force=c.force,planet=checked.planet.name,started_tick=game.tick,deadline=game.tick+36000}
    return {platform=checked.platform.index,planet=checked.planet.name,phase='drop_ordered',arrival_verified=false}
  end
end
function M.in_transit(c)
  local transfer=storage.ai_player and storage.ai_player.space_transfer
  return c.cargo_pod~=nil or transfer~=nil and transfer.character==c
end
local function settle(t,status,detail)
  storage.ai_player.last_space_transfer={id=t.id,status=status,detail=detail,planet=t.planet,started_tick=t.started_tick,tick=game.tick,arrival_verified=status=='landed'}
  storage.ai_player.space_transfer=nil
end
function M.transit(c)
  local t=storage.ai_player.space_transfer
  if t and t.character==c then return {id=t.id,state=t.landing and 'touchdown' or t.pod.valid and t.pod.cargo_pod_state or 'unavailable',planet=t.planet,started_tick=t.started_tick} end
  if c.cargo_pod then return {state=c.cargo_pod.cargo_pod_state,surface=c.surface.name} end
end
function M.tick()
  local t=storage.ai_player and storage.ai_player.space_transfer
  if not t then return end
  if t.landing and game.tick>t.landing.tick then
    local c,landing=t.character,t.landing
    if not c.valid or c.surface~=t.origin or t.force and c.force~=t.force or c.cargo_pod or c.vehicle then settle(t,'failed','character moved or became unavailable during transit'); return end
    if not landing.surface.valid then settle(t,'failed','landing surface unavailable'); return end
    -- Touchdown can still apply impact damage later in its event tick. Move on
    -- the following tick, outside the pod footprint, never into the crash.
    local position=landing.surface.find_non_colliding_position(c.name,{x=landing.position.x+6,y=landing.position.y},16,0.5)
    if not position or not c.teleport(position,landing.surface) then settle(t,'failed','no safe character landing position'); return end
    settle(t,'landed')
  elseif not t.character.valid or not t.pod.valid and not t.landing then settle(t,'failed','character or cargo pod lost before touchdown')
  elseif game.tick>=t.deadline then settle(t,'failed','cargo pod touchdown deadline reached') end
end
function M.landed(event)
  local t=storage.ai_player and storage.ai_player.space_transfer
  if not t or event.cargo_pod~=t.pod then return end
  local pod=event.cargo_pod
  if not pod.valid or not pod.surface.planet or pod.surface.planet.name~=t.planet then settle(t,'failed','cargo pod landed on an unexpected surface'); return end
  t.landing={surface=pod.surface,position={x=pod.position.x,y=pod.position.y},tick=game.tick}
end
return M
