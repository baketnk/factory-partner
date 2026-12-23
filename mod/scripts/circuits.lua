-- Factorio 2.1.22 read-only circuit samples. Never allocate connectors or
-- control behaviors. Network IDs are transient engine identities, not saved names.
local M = {}
local circuit_controls = require('scripts.circuit_controls')
local MAX_SCAN = 4096
local CONNECTORS = {}
for _, name in ipairs{'circuit_red','circuit_green','combinator_input_red','combinator_input_green','combinator_output_red','combinator_output_green'} do
  CONNECTORS[name] = defines.wire_connector_id[name]
end
local function integer(n, name, default, high)
  if n == nil then return default end
  if type(n) ~= 'number' or n ~= n or n % 1 ~= 0 or n < 1 or n > high then error(name .. ' must be an integer from 1 to ' .. high) end
  return n
end
local function wire_name(c)
  if c.wire_type == defines.wire_type.red then return 'red' end
  if c.wire_type == defines.wire_type.green then return 'green' end
end
local function connector_name(e, id)
  -- Generic circuit and combinator-input IDs alias in 2.1.22. Name them by
  -- entity kind, rather than nondeterministic reverse lookup through pairs().
  local combinator = e.type == 'arithmetic-combinator' or e.type == 'decider-combinator' or e.type == 'selector-combinator'
  local names = combinator and {'combinator_input_red','combinator_input_green','combinator_output_red','combinator_output_green'} or {'circuit_red','circuit_green'}
  for _, name in ipairs(names) do if id == CONNECTORS[name] then return name end end
  return tostring(id)
end
local function signal_id(id)
  return {type = id.type or 'item', name = id.name, quality = id.quality or 'normal'}
end
local function ref(e)
  return {name=e.name,type=e.type,unit_number=e.unit_number,position={x=e.position.x,y=e.position.y},surface=e.surface.name,force=e.force.name}
