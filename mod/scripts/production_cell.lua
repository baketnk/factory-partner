-- Read-only, bounded item-logistics overview. Factorio 2.1.22 engine targets
-- and belt links, NOT proximity guesses, lane routing or proof of item delivery.
local M = {}
local MACHINE_TYPES = {'assembling-machine','furnace','rocket-silo','mining-drill','lab'}
local BELT_TYPES = {'transport-belt','underground-belt','splitter'}
local SCANS = {machines=256, inserters=512, belts=1024}
local MAX_INSERTERS, MAX_SIDE, MAX_COMPONENTS, MAX_ENDS = 48, 4, 16, 4
local MAX_STOCK, MAX_RECIPE = 3, 8
local CRAFTING = {['assembling-machine']=true, furnace=true, ['rocket-silo']=true}
local STATUS = {}
for name, value in pairs(defines.entity_status or {}) do STATUS[value] = name end

local function pos(p) return {x=p.x, y=p.y} end
local function distance2(a,b) return (a.x-b.x)^2 + (a.y-b.y)^2 end
local function less(a,b,center)
  local da,db = distance2(a.position,center),distance2(b.position,center)
  if da~=db then return da<db end
  if a.position.x~=b.position.x then return a.position.x<b.position.x end
  if a.position.y~=b.position.y then return a.position.y<b.position.y end
  if a.name~=b.name then return a.name<b.name end
  return a.unit_number<b.unit_number
end
local function ref(e)
  if not e or not e.valid then return nil end
  return {unit_number=e.unit_number, name=e.name, type=e.type,
    position=pos(e.position), force=e.force.name}
