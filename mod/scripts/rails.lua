-- Ground rail construction uses the engine's extension geometry, never guessed offsets.
local M = {}
local TYPES = {['straight-rail']=true, ['half-diagonal-rail']=true,
  ['curved-rail-a']=true, ['curved-rail-b']=true}
local ENDS = {'front', 'back'}
local CONNECTIONS = {'left', 'straight', 'right'}
local function distance(a,b) return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2) end
local function descriptor(e)
  return {unit_number=e.unit_number,name=e.name,position=e.position,direction=e.direction}
end
local function integer(n, max) return type(n)=='number' and n%1==0 and n>=1 and n<=max end
local function resolve(ctx, p)
  if not integer(p.rail_unit_number,4294967295) then error('rail_unit_number must be a positive integer') end
  local e = game.get_entity_by_unit_number(p.rail_unit_number)
  -- Vanilla rails lack the get-by-unit-number prototype flag. Resolve their
  -- IDs through a bounded local scan rather than changing vanilla prototypes.
  if not e and ctx.character then
    local found=ctx.surface.find_entities_filtered{position=ctx.character.position,radius=128,
      type={'straight-rail','half-diagonal-rail','curved-rail-a','curved-rail-b'},limit=4097}
    for i=1,math.min(#found,4096) do
      if found[i].unit_number==p.rail_unit_number then e=found[i]; break end
    end
    if not e and #found>4096 then error('local rail scan truncated; move closer to the target') end
  end
  if not e or not e.valid then error('ground rail not found within 128 tiles') end
  if not TYPES[e.type] then error('unsupported rail type: '..e.type) end
  if e.surface ~= ctx.surface or e.force ~= ctx.force then error('rail must be on your surface and force') end
  return e
end
local function quality(p)
  local q = p.quality or 'normal'
  if type(q) ~= 'string' or not prototypes.quality[q] then error('unknown quality') end
  return q
end
local function cost(name)
  local proto = prototypes.entity[name]
  if not proto or not TYPES[proto.type] then return nil end
  for _, stack in pairs(proto.items_to_place_this or {}) do
    if stack.name == 'rail' then return {name='rail',count=stack.count} end
  end
end
local function extensions(e, end_name)
  local out = {}
  for _, ext in ipairs(e.get_rail_end(defines.rail_direction[end_name]).get_rail_extensions('rail')) do
    if cost(ext.name) then out[#out+1] = ext end
  end
  return out
end
local function available(ctx, ext, q)
  local c = ctx.character
  if not c or not c.valid then return 'character unavailable' end
  if c.vehicle then return 'exit the vehicle before building rails' end
  if distance(c.position, ext.position) > c.reach_distance then return 'out of build reach; walk closer first' end
  local stack = cost(ext.name)
  if not stack then return 'unsupported ground rail' end
  if c.get_main_inventory().get_item_count{name=stack.name,quality=q} < stack.count then return 'not enough rail of requested quality' end
  if not ctx.surface.can_place_entity{name=ext.name,position=ext.position,direction=ext.direction,
    force=ctx.force,quality=q,build_check_type=defines.build_check_type.manual} then return 'placement blocked or wrong terrain' end
end
local function connections(e, end_name)
  local out = {}
  for _, turn in ipairs(CONNECTIONS) do
    local other, direction, reverse = e.get_connected_rail{
      rail_direction=defines.rail_direction[end_name],rail_connection_direction=defines.rail_connection_direction[turn]}
    if other then
      local d = descriptor(other)
      d.connection=turn
      d.rail_direction=direction
      d.reverse_connection=reverse
      out[#out+1]=d
    end
  end
  return out
end
function M.describe(e)
  if not TYPES[e.type] then return nil end
  local out = descriptor(e)
  out.ends = {}
  for _, name in ipairs(ENDS) do
    out.ends[name]={location=e.get_rail_end(defines.rail_direction[name]).location,connections=connections(e,name)}
  end
  return out
end
function M.query(ctx,p)
  local e, q = resolve(ctx,p), quality(p)
  local out = M.describe(e)
  out.quality=q
  for _, name in ipairs(ENDS) do
    local options = {}
    for index, ext in ipairs(extensions(e,name)) do
      local reason = available(ctx,ext,q)
      options[#options+1]={index=index,name=ext.name,position=ext.position,direction=ext.direction,
        goal=ext.goal,cost=cost(ext.name),available=reason==nil,reason=reason}
    end
    out.ends[name].extensions=options
  end
  return out
end
local function straight(e,end_name, options)
  local here = e.get_rail_end(defines.rail_direction[end_name]).location
  local selected
  for _, ext in ipairs(options) do
    local t=prototypes.entity[ext.name].type
    if (t=='straight-rail' or t=='half-diagonal-rail') and ext.goal.direction==here.direction and ext.goal.rail_layer==here.rail_layer then
      if selected then error('ambiguous straight extension; inspect and select a single piece') end
      selected=ext
    end
  end
  if not selected then error('no straight extension at this rail end') end
  return selected
end
local function validate(p)
  if p.rail_end~='front' and p.rail_end~='back' then error('rail_end must be front or back') end
  local n=p.count or 1
  if not integer(n,24) then error('count must be 1–24') end
  if p.extension_index~=nil and not integer(p.extension_index,64) then error('extension_index must be 1–64') end
  if n>1 and p.extension_index~=nil then error('batches require straight continuation; omit extension_index') end
  return n
end
function M.check(ctx,p)
  validate(p)
  local e,q=resolve(ctx,p),quality(p)
  local opts=extensions(e,p.rail_end)
  local ext=p.extension_index and opts[p.extension_index] or (not p.extension_index and straight(e,p.rail_end,opts))
  if not ext then error('extension_index not found; query get_rail_options again') end
  local reason=available(ctx,ext,q)
  if reason then error(reason) end
end
local function same_location(a,b)
  return distance(a.position,b.position)<0.01 and a.direction==b.direction and a.rail_layer==b.rail_layer
end
function M.build(ctx,p)
  local n=validate(p)
  local current,q=resolve(ctx,p),quality(p)
  local end_name=p.rail_end
  local out={status='completed',requested=n,placed=0,results={},spent=0,quality=q}
  for i=1,n do
    local ok, failure=pcall(function()
      local opts=extensions(current,end_name)
      local ext=p.extension_index and opts[p.extension_index] or (not p.extension_index and straight(current,end_name,opts))
      if not ext then error('extension_index not found; query get_rail_options again') end
      local reason=available(ctx,ext,q)
      if reason then error(reason) end
      local e=ctx.surface.create_entity{name=ext.name,position=ext.position,direction=ext.direction,force=ctx.force,quality=q}
      if not e then error('placement failed') end
      -- Confirm actual engine connectivity and the outgoing end before paying.
      local forward
      for _, name in ipairs(ENDS) do
        if same_location(e.get_rail_end(defines.rail_direction[name]).location,ext.goal) then forward=name end
      end
      local linked=false
      for _, neighbor in ipairs(connections(current,end_name)) do if neighbor.unit_number==e.unit_number then linked=true end end
      if not forward or not linked then e.destroy(); error('new rail did not connect as expected') end
      local stack=cost(ext.name)
      local removed=ctx.character.get_main_inventory().remove{name=stack.name,count=stack.count,quality=q}
      if removed~=stack.count then
        e.destroy()
        if removed>0 then ctx.character.get_main_inventory().insert{name=stack.name,count=removed,quality=q} end
        error('inventory changed before payment')
      end
      AIRegistry.add(e)
      out.placed=out.placed+1
      out.spent=out.spent+stack.count
      out.results[#out.results+1]=descriptor(e)
      current,end_name=e,forward
      script.raise_script_built{entity=e}
    end)
    if not ok then out.status='failed'; out.error=tostring(failure); break end
  end
  out.rail_unit_number=current.unit_number
  out.rail_end=end_name
  out.remaining=n-out.placed
  return out
end
return M
