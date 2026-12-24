-- Offline Factorio API fixture: lua tests/charted_map.lua
local map = dofile('mod/scripts/charted_map.lua')
local force, surface, enemy, neutral = {}, {name = 'nauvis'}, {}, {}
game = {tick = 42, forces = {enemy = enemy, neutral = neutral}}
local character = {force = force, surface = surface, position = {x = -0.5, y = 0}}
local all_charted, dense = false, false
force.players = {}
function surface.is_chunk_generated() return true end
local checks, tiles, threat_queries = 0, 0, 0
local function charted(cx, cy)
  return all_charted or (cy == 0 and (cx == -1 or cx == 0))
end
function force.is_chunk_charted(s, pos)
  assert(s == surface)
  checks = checks + 1
  return charted(pos.x, pos.y)
end
function force.is_chunk_visible(s, pos)
  assert(s == surface and charted(pos.x, pos.y))
  return pos.x == -1 and pos.y == 0
end
function surface.get_tile(x, y)
  assert(charted(math.floor(x / 32), math.floor(y / 32)))
  assert(x % 4 == 0 and y % 4 == 0)
  tiles = tiles + 1
  return {name = y == 0 and 'water' or 'grass-1'}
end
function surface.get_pollution(p)
  assert(charted(math.floor(p[1] / 32), math.floor(p[2] / 32)))
  assert(p[1] % 32 == 16 and p[2] % 32 == 16)
  return p[1] == -16 and 30 or 0
end
local function ent(x, y, name, kind, amount)
  return {name = name, type = kind, position = {x = x, y = y}, amount = amount}
end
function surface.find_entities_filtered(f)
  local x, y = f.area[1][1], f.area[1][2]
  assert(charted(x / 32, y / 32))
  assert(f.area[2][1] == x + 32 and f.area[2][2] == y + 32)
  if f.force == enemy then
    threat_queries = threat_queries + 1
    assert(x == -32 and y == 0, 'enemy query in fog')
    assert(f.limit == 33)
    -- The second spawner's bounding box overlaps, but its center is in fog.
    return {ent(-0.5, 10, 'visible-spawner', 'unit-spawner'), ent(0, 10, 'hidden-spawner', 'unit-spawner')}
  end
  if f.type == 'resource' then
    assert(f.force == neutral and f.limit == 1025)
    if x == -32 and y == 0 then
      return {ent(-1, 3, 'iron-ore', 'resource', 10), ent(-8, 7, 'iron-ore', 'resource', 15),
        ent(-8.5, 7, 'iron-ore', 'resource', 5), ent(0, 7, 'iron-ore', 'resource', 99)}
    end
    if dense and x == 0 and y == 0 then
      local results = {}
      for i = 1, f.limit do results[i] = ent(1, 1, 'ore-' .. i, 'resource', 1) end
      return results
    end
    return {}
  end
  assert(f.limit == 65)
  if f.force == force and x == 0 and y == 0 then
    local results = {}
    for i = 1, dense and f.limit or 1 do results[i] = ent(2, 3, 'stone-furnace', 'furnace') end
    return results
  end
  if f.force == neutral and x == -32 and y == 0 then
    return {ent(-3, 3, 'tree-01', 'tree')}
  end
  return {}
end

local m = map.observe(character, {})
assert(m.tick == 42 and m.version == 1 and m.surface == 'nauvis' and m.center.x == -0.5)
assert(m.bounds.left == -2 and m.bounds.right == 1 and m.bounds.top == -1 and m.bounds.bottom == 2)
assert(checks == 9 and tiles == 128 and threat_queries == 1 and #m.chunks == 2)
local visible, fog = m.chunks[1], m.chunks[2]
assert(visible.cx == -1 and visible.visible and visible.pollution == 30)
assert(visible.terrain[8] == 'water' and visible.terrain[9] == 'grass-1')
assert(#visible.natural == 1 and #visible.threats == 1 and visible.threats[1].name == 'visible-spawner')
assert(#visible.resources == 2 and visible.resources[1].x == -8 and visible.resources[1].count == 2)
assert(visible.resources[1].amount == 25 and visible.resources[2].x == -16 and visible.resources[2].amount == 5)
assert(fog.cx == 0 and not fog.visible and #fog.threats == 0 and #fog.buildings == 1)

local blank = map.observe(character, {x = 32000, y = -32000, radius = 0})
assert(#blank.chunks == 0 and blank.bounds.left == 1000 and blank.bounds.top == -1000)
assert(tiles == 128 and threat_queries == 1)
all_charted, dense, checks, tiles, threat_queries = true, true, 0, 0, 0
m = map.observe(character, {x = 0, y = 0, radius = 2})
assert(#m.chunks == 25 and checks == 25 and tiles == 1600 and threat_queries == 1)
local busy = m.chunks[13]
assert(busy.cx == 0 and busy.cy == 0 and #busy.buildings == 64 and busy.limited.buildings)
assert(#busy.resources == 64 and busy.limited.resources)

checks = 0
for _, p in ipairs({false, {radius = 3}, {radius = -1}, {radius = 0.5}, {radius = 0/0},
  {x = 0}, {x = math.huge, y = 0}, {x = 0, y = -1000001}, {surface = 'nauvis'}, {lua = 'return game'}}) do
  assert(not pcall(map.observe, character, p))
end
assert(not pcall(map.observe, nil, {}))
assert(checks == 0, 'invalid request touched the chart')
print('PASS: chart bounds, fog and border filtering, layers, limits, and invalid map requests')
-- No human has ever joined: only the occupied chunk can be observed locally.
function force.is_chunk_charted() return false end
function force.is_chunk_visible() return false end
local local_only = map.observe(character, {radius=2})
assert(#local_only.chunks == 1 and local_only.chunks[1].cx == -1 and not local_only.chunks[1].charted)
assert(#local_only.chunks[1].threats == 0)
assert(#map.observe(character, {x=500, y=500}).chunks == 0)
force.players = {true}
assert(#map.observe(character, {}).chunks == 0)
