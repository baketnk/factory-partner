-- Ordinary inventory-funded placement shared by direct and ordered construction.
local M = {}
local directions = defines.direction or {}
local narration = require('scripts.narration')
function M.spec(p)
  local item = prototypes.item[p.item or '']
  if not item or not item.place_result then error('item is not a placeable entity') end
  for _,axis in ipairs{'x','y'} do
    if type(p[axis])~='number' or p[axis]~=p[axis] or math.abs(p[axis])>1000000 then error('finite x/y coordinates required') end
  end
  local direction = directions[p.direction or 'north']
  if not direction then error('unknown direction') end
  local quality = p.quality or 'normal'
  if not prototypes.quality[quality] then error('unknown quality') end
  if p.underground_type~=nil then
    if item.place_result.type~='underground-belt' then error('underground_type requires an underground belt') end
    if p.underground_type~='input' and p.underground_type~='output' then error('underground_type must be input or output') end
  end
  return item.place_result, {x=p.x,y=p.y}, direction, quality
end
function M.reachable(c,p)
  return (c.position.x-p.x)^2+(c.position.y-p.y)^2 <= c.reach_distance^2
end
function M.match(c,p)
  local proto,pos,direction,quality=M.spec(p)
  for _,e in ipairs(c.surface.find_entities_filtered{position=pos,radius=0.05,name=proto.name,force=c.force,limit=8}) do
    if e.valid and math.abs(e.position.x-pos.x)<0.02 and math.abs(e.position.y-pos.y)<0.02 and e.quality.name==quality
      and e.direction==direction and (e.type~='underground-belt' or e.belt_to_ground_type==(p.underground_type or 'input')) then return e end
  end
end
function M.describe(e)
  local result={entity=e.name,position={x=e.position.x,y=e.position.y},unit_number=e.unit_number,direction=e.direction,quality=e.quality.name}
  if e.type=='underground-belt' then
    result.belt_to_ground_type=e.belt_to_ground_type
    local pair=e.underground_belt_neighbour
    if pair and pair.valid then result.underground_belt_neighbour={unit_number=pair.unit_number,name=pair.name,position=pair.position} end
  end
  return result
end
-- Native can_place_entity may report a legal fast-replace (e.g. wooden chest
-- -> logistic chest). create_entity can then replace the old entity without
-- preserving inventories/bars/settings. We deliberately refuse all occupied
-- collision footprints rather than depend on version-specific fast-replace.
local function ghost_matches(c,proto,pos,direction,quality,underground_type,g)
  if not g.valid or g.type~='entity-ghost' or g.force~=c.force or not g.ghost_prototype
    or g.ghost_prototype.name~=proto.name or g.direction~=direction or g.quality.name~=quality
    or math.abs(g.position.x-pos.x)>0.02 or math.abs(g.position.y-pos.y)>0.02 then return false end
  if proto.type=='underground-belt' then
    local ok,kind=pcall(function() return g.belt_to_ground_type end)
    if not ok or kind~=(underground_type or 'input') then return false end
  end
  return true
end
function M.ghost_matches(c,p,g)
  local proto,pos,direction,quality=M.spec(p)
  return ghost_matches(c,proto,pos,direction,quality,p.underground_type,g)
end
local function occupied(c, proto, pos, direction, p)
  local box=proto.collision_box
  if not box then return false end
  local left,right=box.left_top,box.right_bottom
  if direction==defines.direction.east or direction==defines.direction.west then
    left,right={x=-right.y,y=left.x},{x=-left.y,y=right.x}
  end
  local area={{x=pos.x+left.x,y=pos.y+left.y},{x=pos.x+right.x,y=pos.y+right.y}}
  local found=c.surface.find_entities_filtered{area=area,limit=129}
  if #found>128 then return true end
  for _,e in ipairs(found) do
    if e.valid and e.type~='tile-ghost' and e.type~='resource' and e.type~='corpse' and e.type~='item-entity' and e.type~='character'
      and not ghost_matches(c,proto,pos,direction,p.quality or 'normal',p.underground_type,e) then
      local b=e.bounding_box
      if b and b.left_top.x<area[2].x and b.right_bottom.x>area[1].x
        and b.left_top.y<area[2].y and b.right_bottom.y>area[1].y then return true end
    end
  end
  return false
end
function M.unoccupied(c,proto,pos,direction)
  return not occupied(c,proto,pos,direction,{})
end
function M.place(c,p)
  local proto,pos,direction,quality=M.spec(p)
  local inv=c.get_main_inventory()
  local stack={name=p.item,quality=quality,count=1}
  if inv.get_item_count(stack)<1 then error('item/quality missing from inventory') end
  if not M.reachable(c,pos) then error('out of build reach') end
  if occupied(c,proto,pos,direction,p) then error('placement blocked by existing entity; replacements are not supported') end
  if not c.surface.can_place_entity{name=proto.name,position=pos,direction=direction,force=c.force,build_check_type=defines.build_check_type.manual}
    or not c.surface.can_place_entity{name=proto.name,position=pos,direction=direction,force=c.force,build_check_type=defines.build_check_type.script} then error('placement blocked or wrong terrain') end
  local ghost
  for _,g in ipairs(c.surface.find_entities_filtered{position=pos,radius=0.05,type='entity-ghost',limit=8}) do
    if M.ghost_matches(c,p,g) then ghost=g; break end
  end
  local e
  if ghost then
    -- Native revival preserves ghost recipes, filters, wires and request data.
    -- No script events run until inventory payment is verified below.
    local _,revived=ghost.revive{overflow=inv,raise_revive=false}
    e=revived
  else
    e=c.surface.create_entity{name=proto.name,position=pos,direction=direction,quality=quality,force=c.force,type=p.underground_type,
      preserve_ghosts_and_corpses=true}
  end
  if not e then error('placement failed') end
  -- Publish only after verified payment. A synchronous script_raised_built
  -- handler must not be able to take the last item before our debit.
  if inv.remove(stack)~=1 then e.destroy(); error('inventory changed before payment') end
  AIRegistry.add(e)
  local result=M.describe(e)
  narration.action(p,{position=e.position},c.surface.name)
  script.raise_script_built{entity=e}
  return result
end
return M
