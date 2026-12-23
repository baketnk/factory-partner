-- Collects world state into a JSON-serialisable table.
-- The bridge (Python) is responsible for assembling the LLM prompt.
-- This module only gathers facts — it does not format prompts.

AIPerception = {}
local spatial = require("scripts.spatial")
local vehicles = require("scripts.vehicles")
local rails = require("scripts.rails")
local entity_requests = require("scripts.entity_requests")

-- Entity status enum → readable string
-- Missing status names are ignored for compatibility with the pinned 2.1 API.
local STATUS_NAMES = {}
if defines.entity_status.working then STATUS_NAMES[defines.entity_status.working] = "working" end
if defines.entity_status.normal then STATUS_NAMES[defines.entity_status.normal] = "normal" end
if defines.entity_status.no_power then STATUS_NAMES[defines.entity_status.no_power] = "no_power" end
if defines.entity_status.low_power then STATUS_NAMES[defines.entity_status.low_power] = "low_power" end
if defines.entity_status.not_plugged_in_electric_network then STATUS_NAMES[defines.entity_status.not_plugged_in_electric_network] = "no_power" end
if defines.entity_status.no_fuel then STATUS_NAMES[defines.entity_status.no_fuel] = "no_fuel" end
if defines.entity_status.no_recipe then STATUS_NAMES[defines.entity_status.no_recipe] = "no_recipe" end
if defines.entity_status.no_ingredients then STATUS_NAMES[defines.entity_status.no_ingredients] = "no_ingredients" end
if defines.entity_status.item_ingredient_shortage then STATUS_NAMES[defines.entity_status.item_ingredient_shortage] = "no_ingredients" end
if defines.entity_status.fluid_ingredient_shortage then STATUS_NAMES[defines.entity_status.fluid_ingredient_shortage] = "no_fluid_ingredient" end
if defines.entity_status.waiting_for_source_items then STATUS_NAMES[defines.entity_status.waiting_for_source_items] = "no_ingredients" end
if defines.entity_status.full_output then STATUS_NAMES[defines.entity_status.full_output] = "output_full" end
if defines.entity_status.not_enough_space_in_output then STATUS_NAMES[defines.entity_status.not_enough_space_in_output] = "output_full" end
if defines.entity_status.waiting_for_space_in_destination then STATUS_NAMES[defines.entity_status.waiting_for_space_in_destination] = "output_full" end
if defines.entity_status.full_burnt_result_output then STATUS_NAMES[defines.entity_status.full_burnt_result_output] = "burnt_output_full" end
if defines.entity_status.no_input_fluid then STATUS_NAMES[defines.entity_status.no_input_fluid] = "no_input_fluid" end
if defines.entity_status.missing_required_fluid then STATUS_NAMES[defines.entity_status.missing_required_fluid] = "no_input_fluid" end
if defines.entity_status.low_input_fluid then STATUS_NAMES[defines.entity_status.low_input_fluid] = "low_input_fluid" end
if defines.entity_status.disabled_by_control_behavior then STATUS_NAMES[defines.entity_status.disabled_by_control_behavior] = "disabled" end
if defines.entity_status.disabled_by_script then STATUS_NAMES[defines.entity_status.disabled_by_script] = "disabled" end
if defines.entity_status.disabled then STATUS_NAMES[defines.entity_status.disabled] = "disabled" end
if defines.entity_status.opened_by_circuit_network then STATUS_NAMES[defines.entity_status.opened_by_circuit_network] = "opened" end
if defines.entity_status.closed_by_circuit_network then STATUS_NAMES[defines.entity_status.closed_by_circuit_network] = "closed" end
if defines.entity_status.preparing_rocket_for_launch then STATUS_NAMES[defines.entity_status.preparing_rocket_for_launch] = "preparing_rocket" end
if defines.entity_status.waiting_to_launch_rocket then STATUS_NAMES[defines.entity_status.waiting_to_launch_rocket] = "waiting_to_launch" end
if defines.entity_status.launching_rocket then STATUS_NAMES[defines.entity_status.launching_rocket] = "launching_rocket" end
if defines.entity_status.no_modules_to_transmit then STATUS_NAMES[defines.entity_status.no_modules_to_transmit] = "no_modules" end
if defines.entity_status.recharging_after_power_outage then STATUS_NAMES[defines.entity_status.recharging_after_power_outage] = "recharging" end
if defines.entity_status.waiting_for_target_to_be_built then STATUS_NAMES[defines.entity_status.waiting_for_target_to_be_built] = "waiting_for_target" end
if defines.entity_status.waiting_for_train then STATUS_NAMES[defines.entity_status.waiting_for_train] = "waiting_for_train" end
if defines.entity_status.no_ammo then STATUS_NAMES[defines.entity_status.no_ammo] = "no_ammo" end
if defines.entity_status.no_research_in_progress then STATUS_NAMES[defines.entity_status.no_research_in_progress] = "no_research" end
if defines.entity_status.missing_science_packs then STATUS_NAMES[defines.entity_status.missing_science_packs] = "no_research" end
if defines.entity_status.charging then STATUS_NAMES[defines.entity_status.charging] = "charging" end
if defines.entity_status.discharging then STATUS_NAMES[defines.entity_status.discharging] = "discharging" end
if defines.entity_status.fully_charged then STATUS_NAMES[defines.entity_status.fully_charged] = "fully_charged" end
if defines.entity_status.out_of_logistic_network then STATUS_NAMES[defines.entity_status.out_of_logistic_network] = "no_logistic_network" end
if defines.entity_status.no_minable_resources then STATUS_NAMES[defines.entity_status.no_minable_resources] = "depleted" end
if defines.entity_status.marked_for_deconstruction then STATUS_NAMES[defines.entity_status.marked_for_deconstruction] = "marked_for_deconstruction" end
if defines.entity_status.recipe_not_researched then STATUS_NAMES[defines.entity_status.recipe_not_researched] = "recipe_not_researched" end
if defines.entity_status.low_temperature then STATUS_NAMES[defines.entity_status.low_temperature] = "low_temperature" end
if defines.entity_status.paused then STATUS_NAMES[defines.entity_status.paused] = "paused" end

