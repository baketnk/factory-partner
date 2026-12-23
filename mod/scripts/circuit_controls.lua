-- Bounded ordinary circuit controls. Never use script/radar wire origins or
-- bypass wire reach. Native 2.1 red/green shortcut wires consume no items.
local M={}
local CONNECTORS={circuit_red='red',circuit_green='green',combinator_input_red='red',combinator_input_green='green',
  combinator_output_red='red',combinator_output_green='green'}
local COMPARATORS={['=']='=',['>']='>',['<']='<',['>=']='≥',['<=']='≤',['!=']='≠',['≥']='≥',['≤']='≤',['≠']='≠'}
local function combinator(e)
  return e.type=='arithmetic-combinator' or e.type=='decider-combinator' or e.type=='selector-combinator'
end
local function ref(e)
  return {name=e.name,type=e.type,unit_number=e.unit_number,position={x=e.position.x,y=e.position.y},force=e.force.name,surface=e.surface.name}
end
local function quality(q)
  if type(q)=='string' then return q end
  return q and q.name or 'normal'
end
local function signal_read(s)
  if not s or not s.name then return nil end
  return {type=s.type or 'item',name=s.name,quality=quality(s.quality)}
end
local function signal(s)
  if type(s)~='table' then error('signal must be an object') end
  for k in pairs(s) do if k~='type' and k~='name' and k~='quality' then error('unknown signal field '..tostring(k)) end end
  local kind=s.type or 'item'
  local catalog=kind=='item' and prototypes.item or kind=='fluid' and prototypes.fluid or kind=='virtual' and prototypes.virtual_signal
  if not catalog or type(s.name)~='string' or not catalog[s.name] then error('unknown signal type/name') end
  if s.name=='signal-each' or s.name=='signal-anything' or s.name=='signal-everything' then error('wildcard circuit signals are not supported') end
  local q=s.quality or 'normal'
  if type(q)~='string' or not prototypes.quality[q] then error('unknown signal quality') end
  if kind~='item' and q~='normal' then error('non-item circuit signals have no quality') end
  return {type=kind,name=s.name,quality=q}
end
local function condition(p)
  if type(p.circuit_enabled)~='boolean' then error('circuit_enabled must be boolean') end
  local input=p.condition
  if not input then
    if p.circuit_enabled then error('enabling requires a complete condition') end
    return nil
  end
  if type(input)~='table' then error('condition must be an object') end
  for k in pairs(input) do
    if k~='first_signal' and k~='second_signal' and k~='constant' and k~='comparator' then error('unknown condition field '..tostring(k)) end
  end
  if not COMPARATORS[input.comparator] then error('invalid circuit comparator') end
  if (input.constant~=nil)==(input.second_signal~=nil) then error('condition needs exactly one of constant or second_signal') end
  local out={first_signal=signal(input.first_signal),comparator=COMPARATORS[input.comparator]}
  if input.constant~=nil then
    local n=input.constant
    if type(n)~='number' or n~=n or n%1~=0 or n< -2147483648 or n>2147483647 then error('constant must be a signed 32-bit integer') end
    out.constant=n
  else out.second_signal=signal(input.second_signal) end
  return out
end
local function endpoint(c,e,x,y)
  if not e or not e.valid or e.type=='entity-ghost' or e.type=='tile-ghost' or e.type=='character' then error('circuit endpoint must be a real entity') end
  if e.force~=c.force or e.surface~=c.surface then error('circuit endpoint must belong to your force and surface') end
  if type(x)~='number' or type(y)~='number' or x~=x or y~=y or math.abs(x)>1000000 or math.abs(y)>1000000 then error('finite endpoint coordinates required') end
  if math.abs(e.position.x-x)>0.02 or math.abs(e.position.y-y)>0.02 then error('use exact inspected circuit endpoint coordinates') end
  if not c.can_reach_entity(e) then error('circuit endpoint is out of reach') end
end
local function connector_id(e,name,wire)
  if not CONNECTORS[name] or CONNECTORS[name]~=wire then error('connector and wire color must match') end
  if combinator(e)~=(name:find('combinator_',1,true)~=nil) then error('use explicit input/output connectors for combinators; generic circuit connectors for other entities') end
  local id=defines.wire_connector_id[name]
  if id==nil then error('unsupported circuit connector') end
  return id
end
function M.connector_name(e,id)
  local names=combinator(e) and {'combinator_input_red','combinator_input_green','combinator_output_red','combinator_output_green'} or {'circuit_red','circuit_green'}
  for _,n in ipairs(names) do if defines.wire_connector_id[n]==id then return n end end
  return tostring(id)
