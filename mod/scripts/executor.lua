local M = {}
local DIRECTIONS = {
  east = defines.direction.east, southeast = defines.direction.southeast,
  south = defines.direction.south, southwest = defines.direction.southwest,
  west = defines.direction.west, northwest = defines.direction.northwest,
  north = defines.direction.north, northeast = defines.direction.northeast
}
local OCTANTS = {"east", "southeast", "south", "southwest", "west", "northwest", "north", "northeast"}
local function distance(a, b) return math.sqrt((a.x - b.x)^2 + (a.y - b.y)^2) end
local function state() return storage.ai_player end
local narration = require("scripts.narration")
local inventories = require("scripts.inventories")
local configuration = require("scripts.configuration")
local entity_requests = require("scripts.entity_requests")
local circuit_controls = require("scripts.circuit_controls")
local combat = require("scripts.combat")
local vehicles = require("scripts.vehicles")
local attention = require("scripts.attention")
local inserters = require("scripts.inserters")
local rails = require("scripts.rails")
local ghosts = require("scripts.ghosts")
local construction = require("scripts.construction")
local platforms = require("scripts.platforms")
local placement = require("scripts.placement")
local function character() return AICharacter.get_character() end
local function position(p)
  if type(p.x) ~= "number" or type(p.y) ~= "number" or p.x ~= p.x or p.y ~= p.y or math.abs(p.x) > 1000000 or math.abs(p.y) > 1000000 then error("finite x/y coordinates required") end
  return {x = p.x, y = p.y}
end
local function count(p)
  local n = p.count or 1
  if type(n) ~= "number" or n % 1 ~= 0 or n < 1 or n > 100 then error("count must be 1–100") end
  return n
