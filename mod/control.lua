-- Co-op lifecycle and bounded external interface; observation/query modules derive
-- from AI Player v3. The upstream autonomous router/teleport skills are not loaded.
require("scripts.character")
require("scripts.registry")
require("scripts.perception")
require("scripts.queries")
local executor = require("scripts.executor")
local research = require("scripts.research")
local narration = require("scripts.narration")
local inventories = require("scripts.inventories")
local combat = require("scripts.combat")
local vehicles = require("scripts.vehicles")
local platforms = require("scripts.platforms")
local circuits = require("scripts.circuits")
local research_events = require("scripts.research_events")
local alerts = require("scripts.alerts")
local views = require("scripts.views")
local charted_map = require("scripts.charted_map")
local ghost_plans = require('scripts.ghost_plans')
local blueprints = require('scripts.blueprints')
local construction = require('scripts.construction')

local function label() return storage.ai_player.label or "Partner" end
local function initialize()
  storage.ai_player = storage.ai_player or {}
  local s = storage.ai_player
  s.force_name = "player"
  s.autonomy_enabled = false
  s.enabled = false
  s.machines = s.machines or {}
  s.chat_log = s.chat_log or {}
  s.chat_id = s.chat_id or 0
  s.requests = s.requests or {}
  s.request_order = s.request_order or {}
  s.results = s.results or {}
  if s.verbose_chat == nil then s.verbose_chat = false end
  s.narration_recent = s.narration_recent or {}
  s.narration_recent_order = s.narration_recent_order or {}
  executor.stop("configuration changed")
end