end
function M.links(connector,limit)
  local rows={}
  for i,link in ipairs(connector.connections or {}) do
    if i>256 then break end
    local target=link.target
    if target and target.valid then
      local origin=(link.origin==nil or link.origin==defines.wire_origin.player) and 'player' or link.origin==defines.wire_origin.script and 'script' or 'radars'
      rows[#rows+1]={target=ref(target.owner),target_connector=M.connector_name(target.owner,target.wire_connector_id),origin=origin}
    end
  end
  table.sort(rows,function(a,b)
    if a.target.position.x~=b.target.position.x then return a.target.position.x<b.target.position.x end
    if a.target.position.y~=b.target.position.y then return a.target.position.y<b.target.position.y end
    if a.target_connector~=b.target_connector then return a.target_connector<b.target_connector end
    return a.origin<b.origin
  end)
  local total=connector.connection_count or #rows
  while #rows>limit do rows[#rows]=nil end
  return rows,total
end
function M.condition_state(e)
  local cb=e.get_control_behavior()
  local out={enabled=cb and cb.circuit_enable_disable or false,disabled=cb and cb.disabled or false}
  local native=cb and cb.circuit_condition
  if native then
    out.condition={first_signal=signal_read(native.first_signal),second_signal=signal_read(native.second_signal),
      comparator=native.comparator,constant=native.constant,fulfilled=native.fulfilled}
  end
  return out
end
function M.check(c,p,e,target)
  local allowed={action=true,x=true,y=true,name=true,observed_tick=true}
  if p.action=='set_inserter_condition' then allowed.circuit_enabled=true; allowed.condition=true
  else
    for _,k in ipairs{'target_x','target_y','target_name','wire','source_connector','target_connector'} do allowed[k]=true end
  end
  for k in pairs(p) do if not allowed[k] then error('unknown circuit control field '..tostring(k)) end end
  local tech=c.force.technologies['circuit-network']
  if not tech or not tech.researched then error('circuit-network research required') end
  endpoint(c,e,p.x,p.y)
  if p.action=='set_inserter_condition' then
    if e.type~='inserter' then error('circuit condition target must be an inserter') end
    return condition(p)
  end
  if p.action~='connect_wire' and p.action~='disconnect_wire' then error('unknown circuit control action') end
  if p.wire~='red' and p.wire~='green' then error('wire must be red or green') end
  endpoint(c,target,p.target_x,p.target_y)
  if e==target then error('wire endpoints must be distinct entities') end
  local a=connector_id(e,p.source_connector,p.wire)
  local b=connector_id(target,p.target_connector,p.wire)
  -- Read-only eligibility never allocates a connector. Engine support/range is
  -- rechecked at application if a connector has not yet been allocated.
  local from,to=e.get_wire_connector(a,false),target.get_wire_connector(b,false)
  if p.action=='connect_wire' and from and to and not from.can_wire_reach(to) then error('wire exceeds native connector reach') end
  return a,b
end
function M.apply(c,p,e,target)
  local a,b=M.check(c,p,e,target)
  if p.action=='set_inserter_condition' then
    local cb=e.get_or_create_control_behavior()
    if not cb then error('inserter has no circuit control behavior') end
    if a then cb.circuit_condition=a end
    cb.circuit_enable_disable=p.circuit_enabled
    return {entity=ref(e),inserter={circuit=M.condition_state(e)}}
  end
  local from,to=e.get_wire_connector(a,p.action=='connect_wire'),target.get_wire_connector(b,p.action=='connect_wire')
  local connected,changed=false,false
  if from and to then
    local before=from.is_connected_to(to,defines.wire_origin.player)
    if p.action=='connect_wire' then
      if not from.can_wire_reach(to) then error('wire exceeds native connector reach') end
      if not before then changed=from.connect_to(to,true,defines.wire_origin.player) end
      connected=from.is_connected_to(to,defines.wire_origin.player)
      if not connected then error('native wire connection rejected') end
    else
      if before then changed=from.disconnect_from(to,defines.wire_origin.player) end
      connected=from.is_connected_to(to,defines.wire_origin.player)
      if connected then error('native wire disconnection rejected') end
    end
  elseif p.action=='connect_wire' then error('connector unavailable on circuit endpoint') end
  return {from=ref(e),to=ref(target),wire=p.wire,source_connector=p.source_connector,target_connector=p.target_connector,
    connected=connected,changed=changed}
end
return M