end
local function remember(id, result)
  local s = state()
  if not s.requests[id] then s.request_order[#s.request_order + 1] = id end
  local previous = s.requests[id]
  s.requests[id] = result
  while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
  -- Immediate placements/transfers need terminal receipts too, not only actions
  -- that passed through finish(). Replays must not emit another completion.
  if result.status ~= 'running' and result.action ~= 'stop' and (not previous or previous.status ~= result.status) then
    s.results[#s.results + 1] = result
    while #s.results > 12 do table.remove(s.results, 1) end
  end
  return result
end
local function finish(status, detail)
  local s, c = state(), character()
  if c then
    c.walking_state = {walking = false, direction = defines.direction.north}
    c.mining_state = {mining = false}
    combat.stop(c)
  end
  local task = s.task
  vehicles.stop(c, task and task.vehicle)
  if task then
    local result = {id = task.id, action = task.action, status = status, detail = detail, tick = game.tick}
    if task.action == "construct" then
      result.construction = construction.finish(task, status, detail)
    end
    if task.action == "drive_to" then
      result.position = c and {x=c.position.x,y=c.position.y} or nil
      result.goal = task.goal
      result.vehicle = vehicles.describe(task.vehicle)
      result.arrival_verified = status == "completed"
    end
    if task.action == "craft" then
      result.recipe = task.recipe
      result.accepted_count = task.accepted_count
      result.queue_baseline = task.queue_baseline
      result.queue_jobs_completed = task.queue_jobs_completed or 0
      result.craft_stalled = task.craft_stalled or false
      result.tracking_scope = "whole_queue"
      result.completion_confirmed = status == "completed"
      if status ~= "completed" then
        result.queued_work_continues = true
        result.detail = (detail or "craft interrupted") .. "; already queued crafts are not cancelled and may continue"
      end
    end
    remember(task.id, result)
  end
  s.task = nil
end
function M.stop(reason) if state() then finish("cancelled", reason) end end
local function nearby(c, p)
  local target, best_distance = nil, math.huge
  local requested = position(p)
  for _, e in pairs(c.surface.find_entities_filtered{position = requested, radius = 0.75, name = p.name}) do
    if e.valid and e ~= c and e.type ~= "character" then
      local d = distance(e.position, requested)
      if d < best_distance or (d == best_distance and target and
          (e.position.x < target.position.x or (e.position.x == target.position.x and
          (e.position.y < target.position.y or (e.position.y == target.position.y and
          (e.name < target.name or (e.name == target.name and (e.unit_number or 0) < (target.unit_number or 0)))))))) then
        target, best_distance = e, d
      end
    end
  end
  if not target then error("no target at that position") end
  -- Engine access rules include natural-object/resource reach and target boxes.
  -- Trees can be outside mining reach while inside the generic 10-tile reach.
  if not c.can_reach_entity(target) then error("out of reach; walk closer first") end
  return target
end
local function request_path(task, c)
  c.walking_state = {walking = false, direction = defines.direction.north}
  task.path, task.retry_tick = nil, nil
  task.last_position = {x = c.position.x, y = c.position.y}
  task.last_progress_tick = game.tick
  task.path_request = c.surface.request_path{
    bounding_box = c.prototype.collision_box, collision_mask = c.prototype.collision_mask,
    start = c.position, goal = task.goal, force = c.force, radius = 0.5,
    can_open_gates = true, entity_to_ignore = c
  }
  task.phase = "finding_path"
end
local function retry_walk(task, c, detail)
  c.walking_state = {walking = false, direction = defines.direction.north}
  task.path, task.path_request = nil, nil
  task.walk_retries = (task.walk_retries or 0) + 1
  if task.walk_retries > 3 then finish("failed", detail); return end
  task.retry_tick = game.tick + 60
end
local function inventory(entity, slot) return inventories.target(entity, slot) end

local function chest_limit(c, p)
  local target = nearby(c, p)
  if target.type ~= "container" and target.type ~= "logistic-container" then error("target is not a chest") end
  if target.force ~= c.force then error("chest must belong to your force") end
  local inv = target.get_inventory(defines.inventory.chest)
  if not inv or not inv.supports_bar() then error("chest does not support an inventory limit") end
  local n = p.limit_slots
  if type(n) ~= "number" or n % 1 ~= 0 or n < 0 or n > #inv then error("limit_slots must be an integer from 0 to chest capacity (" .. #inv .. ")") end
  return inv, n, target
end

local function check_conditions(c, conditions)
  if conditions == nil then return end
  if type(conditions) ~= "table" then error("conditions must be an array") end
  local n = #conditions
  if n > 4 then error("at most 4 conditions are allowed") end
  for key in pairs(conditions) do
    if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > n then error("conditions must be a dense array") end
  end
  for i, condition in ipairs(conditions) do
    if type(condition) ~= "table" then error("condition " .. i .. " must be an object") end
    for key in pairs(condition) do
      if key ~= "kind" and key ~= "item" and key ~= "count" and key ~= "quality" and key ~= "x" and key ~= "y" and key ~= "name" and key ~= "slot" then
        error("condition " .. i .. " has unsupported field " .. tostring(key))
      end
    end
    if condition.kind ~= "inventory_at_least" and condition.kind ~= "inventory_below" then error("condition " .. i .. " has invalid kind") end
    if type(condition.item) ~= "string" or condition.item == "" then error("condition " .. i .. " requires an item") end
    local threshold = condition.count
    if type(threshold) ~= "number" or threshold % 1 ~= 0 or threshold < 0 or threshold > 1000000 then error("condition " .. i .. " count must be an integer from 0 to 1000000") end
    local quality = condition.quality
    if quality == nil then quality = "normal" end
    if type(quality) ~= "string" or quality == "" then error("condition " .. i .. " quality must be a nonempty string") end
    local slot = condition.slot
    if slot ~= nil and slot ~= "fuel" and slot ~= "output" and slot ~= "input" and slot ~= "lab" and slot ~= "chest" and slot ~= "ammo" then error("condition " .. i .. " has invalid slot") end
    local has_x, has_y = condition.x ~= nil, condition.y ~= nil
    if has_x ~= has_y then error("condition " .. i .. " requires both x and y") end
    local target, inv
    if not has_x then
      if slot ~= nil or condition.name ~= nil then error("name/slot requires an entity target") end
      inv = c.get_main_inventory()
    else
      local pos = position(condition)
      if condition.name ~= nil and (type(condition.name) ~= "string" or condition.name == "") then error("condition " .. i .. " name must be a nonempty string") end
      local seen, ambiguous = false, false
      for _, entity in pairs(c.surface.find_entities_filtered{position = pos, radius = 0.75, name = condition.name}) do
        if entity.valid and entity ~= c and entity.type ~= "character" and distance(entity.position, pos) <= 0.75 then
          seen = true
          -- Paving/structure ghosts can share the exact center of a chest.
          -- Resolve the requested inventory capability before choosing a target.
          local supported, candidate = pcall(inventory, entity, slot or "chest")
          if supported and candidate then
            local d = distance(entity.position, pos)
            if not target or d < distance(target.position, pos) then target, inv, ambiguous = entity, candidate, false
            elseif math.abs(d-distance(target.position,pos)) < 0.000001 then ambiguous = true end
          end
        end
      end
      if not target then error("condition " .. i .. (seen and " target does not support that inventory" or " target not found")) end
      if ambiguous then error("condition " .. i .. " inventory target is ambiguous; supply name") end
    end
    if not inv then error("condition " .. i .. " inventory unavailable") end
    local actual = inv.get_item_count{name = condition.item, quality = quality}
    local matched = condition.kind == "inventory_at_least" and actual >= threshold or condition.kind == "inventory_below" and actual < threshold
    if not matched then error("condition " .. i .. " unmet: " .. condition.item .. " (" .. quality .. ") count " .. actual .. ", expected " .. (condition.kind == "inventory_at_least" and "at least " or "below ") .. threshold) end
  end
end

-- Read-only candidate gate. Natural-language descriptions are not reach checks.
-- Start still enforces all action rules; this only filters impossible approaches
-- and spatial actions before inference, and is checked again before execution.
function M.check(p, conditions)
  local c = character()
  if not c then return {eligible = false, reason = "character unavailable"} end
  if state().task then return {eligible = false, reason = "character is busy"} end
  local ok, reason = pcall(function()
    if platforms.in_transit(c) and p.action~='wait' and p.action~='stop' then error('wait for cargo pod transit first') end
    check_conditions(c, conditions)
    if p.action == "enter_vehicle" then
      vehicles.check(c,p,nearby(c,p))
    elseif p.action == "drive_to" or p.action == "exit_vehicle" then
      if p.action == "drive_to" then position(p) end
      vehicles.check(c,p)
      if p.action == "drive_to" and distance(c.position,p) <= 2 and math.abs(c.vehicle.speed) <= 0.001 then return "already at destination" end
    elseif p.action == "walk_to" then
      if c.vehicle then return "exit the vehicle before walking" end
      local d = distance(c.position, position(p))
      if d <= 0.75 then return "already at destination" end
      if d > 256 then return "walk destination exceeds 256 tiles" end
    elseif p.action == 'revive_ghost' then
      ghosts.check(c,p)
    elseif p.action == "extend_rail" then
      rails.check({character=c,surface=c.surface,force=c.force},p)
    elseif p.action == "place" then
      if distance(c.position, position(p)) > c.reach_distance then return "out of build reach; walk closer first" end
    elseif p.action == "shoot_at" then
      position(p)
      combat.check(c, p)
    elseif p.action == "transfer_inventory" then
      if p.source_inventory == p.destination_inventory then error("source and destination must differ") end
      inventories.character(c, p.source_inventory)
      inventories.character(c, p.destination_inventory)
    elseif p.action=='connect_wire' or p.action=='disconnect_wire' or p.action=='set_inserter_condition' then
      local target=p.action~='set_inserter_condition' and nearby(c,{x=p.target_x,y=p.target_y,name=p.target_name}) or nil
      circuit_controls.check(c,p,nearby(c,p),target)
    elseif p.action == 'set_entity_logistic_request' then
      entity_requests.check(c,p,nearby(c,p))
    elseif p.action == 'set_splitter_filter' or p.action == 'rotate_entity' or p.action == 'set_logistic_request' then
      configuration.check(c,p,p.action~='set_logistic_request' and nearby(c,p) or nil)
    elseif p.action == "set_inserter_filter" then
      inserters.check(nearby(c,p), c, p)
    elseif p.action == "set_chest_limit" then
      chest_limit(c, p)
    elseif platforms.actions[p.action] then
      platforms.check(c,p)
    elseif p.action == "mine" or p.action == "insert" or p.action == "take" or p.action == "set_recipe" then
      nearby(c, p)
    elseif p.action ~= "craft" and p.action ~= "wait" and p.action ~= "stop" then
      return "unknown action"
    end
  end)
  if not ok then return {eligible = false, reason = tostring(reason)} end
  return {eligible = reason == nil, reason = reason}
end

function M.start(id, p)
  local s, c = state(), character()
  if s.requests[id] then return s.requests[id] end
  if not c then error("no character; restart AI control to respawn") end
  if p.action == "stop" then
    finish("cancelled", "stop requested")
    return remember(id, {id = id, status = "completed", action = "stop", tick = game.tick})
  end
  if s.task then error("character is busy; observe or stop the active action") end
  if p.observed_tick and (type(p.observed_tick) ~= "number" or p.observed_tick~=p.observed_tick or game.tick - p.observed_tick > 300 or p.observed_tick > game.tick) then
    remember(id,{id=id,action=p.action,status='rejected',tick=game.tick,error='stale observation; observe again',effects='none'})
    error("stale observation; observe again")
  end
  if platforms.in_transit(c) and p.action~='wait' then error('wait for cargo pod transit first') end
  if platforms.actions[p.action] then
    local result=platforms.apply(c,p,id)
    result.id,result.action,result.tick,result.status=id,p.action,game.tick,'completed'
    return remember(id,result)
  end
  local task = {id = id, action = p.action, started_tick = game.tick, deadline = game.tick + 1800, phase = "running"}
  local inv = c.get_main_inventory()
  if p.action == "enter_vehicle" or p.action == "exit_vehicle" then
    local v = vehicles.check(c,p,p.action == "enter_vehicle" and nearby(c,p) or nil)
    if p.action == "enter_vehicle" then vehicles.enter(c,v,p) else vehicles.exit(c,v) end
    narration.action(p,{target=v.name,position=v.position},c.surface.name)
    return remember(id,{id=id,action=p.action,status="completed",tick=game.tick,vehicle=vehicles.describe(v)})
  elseif p.action == "drive_to" then
    position(p)
    vehicles.start(c,p,task)
  elseif p.action == "walk_to" then
    if c.vehicle then error("exit the vehicle before walking") end
    task.goal = position(p)
    if distance(c.position, task.goal) > 256 then error("walk destinations must be within 256 tiles") end
    task.last_position = {x = c.position.x, y = c.position.y}
    task.last_progress_tick = game.tick
    request_path(task, c)
  elseif p.action == "mine" then
    local target = nearby(c, p)
    if target.type ~= "resource" and target.type ~= "tree" then error("natural mining targets only") end
    if not target.minable then error("target is not minable") end
    local products = target.prototype.mineable_properties and target.prototype.mineable_properties.products
    if not products or not products[1] or products[1].type ~= "item" then error("target has no hand-mineable item product") end
    task.target, task.item, task.count = target, products[1].name, count(p)
    task.before = inv.get_item_count(task.item)
    task.last_mining_progress, task.last_progress_tick = 0, game.tick
    -- Select the resolved entity explicitly: hovering its center can select a
    -- neighboring tree's overlapping selection box instead. Reach was checked.
    c.selected = target
    if c.selected ~= target then error("mining target cannot be selected") end
    c.mining_state = {mining = true, position = target.position}
  elseif p.action == "craft" then
    local recipe = c.force.recipes[p.recipe or ""]
    if not recipe or not recipe.enabled then error("recipe is not unlocked") end
    local requested = count(p)
    -- A playerless LuaEntity can finish a lab without publishing the craft
    -- to force statistics. Track only the vanilla one-lab bootstrap trigger.
    if p.recipe == 'lab' and not c.player and (c.crafting_queue_size or 0) == 0 then
      local tech = c.force.technologies['automation-science-pack']
      local trigger = tech and tech.prototype.research_trigger
      local lab = {name='lab',quality='normal'}
      if trigger and trigger.type=='craft-item' and trigger.item.name=='lab' and trigger.count==1
        and not tech.researched and tech.enabled and c.force.technologies['steam-power'].researched
        and c.force.technologies['electronics'].researched
        and c.force.get_item_production_statistics(c.surface).get_input_count(lab)==0 then
        task.lab_before=c.get_main_inventory().get_item_count(lab)
        task.lab_surface=c.surface.index
        task.lab_unit=c.unit_number
      end
    end
    local queued = c.begin_crafting{recipe = p.recipe, count = requested}
    if queued == 0 then error("cannot craft: missing ingredients or recipe is not hand-craftable") end
    task.recipe, task.requested_count, task.accepted_count = p.recipe, requested, queued
    task.phase = "crafting"
    task.queue_baseline = c.crafting_queue_size or 0
    task.last_queue_size = task.queue_baseline
    task.last_queue_count = 0
    for _, entry in ipairs(c.crafting_queue or {}) do task.last_queue_count = task.last_queue_count + entry.count end
    task.last_crafting_progress = c.crafting_queue_progress or 0
    task.queue_jobs_completed, task.craft_stalled = 0, false
    -- Hand crafting can take far longer than the generic action deadline. Keep
    -- a generous per-item hard bound; ordinary progress resets stall detection.
    task.deadline = game.tick + math.min(3600 + queued * 3600, 360000)
    task.last_progress_tick = game.tick
  elseif p.action == 'revive_ghost' then
    local result=ghosts.run(c,p)
    result.id, result.action, result.tick = id, p.action, game.tick
    return remember(id,result)
  elseif p.action == "extend_rail" then
    local result=rails.build({character=c,surface=c.surface,force=c.force},p)
    result.id, result.action, result.tick = id, p.action, game.tick
    return remember(id,result)
  elseif p.action == "construct" then
    construction.start(c,task,p)
  elseif p.action == "place" then
    local result = placement.place(c,p)
    result.id, result.action, result.status, result.tick = id, p.action, "completed", game.tick
    return remember(id,result)
  elseif p.action == "insert" or p.action == "take" then
    local target = nearby(c, p)
    if (p.slot=='chest' or p.slot=='input' or p.slot=='output' or p.slot=='fuel' or p.slot=='lab') and target.force~=c.force then error('machine must belong to your force') end
    if p.slot == 'rocket' and target.force ~= c.force then error('rocket cargo must belong to your force') end
    if p.slot == 'corpse' then
      if p.action ~= 'take' or target.type ~= 'character-corpse' then error('corpse slot is take-only from a character corpse') end
      if game.get_player(target.character_corpse_player_index) then error('human player corpses are not an AI recovery target') end
      -- Native playerless character corpses are neutral, not the living force.
      if target.force ~= c.force and target.force.name ~= 'neutral' then error('corpse must be neutral or belong to your force') end
    end
    local actor_inv = inventories.character(c, p.actor_inventory or "main")
    local moved
    if p.slot=='held' then
      if p.action~='take' or target.type~='inserter' then error('held slot is take-only from an inserter') end
      moved=inventories.transfer_held(target.held_stack,actor_inv,p.item,p.quality or 'normal',count(p))
    else
      local other = inventory(target, p.slot or "chest")
      if not other then error("target inventory does not support that slot") end
      local source, dest = actor_inv, other
      if p.action == "take" then source, dest = other, actor_inv end
      moved = inventories.transfer(source, dest, p.item, p.quality or "normal", count(p))
    end
    if target.unit_number then attention.transfer(c,target,p,moved) end
    narration.action(p, {target = target.name, position = target.position, count = moved}, c.surface.name)
    return remember(id, {id = id, action = p.action, status = "completed", tick = game.tick, count = moved,
      item = p.item, quality = p.quality or 'normal', target = target.name,
      position = {x=target.position.x,y=target.position.y}, slot = p.slot or 'chest', actor_inventory = p.actor_inventory or 'main'})
  elseif p.action == "transfer_inventory" then
    if not p.source_inventory or not p.destination_inventory then error("provide source_inventory and destination_inventory") end
    local moved = inventories.transfer(inventories.character(c, p.source_inventory), inventories.character(c, p.destination_inventory), p.item, p.quality or "normal", count(p))
    narration.action(p, {count = moved}, c.surface.name)
    return remember(id, {id = id, action = p.action, status = "completed", tick = game.tick, count = moved})
  elseif p.action == "shoot_at" then
    task.goal = position(p)
    local index, seconds = combat.start(c, p)
    task.gun_index, task.deadline = index, game.tick + math.ceil(seconds * 60)
    task.phase = "shooting"
  elseif p.action=='connect_wire' or p.action=='disconnect_wire' or p.action=='set_inserter_condition' then
    local target=p.action~='set_inserter_condition' and nearby(c,{x=p.target_x,y=p.target_y,name=p.target_name}) or nil
    local result=circuit_controls.apply(c,p,nearby(c,p),target)
    result.id,result.action,result.status,result.tick=id,p.action,'completed',game.tick
    return remember(id,result)
  elseif p.action == 'set_entity_logistic_request' then
    local result=entity_requests.apply(c,p,nearby(c,p))
    result.id,result.action,result.status,result.tick=id,p.action,'completed',game.tick
    return remember(id,result)
  elseif p.action == 'set_splitter_filter' or p.action == 'rotate_entity' or p.action == 'set_logistic_request' then
    local target=p.action~='set_logistic_request' and nearby(c,p) or nil
    local result=configuration.apply(c,p,target)
    result.id,result.action,result.status,result.tick=id,p.action,'completed',game.tick
    return remember(id,result)
  elseif p.action == "set_inserter_filter" then
    local target = nearby(c,p)
    local configured = inserters.apply(target,c,p)
    narration.action(p, {target=target.name,position=target.position}, c.surface.name)
    return remember(id, {id=id,action=p.action,status="completed",tick=game.tick,position=target.position,inserter=configured})
  elseif p.action == "set_chest_limit" then
    local chest, n, target = chest_limit(c, p)
    -- Factorio's bar is the first BLOCKED 1-based slot; agents specify the
    -- number of usable slots. Full capacity clears the bar, zero blocks all.
    if n == #chest then chest.set_bar() else chest.set_bar(n + 1) end
    narration.action(p, {target = target.name, position = target.position, inventory_size = #chest}, c.surface.name)
    return remember(id, {id = id, action = p.action, status = "completed", tick = game.tick,
      inventory_size = #chest, limit_slots = chest.get_bar() - 1})
  elseif p.action == "set_recipe" then
    local target = nearby(c, p)
    if target.type ~= "assembling-machine" then error("set_recipe currently supports assembling machines") end
    local recipe = c.force.recipes[p.recipe or ""]
    if not recipe or not recipe.enabled then error("recipe is not unlocked") end
    local returned = target.set_recipe(p.recipe, p.quality or "normal")
    for _, stack in ipairs(returned) do
      local inserted = inv.insert(stack)
      if inserted < stack.count then
        c.surface.spill_item_stack{position = c.position, stack = {name = stack.name, quality = stack.quality, count = stack.count - inserted}, enable_looted = true, force = c.force, allow_belts = false}
      end
    end
    narration.action(p, {target = target.name, position = target.position}, c.surface.name)
    return remember(id, {id = id, action = p.action, status = "completed", tick = game.tick})
  elseif p.action == "wait" then
    task.deadline = game.tick + math.min(math.max(tonumber(p.seconds) or 1, 0.1), 10) * 60
  else error("unknown action") end
  s.task = task
  narration.action(p, {target = task.target and task.target.name, position = task.goal or (task.target and task.target.position),
    count = task.accepted_count or task.count, item = task.item}, c.surface.name)
  local result = {id = id, action = p.action, status = "running", tick = game.tick}
  if task.action == "construct" then result.construction = construction.summary(task.job_id) end
  if task.action == "craft" then
    result.recipe, result.accepted_count, result.requested_count = task.recipe, task.accepted_count, task.requested_count
    result.queue_baseline, result.queue_jobs_completed = task.queue_baseline, task.queue_jobs_completed
    result.queued_work_continues, result.completion_confirmed, result.tracking_scope = true, false, "whole_queue"
    result.detail = "crafts queued; operation remains running until the hand-craft queue drains"
  end
  return remember(id, result)
end

function M.path_finished(event)
  local task = state().task
  if not task or task.path_request ~= event.id then return end
  if task.action == "construct" then construction.path_finished(task,event); return end
  task.path_request = nil
  local c = character()
  if not c or not c.valid then return end
  if event.try_again_later then retry_walk(task, c, "walking path retries exhausted"); return end
  if not event.path then retry_walk(task, c, "no walking path"); return end
  task.path, task.waypoint, task.phase = event.path, 1, "walking"
  task.last_position = {x = c.position.x, y = c.position.y}
  task.last_progress_tick = game.tick
end

function M.tick(tick)
  local s, c = state(), character()
  local task = s and s.task
  if not task then return end
  if not s.enabled or not c then finish("failed", "character unavailable or control stopped"); return end
  if tick >= task.deadline and not (task.action == "craft" and (not c.crafting_queue or #c.crafting_queue == 0)) then
    finish((task.action == "wait" or task.action == "shoot_at") and "completed" or task.action == "craft" and "queued" or "failed", task.action == "wait" and "wait finished" or task.action == "shoot_at" and "shooting burst finished" or task.action == "craft" and "craft tracking limit reached; work remains queued, inspect crafting_queue before scheduling more" or "action deadline reached")
    return
  end
  if task.action == "construct" then
    local ok,status,detail = pcall(construction.tick,c,task,tick)
    if not ok then finish("failed",tostring(status))
    elseif status then finish(status,detail) end
  elseif task.action == "drive_to" then
    local status, detail = vehicles.tick(c,task,tick)
    if status then finish(status,detail) end
  elseif task.action == "walk_to" then
    if distance(c.position, task.goal) <= 1 then finish("completed", "arrived within 1 tile"); return end
    if task.retry_tick and tick >= task.retry_tick then request_path(task, c) end
    if not task.path then return end
    local point = task.path[task.waypoint]
    while point and distance(c.position, point.position) < 0.35 do
      task.waypoint = task.waypoint + 1
      point = task.path[task.waypoint]
    end
    if not point then retry_walk(task, c, "walking path ended before destination"); return end
    if tick - task.last_progress_tick >= 120 then
      if distance(c.position, task.last_position) < 0.1 then retry_walk(task, c, "walking is blocked"); return end
      task.last_position = {x = c.position.x, y = c.position.y}
      task.last_progress_tick = tick
    end
    local angle = math.atan2(point.position.y - c.position.y, point.position.x - c.position.x)
    local octant = math.floor(angle / (math.pi / 4) + 0.5) % 8 + 1
    c.walking_state = {walking = true, direction = DIRECTIONS[OCTANTS[octant]]}
  elseif task.action == "shoot_at" then
    -- Engine owns targeting, hostility, range, ammo compatibility and cooldown.
    -- Keep the cursor fixed for this burst; a new candidate can retarget later.
    c.shooting_state = {state = defines.shooting.shooting_enemies, position = task.goal}
  elseif task.action == "mine" then
    if not task.target.valid or c.get_main_inventory().get_item_count(task.item) - task.before >= task.count then finish("completed", "mining finished"); return end
    if not c.can_reach_entity(task.target) then finish("failed", "mining target out of reach; walk closer first"); return end
    c.selected = task.target
    if c.selected ~= task.target then finish("failed", "mining target cannot be selected"); return end
    local progress = c.character_mining_progress
    local gained = c.get_main_inventory().get_item_count(task.item) - task.before
    if progress ~= task.last_mining_progress or gained ~= (task.last_mined_count or 0) then
      task.last_progress_tick = tick
    elseif tick - task.last_progress_tick >= 120 then
      finish("failed", "mining made no progress for 120 ticks; check reach, target and inventory space"); return
    end
    task.last_mining_progress, task.last_mined_count = progress, gained
    c.mining_state = {mining = true, position = task.target.position}
  elseif task.action == "craft" then
    local queue_size = c.crafting_queue_size or 0
    local progress = c.crafting_queue_progress or 0
    local queue_count = 0
    for _, entry in ipairs(c.crafting_queue or {}) do queue_count = queue_count + entry.count end
    if queue_count < task.last_queue_count or queue_size < task.last_queue_size or progress ~= task.last_crafting_progress then
      task.last_progress_tick = tick
      task.craft_stalled = false
      task.queue_jobs_completed = task.queue_jobs_completed + math.max(0, task.last_queue_count - queue_count)
    elseif tick - task.last_progress_tick >= 3600 then
      task.craft_stalled = true
    end
    task.status_detail = task.craft_stalled
      and "craft appears stalled; queued work remains active and may continue; do not retry blindly"
      or "craft queue is progressing; requested crafts/intermediates remain queued"
    task.last_queue_size, task.last_queue_count, task.last_crafting_progress = queue_size, queue_count, progress
    task.queue_size, task.queue_craft_count = queue_size, queue_count
    remember(task.id, {id = task.id, action = "craft", status = "running", tick = tick,
      recipe = task.recipe, requested_count = task.requested_count, accepted_count = task.accepted_count, queue_baseline = task.queue_baseline,
      queue_jobs_completed = task.queue_jobs_completed, craft_stalled = task.craft_stalled, detail = task.status_detail,
      queued_work_continues = true, completion_confirmed = false, tracking_scope = "whole_queue"})
    -- The player's queue is serial. Do not infer completion from the requested
    -- recipe disappearing: begin_crafting may have queued intermediates. Waiting
    -- for an empty queue is conservative and avoids declaring partial completion.
    if not c.crafting_queue or #c.crafting_queue == 0 then
      if task.lab_before and c.unit_number==task.lab_unit and c.surface.index==task.lab_surface then
        local lab={name='lab',quality='normal'}
        local stats=c.force.get_item_production_statistics(c.surface)
        local tech=c.force.technologies['automation-science-pack']
        if not tech.researched and stats.get_input_count(lab)==0
          and c.get_main_inventory().get_item_count(lab)-task.lab_before == task.accepted_count then
          stats.on_flow(lab,task.accepted_count)
        end
      end
      finish("completed", "craft queue drained; requested crafts and queued intermediates completed")
    end
  end
end
return M
