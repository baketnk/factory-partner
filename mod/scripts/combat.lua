-- Holding Space toward a cursor position, not force-fire or scripted damage.
local M = {}
local inventories = require('scripts.inventories')
function M.check(c, p)
  local seconds = p.seconds or 1
  if type(seconds) ~= 'number' or seconds ~= seconds or seconds < 0.1 or seconds > 3 then error('shoot_at seconds must be 0.1–3') end
  if math.abs(p.x - c.position.x) > 256 or math.abs(p.y - c.position.y) > 256 then error('shoot position exceeds 256 tiles') end
  local guns, ammo = inventories.character(c, 'guns'), inventories.character(c, 'ammo')
  local index = p.gun_index or c.selected_gun_index
  if type(index) ~= 'number' or index % 1 ~= 0 or not guns or index < 1 or index > #guns then error('invalid gun_index') end
  if not guns[index].valid_for_read then error('selected gun slot is empty; equip a weapon first') end
  if not ammo or not ammo[index] or not ammo[index].valid_for_read then error('selected weapon has no ammunition') end
  return index, seconds
end
function M.stop(c)
  c.shooting_state = {state = defines.shooting.not_shooting, position = c.position}
end
function M.start(c, p)
  local index, seconds = M.check(c, p)
  c.selected_gun_index = index
  c.shooting_state = {state = defines.shooting.shooting_enemies, position = {x = p.x, y = p.y}}
  return index, seconds
end
function M.describe(c)
  local s = c.shooting_state
  return {selected_gun_index = c.selected_gun_index, shooting = s and s.state ~= defines.shooting.not_shooting or false,
    shooting_position = s and s.position or nil}
end
return M