end
local function sample(e, connector, limit)
  local wire = wire_name(connector)
  local net = e.get_circuit_network(connector.wire_connector_id)
  local connected = net ~= nil and net.valid
  local signals = {}
  if connected then
    for _, s in ipairs(net.signals or {}) do
      local entry = signal_id(s.signal)
      entry.count = s.count
      signals[#signals+1] = entry
    end
  end
  table.sort(signals,function(a,b)
    if a.type ~= b.type then return a.type < b.type end
    if a.name ~= b.name then return a.name < b.name end
    return a.quality < b.quality
  end)
  local count = #signals
  while #signals > limit do signals[#signals] = nil end
  local links,link_count=circuit_controls.links(connector,16)
  return {wire=wire,connector=connector_name(e, connector.wire_connector_id),connected=connected,
    connections=links,connection_count=link_count,connections_truncated=link_count>#links,
    network_id=connected and net.network_id or nil,connected_circuit_count=connected and net.connected_circuit_count or 0,
    signals=signals,signal_count=count,signals_truncated=count>#signals,sample_tick=game.tick-1}
end
local function connectors(e)
  local out = {}
  for _, c in pairs(e.get_wire_connectors(false)) do
    if wire_name(c) then out[#out+1] = c end
  end
  table.sort(out,function(a,b)return a.wire_connector_id < b.wire_connector_id end)
  return out
end
local function position_less(a,b)
  if a.position.x ~= b.position.x then return a.position.x < b.position.x end
  if a.position.y ~= b.position.y then return a.position.y < b.position.y end
  if a.name ~= b.name then return a.name < b.name end
  return (a.unit_number or 0) < (b.unit_number or 0)
end
function M.read(ctx,p)
  p = p or {}
  local allowed={x=true,y=true,name=true,entity=true,type=true,radius=true,connector=true,wire=true,signal_limit=true}
  for k in pairs(p) do if not allowed[k] then error('read_circuit_networks does not accept parameter '..tostring(k)) end end
  if type(p.x)~='number' or type(p.y)~='number' or p.x~=p.x or p.y~=p.y or math.abs(p.x)>1000000 or math.abs(p.y)>1000000 then error('finite x,y coordinates required') end
  local radius=p.radius or 4
  if type(radius)~='number' or radius~=radius or radius<=0 or radius>16 then error('radius must be greater than 0 and at most 16') end
  if p.name and p.entity and p.name~=p.entity then error('name and entity filters conflict') end
  if p.wire and p.wire~='red' and p.wire~='green' then error('wire must be red or green') end
  if p.connector and not CONNECTORS[p.connector] then error('unknown symbolic connector') end
  if p.connector and p.wire and not p.connector:find(p.wire,1,true) then error('connector and wire conflict') end
  local limit=integer(p.signal_limit,'signal_limit',32,128)
  local raw=ctx.surface.find_entities_filtered{position={x=p.x,y=p.y},radius=radius,name=p.name or p.entity,type=p.type,force=ctx.force,limit=MAX_SCAN+1}
  local truncated=#raw>MAX_SCAN
  while #raw>MAX_SCAN do raw[#raw]=nil end
  table.sort(raw,function(a,b)
    local da=(a.position.x-p.x)^2+(a.position.y-p.y)^2
    local db=(b.position.x-p.x)^2+(b.position.y-p.y)^2
    if da~=db then return da<db end
    return position_less(a,b)
  end)
  local e=raw[1]
  if not e then error('no matching shared-force entity') end
  local rows={}
  for _,c in ipairs(connectors(e)) do
    if (not p.connector or CONNECTORS[p.connector]==c.wire_connector_id) and (not p.wire or p.wire==wire_name(c)) then
      rows[#rows+1]=sample(e,c,limit)
    end
  end
  if p.connector and #rows==0 then error('connector unavailable or unallocated on target') end
  return {tick=game.tick,entity=ref(e),networks=rows,returned_count=#rows,scan_truncated=truncated,nearest_complete=not truncated}
end
local function radar_ref(e)
  local entry=ref(e)
  local cb=e.get_control_behavior()
  local mode=cb and cb.mode
  entry.mode=mode==defines.control_behavior.radar.mode.universe and 'universe' or 'surface'
  if cb and cb.universe_channel then entry.universe_channel=signal_id(cb.universe_channel) end
  entry.power=e.energy
  for name,value in pairs(defines.entity_status) do if e.status==value then entry.status=name; break end end
  return entry
end
function M.radars(ctx,p)
  p=p or {}
  for k in pairs(p) do if k~='surface' and k~='limit' and k~='signal_limit' then error('get_radar_networks does not accept parameter '..tostring(k)) end end
  if p.surface and (type(p.surface)~='string' or p.surface=='') then error('surface must be a name') end
  local surface=ctx.surface
  if p.surface then
    surface=game.surfaces[p.surface]
    if not surface then error('unknown surface') end
  end
  local limit=integer(p.limit,'limit',8,32)
  local signal_limit=integer(p.signal_limit,'signal_limit',32,128)
  local raw=surface.find_entities_filtered{type='radar',force=ctx.force,limit=MAX_SCAN+1}
  local scan_truncated=#raw>MAX_SCAN
  while #raw>MAX_SCAN do raw[#raw]=nil end
  table.sort(raw,position_less)
  local radars, networks, by_key={},{},{}
  for i=1,math.min(limit,#raw) do
    local e=raw[i]
    local r=radar_ref(e)
    r.connections={}
    for _,c in ipairs(connectors(e)) do
      local row=sample(e,c,signal_limit)
      local key=row.connected and (row.wire..':'..row.network_id) or nil
      r.connections[#r.connections+1]={wire=row.wire,connector=row.connector,connected=row.connected,network_id=row.network_id}
      if key then
        if not by_key[key] then
          row.radars={}
          by_key[key]=row
          networks[#networks+1]=row
        end
        by_key[key].radars[#by_key[key].radars+1]=e.unit_number
      end
    end
    radars[#radars+1]=r
  end
  table.sort(networks,function(a,b)if a.wire~=b.wire then return a.wire<b.wire end return a.network_id<b.network_id end)
  local network_count=#networks
  while #networks>limit do networks[#networks]=nil end
  return {tick=game.tick,surface=surface.name,force=ctx.force.name,radars=radars,networks=networks,
    radar_count=#radars,scanned_count=#raw,radars_truncated=scan_truncated or #raw>#radars,
    network_count=network_count,networks_truncated=network_count>#networks,scan_truncated=scan_truncated,
    truncated=scan_truncated or #raw>#radars or network_count>#networks}
end
function M.observe(c)
  return M.radars({surface=c.surface,force=c.force},{})
end
return M