local function status_string(entity)
  if not entity.status then return nil end
  return STATUS_NAMES[entity.status] or ("status_" .. tostring(entity.status))
end

-- Top-N items from an inventory by count.
-- Factorio 2.0: get_contents() returns array of {name, count, quality} tables,
-- not the Factorio 1.x dict {[name] = count}.
local function summarize_inventory(inv, limit)
  if not inv then return {} end
  local contents = inv.get_contents()
  if not contents then return {} end
  table.sort(contents, function(a, b) return a.count > b.count end)
  local result = {}
  for i = 1, math.min(limit or 10, #contents) do
    result[i] = {name = contents[i].name, count = contents[i].count, quality = contents[i].quality}
  end
  return result
end

-- Fuel inventory for a burner entity
local function get_fuel_contents(entity)
  local ok, inv = pcall(function() return entity.get_fuel_inventory() end)
  if ok and inv then return summarize_inventory(inv, 3) end
  return nil
end

-- Factorio 2.1 uses a shared input index for furnaces and assembling machines.
local function get_input_contents(entity)
  local ok, inv = pcall(function() return entity.get_inventory(defines.inventory.crafter_input) end)
  if ok and inv then return summarize_inventory(inv, 5) end
  return nil
end

-- Output inventory
local function get_output_contents(entity)
  local ok, inv = pcall(function() return entity.get_output_inventory() end)
  if ok and inv then return summarize_inventory(inv, 5) end
  return nil
end

local function round1(n) return math.floor(n * 10 + 0.5) / 10 end

-- Factorio 2.1 uses LuaEntity fluid-storage methods, not LuaFluidBox.
-- Keep engine-provided world coordinates exact: rounding half-tile ports can
-- mislead pipe routing. target_position is the intended neighbor connection,
-- not necessarily a buildable pipe center (notably underground connections).
local function get_fluid_details(entity)
  if entity.fluids_count == 0 then return nil, nil end
  local conns, boxes = {}, {}
  for i = 1, entity.fluids_count do
    local filter = entity.get_fluid_filter(i)
    local box = {index = i, capacity = entity.get_fluid_capacity(i),
      filter = filter and filter.name or nil, contents = entity.get_fluid(i)}
    boxes[#boxes + 1] = box
    for j, c in ipairs(entity.get_fluid_box_pipe_connections(i) or {}) do
      local target = c.target
      local conn = {
        fluidbox_index = i, connection_index = j,
        fluid = box.filter, flow = c.flow_direction,
        connection_type = c.connection_type,
        position = {x = c.position.x, y = c.position.y},
        target_position = {x = c.target_position.x, y = c.target_position.y},
        connected = target ~= nil and target.valid,
      }
      if target and target.valid then
        conn.target = {name = target.name, unit_number = target.unit_number,
          position = {x = target.position.x, y = target.position.y},
          fluidbox_index = c.target_fluidbox_index,
          connection_index = c.target_pipe_connection_index}
      end
      conns[#conns + 1] = conn
    end
  end
  return conns, boxes
end

-- Slots available on this entity type (mirrors bridge prototypes.py)
local ENTITY_SLOTS = {
  ["stone-furnace"]        = {"fuel","input","output"},
  ["steel-furnace"]        = {"fuel","input","output"},
  ["electric-furnace"]     = {"input","output"},
  ["burner-mining-drill"]  = {"fuel"},
  ["electric-mining-drill"]= {},
  ["assembling-machine-1"] = {"input","output"},
  ["assembling-machine-2"] = {"input","output"},
  ["assembling-machine-3"] = {"input","output"},
  ["boiler"]               = {"fuel"},
  ["lab"]                  = {"lab"},
  ["roboport"]             = {"robots", "material"},
  ["inserter"]             = {"held"},
  ["gun-turret"]           = {"ammo"},
  ["wooden-chest"]         = {"chest"},
  ["iron-chest"]           = {"chest"},
  ["steel-chest"]          = {"chest"},
}

local function entity_slots(entity_name)
  return ENTITY_SLOTS[entity_name] or {}
end

-- Is this entity on an enemy force?
local function is_enemy(entity, player_force)
  return entity.force and entity.force.is_enemy(player_force)
end

-- Detect current game phase from RESEARCH milestones — science is the true
-- progress marker. One rung per science tier, highest first:
--   0 bootstrap (no red science) · 1 red/automation · 2 green/logistic
--   3 military · 4 blue/chemical · 5 production+utility · 6 rocket
local function detect_game_phase(force)
  local t = force.technologies
  local function done(n) return t[n] and t[n].researched end
  if done("space-science-pack") or done("rocket-silo")            then return 6 end
  if done("production-science-pack") or done("utility-science-pack") then return 5 end
  if done("chemical-science-pack")                                then return 4 end
  if done("military-science-pack")                               then return 3 end
  if done("logistic-science-pack")                              then return 2 end
  if done("automation") or done("automation-science-pack")     then return 1 end
  return 0
end

-- Local anchors identify distinct engine networks; readings cover each whole
-- network and are not a force-wide sum or a first-pole historical average.
local power_networks = require("scripts.power")

-- Production statistics — the canonical "is the factory growing" signal.
-- All-time totals + last-minute rates for a small whitelist of milestone
-- items, plus researched-tech count. Compact by design (only nonzero items)
-- so it stays cheap in the prompt; the bridge's metrics.jsonl also snapshots
-- it per turn for run evaluation (bridge/metrics.py, bridge/report.py).
local PRODUCTION_ITEMS = {
  "wood", "coal", "stone", "iron-ore", "copper-ore",
  "iron-plate", "copper-plate", "stone-brick", "steel-plate",
  "iron-gear-wheel", "copper-cable", "electronic-circuit",
  "automation-science-pack", "logistic-science-pack", "military-science-pack",
  "chemical-science-pack", "production-science-pack", "utility-science-pack",
  "space-science-pack",
}

local function compute_production(force, surface)
  local production = {items = {}}
  pcall(function()
    local stats = force.get_item_production_statistics(surface)
    local idx = defines.flow_precision_index.one_minute
    for _, name in ipairs(PRODUCTION_ITEMS) do
      local total = stats.get_input_count(name)
      if total and total > 0 then
        local per_min = stats.get_flow_count{
          name = name, category = "input", precision_index = idx, count = true,
        }
        production.items[name] = {total = total, per_min = math.floor(per_min + 0.5)}
      end
    end
  end)
  local researched = 0
  for _, t in pairs(force.technologies) do
    if t.researched then researched = researched + 1 end
  end
  production.techs_researched = researched
  return production
end

-- -------------------------------------------------------------------------
-- Whole-base machine view (scale-aware). One force-wide scan yields:
--   * aggregate counts by_type and by_status (always cheap to read)
--   * attention: machines with a PROBLEM status, nearest-first, bounded
--   * machines: a full per-machine roster ONLY while the base is small
--     (<= FACTORY_DETAIL_THRESHOLD) — "individual machines at the start";
--     above the threshold we rely on aggregates + attention to keep the prompt
--     bounded as the base grows to hundreds of machines.
-- Also returns the categorised `needs` buckets the router uses for maintenance,
-- now computed factory-WIDE instead of from the local 25-entity sample.
-- (Later optimisation: maintain an event-driven registry to avoid this scan.)
-- -------------------------------------------------------------------------
local MACHINE_TYPES = {
  "assembling-machine", "furnace", "mining-drill", "lab", "boiler",
  "generator", "ammo-turret", "offshore-pump", "pump", "rocket-silo",
}

-- Statuses that mean "this machine needs action" (vs benign working/normal/etc.)
local PROBLEM_STATUS = {
  no_power = true, low_power = true, no_fuel = true, no_recipe = true,
  no_ingredients = true, no_fluid_ingredient = true, output_full = true,
  burnt_output_full = true, no_input_fluid = true, low_input_fluid = true,
  depleted = true, no_ammo = true, no_research = true,
  recipe_not_researched = true, low_temperature = true,
}

local FACTORY_DETAIL_THRESHOLD = 30  -- emit per-machine roster at/below this total
local ATTENTION_LIMIT = 20

local function gather_factory(surface, force, cpos)
  -- Read the maintained registry instead of rescanning the surface each tick
  -- (registry.lua; kept fresh by events + periodic reconcile). MACHINE_TYPES is
  -- retained as documentation of what counts as a machine — the registry tracks
  -- the same set.
  local machines = AIRegistry.machines()
  local by_type, by_status, attention = {}, {}, {}
  local needs = {burners_low_fuel = {}, machines_no_recipe = {},
                 machines_no_input = {}, outputs_full = {}}
  local total = 0

  for _, e in ipairs(machines) do
    if e.valid then
      total = total + 1
      by_type[e.name] = (by_type[e.name] or 0) + 1
      local st = status_string(e)
      if st then by_status[st] = (by_status[st] or 0) + 1 end
      if st and PROBLEM_STATUS[st] then
        local epos = {x = math.floor(e.position.x), y = math.floor(e.position.y)}
        local dx, dy = e.position.x - cpos.x, e.position.y - cpos.y
        attention[#attention + 1] = {name = e.name, type = e.type, status = st,
          position = epos, distance = math.floor(math.sqrt(dx * dx + dy * dy))}
        if     st == "no_fuel"        then table.insert(needs.burners_low_fuel,  {name = e.name, position = epos})
        elseif st == "no_recipe"      then table.insert(needs.machines_no_recipe, {name = e.name, position = epos})
        elseif st == "no_ingredients" then table.insert(needs.machines_no_input,  {name = e.name, position = epos})
        elseif st == "output_full"    then table.insert(needs.outputs_full,       {name = e.name, position = epos}) end
      end
    end
  end

  table.sort(attention, function(a, b) return a.distance < b.distance end)
  while #attention > ATTENTION_LIMIT do table.remove(attention) end

  local factory = {total = total, by_type = by_type, by_status = by_status, attention = attention}

  -- Small base: include the full per-machine roster (lightweight). Second pass
  -- only runs when total is small, so it's cheap.
  if total > 0 and total <= FACTORY_DETAIL_THRESHOLD then
    local roster = {}
    for _, e in ipairs(machines) do
      if e.valid then
        local entry = {name = e.name, type = e.type, status = status_string(e),
          position = {x = math.floor(e.position.x), y = math.floor(e.position.y)}}
        if e.type == "assembling-machine" or e.type == "furnace" then
          local r = e.get_recipe(); entry.recipe = r and r.name or nil
        end
        roster[#roster + 1] = entry
      end
    end
    factory.machines = roster
  end

  return factory, needs
end

-- -------------------------------------------------------------------------
-- Per-entity description — the standard perception entry for ONE entity.
-- Shared by the gather() nearby scan and external queries (AIQueries
-- inspect_entity), so an MCP client inspecting an entity sees EXACTLY what
-- the autonomous router sees.
-- -------------------------------------------------------------------------
local belts = require("scripts.belts")
local inserters = require("scripts.inserters")
local ghosts = require("scripts.ghosts")
function AIPerception.describe_entity(e, force, detailed)
  local entry = {
    name        = e.name,
    type        = e.type,
    position    = {x = e.position.x, y = e.position.y},
    unit_number = e.unit_number,
    is_enemy    = is_enemy(e, force),
    slots       = entity_slots(e.name),
  }

  if e.type == "car" or e.type == 'locomotive' then entry.vehicle = vehicles.describe(e) end
  if e.type == 'entity-ghost' then entry.ghost = ghosts.describe(e) end
  if detailed then entry.rail = rails.describe(e) end

  -- Status for machines
  if e.status then
    entry.status = status_string(e)
  end

  -- Recipe for crafting machines
  if e.type == "assembling-machine" or e.type == "furnace" then
    local recipe = e.get_recipe()
    entry.recipe = recipe and recipe.name or nil
    entry.fuel   = get_fuel_contents(e)
    entry.input  = get_input_contents(e)
    entry.output = get_output_contents(e)
  end

  -- Fuel for burner miners
  if e.type == "mining-drill" and e.burner then
    entry.fuel = get_fuel_contents(e)
    entry.drop_position = e.drop_position
  end

  -- Contents for containers
  if e.type == "container" or e.type == "logistic-container" then
    local chest_inv = e.get_inventory(defines.inventory.chest)
    entry.contents = summarize_inventory(chest_inv, 5)
    if chest_inv then
      entry.contents_count = #chest_inv.get_contents()
      entry.contents_truncated = entry.contents_count > #entry.contents
      entry.inventory_size = #chest_inv
      entry.bar_supported = chest_inv.supports_bar()
      if entry.bar_supported then entry.limit_slots = chest_inv.get_bar() - 1 end
    end
  end

  if e.type == 'character-corpse' then
    local inv = e.get_inventory(defines.inventory.character_corpse)
    entry.contents = summarize_inventory(inv, detailed and 64 or 8)
    entry.contents_count = inv and #inv.get_contents() or 0
    entry.contents_truncated = entry.contents_count > #entry.contents
    entry.inventory_size = inv and #inv or 0
    entry.corpse_player_index = e.character_corpse_player_index
    entry.death_tick = e.character_corpse_tick_of_death
  end

  if detailed and e.force == force and entity_requests.supported(e) then
    entry.logistics = entity_requests.read(e,{})
  end
  if e.type == 'cargo-landing-pad' then
    local inv = e.get_inventory(defines.inventory.cargo_landing_pad_main)
    entry.contents = summarize_inventory(inv, detailed and 32 or 8)
    entry.contents_count = inv and #inv.get_contents() or 0
    entry.contents_truncated = entry.contents_count > #entry.contents
  end

  -- Lab science pack contents
  if e.type == "lab" then
    local lab_inv = e.get_inventory(defines.inventory.lab_input)
    entry.contents = summarize_inventory(lab_inv, 5)
  end

  -- Turret ammo
  if e.type == "ammo-turret" then
    local ammo_inv = e.get_inventory(defines.inventory.turret_ammo)
    entry.contents = summarize_inventory(ammo_inv, 3)
  end

  -- Roboport inventories are explicit transfer endpoints; expose bounded local
  -- contents and network totals only when this individual entity is inspected.
  if e.type == "roboport" then
    local robots = e.get_inventory(defines.inventory.roboport_robot)
    local material = e.get_inventory(defines.inventory.roboport_material)
    entry.robots = summarize_inventory(robots, 8)
    entry.material = summarize_inventory(material, 8)
    entry.robot_slots = robots and #robots or 0
    entry.material_slots = material and #material or 0
    local network = e.logistic_network
    if detailed and network then
      local stock = network.get_contents()
      table.sort(stock, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.name ~= b.name then return a.name < b.name end
        return a.quality < b.quality
      end)
      local items = {}
      for i = 1, math.min(12, #stock) do
        items[i] = {name = stock[i].name, count = stock[i].count, quality = stock[i].quality}
      end
      entry.logistic_network = {
        id = network.network_id,
        available_logistic_robots = network.available_logistic_robots,
        all_logistic_robots = network.all_logistic_robots,
        available_construction_robots = network.available_construction_robots,
        all_construction_robots = network.all_construction_robots,
        stock = items, stock_count = #stock, stock_truncated = #stock > #items,
      }
    end
  end

  -- Inserter held stacks are not inventories; expose a read-only bounded sample.
  if e.type == "inserter" then
    local held = e.held_stack
    if held and held.valid_for_read then
      entry.held = {name = held.name, count = held.count, quality = held.quality.name}
      if held.prototype.type == "ammo" then entry.held.ammo = held.ammo end
      if held.prototype.type == "armor" then entry.held.durability = held.durability end
    end
  end

  -- Includes pipes, tanks and recipe-dependent crafting-machine fluid storage.
  entry.fluid_connections, entry.fluidboxes = get_fluid_details(e)
  for key, value in pairs(belts.describe(e, detailed)) do entry[key] = value end
  for key, value in pairs(inserters.describe(e)) do entry[key] = value end
  for key, value in pairs(power_networks.describe(e, detailed)) do entry[key] = value end

  return entry
end

-- -------------------------------------------------------------------------
-- Main perception gather
-- -------------------------------------------------------------------------

function AIPerception.gather(character)
  local surface = character.surface
  local pos = character.position
  local force = character.force
  local radius = settings.global["factory-partner-vision-radius"].value

  local perception = {}

  -- Character state
  perception.character = {
    position  = {x = math.floor(pos.x), y = math.floor(pos.y)},
    health    = math.floor(character.health),
    health_pct= math.floor((character.health / (character.max_health or 250)) * 100),
    direction = character.direction,
    is_mining = character.mining_state and character.mining_state.mining or false,
    is_walking= character.walking_state and character.walking_state.walking or false,
  }

  -- Home/base anchor + how far the character has wandered from it.
  local home = storage.ai_player and storage.ai_player.home_position
  if home then
    local dx, dy = pos.x - home.x, pos.y - home.y
    perception.home = {
      position = {x = home.x, y = home.y},
      distance = math.floor(math.sqrt(dx * dx + dy * dy)),
    }
  end

  -- Character inventory — show the FULL inventory (high limit). Truncating to
  -- the top-N by count hid low-count buildables (e.g. 4 burner-mining-drill),
  -- so the model thought it had 0 and never placed them.
  local char_inv = character.get_inventory(defines.inventory.character_main)
  perception.inventory = summarize_inventory(char_inv, 100)

  -- What can be crafted right now
  local craftable = {}
  for name, recipe in pairs(force.recipes) do
    if recipe.enabled and character.get_craftable_count(name) > 0 then
      table.insert(craftable, name)
      if #craftable >= 25 then break end
    end
  end
  perception.craftable = craftable

  -- Separate category scans reserve detail for containers and machines even
  -- in belt/resource-dense areas. Infrastructure is summarized locally.
  perception.nearby_entities, perception.nearby_entities_meta, perception.infrastructure =
    spatial.observe(surface, pos, radius, character, force, AIPerception.describe_entity)

  -- Nearby resources grouped by type
  local raw_resources = surface.find_entities_filtered{
    type = "resource",
    position = pos,
    radius = radius
  }
  local resource_groups = {}
  for _, r in ipairs(raw_resources) do
    if r.valid then
      local name = r.name
      if not resource_groups[name] then
        resource_groups[name] = {name=name, patch_count=0, total_amount=0, nearest=nil, nearest_dist=math.huge}
      end
      local g = resource_groups[name]
      g.patch_count = g.patch_count + 1
      g.total_amount = g.total_amount + (r.amount or 0)
      local dx = r.position.x - pos.x
      local dy = r.position.y - pos.y
      local dist = math.sqrt(dx*dx + dy*dy)
      if dist < g.nearest_dist then
        g.nearest_dist = dist
        g.nearest = {x = math.floor(r.position.x), y = math.floor(r.position.y)}
        g.nearest_distance = math.floor(dist)
      end
    end
  end
  local resources = {}
  for _, g in pairs(resource_groups) do
    g.nearest_dist = nil  -- remove internal field before serialising
    table.insert(resources, g)
  end
  perception.nearby_resources = resources

  -- Enemies
  local enemy_entities = surface.find_entities_filtered{
    position = pos,
    radius = radius,
    force = "enemy"
  }
  local enemies = {}
  for _, e in ipairs(enemy_entities) do
    if e.valid then
      local dx = e.position.x - pos.x
      local dy = e.position.y - pos.y
      table.insert(enemies, {
        name     = e.name,
        type     = e.type,
        position = {x = math.floor(e.position.x), y = math.floor(e.position.y)},
        distance = math.floor(math.sqrt(dx*dx + dy*dy)),
      })
      if #enemies >= 10 then break end
    end
  end
  table.sort(enemies, function(a,b) return a.distance < b.distance end)
  perception.enemies = enemies

  -- Nearby water tiles (for offshore pump placement).
  -- collides_with("water-tile") no longer works in Factorio 2.0 — collision layers
  -- are now prototype-defined (CollisionLayerID). Use find_tiles_filtered with
  -- vanilla water tile names instead.
  local water_tile_names = {"water", "deepwater", "water-green", "deepwater-green"}
  local px, py = math.floor(pos.x), math.floor(pos.y)
  local water_tiles = surface.find_tiles_filtered{
    name   = water_tile_names,
    area   = {{px - 15, py - 15}, {px + 15, py + 15}},
    limit  = 5,
  }
  local water = {}
  for _, t in ipairs(water_tiles) do
    table.insert(water, {x = math.floor(t.position.x), y = math.floor(t.position.y)})
  end
  perception.nearby_water = water

  -- Environment
  perception.environment = {
    surface       = surface.name,
    ticks_played  = game.tick,
    daytime       = surface.daytime,
    peaceful_mode = surface.peaceful_mode,
    pollution     = surface.get_pollution(pos),
  }

  -- Game phase (0–5)
  perception.game_phase = detect_game_phase(force)

  -- Research state — nothing progresses unless a tech is queued (use the
  -- research skill). current = nil means NO research is queued.
  local cur = force.current_research
  perception.research = {
    current  = cur and cur.name or nil,
    progress = cur and force.research_progress or 0,
  }

  -- Whole-base machine view (scale-aware) + factory-wide maintenance needs.
  -- factory.summary scales to hundreds of machines (aggregate counts +
  -- nearest-first exceptions); factory.machines is the per-machine roster while
  -- the base is small. needs is the same data bucketed for skill routing.
  local factory, needs = gather_factory(surface, force, pos)
  perception.factory = factory
  perception.needs = needs
  perception.power = power_networks.observe(surface, force, pos, radius)
  perception.production = compute_production(force, surface)

  -- Human-placed entity-ghosts = explicit build intent (build_ghosts skill).
  -- Search the ENTIRE surface: ghosts can be far from the character (e.g. an oil
  -- outpost the human blueprinted 200+ tiles away). build_ghosts teleports there.
  local ghost_entities = surface.find_entities_filtered{type = "entity-ghost"}
  local ghost_list = {}
  for _, g in ipairs(ghost_entities) do
    if g.valid and #ghost_list < 25 then
      local proto = prototypes.entity[g.ghost_name]
      local item = proto and proto.items_to_place_this and proto.items_to_place_this[1]
        and proto.items_to_place_this[1].name
      table.insert(ghost_list, {
        ghost_name = g.ghost_name,
        position   = {x = math.floor(g.position.x), y = math.floor(g.position.y)},
        have_item  = (item and char_inv and char_inv.get_item_count(item) > 0) or false,
      })
    end
  end
  perception.ghosts = {count = #ghost_entities, list = ghost_list}

  -- Human-marked deconstruction = explicit "remove this" intent (deconstruct
  -- skill). Second-highest priority after ghosts. Mirrors the ghost block.
  local decon_entities = surface.find_entities_filtered{to_be_deconstructed = true}
  local decon_list = {}
  for _, m in ipairs(decon_entities) do
    if m.valid and #decon_list < 25 then
      table.insert(decon_list, {
        name     = m.name,
        position = {x = math.floor(m.position.x), y = math.floor(m.position.y)},
        minable  = m.minable,
      })
    end
  end
  perception.deconstruction = {count = #decon_entities, list = decon_list}

  return perception
end

-- -------------------------------------------------------------------------
-- Compact situation snapshot for external (MCP/harness) callers. Reuses the
-- SAME registry-backed machine view the autonomous router sees (gather_factory),
-- but skips the heavy nearby-entity/resource/water scans — a harness wants the
-- factory picture + maintenance needs to decide its next skill, not the full
-- 25-entity local detail. JSON-serialisable.
-- -------------------------------------------------------------------------
function AIPerception.factory_state(character)
  local surface = character.surface
  local pos     = character.position
  local force   = character.force

  local factory, needs = gather_factory(surface, force, pos)

  -- The router consumes the per-machine `needs` lists; a harness only needs the
  -- counts to gauge how much maintenance is pending (it can act via fuel_all etc).
  local needs_counts = {}
  for bucket, list in pairs(needs) do needs_counts[bucket] = #list end

  local home = storage.ai_player and storage.ai_player.home_position
  local home_distance = nil
  if home then
    local dx, dy = pos.x - home.x, pos.y - home.y
    home_distance = math.floor(math.sqrt(dx * dx + dy * dy))
  end

  local cur = force.current_research
  local char_inv = character.get_inventory(defines.inventory.character_main)

  return {
    tick       = game.tick,
    game_phase = detect_game_phase(force),
    coop       = (storage.ai_player and storage.ai_player.force_name) == "player",
    autonomy   = (storage.ai_player and storage.ai_player.autonomy_enabled) ~= false,
    power      = power_networks.observe(surface, force, pos, settings.global["factory-partner-vision-radius"].value),
    character  = {
      position      = {x = math.floor(pos.x), y = math.floor(pos.y)},
      health_pct    = math.floor((character.health / (character.max_health or 250)) * 100),
      home_distance = home_distance,
    },
    inventory  = summarize_inventory(char_inv, 100),
    research   = {
      current  = cur and cur.name or nil,
      progress = cur and round1(force.research_progress * 100) or 0,
    },
    factory    = factory,        -- total, by_type, by_status, attention[, machines roster if small]
    production = compute_production(force, surface),
    needs      = needs_counts,   -- bucket -> count of machines needing that action
    ghosts          = surface.count_entities_filtered{type = "entity-ghost"},
    deconstruction  = surface.count_entities_filtered{to_be_deconstructed = true},
  }
end

return AIPerception
