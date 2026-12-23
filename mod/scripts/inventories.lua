-- Explicit character inventories and metadata-preserving physical transfers.
local M = {}
local CHARACTER = {main = 'character_main', ammo = 'character_ammo', guns = 'character_guns', armor = 'character_armor'}
function M.character(c, name)
  local key = CHARACTER[name or 'main']
  if not key then error('unknown character inventory') end
  return c.get_inventory(defines.inventory[key])
end
function M.target(e, slot)
  slot = slot or 'chest'
  if slot == 'fuel' then return e.get_fuel_inventory() end
  if slot == 'output' then return e.get_output_inventory() end
  if slot == 'input' then return e.get_inventory(defines.inventory.crafter_input) end
  if slot == 'lab' and e.type == 'lab' then return e.get_inventory(defines.inventory.lab_input) end
  if slot == 'ammo' and e.type == 'ammo-turret' then return e.get_inventory(defines.inventory.turret_ammo) end
  if slot == 'robots' and e.type == 'roboport' then return e.get_inventory(defines.inventory.roboport_robot) end
  if slot == 'material' and e.type == 'roboport' then return e.get_inventory(defines.inventory.roboport_material) end
  if slot == 'rocket' and e.type == 'rocket-silo' then return e.get_inventory(defines.inventory.rocket_silo_rocket) end
  if slot == 'corpse' and e.type == 'character-corpse' then return e.get_inventory(defines.inventory.character_corpse) end
  if slot == 'chest' and (e.type == 'container' or e.type == 'logistic-container') then
    return e.get_inventory(defines.inventory.chest)
  end
  return nil
end
function M.describe(c)
  local result = {}
  for name in pairs(CHARACTER) do
    local inv = M.character(c, name)
    local entry = {size = inv and #inv or 0, contents = {}, slots = {}}
    if inv then
      entry.contents = inv.get_contents()
      table.sort(entry.contents, function(a,b) if a.name ~= b.name then return a.name < b.name end return a.quality < b.quality end)
      -- Main inventory remains the existing full summary; auxiliary slots retain
      -- ammo/durability and equipment identity, without copying every main slot.
      if name ~= 'main' then
        for i = 1, #inv do
          local stack = inv[i]
          if stack.valid_for_read then
            local value = {index = i, name = stack.name, count = stack.count, quality = stack.quality.name}
            if stack.prototype.type == 'ammo' then value.ammo = stack.ammo end
            if stack.prototype.type == 'armor' then value.durability = stack.durability end
            entry.slots[#entry.slots + 1] = value
          end
        end
      end
    end
    result[name] = entry
  end
  return result
end
function M.transfer_held(source, dest, item, quality, count)
  if not source or not source.valid_for_read then error('inserter hand is empty') end
  if not dest then error('destination inventory unavailable') end
  if source.name ~= item or source.quality.name ~= quality then error('requested item/quality is not in inserter hand') end
  local moved, last = 0, #dest
  if dest.supports_bar() then last = math.min(last, dest.get_bar() - 1) end
  for j = 1, last do
    if moved >= count or not source.valid_for_read then break end
    local before = source.count
    dest[j].transfer_stack(source, math.min(count - moved, before))
    moved = moved + before - (source.valid_for_read and source.count or 0)
  end
  if moved == 0 then error('destination cannot accept the held item') end
  return moved
end
function M.transfer(source, dest, item, quality, count)
  if not source or not dest then error('inventory unavailable or unsupported slot') end
  if source == dest then error('source and destination inventories must differ') end
  local moved = 0
  -- Weight-limited inventories grow slots with their contents; #inv is not a
  -- capacity. Stage a bounded real stack and let the engine allocate cargo slots.
  if source.max_weight or dest.max_weight then
    local staging = game.create_inventory(1)
    local ok, err = pcall(function()
      while moved < count do
        local stack = source.find_item_stack{name=item,quality=quality}
        if not stack then break end
        staging[1].transfer_stack(stack, math.min(count-moved, stack.count))
        local accepted = dest.transfer_from_stack(staging[1])
        moved = moved + accepted
        if staging[1].valid_for_read then
          source.transfer_from_stack(staging[1])
          if staging[1].valid_for_read then error('could not restore untransferred cargo') end
        end
        if accepted == 0 then break end
      end
    end)
    if staging[1].valid_for_read then source.transfer_from_stack(staging[1]) end
    -- Never destroy a stack if an unexpected native failure prevented restoration.
    if not staging[1].valid_for_read then staging.destroy() end
    if not ok then error(err) end
    if moved == 0 then error('requested item/quality missing or destination cannot accept the item') end
    return moved
  end
  local last = #dest
  if dest.supports_bar() then last = math.min(last, dest.get_bar() - 1) end
  -- Transfer actual LuaItemStacks, including partial magazine rounds, armor
  -- equipment, spoilage and tags. Never remove/recreate generic item counts.
  for i = 1, #source do
    local stack = source[i]
    if stack.valid_for_read and stack.name == item and stack.quality.name == quality then
      for j = 1, last do
        if moved >= count or not stack.valid_for_read then break end
        local before = stack.count
        dest[j].transfer_stack(stack, math.min(count - moved, before))
        moved = moved + before - (stack.valid_for_read and stack.count or 0)
      end
    end
    if moved >= count then break end
  end
  if moved == 0 then
    if source.get_item_count{name = item, quality = quality} == 0 then error('requested item/quality is missing') end
    error('destination cannot accept the item')
  end
  return moved
end
return M