end
local function scan(ctx,center,radius,types,key)
  -- The extra entity is a sentinel, not a retained node/detail candidate. It
  -- may still appear as an engine target or an external boundary reference.
  local raw=ctx.surface.find_entities_filtered{position=center,radius=radius,
    type=types,force=ctx.force,limit=SCANS[key]+1}
  local cut=#raw>SCANS[key]
  if cut then raw[#raw]=nil end
  table.sort(raw,function(a,b) return less(a,b,center) end)
  return raw,{scanned_count=#raw,scan_limit=SCANS[key],scan_truncated=cut,nearest_complete=not cut}
end
local function limited(list,n)
  local out={}
  for i=1,math.min(n,#list) do out[i]=list[i] end
  return {entries=out,count=#list,truncated=#list>#out}
end
local function stock(inv)
  local items=inv and inv.get_contents() or {}
  table.sort(items,function(a,b)
    if a.count~=b.count then return a.count>b.count end
    if a.name~=b.name then return a.name<b.name end
    return a.quality<b.quality
  end)
  return limited(items,MAX_STOCK)
end
local function recipe_ids(items)
  -- Deliberately identities only. Recipe quantities/probabilities, productivity,
  -- quality and temperature constraints belong in detailed recipe inspection.
  local ids={}
  for i=1,math.min(MAX_RECIPE,#items) do ids[i]={name=items[i].name,type=items[i].type} end
  return {entries=ids,count=#items,truncated=#items>#ids}
end

local function belt_graph(entities,scan_truncated)
  local nodes,order={},{}
  for _,e in ipairs(entities) do
    nodes[e.unit_number]={entity=e,adjacent={},inputs=0,outputs=0,boundaries={}}
    order[#order+1]=e.unit_number
  end
  local seen={}
  local function edge(a,b)
    if not a or not b or not a.valid or not b.valid then return end
    local key=tostring(a.unit_number)..':'..tostring(b.unit_number)
    if seen[key] then return end
    seen[key]=true
    local from,to=nodes[a.unit_number],nodes[b.unit_number]
    if from then
      from.outputs=from.outputs+1
      if to then from.adjacent[b.unit_number]=true
      else from.boundaries[#from.boundaries+1]={direction='output',inside=ref(a),outside=ref(b)} end
    end
    if to then
      to.inputs=to.inputs+1
      if from then to.adjacent[a.unit_number]=true
      else to.boundaries[#to.boundaries+1]={direction='input',inside=ref(b),outside=ref(a)} end
    end
  end
  for _,id in ipairs(order) do
    local e=nodes[id].entity
    local neighbours=e.belt_neighbours
    for _,other in ipairs(neighbours.outputs) do edge(e,other) end
    for _,other in ipairs(neighbours.inputs) do edge(other,e) end
    if e.type=='underground-belt' then
      local other=e.underground_belt_neighbour
      if e.belt_to_ground_type=='input' then edge(e,other) else edge(other,e) end
    end
  end
  local membership,components={},{}
  for _,seed in ipairs(order) do
    if not membership[seed] then
      local id=#components+1
      local rec={id=id,count=0,underground_count=0,splitter_count=0,
        inputs={},outputs={},boundary_connections={}}
      local inputs,outputs,boundaries={},{},{}
      components[id]=rec
      local queue,head={seed},1; membership[seed]=id
      while head<=#queue do
        local node=nodes[queue[head]]; head=head+1
        local e=node.entity; rec.count=rec.count+1
        if not rec.bounds then rec.bounds={min_x=e.position.x,max_x=e.position.x,min_y=e.position.y,max_y=e.position.y}
        else
          local b=rec.bounds
          b.min_x=math.min(b.min_x,e.position.x); b.max_x=math.max(b.max_x,e.position.x)
          b.min_y=math.min(b.min_y,e.position.y); b.max_y=math.max(b.max_y,e.position.y)
        end
        if e.type=='splitter' then rec.splitter_count=rec.splitter_count+1 end
        if e.type=='underground-belt' then rec.underground_count=rec.underground_count+1 end
        if node.inputs==0 then inputs[#inputs+1]=ref(e) end
        if node.outputs==0 then outputs[#outputs+1]=ref(e) end
        for _,b in ipairs(node.boundaries) do boundaries[#boundaries+1]=b end
        local adjacent={}
        for other in pairs(node.adjacent) do adjacent[#adjacent+1]=other end
        table.sort(adjacent)
        for _,other in ipairs(adjacent) do
          if not membership[other] then membership[other]=id; queue[#queue+1]=other end
        end
      end
      rec.inputs=limited(inputs,MAX_ENDS); rec.outputs=limited(outputs,MAX_ENDS)
      rec.boundary_connections=limited(boundaries,MAX_ENDS)
      rec.open_boundary=#boundaries>0 or scan_truncated
      rec.truncated=rec.inputs.truncated or rec.outputs.truncated or rec.boundary_connections.truncated
    end
  end
  return membership,components
end

function M.query(ctx,p)
  local center=p.x and {x=p.x,y=p.y} or (ctx.character and ctx.character.position)
  if not center then error('no position; provide x,y') end
  local radius,limit=p.radius or 32,p.limit or 12
  if radius>64 then error('get_production_cell radius must be at most 64') end
  if limit%1~=0 or limit<1 or limit>24 then error('limit must be an integer from 1 to 24') end
  local machines,mm=scan(ctx,center,radius,MACHINE_TYPES,'machines')
  local inserters,im=scan(ctx,center,radius,'inserter','inserters')
  local belts,bm=scan(ctx,center,radius,BELT_TYPES,'belts')
  local membership,components=belt_graph(belts,bm.scan_truncated)
  local out={tick=game.tick,surface=ctx.surface.name,force=ctx.force.name,center=pos(center),radius=radius,
    local_only=true,connectivity='engine_targets_and_weak_belt_components_not_item_routing',
    machines={},inserters={},belt_components={},scans={machines=mm,inserters=im,belts=bm},
    machine_count=#machines,limits={machines=limit,inserters=MAX_INSERTERS,per_machine_side=MAX_SIDE,
      belt_components=MAX_COMPONENTS,belt_endpoints=MAX_ENDS,stock_entries=MAX_STOCK,recipe_entries=MAX_RECIPE}}
  local selected,attachments={},{}
  for i=1,math.min(limit,#machines) do
    local e=machines[i]
    local entry=ref(e)
    entry.direction=e.direction; entry.quality=e.quality.name
    entry.status=e.status and (STATUS[e.status] or ('status_'..tostring(e.status))) or nil
    entry.feeds={}; entry.outputs={}
    entry.feed_count=0; entry.output_count=0
    if CRAFTING[e.type] then
      local recipe,quality=e.get_recipe()
      if recipe then
        entry.recipe={name=recipe.name,quality=quality and quality.name,
          ingredients=recipe_ids(recipe.ingredients),products=recipe_ids(recipe.products)}
      end
      entry.input=stock(e.get_inventory(defines.inventory.crafter_input))
      entry.output=stock(e.get_output_inventory())
    elseif e.type=='lab' then entry.input=stock(e.get_inventory(defines.inventory.lab_input)) end
    out.machines[#out.machines+1]=entry
    selected[e.unit_number]=entry
  end
  -- Only engine-resolved targets associate inserters with machines. A rotated,
  -- long-handed or custom-vector inserter never uses guessed cardinal offsets.
  for _,e in ipairs(inserters) do
    local pickup,drop=e.pickup_target,e.drop_target
    local from=pickup and pickup.valid and selected[pickup.unit_number]
    local to=drop and drop.valid and selected[drop.unit_number]
    if from or to then
      attachments[e.unit_number]={entity=e,pickup=pickup,drop=drop}
      if from then from.output_count=from.output_count+1 end
      if to then to.feed_count=to.feed_count+1 end
    end
  end
  local included,touched,component_order={},{},{}
  local function endpoint(position,target)
    local result={position=pos(position),target=ref(target),has_target=target~=nil and target.valid}
    local id=target and target.valid and membership[target.unit_number]
    if id then
      result.belt_component=id
      if not touched[id] then touched[id]=true; component_order[#component_order+1]=id end
    end
    return result
  end
  local function include(a)
    local e=a.entity
    if not included[e.unit_number] then
      if #out.inserters>=MAX_INSERTERS then return false end
      local rec=ref(e)
      rec.pickup=endpoint(e.pickup_position,a.pickup); rec.drop=endpoint(e.drop_position,a.drop)
      rec.use_filters=e.use_filters; rec.filter_mode=e.inserter_filter_mode
      rec.status=e.status and (STATUS[e.status] or ('status_'..tostring(e.status))) or nil
      out.inserters[#out.inserters+1]=rec; included[e.unit_number]=true
    end
    return true
  end
  -- Prioritize nearest machines, then nearest inserters within the bounded
  -- scan. One inserter can appear on both machines, but is described just once.
  for _,machine in ipairs(out.machines) do
    for _,e in ipairs(inserters) do
      local a=attachments[e.unit_number]
      if a then
        local from=a.pickup and a.pickup.valid and a.pickup.unit_number==machine.unit_number
        local to=a.drop and a.drop.valid and a.drop.unit_number==machine.unit_number
        if ((from and #machine.outputs<MAX_SIDE) or (to and #machine.feeds<MAX_SIDE)) and include(a) then
          if from and #machine.outputs<MAX_SIDE then machine.outputs[#machine.outputs+1]=e.unit_number end
          if to and #machine.feeds<MAX_SIDE then machine.feeds[#machine.feeds+1]=e.unit_number end
        end
      end
    end
    machine.feeds_truncated=machine.feed_count>#machine.feeds
    machine.outputs_truncated=machine.output_count>#machine.outputs
  end
  -- Mining drills (and e.g. recyclers with a direct output) have no output
  -- inserter. Retain their engine drop point even when it targets bare ground.
  for i,machine in ipairs(out.machines) do
    local e=machines[i]
    if e.type=='mining-drill' or (CRAFTING[e.type] and e.drop_target) then
      machine.direct_output=endpoint(e.drop_position,e.drop_target)
    end
  end
  local emitted={}
  for i=1,math.min(MAX_COMPONENTS,#component_order) do
    local id=component_order[i]; emitted[id]=true
    out.belt_components[#out.belt_components+1]=components[id]
  end
  local function mark(endpoint_record)
    if endpoint_record and endpoint_record.belt_component then
      endpoint_record.belt_component_omitted=not emitted[endpoint_record.belt_component]
    end
  end
  for _,e in ipairs(out.inserters) do mark(e.pickup); mark(e.drop) end
  for _,e in ipairs(out.machines) do mark(e.direct_output) end
  local attachment_count=0
  for _ in pairs(attachments) do attachment_count=attachment_count+1 end
  out.inserter_count=attachment_count
  out.belt_component_count=#component_order
  out.machines_truncated=#machines>#out.machines
  out.inserters_truncated=attachment_count>#out.inserters
  out.belt_components_truncated=#component_order>#out.belt_components
  out.truncated=mm.scan_truncated or im.scan_truncated or bm.scan_truncated or out.machines_truncated
    or out.inserters_truncated or out.belt_components_truncated
  for _,e in ipairs(out.machines) do
    if e.feeds_truncated or e.outputs_truncated or (e.input and e.input.truncated)
      or (e.output and e.output.truncated) or (e.recipe and (e.recipe.ingredients.truncated or e.recipe.products.truncated)) then
      out.truncated=true
    end
  end
  for _,c in ipairs(out.belt_components) do if c.truncated then out.truncated=true end end
  out.returned_count=#out.machines
  return out
end
return M
