-- Factorio 2.1.22 LuaElectricSubNetwork.parent_network.flow_last_tick.
-- Flow energies are J/tick; rates below are W at Factorio's 60 ticks/s.
-- Satisfaction is a dimensionless fraction, not a rate. Network IDs are transient.
local M = {}
local MAX_SCAN, MAX_NETWORKS, MAX_SUBNETWORKS, MAX_DETAILS = 4096, 12, 4096, 48

local function finite(v) return type(v)=="number" and v==v and math.abs(v)<math.huge end
local function distance2(a,b) return (a.x-b.x)^2+(a.y-b.y)^2 end
local function primary(entity)
  -- Both electric poles and entities with electric energy sources support this.
  return entity.electric_network
end

local function snapshot(sub, detailed, cache)
  if not sub or not sub.valid then return nil end
  local network = sub.parent_network
  if not network or not network.valid then return {subnetwork_id=sub.id, available=false} end
  local flow = network.flow_last_tick
  local ids, key = {}, sub.id
  local subs = network.sub_networks
  for i=1,math.min(#subs,MAX_SUBNETWORKS) do
    local id=subs[i].id
    if id<key then key=id end
    if detailed and #ids<16 then ids[#ids+1]=id end
  end
  if cache then
    cache[sub.id]=key
    for i=1,math.min(#subs,MAX_SUBNETWORKS) do cache[subs[i].id]=key end
  end
  local out={network_id=key, subnetwork_id=sub.id, available=flow~=nil,
    subnetwork_count=#subs, subnetworks_truncated=#subs>MAX_SUBNETWORKS,
    sample_tick=game.tick-1}
  if detailed then out.subnetwork_ids=ids; out.subnetwork_ids_truncated=#subs>#ids end
  if not flow then return out end
  for field,source in pairs{capacity_w="maximum_production",demand_w="maximum_consumption",transfer_w="total_transfer"} do
    if finite(flow[source]) then out[field]=flow[source]*60 end
  end
  if finite(flow.primary_demand) and finite(flow.secondary_demand) then
    out.consumer_demand_w=(flow.primary_demand+flow.secondary_demand)*60
  end
  for _,field in ipairs{"consumption_satisfaction","production_satisfaction","accumulator_energy","accumulator_capacity"} do
    if finite(flow[field]) then out[field]=flow[field] end
  end
  if out.demand_w and out.demand_w<=0 then out.state="idle"
  elseif out.consumption_satisfaction then
    out.state=out.consumption_satisfaction>=0.99 and "satisfied" or ((out.capacity_w or 0)<=0 and "no_power" or "low_power")
  end
  return out
end

function M.describe(entity,detailed)
  local sub=primary(entity)
  if not sub and entity.type~="electric-pole" and entity.electric_buffer_size==nil then return {} end
  local out={power_network={connected=sub~=nil,primary_only=true}}
  if sub then
    out.electric_network_id=sub.id
    out.power_network.snapshot=snapshot(sub,detailed)
  end
  return out
end

local function nearer(center)
  return function(a,b)
    local da,db=distance2(a.position,center),distance2(b.position,center)
    if da~=db then return da<db end
    if a.position.x~=b.position.x then return a.position.x<b.position.x end
    if a.position.y~=b.position.y then return a.position.y<b.position.y end
    return (a.unit_number or 0)<(b.unit_number or 0)
  end
end

function M.observe(surface,force,position,radius)
  local raw=surface.find_entities_filtered{type="electric-pole",force=force,position=position,radius=radius,limit=MAX_SCAN+1}
  local truncated=#raw>MAX_SCAN
  while #raw>MAX_SCAN do raw[#raw]=nil end
  table.sort(raw,nearer(position))
  local seen,networks,cache={},{},{}
  local count,disconnected,details,assessed=0,0,0,0
  local assessment_truncated=false
  for _,pole in ipairs(raw) do
    local sub=pole.valid and primary(pole)
    if sub then
      if not cache[sub.id] then
        if details>=MAX_DETAILS then assessment_truncated=true; break end
        details=details+1
        local value=snapshot(sub,false,cache)
        local key=value.network_id or ("sub-"..sub.id)
        cache[sub.id]=key
        if not seen[key] then
          seen[key]=true; count=count+1
          if #networks<MAX_NETWORKS then
            value.anchor={name=pole.name,x=pole.position.x,y=pole.position.y}
            networks[#networks+1]=value
          end
        end
      end
    else disconnected=disconnected+1 end
    assessed=assessed+1
  end
  return {has_grid=#raw>0,scope="networks_with_local_pole_anchors",sample_tick=game.tick-1,networks=networks,
    sampled_poles=#raw,assessed_poles=assessed,disconnected_poles=disconnected,distinct_networks_sampled=count,
    scan_truncated=truncated,assessment_truncated=assessment_truncated,networks_truncated=count>#networks or assessment_truncated,
    truncated=truncated or assessment_truncated or count>#networks}
end

function M.query(ctx,params)
  local p=params or {}
  local allowed={x=true,y=true,name=true,entity=true,type=true,radius=true}
  for k in pairs(p) do if not allowed[k] then error("get_power_network does not accept "..tostring(k)) end end
  if (p.x==nil)~=(p.y==nil) then error("provide both x and y") end
  local center=p.x~=nil and {x=p.x,y=p.y} or (ctx.character and ctx.character.position)
  if not center or not finite(center.x) or not finite(center.y) or math.abs(center.x)>1e6 or math.abs(center.y)>1e6 then error("finite x/y required") end
  if p.name and p.entity and p.name~=p.entity then error("name and entity conflict") end
  for _,k in ipairs{"name","entity","type"} do
    if p[k]~=nil and (type(p[k])~="string" or #p[k]<1 or #p[k]>200) then error("invalid "..k) end
  end
  local radius=p.radius or 4
  if not finite(radius) or radius<=0 or radius>16 then error("radius must be greater than0 and at most16") end
  local raw=ctx.surface.find_entities_filtered{position=center,radius=radius,force=ctx.force,name=p.name or p.entity,type=p.type,limit=MAX_SCAN+1}
  local truncated=#raw>MAX_SCAN
  while #raw>MAX_SCAN do raw[#raw]=nil end
  table.sort(raw,nearer(center))
  local entity=raw[1]
  if not entity then error("no matching shared-force entity") end
  local out=M.describe(entity,true)
  out.entity={name=entity.name,type=entity.type,unit_number=entity.unit_number,position=entity.position,surface=entity.surface.name,force=entity.force.name}
  out.tick,out.scan_truncated,out.nearest_complete=game.tick,truncated,not truncated
  return out
end
return M
