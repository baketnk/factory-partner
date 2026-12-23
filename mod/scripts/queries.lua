-- Read-only world/prototype queries for external callers (the MCP server via
-- the "ai_player" remote interface; see control.lua). Where skills DO things,
-- queries only LOOK — none of these mutate game state.
--
-- Each query gets (ctx, params):
--   ctx    = {surface, force, character}  — character may be nil; queries that
--            need a position fall back to it only when x/y are not given.
--   params = flat table from the caller (numbers/strings).
-- All queries return a JSON-serialisable table; {error = "..."} on failure.
-- Dispatch is pcall-guarded in AIQueries.run so a bad query never crashes the mod.

AIQueries = {}

local REGISTRY = {}
local research = require("scripts.research")
local circuits = require("scripts.circuits")
local inventories = require("scripts.inventories")
local combat = require("scripts.combat")
local alerts = require("scripts.alerts")
local configuration = require("scripts.configuration")
REGISTRY.get_entity_logistics = require("scripts.entity_requests").query
local placement = require("scripts.placement")
local platforms = require("scripts.platforms")

REGISTRY.read_circuit_networks = circuits.read
REGISTRY.get_radar_networks = circuits.radars
REGISTRY.get_power_network = require("scripts.power").query
REGISTRY.get_alerts = function(ctx, p) return alerts.read(ctx.force, p) end
REGISTRY.get_rail_options = require("scripts.rails").query
REGISTRY.get_factory_warnings = require("scripts.warnings").query
REGISTRY.get_production_cell = require("scripts.production_cell").query
REGISTRY.get_production_statistics = require("scripts.statistics").query
REGISTRY.get_character_logistics = function(ctx,p)
  if not ctx.character then error('character unavailable') end
  return configuration.logistics(ctx.character,p)
end

REGISTRY.get_research = function(ctx, p)
  return research.inspect(ctx.force)
end
REGISTRY.get_space_platforms = function(ctx,p) return platforms.query(ctx.force,p) end
REGISTRY.get_platform_layout = function(ctx,p) return platforms.layout(ctx.force,p) end
REGISTRY.get_rocket_cargo = function(ctx,p) return platforms.rocket_cargo(ctx,p) end

REGISTRY.get_technology = function(ctx, p)
  local tech = ctx.force.technologies[p.name or ""]
  if not tech then return {error = "unknown technology"} end
  return research.describe(ctx.force, tech)
end

local function num(v, default) return tonumber(v) or default end
local function round1(n) return math.floor(n * 10 + 0.5) / 10 end

