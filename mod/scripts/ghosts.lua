-- Bounded, paid revival of one nearby vanilla ground-rail ghost.
local M = {}
local TYPES = {['straight-rail']=true,['half-diagonal-rail']=true,
  ['curved-rail-a']=true,['curved-rail-b']=true}
local function distance(a,b) return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2) end
local function quality(p)
  local q=p.quality or 'normal'
  if type(q)~='string' or not prototypes.quality[q] then error('unknown quality') end
  return q
end
local function unit(p)
  local n=p.ghost_unit_number
  if type(n)~='number' or n%1~=0 or n<1 or n>4294967295 then error('ghost_unit_number must be a positive 32-bit integer') end
  return n
end
local function find(ctx,n)
  local c=ctx.character
  if not c or not c.valid then error('character unavailable') end
  -- Ghosts are not guaranteed to be returned by get_entity_by_unit_number.
  local found=ctx.surface.find_entities_filtered{position=c.position,radius=128,type='entity-ghost',limit=4097}
  for i=1,math.min(#found,4096) do
    local e=found[i]
    if e.valid and e.unit_number==n then return e end
  end
  if #found>4096 then error('local ghost scan truncated; move closer to the target') end
  error('entity ghost not found within 128 tiles')
end
local function prototype(e)
  local p=e.ghost_prototype
  if not p or not TYPES[p.type] then error('only ground straight, half-diagonal and curved rail ghosts are supported') end
  return p
end
local function cost(proto)
  local items=proto.items_to_place_this
  if not items then return nil end
  for _,stack in pairs(items) do
    if type(stack.name)=='string' and type(stack.count)=='number' and stack.count>0 then
      return {name=stack.name,count=stack.count}
    end
  end
end
function M.describe(e)
  if not e or not e.valid or e.type~='entity-ghost' then return nil end
  local proto=e.ghost_prototype
  if not proto then return nil end
  local items={}
  for _,stack in pairs(proto.items_to_place_this or {}) do
    items[#items+1]={name=stack.name,count=stack.count}
  end
  return {unit_number=e.unit_number,ghost_name=e.ghost_name,ghost_type=proto.type,
    ghost_prototype=proto.name,position=e.position,direction=e.direction,
    quality=e.quality and e.quality.name or 'normal',items_to_place_this=items,
    plan=e.tags and e.tags.partner_plan or nil}
end
local function inspect(ctx,p)
  local c=ctx.character
  if not c or not c.valid then error('character unavailable') end
  if c.vehicle then error('exit the vehicle before reviving rails') end
  local e=find(ctx,unit(p)); local proto=prototype(e); local q=quality(p)
  if e.surface~=ctx.surface or e.force~=ctx.force then error('ghost must be on your surface and force') end
  if not c.can_reach_entity(e) then error('out of reach; walk closer first') end
  if e.quality.name~=q then error('requested quality does not match ghost quality') end
  local item=cost(proto)
  if not item then error('rail prototype has no placement item cost') end
  local inv=c.get_main_inventory()
  if not inv or inv.get_item_count{name=item.name,quality=q}<item.count then error('not enough '..item.name..' of requested quality') end
  if not ctx.surface.can_place_entity{name=proto.name,position=e.position,direction=e.direction,
      force=ctx.force,quality=q,build_check_type=defines.build_check_type.manual} then
    error('placement blocked or wrong terrain')
  end
  return e,proto,q,item,inv
end
function M.check(c,p)
  inspect({character=c,surface=c and c.surface,force=c and c.force},p)
end
function M.run(c,p)
  local ctx={character=c,surface=c and c.surface,force=c and c.force}
  local ghost,proto,q,item,inv=inspect(ctx,p)
  local detail=M.describe(ghost)
  local removed=inv.remove{name=item.name,count=item.count,quality=q}
  if removed~=item.count then
    if removed>0 then inv.insert{name=item.name,count=removed,quality=q} end
    error('inventory changed before payment')
  end
  local ok,collided,revived,proxy=pcall(function()
    return ghost.revive{overflow=inv,raise_revive=false}
  end)
  if not ok or not revived or not revived.valid then
    local refunded=inv.insert{name=item.name,count=item.count,quality=q}
    if refunded<item.count then
      ctx.surface.spill_item_stack{position=detail.position,stack={name=item.name,count=item.count-refunded,quality=q},
        enable_looted=true,force=ctx.force,allow_belts=false}
    end
    error(ok and 'ghost could not be revived; payment refunded' or ('revive failed; payment refunded: '..tostring(collided)))
  end
  AIRegistry.add(revived)
  local overflow={}
  for _,stack in pairs(collided or {}) do
    overflow[#overflow+1]={name=stack.name,count=stack.count,quality=stack.quality and stack.quality.name or 'normal'}
  end
  return {status='completed',ghost_unit_number=detail.unit_number,entity={unit_number=revived.unit_number,
    name=revived.name,type=revived.type,position=revived.position,quality=revived.quality.name},
    spent={name=item.name,count=item.count,quality=q},collided_items=overflow,
    item_request_proxy=proxy and proxy.valid and proxy.unit_number or nil}
end
return M
