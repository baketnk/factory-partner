-- Fixed, read-only scan of Partner's own chart, never the whole surface.
local M = {}
local CHUNK, TERRAIN_STEP, RESOURCE_STEP = 32, 4, 8
local NATURAL = {'tree', 'cliff'}
local THREATS = {'unit-spawner', 'turret', 'unit', 'spider-unit', 'segmented-unit',
  'ammo-turret', 'electric-turret', 'fluid-turret', 'artillery-turret'}
local BUILDINGS = {
  'assembling-machine', 'furnace', 'mining-drill', 'lab', 'container', 'logistic-container',
  'inserter', 'transport-belt', 'underground-belt', 'splitter', 'loader', 'loader-1x1',
  'pipe', 'pipe-to-ground', 'pump', 'offshore-pump', 'storage-tank', 'electric-pole',
  'boiler', 'generator', 'burner-generator', 'solar-panel', 'accumulator', 'reactor',
  'heat-pipe', 'heat-interface', 'fusion-reactor', 'fusion-generator', 'beacon',
  'ammo-turret', 'electric-turret', 'fluid-turret', 'artillery-turret', 'wall', 'gate',
  'radar', 'roboport', 'train-stop', 'rail-signal', 'rail-chain-signal', 'straight-rail',
  'half-diagonal-rail', 'curved-rail-a', 'curved-rail-b', 'elevated-straight-rail',
  'elevated-half-diagonal-rail', 'elevated-curved-rail-a', 'elevated-curved-rail-b',
  'rail-ramp', 'rail-support', 'rocket-silo', 'cargo-landing-pad', 'agricultural-tower',
  'lightning-attractor', 'asteroid-collector', 'thruster', 'space-platform-hub',
  'constant-combinator', 'arithmetic-combinator', 'decider-combinator', 'selector-combinator', 'lamp',
}

local function coordinate(n)
  return type(n) == 'number' and math.abs(n) <= 1000000
end

local function scan(surface, area, types, force, budget, visit)
  local seen = 0
  for _, e in ipairs(surface.find_entities_filtered{
    area = area, type = types, force = force, limit = budget + 1,
  }) do
    -- Area queries may include bounding boxes overlapping from adjacent chunks.
    -- Only report (or count toward the output cap) entity centers in this chunk.
    local p = e.position
    if p.x >= area[1][1] and p.y >= area[1][2] and p.x < area[2][1] and p.y < area[2][2] then
      seen = seen + 1
      if seen > budget then return true end
      visit(e, p)
    end
  end
  return false
end

local function points(surface, area, types, force, budget, out)
  return scan(surface, area, types, force, budget, function(e, p)
    out[#out + 1] = {x = p.x, y = p.y, name = e.name, type = e.type}
  end)
end

local function resources(surface, area, neutral, out)
  local bins, full = {}, false
  local capped = scan(surface, area, 'resource', neutral, 1024, function(e, p)
    local x, y = math.floor(p.x / RESOURCE_STEP), math.floor(p.y / RESOURCE_STEP)
    local name = e.name
    local key = x .. ':' .. y .. ':' .. name
    local bin = bins[key]
    if not bin then
      if #out == 64 then full = true; return end
      bin = {x = x * RESOURCE_STEP, y = y * RESOURCE_STEP, name = name, count = 0, amount = 0}
      bins[key] = bin
      out[#out + 1] = bin
    end
    bin.count = bin.count + 1
    bin.amount = bin.amount + e.amount
  end)
  return capped or full
end

local function read_chunk(surface, force, pos)
  local x, y = pos.x * CHUNK, pos.y * CHUNK
  local area = {{x, y}, {x + CHUNK, y + CHUNK}}
  local visible = force.is_chunk_visible(surface, pos)
  local chunk = {
    cx = pos.x, cy = pos.y, visible = visible,
    pollution = surface.get_pollution{x + CHUNK / 2, y + CHUNK / 2},
    terrain = {}, natural = {}, resources = {}, buildings = {}, threats = {}, limited = {},
  }
  for ty = y, y + CHUNK - 1, TERRAIN_STEP do
    for tx = x, x + CHUNK - 1, TERRAIN_STEP do
      chunk.terrain[#chunk.terrain + 1] = surface.get_tile(tx, ty).name
    end
  end
  local limited = chunk.limited
  local neutral = game.forces.neutral
  limited.natural = points(surface, area, NATURAL, neutral, 64, chunk.natural)
  limited.resources = resources(surface, area, neutral, chunk.resources)
  limited.buildings = points(surface, area, BUILDINGS, force, 64, chunk.buildings)
  local enemy = game.forces.enemy
  limited.threats = not not (visible and enemy and points(surface, area, THREATS, enemy, 32, chunk.threats))
  return chunk
end

function M.observe(character, p)
  if type(p) ~= 'table' then error('map parameters must be an object') end
  for key in pairs(p) do
    if key ~= 'x' and key ~= 'y' and key ~= 'radius' then error('unexpected map field') end
  end
  local radius = p.radius == nil and 1 or p.radius
  if type(radius) ~= 'number' or not (radius >= 0 and radius <= 2) or radius % 1 ~= 0 then
    error('map radius must be an integer from 0 to 2 chunks')
  end
  if (p.x ~= nil or p.y ~= nil) and not (coordinate(p.x) and coordinate(p.y)) then
    error('map center requires two finite tile coordinates within ±1000000')
  end
  if not character then error('Partner has no active character') end
  local surface, force = character.surface, character.force
  local x, y = p.x, p.y
  if x == nil then
    local position = character.position
    x, y = position.x, position.y
  end
  local cx, cy = math.floor(x / CHUNK), math.floor(y / CHUNK)
  local left, top, right, bottom = cx - radius, cy - radius, cx + radius + 1, cy + radius + 1
  local chunks = {}
  for cy = top, bottom - 1 do
    for cx = left, right - 1 do
      local pos = {x = cx, y = cy}
      local charted = force.is_chunk_charted(surface, pos)
      -- A headless force with no players can have an empty chart. Fall back
      -- only to the generated chunk physically occupied by Partner, never
      -- to an arbitrary requested center. Keep the same threat visibility gate.
      local here = character.position
      if charted or (#force.players == 0 and cx == math.floor(here.x / CHUNK)
          and cy == math.floor(here.y / CHUNK) and surface.is_chunk_generated(pos)) then
        local chunk = read_chunk(surface, force, pos)
        chunk.charted = charted
        chunks[#chunks + 1] = chunk
      end
    end
  end
  return {
    version = 1, tick = game.tick, surface = surface.name, center = {x = x, y = y},
    bounds = {left = left, top = top, right = right, bottom = bottom},
    chunk_size = CHUNK, terrain_step = TERRAIN_STEP, resource_step = RESOURCE_STEP,
    chunks = chunks,
  }
end

return M