local function dist(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

-- Resolve the query's center point: explicit x/y beats character position.
local function center_of(ctx, p)
  if p.x and p.y then return {x = tonumber(p.x), y = tonumber(p.y)} end
  if ctx.character then return ctx.character.position end
  return nil
end

-- Query-specific validation prevents a misspelled filter from silently
-- changing the question. Keep this authoritative for direct RPC callers too.
local PARAMS = {
  get_entity_logistics = {"x","y","name","section_start","section_limit","slot_start","slot_limit"},
  get_character_logistics = {}, get_space_platforms = {"platform", "limit"},
  get_platform_layout = {"platform", "x", "y", "radius", "limit"},
  get_rocket_cargo = {"x", "y", "item", "quality"},
  get_research = {}, get_technology = {"name"}, get_recipe = {"name"},
  get_alerts = {"surface", "type", "limit"},
  get_rail_options = {"rail_unit_number", "quality"},
  get_factory_warnings = {"x", "y"},
  get_production_cell = {"x", "y", "radius", "limit"},
  get_production_statistics = {"kind", "window", "surface", "name", "quality", "limit", "sample_index"},
  get_character_state = {}, get_resource_patch = {"resource", "x", "y", "radius"},
  can_place = {"entity", "x", "y", "direction"},
  nearest_buildable = {"entity", "x", "y", "radius"},
  inspect_entity = {"name", "entity", "type", "x", "y", "radius"},
  find_entities = {"name", "entity", "type", "force", "x", "y", "radius", "limit", "contains_item", "quality", "min_count"},
  get_enemies = {"x", "y", "radius"},
  read_circuit_networks = {"x", "y", "name", "entity", "type", "radius", "connector", "wire", "signal_limit"},
  get_radar_networks = {"surface", "limit", "signal_limit"},
  get_power_network = {"x", "y", "name", "entity", "type", "radius"},
}
local function validate(name, p)
  if type(p) ~= "table" then error("params must be an object") end
  local allowed = {}
  for _, key in ipairs(PARAMS[name] or {}) do allowed[key] = true end
  for key, value in pairs(p) do
    if not allowed[key] then error(name .. " does not accept parameter " .. tostring(key)) end
    if key == "x" or key == "y" or key == "radius" or key == "limit" or key == "min_count" or key == "signal_limit" or key == "rail_unit_number" or key == "sample_index" or key == "platform" or key == "section_start" or key == "section_limit" or key == "slot_start" or key == "slot_limit" then
      if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then error(key .. " must be finite") end
    elseif type(value) ~= "string" or value == "" or #value > 200 then error(key .. " must be a nonempty string (at most 200 bytes)") end
  end
  if (p.x == nil) ~= (p.y == nil) then error("provide both x and y") end
  if p.x and (math.abs(p.x) > 1000000 or math.abs(p.y) > 1000000) then error("coordinates exceed map query bounds") end
  if p.radius and (p.radius <= 0 or p.radius > 200) then error("radius must be greater than 0 and at most 200") end
  if name == "get_space_platforms" and p.limit and (p.limit % 1 ~= 0 or p.limit < 1 or p.limit > 50) then error("limit must be an integer from 1 to 50") end
  if name == "get_platform_layout" and (not p.platform or p.platform % 1 ~= 0 or p.platform < 1 or p.platform > 4294967295) then error("platform must be a uint32") end
  if name == "get_platform_layout" and p.radius and (p.radius % 1 ~= 0 or p.radius < 1 or p.radius > 128) then error("radius must be an integer from 1 to 128") end
  if name == "get_platform_layout" and p.limit and (p.limit % 1 ~= 0 or p.limit < 1 or p.limit > 100) then error("limit must be an integer from 1 to 100") end
  if name == "get_rocket_cargo" and ((not p.x) or (not p.y)) then error("x and y are required") end
  if name == "get_rocket_cargo" and p.item and not prototypes.item[p.item] then error("unknown item") end
  if name == "get_rocket_cargo" and p.quality and not prototypes.quality[p.quality] then error("unknown quality") end
  if p.entity and p.name and p.entity ~= p.name then error("name and entity filters conflict") end
  if (name == "find_entities" or name == "inspect_entity" or name == "read_circuit_networks" or name == "get_power_network") then
    if p.type and defines.prototypes.entity[p.type] == nil then error("unknown entity type " .. p.type) end
    local prototype = p.name or p.entity
    if prototype and not prototypes.entity[prototype] then error("unknown entity prototype " .. prototype) end
  end
end

local function entity_less(a, b, center)
  local da, db = dist(a.position, center), dist(b.position, center)
  if da ~= db then return da < db end
  if a.position.x ~= b.position.x then return a.position.x < b.position.x end
  if a.position.y ~= b.position.y then return a.position.y < b.position.y end
  if a.name ~= b.name then return a.name < b.name end
  return (a.unit_number or 0) < (b.unit_number or 0)
end

REGISTRY.find_entities = function(ctx, p)
  local center = center_of(ctx, p)
  if not center then error("no position; provide x,y") end
  local radius, limit = p.radius or 32, p.limit or 20
  if radius > 128 then error("find_entities radius must be at most 128") end
  if limit % 1 ~= 0 or limit < 1 or limit > 100 then error("limit must be an integer from 1 to 100") end
  if p.min_count and (p.min_count % 1 ~= 0 or p.min_count < 1 or p.min_count > 1000000) then error("min_count must be an integer from 1 to 1000000") end
  if (p.quality or p.min_count) and not p.contains_item then error("quality/min_count requires contains_item") end
  if p.contains_item and not prototypes.item[p.contains_item] then error("unknown item " .. p.contains_item) end
  if p.quality and not prototypes.quality[p.quality] then error("unknown quality " .. p.quality) end
  local force = ctx.force
  if p.force == "any" then force = nil
  elseif p.force then force = game.forces[p.force]; if not force then error("unknown force " .. p.force) end end
  local filter = {position = center, radius = radius, name = p.name or p.entity, type = p.type, force = force, limit = 4097}
  local raw = ctx.surface.find_entities_filtered(filter)
  local scan_truncated = #raw > 4096
  if scan_truncated then raw[4097] = nil end
  table.sort(raw, function(a, b) return entity_less(a, b, center) end)
  local matches = {}
  for _, e in ipairs(raw) do
    if e.valid and e ~= ctx.character then
      local inv = (e.type == "container" or e.type == "logistic-container") and e.get_inventory(defines.inventory.chest) or nil
      local item_count
      if p.contains_item and inv then item_count = inv.get_item_count{name = p.contains_item, quality = p.quality or "normal"} end
      if not p.contains_item or (item_count and item_count >= (p.min_count or 1)) then
        matches[#matches + 1] = {entity = e, inventory = inv, item_count = item_count}
      end
    end
  end
  local entities = {}
  for i = 1, math.min(limit, #matches) do
    local match, entry = matches[i], {}
    local e, inv = match.entity, match.inventory
    entry.name, entry.type, entry.unit_number = e.name, e.type, e.unit_number
    entry.position, entry.distance = {x = e.position.x, y = e.position.y}, dist(e.position, center)
    entry.surface, entry.force = e.surface.name, e.force.name
    if inv then
      local contents = inv.get_contents()
      table.sort(contents, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.name ~= b.name then return a.name < b.name end
        return a.quality < b.quality
      end)
      entry.contents, entry.contents_count = {}, #contents
      for j = 1, math.min(5, #contents) do entry.contents[j] = contents[j] end
      entry.contents_truncated = #contents > 5
      entry.inventory_size, entry.bar_supported = #inv, inv.supports_bar()
      if entry.bar_supported then entry.limit_slots = inv.get_bar() - 1 end
    end
    entry.item_count = match.item_count
    entities[#entities + 1] = entry
  end
  return {entities = entities, center = {x = center.x, y = center.y}, surface = ctx.surface.name,
    radius = radius, returned_count = #entities, matched_count = #matches, scanned_count = #raw,
    truncated = scan_truncated or #matches > limit, scan_truncated = scan_truncated,
    nearest_complete = not scan_truncated, quality = p.contains_item and (p.quality or "normal") or nil}
end

-- -------------------------------------------------------------------------
-- get_recipe — ingredients/products/craft time for one recipe, plus whether
-- this force has it unlocked and whether it is hand-craftable. Fills the gap
-- left by perception.craftable (names only): the model can now plan multi-step
-- crafts ("gear needs 2 iron-plate") instead of guessing.
-- -------------------------------------------------------------------------
REGISTRY.get_recipe = function(ctx, p)
  local name = p.name
  if not name then return {error = "missing recipe name"} end
  local proto = prototypes.recipe[name]
  if not proto then return {error = "no recipe named '" .. tostring(name) .. "'"} end

  local ingredients = {}
  for _, ing in ipairs(proto.ingredients or {}) do
    ingredients[#ingredients + 1] = {name = ing.name, amount = ing.amount, type = ing.type}
  end
  local products = {}
  for _, pr in ipairs(proto.products or {}) do
    products[#products + 1] = {name = pr.name, amount = pr.amount or pr.amount_max, type = pr.type}
  end

  local categories = {}
  local hand_craftable = false
  local character_categories = {}
  if ctx.character and ctx.character.valid then
    -- Runtime LuaEntityPrototype exposes a dictionary (not the data-stage array).
    character_categories = ctx.character.prototype.crafting_categories or {}
  end
  for _, category in ipairs(proto.categories or {}) do
    categories[#categories + 1] = category
    if character_categories[category] then hand_craftable = true end
  end

  local frecipe = ctx.force.recipes[name]
  return {
    name           = name,
    categories     = categories,
    category       = categories[1], -- Compatibility summary; categories is authoritative.
    energy         = proto.energy,   -- craft time in seconds at crafting speed 1
    ingredients    = ingredients,
    products       = products,
    enabled        = (frecipe and frecipe.enabled) or false,
    -- Character crafting categories are prototype-defined and may include
    -- categories beyond the vanilla "crafting" category.
    hand_craftable = hand_craftable,
  }
end

-- -------------------------------------------------------------------------
-- get_resource_patch — bounding box, tile count, and total amount of a
-- resource around a point (FLE-style get_resource_patch). Complements
-- perception.nearby_resources (which only reports the nearest tile): with the
-- bbox the model can plan drill rows along the patch instead of guessing.
-- -------------------------------------------------------------------------
REGISTRY.get_resource_patch = function(ctx, p)
  local resource = p.resource
  if not resource then return {error = "missing resource name"} end
  if not prototypes.entity[resource] then
    return {error = "no resource prototype '" .. tostring(resource) .. "'"}
  end
  local center = center_of(ctx, p)
  if not center then return {error = "no position — pass x,y or spawn the character"} end
  local radius = math.min(num(p.radius, 48), 128)

  local ents = ctx.surface.find_entities_filtered{
    type = "resource", name = resource, position = center, radius = radius,
  }
  if #ents == 0 then
    return {found = false, resource = resource, radius = radius}
  end

  local minx, miny = math.huge, math.huge
  local maxx, maxy = -math.huge, -math.huge
  local total = 0
  local nearest, ndist = nil, math.huge
  for _, r in ipairs(ents) do
    if r.valid then
      local rp = r.position
      if rp.x < minx then minx = rp.x end
      if rp.y < miny then miny = rp.y end
      if rp.x > maxx then maxx = rp.x end
      if rp.y > maxy then maxy = rp.y end
      total = total + (r.amount or 0)
      local d = dist(rp, center)
      if d < ndist then ndist = d; nearest = rp end
    end
  end

  return {
    found        = true,
    resource     = resource,
    tiles        = #ents,
    total_amount = total,
    bounding_box = {
      left_top     = {x = math.floor(minx), y = math.floor(miny)},
      right_bottom = {x = math.ceil(maxx),  y = math.ceil(maxy)},
    },
    nearest          = {x = math.floor(nearest.x), y = math.floor(nearest.y)},
    nearest_distance = math.floor(ndist),
  }
end

-- -------------------------------------------------------------------------
-- can_place — ask Factorio's authoritative manual-placement check whether
-- `entity` fits at {x,y}. Uses the engine check rather than action-module
-- helpers so this query remains independent of the executor implementation.
-- -------------------------------------------------------------------------
-- Adjacent land centres facing water. Bound all scans, including misses.
REGISTRY.shore = function(ctx,p)
  local c=ctx.character
  if not c then return {error='no character'} end
  local s=ctx.surface
  local tiles=s.find_tiles_filtered{position=c.position,radius=128,name='water',limit=8193}
  local sites={}
  for i,t in ipairs(tiles) do
    if i>8192 then break end
    for _,d in ipairs{{1,0,'west'},{0,1,'north'},{-1,0,'east'},{0,-1,'south'}} do
      local pos={x=t.position.x+0.5+d[1],y=t.position.y+0.5+d[2]}
      if s.get_tile(pos).name~='water' then
        local spec={name='offshore-pump',position=pos,direction=defines.direction[d[3]],force=ctx.force,
                    build_check_type=defines.build_check_type.script}
        if s.can_place_entity(spec) then
          spec.build_check_type=defines.build_check_type.manual
          if s.can_place_entity(spec) then sites[#sites+1]={position=pos,direction=d[3],distance=dist(pos,c.position)} end
        end
      end
    end
  end
  table.sort(sites,function(a,b) return a.distance<b.distance end)
  local total=#sites
  while #sites>32 do sites[#sites]=nil end
  return {sites=sites,truncated=#tiles>8192 or total>32}
end

REGISTRY.can_place = function(ctx, p)
  if not (p.entity and p.x and p.y) then return {error = "need entity, x, y"} end
  if not prototypes.entity[p.entity] then
    return {error = "no entity prototype '" .. tostring(p.entity) .. "'"}
  end
  local position = {x = tonumber(p.x), y = tonumber(p.y)}
  local direction_names = {
    north = defines.direction.north, northeast = defines.direction.northeast,
    east = defines.direction.east, southeast = defines.direction.southeast,
    south = defines.direction.south, southwest = defines.direction.southwest,
    west = defines.direction.west, northwest = defines.direction.northwest,
  }
  local direction = direction_names[(p.direction or "north"):lower()]
  if not direction then return {error = "unknown direction"} end
  local dir = direction

  local ok = ctx.surface.can_place_entity{
    name      = p.entity,
    position  = position,
    direction = dir,
    force     = ctx.force,
    build_check_type = defines.build_check_type.manual,
  }
  ok = ok and ctx.surface.can_place_entity{name=p.entity,position=position,direction=dir,force=ctx.force,
      build_check_type=defines.build_check_type.script}
  ok = ok and placement.unoccupied(ctx,prototypes.entity[p.entity],position,dir)
  return {
    can_place = ok,
    reason    = (not ok) and "blocked, misaligned, or wrong tile" or nil,
  }
end

-- -------------------------------------------------------------------------
-- nearest_buildable — search deterministic half-tile candidates, accepting only
-- positions/directions that pass the same engine manual placement check as build.
-- -------------------------------------------------------------------------
REGISTRY.nearest_buildable = function(ctx, p)
  if not p.entity then return {error = "missing entity name"} end
  if not prototypes.entity[p.entity] then
    return {error = "no entity prototype '" .. tostring(p.entity) .. "'"}
  end
  local center = center_of(ctx, p)
  if not center then return {error = "no position — pass x,y or spawn the character"} end
  local radius = math.min(num(p.radius, 32), 128)

  local force = ctx.force
  local directions = {
    {name="north", value=defines.direction.north}, {name="northeast", value=defines.direction.northeast},
    {name="east", value=defines.direction.east}, {name="southeast", value=defines.direction.southeast},
    {name="south", value=defines.direction.south}, {name="southwest", value=defines.direction.southwest},
    {name="west", value=defines.direction.west}, {name="northwest", value=defines.direction.northwest},
  }
  -- Collision search alone ignores placement rules (e.g. resource/water
  -- requirements). Enumerate deterministic half-tile candidates by distance.
  local candidates = {}
  -- Bound both allocation and engine placement calls even for a 128-tile query.
  -- A capped miss is not proof that the rest of the requested radius is blocked.
  local search_radius = math.min(radius,16)
  local steps = math.floor(search_radius * 2)
  local cx, cy = math.floor(center.x * 2 + 0.5), math.floor(center.y * 2 + 0.5)
  for dx = -steps, steps do
    for dy = -steps, steps do
      local pos = {x=(cx+dx)/2, y=(cy+dy)/2}
      local d = dist(pos, center)
      if d <= search_radius then candidates[#candidates + 1] = {position=pos, distance=d} end
    end
  end
  table.sort(candidates, function(a,b)
    if a.distance ~= b.distance then return a.distance < b.distance end
    if a.position.x ~= b.position.x then return a.position.x < b.position.x end
    return a.position.y < b.position.y
  end)
  local checked = 0
  for _, candidate in ipairs(candidates) do
    if checked >= 1024 then break end
    checked = checked + 1
    local pos = candidate.position
      for _, direction in ipairs(directions) do
        if ctx.surface.can_place_entity{name=p.entity, position=pos, direction=direction.value, force=force,
            build_check_type=defines.build_check_type.manual}
            and placement.unoccupied(ctx,prototypes.entity[p.entity],pos,direction.value) then
          return {found=true, entity=p.entity, position={x=round1(pos.x),y=round1(pos.y)},
            direction=direction.name, distance=dist(pos,center), checked_positions=checked}
        end
      end
  end
  return {found=false, entity=p.entity, radius=radius, checked_positions=checked,
    search_truncated=radius>search_radius or checked<#candidates}
end

-- -------------------------------------------------------------------------
-- inspect_entity — full perception-grade detail of ONE entity at/near {x,y}:
-- status, recipe, fuel/input/output contents, fluid connections, slots — the
-- same entry the autonomous router sees for nearby entities, queryable at any
-- position on the map (ai-companion building_info equivalent).
-- -------------------------------------------------------------------------
REGISTRY.inspect_entity = function(ctx, p)
  if not (p.x and p.y) then return {error = "need x, y"} end
  local position = {x = tonumber(p.x), y = tonumber(p.y)}
  local filter = {position = position, radius = math.min(num(p.radius, 4), 16)}
  if p.radius and p.radius > 16 then error("inspect_entity radius must be at most 16; use find_entities for discovery") end
  filter.name, filter.type = p.name or p.entity, p.type

  local best = nil
  for _, e in ipairs(ctx.surface.find_entities_filtered(filter)) do
    if e.valid and e.type ~= "character" then
      if not best or entity_less(e, best, position) then best = e end
    end
  end
  if not best then
    return {error = string.format("no matching entity within %.2f tiles of {%.2f,%.2f}",
      filter.radius, position.x, position.y)}
  end

  local entry = AIPerception.describe_entity(best, ctx.force, true)
  entry.health    = best.health and math.floor(best.health) or nil
  entry.force     = best.force and best.force.name or nil
  entry.direction = best.direction
  entry.minable   = best.minable
  if best.type == 'lab' or best.type == 'generator' or best.type == 'electric-pole' then
    entry.network_id = best.electric_network_id
    entry.connected = best.is_connected_to_electric_network()
  end
  return entry
end

-- -------------------------------------------------------------------------
-- get_enemies — enemies around a point, nearest-first with health and a
-- composition/threat summary (ai-companion world_enemies equivalent).
-- Threat: danger (>5 enemies), caution (1-5), safe (0).
-- -------------------------------------------------------------------------
REGISTRY.get_enemies = function(ctx, p)
  local center = center_of(ctx, p)
  if not center then return {error = "no position — pass x,y or spawn the character"} end
  local radius = math.min(num(p.radius, 50), 200)

  local ents = ctx.surface.find_entities_filtered{
    position = center, radius = radius, force = "enemy",
    type = {"unit", "unit-spawner", "turret"},
  }

  local list = {}
  local composition = {units = 0, spawners = 0, worms = 0}
  for _, e in ipairs(ents) do
    if e.valid then
      if     e.type == "unit"         then composition.units    = composition.units + 1
      elseif e.type == "unit-spawner" then composition.spawners = composition.spawners + 1
      else                                 composition.worms    = composition.worms + 1 end
      list[#list + 1] = {
        name       = e.name,
        type       = e.type,
        position   = {x = math.floor(e.position.x), y = math.floor(e.position.y)},
        health     = e.health and math.floor(e.health) or nil,
        max_health = e.max_health and math.floor(e.max_health) or nil,
        distance   = math.floor(dist(e.position, center)),
      }
    end
  end
  table.sort(list, function(a, b) return a.distance < b.distance end)
  while #list > 20 do table.remove(list) end

  local threat = "safe"
  if #ents > 5 then threat = "danger"
  elseif #ents > 0 then threat = "caution" end

  return {
    count        = #ents,
    threat_level = threat,
    composition  = composition,
    radius       = radius,
    enemies      = list,   -- nearest-first, capped at 20
  }
end

-- -------------------------------------------------------------------------
-- get_character_state — live embodiment state of the AI character, including
-- the HAND-CRAFTING QUEUE, which no other surface exposes (perception shows
-- inventory but not what is mid-craft). Essential for diagnosing "craft was
-- queued but nothing happened" — e.g. the phase-0 craft-trigger issue.
-- -------------------------------------------------------------------------
REGISTRY.get_character_state = function(ctx, p)
  local c = ctx.character
  if not c then return {error = "no ai character — spawn_ai_player first"} end

  local queue = {}
  local okq, q = pcall(function() return c.crafting_queue end)
  if okq and q then
    for _, item in ipairs(q) do
      queue[#queue + 1] = {recipe = item.recipe, count = item.count}
    end
  end

  local home = storage.ai_player and storage.ai_player.home_position
  return {
    position   = {x = round1(c.position.x), y = round1(c.position.y)},
    surface    = c.surface.name,
    force      = c.force.name,
    health     = math.floor(c.health),
    health_pct = math.floor((c.health / (c.max_health or 250)) * 100),
    is_walking = (c.walking_state and c.walking_state.walking) or false,
    is_mining  = (c.mining_state and c.mining_state.mining) or false,
    character_inventories = inventories.describe(c),
    combat = combat.describe(c),
    crafting_queue      = queue,
    crafting_queue_size = c.crafting_queue_size or 0,
    crafting_progress   = round1(c.crafting_queue_progress or 0),
    home = home and {
      position = {x = home.x, y = home.y},
      distance = math.floor(dist(c.position, home)),
    } or nil,
  }
end

-- -------------------------------------------------------------------------
-- Dispatch
-- -------------------------------------------------------------------------

AIQueries.REGISTRY = REGISTRY

function AIQueries.list()
  local names = {}
  for n in pairs(REGISTRY) do names[#names + 1] = n end
  table.sort(names)
  return names
end

function AIQueries.run(name, params)
  local fn = REGISTRY[name]
  if not fn then
    return {error = "unknown query '" .. tostring(name) .. "' — known: "
      .. table.concat(AIQueries.list(), ", ")}
  end
  local character = AICharacter.get_character()
  local ctx = {
    character = character,
    force     = AICharacter.get_force() or game.forces.player,
    surface   = (character and character.surface) or game.surfaces["nauvis"],
  }
  local ok, result = pcall(function()
    validate(name, params or {})
    return fn(ctx, params or {})
  end)
  if not ok then return {error = tostring(result)} end
  return result
end

return AIQueries