script.on_init(initialize)
script.on_configuration_changed(initialize)
script.on_event(defines.events.on_script_path_request_finished, executor.path_finished)
script.on_event(defines.events.on_research_finished, research_events.finished)
script.on_event(defines.events.on_cargo_pod_finished_descending, platforms.landed)
local attention=require("scripts.attention")
script.on_event(defines.events.on_tick, function(event)
  platforms.tick()
  executor.tick(event.tick)
  if event.tick % 30 == 0 then research_events.tick() end
  if event.tick % 60 == 0 then views.tick() end
  local s = storage.ai_player
  if s.respawn_tick and s.enabled and event.tick >= s.respawn_tick then
    if not AICharacter.spawn_ai_player() then s.respawn_tick = event.tick + 60 end
  end
  local c = AICharacter.get_character()
  if s.enabled and s.watch then attention.tick(c) end
  if event.tick % 600 == 0 and c then AIRegistry.reconcile(c.surface, c.force) end
  if event.tick % 120 == 0 and c then
    local p = c.position
    c.force.chart(c.surface, {{p.x - 32, p.y - 32}, {p.x + 32, p.y + 32}})
    if s.map_tag and s.map_tag.valid then s.map_tag.destroy() end
    s.map_tag = c.force.add_chart_tag(c.surface, {position = p, text = label(), icon = {type = "virtual", name = "signal-M"}})
  end
end)
script.on_event(defines.events.on_entity_died, function(event)
  if event.entity == storage.ai_player.character then
    executor.stop("character died")
    storage.ai_player.character = nil
    storage.ai_player.respawn_tick = game.tick + 600
    game.print("["..label().."] My character died. Respawning in 10 seconds.")
  end
end)
local function record_chat(event)
  local s = storage.ai_player
  local player = event.player_index and game.get_player(event.player_index)
  if event.player_index and not player then return end
  local message = type(event.message) == "string" and event.message or ""
  -- Bound chat in bytes without cutting a multi-byte character.
  if #message > 90 then
    local n = 91
    while n > 1 and message:byte(n) >= 128 and message:byte(n) < 192 do n=n-1 end
    message = message:sub(1,n-1)
  end
  local command = message:match("^%s*(.-)%s*$"):lower()
  if command == '!view' or command == '!view here' then
    local ok, result = pcall(views.share, player, command == '!view here')
    if not ok and player then player.print('['..label()..'] '..tostring(result)) end
    return
  end
  if command == "!verbose" or command == "!verbose on" or command == "!verbose off" or command == "!verbose status" then
    if command == "!verbose" or command == "!verbose on" then
      if command == "!verbose" then s.verbose_chat = not s.verbose_chat else s.verbose_chat = true end
      game.print(narration.tag('['..label()..'] Verbose narration is '..(s.verbose_chat and 'on.' or 'off.'),narration.system_trace()))
    elseif command == "!verbose off" then
      s.verbose_chat = false
      game.print(narration.tag('['..label()..'] Verbose narration is off.',narration.system_trace()))
    else
      game.print(narration.tag('['..label()..'] Verbose narration is '..(s.verbose_chat and 'on.' or 'off.'),narration.system_trace()))
    end
    return
  elseif command:match("^!verbose%s") then
    game.print(narration.tag('['..label()..'] Usage: !verbose [on|off|status]',narration.system_trace()))
    return
  end
  s.chat_id = s.chat_id + 1
  s.chat_log[#s.chat_log + 1] = {id = s.chat_id, tick = event.tick, player = player and player.name or "Server", message = message}
  while #s.chat_log > 100 do table.remove(s.chat_log, 1) end
end
script.on_event(defines.events.on_console_chat, record_chat)

-- Transient read cache: do not persist alert objects or alter player settings.
local alert_cache, alert_cache_tick, alert_cache_force
local function active_alerts()
  local force = AICharacter.get_force()
  if not alert_cache or alert_cache_force ~= force.index or game.tick - alert_cache_tick >= 120 then
    alert_cache = alerts.read(force, {})
    alert_cache_tick, alert_cache_force = game.tick, force.index
  end
  return alert_cache
end

local function events(p)
  local s = storage.ai_player
  local c = AICharacter.get_character()
  local state = {tick = game.tick, world_id = s.world_id, enabled = s.enabled, verbose_chat = s.verbose_chat, recent_results = s.results,
    research_events = research_events.snapshot(), alerts = active_alerts(), view = views.current()}
  if p.include_chat ~= false then
    state.chat = {}
    for _, entry in ipairs(s.chat_log) do
      if entry.id > (tonumber(p.chat_after) or 0) then state.chat[#state.chat + 1] = entry end
    end
    state.chat_dropped_through = #s.chat_log > 0 and s.chat_log[1].id - 1 or 0
  end
  if c then
    state.character = {position = {x = c.position.x, y = c.position.y}, surface = c.surface.name, health = c.health, unit_number = c.unit_number}
    state.vehicle = vehicles.describe(c.vehicle)
    if c.surface.platform and c.surface.platform.force==c.force then
      state.space_platform = platforms.describe(c.surface.platform)
    end
    state.space_transit = platforms.transit(c)
    state.last_space_transfer = s.last_space_transfer
    if s.task then
      state.active_action = {id = s.task.id, action = s.task.action, phase = s.task.phase, started_tick = s.task.started_tick, deadline = s.task.deadline}
      if s.task.action == 'construct' then state.active_action.construction = construction.summary(s.task.job_id) end
      if s.task.action == "drive_to" then state.active_action.goal = s.task.goal end
      if s.task.action == "shoot_at" then
        state.active_action.target_position, state.active_action.gun_index = s.task.goal, s.task.gun_index
      end
      if s.task.action == "craft" then
        for _, key in ipairs{"recipe", "requested_count", "accepted_count", "queue_size", "queue_craft_count", "queue_jobs_completed", "last_progress_tick", "craft_stalled", "status_detail"} do
          state.active_action[key] = s.task[key]
        end
        state.active_action.tracking_scope = "whole_queue"
        state.active_action.queued_work_continues = true
      end
    end
  end
  local players = {}
  for _, player in pairs(game.connected_players) do
    players[#players + 1] = {name = player.name, position = player.position, surface = player.surface.name}
  end
  state.players = players
  return state
end

local function observe(p)
  if p.include_chat == nil then p.include_chat = false end
  local state = events(p)
  local c = AICharacter.get_character()
  if c then
    local perception = AIPerception.gather(c)
    if perception.factory then perception.factory.machines = nil end
    perception.needs = nil
    state.perception = perception
    state.inventory = c.get_main_inventory().get_contents()
    state.crafting_queue = c.crafting_queue
    state.character_inventories = inventories.describe(c)
    state.combat = combat.describe(c)
    state.radar_networks = circuits.observe(c)
  end
  return state
end

local function dispatch(request)
  local s = storage.ai_player
  local method, p = request.method, request.params or {}
  if request.expected_world_id~=nil and (type(request.expected_world_id)~='string' or request.expected_world_id~=s.world_id) then error('world changed; request rejected') end
  if method == "ping" then return {version = 1, mod_version = script.active_mods["factory-partner"], world_id = s.world_id, tick = game.tick} end
  if method == 'science' then
    local force=AICharacter.get_force()
    local r=research.inspect(force)
    return {current=force.current_research and force.current_research.name,progress=force.research_progress,available=r.available,ready_triggers=r.ready_triggers,truncated=r.truncated}
  end
  if method == 'brief' then
    local c = AICharacter.get_character()
    local messages, players, items = {}, {}, {}
    for i=#s.chat_log,1,-1 do
      local line = s.chat_log[i]
      if line.id <= (p.after or 0) then break end
      if line.message:match('^!bot%s') then
        table.insert(messages, 1, line.message:sub(6))
        if #messages == 4 then break end
      end
    end
    for i,player in pairs(game.connected_players) do
      if #players < 3 and c and player.surface == c.surface then
        players[#players+1] = player.position
      end
    end
    if c then
      for i,v in ipairs(c.get_main_inventory().get_contents()) do
        if i>24 then break end
        items[v.name] = (items[v.name] or 0) + v.count
      end
    end
    return {partner_transfers_5m=c and attention.summary(c),cell_watch=s.watch and s.watch.result,
            tick=game.tick, chat_id=s.chat_id, messages=messages, inventory=items,
            position=c and c.position, players=players, surface=c and c.surface.name}
  end
  if method == "observe" then return observe(p) end
  if method == "map" then return charted_map.observe(AICharacter.get_character(), p) end
  if method == "events" then return events(p) end
  if method == "query" then return AIQueries.run(p.name, p.params or {}) end
  if method == "check_actions" then
    if type(p.candidates) ~= "table" or #p.candidates > 24 then error("at most 24 candidates required") end
    local checks = {}
    for _, entry in ipairs(p.candidates) do
      local check = executor.check(entry.action, entry.conditions)
      check.id = entry.id
      checks[#checks + 1] = check
    end
    return {tick = game.tick, checks = checks}
  end
  if method == 'construction_status' then return construction.status(p) end
  if method == "result" then return s.requests[p.id] or {status = "unknown"} end
  if method == "enable" then
    if p.enabled then
      if type(request.lease) ~= "string" then error("control lease required") end
      if not s.world_id then
        local id = p.world_id or request.id
        if type(id) ~= "string" or #id < 1 or #id > 64 or not id:match("^[%w_-]+$") then error("valid world identity required") end
        s.world_id = id
      end
      executor.stop("controller started")
      if p.label then
        if type(p.label) ~= 'string' or #p.label > 24 or not p.label:match('^[%w_%- ]+$') then error('invalid name') end
        s.label = p.label
      end
      s.lease = request.lease
      s.enabled = true
      local c = AICharacter.get_character()
      if not c then AICharacter.spawn_ai_player() end
      c = AICharacter.get_character()
      if not c then error("could not spawn Partner") end
      AIRegistry.reconcile(c.surface, c.force)
    elseif request.lease == s.lease then
      executor.stop("controller stopped")
      s.watch=nil; s.transfers=nil; s.last_eviction=nil
      s.enabled = false
    else error("stale control lease") end
    return {enabled = s.enabled, world_id = s.world_id}
  end
  if not s.enabled or request.lease ~= s.lease then error("AI control is stopped or lease is stale") end
  if method == 'construction_preview' then return construction.preview(AICharacter.get_character(),request.id,p) end
  if method == 'blueprint' then
    if s.requests[request.id] then return s.requests[request.id] end
    local result = blueprints.run(AICharacter.get_character(), p)
    if p.operation == 'capture' then
      result.request_id, result.tick = request.id, game.tick
      s.requests[request.id] = result
      s.request_order[#s.request_order + 1] = request.id
      while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
    end
    return result
  end
  if method == 'place_ghosts' then
    if s.requests[request.id] then return s.requests[request.id] end
    local result = ghost_plans.place(AICharacter.get_character(), p)
    result.id, result.tick = request.id, game.tick
    s.requests[request.id] = result
    s.request_order[#s.request_order + 1] = request.id
    while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
    return result
  end
  if method == "capture_view" then return views.request(p) end
  if method == "view_ready" then
    local view = views.current()
    if not view or view.view_id ~= p.view_id then error('unknown view request') end
    if view.status ~= 'awaiting_image' and view.status ~= 'ready' then error('view has not been shared') end
    s.view.status = 'ready'
    return views.current()
  end
  if method == "announce" then return narration.rpc(request, p.message) end
  if method == "say" then
    if s.requests[request.id] then return s.requests[request.id] end
    if type(p.message) ~= "string" or #p.message > 2000 then error("message must be at most 2000 bytes") end
    game.print({"", "["..label().."] ", s.verbose_chat and narration.tag(p.message) or p.message}, {color = {r = 0.65, g = 0.85, b = 0.65}})
    local result = {said = true, id = request.id, tick = game.tick}
    s.requests[request.id] = result
    s.request_order[#s.request_order + 1] = request.id
    while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
    return result
  end
  if method == "select_research" then
    if s.requests[request.id] then return s.requests[request.id] end
    for key in pairs(p) do
      if key ~= "technology" and key ~= "if_idle" then error("unknown select_research field: " .. tostring(key)) end
    end
    if p.if_idle ~= nil and type(p.if_idle) ~= "boolean" then error("if_idle must be boolean") end
    research.select(AICharacter.get_force(), p.technology, p.if_idle)
    local result = {technology=p.technology}
    result.id, result.status, result.tick = request.id, "completed", game.tick
    s.requests[request.id] = result
    s.request_order[#s.request_order + 1] = request.id
    while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
    return result
  end
  if method == "watch" then return attention.start(AICharacter.get_character(),p) end
  if method == "action" then return executor.start(request.id, p) end
  error("unknown method")
end

commands.add_command("partner-rpc", "Partner's JSON interface for the local harness", function(event)
  if event.player_index and not game.get_player(event.player_index).admin then return end
  local request = helpers.json_to_table(event.parameter or "")
  if type(request) ~= "table" or type(request.id) ~= "string" or #request.id > 128 then
    rcon.print(helpers.table_to_json({ok = false, error = "invalid request"}))
    return
  end
  local ok, result = pcall(function()
    narration.begin_request(request)
    return dispatch(request)
  end)
  narration.end_request()
  rcon.print(helpers.table_to_json(ok and {ok = true, result = result} or {ok = false, error = tostring(result)}))
end)
