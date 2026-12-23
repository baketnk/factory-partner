local M = {}
local function state() return storage.ai_player end
-- Display identity only; never a control lease or transport/sender authority.
local current_trace
local lanes={main=true,d3=true,research=true,production=true,defense=true,skill=true,direct=true,game=true,system=true}
local function fallback(lane,id)
  local hash=5381
  for i=1,#tostring(id or '') do hash=(hash*33+string.byte(tostring(id or ''),i))%4294967296 end
  return lane..':'..string.format('%08x',hash)
end
function M.begin_request(request)
  local trace=request.trace
  if trace~=nil then
    if type(trace)~='string' then error('invalid verbose lane identity') end
    local lane,id=trace:match('^([a-z%d]+):([0-9a-f]+)$')
    if not lanes[lane] or not id or #id~=8 then error('invalid verbose lane identity') end
    current_trace=trace
  else current_trace=fallback('direct',request.id) end
end
function M.end_request() current_trace=nil end
function M.system_trace() return fallback('system',state() and state().world_id) end
function M.tag(message,trace)
  local suffix=' ['..(trace or current_trace or fallback('game',state() and state().world_id))..']'
  if message:sub(-#suffix)==suffix then return message end
  return message..suffix
end
local function remember(id, result)
  local s = state()
  if not s.requests[id] then s.request_order[#s.request_order + 1] = id end
  s.requests[id] = result
  while #s.request_order > 128 do s.requests[table.remove(s.request_order, 1)] = nil end
  return result
end
local function bounded_text(message)
  return type(message) == "string" and #message <= 2000
end
function M.announce(message)
  local s = state()
  if not bounded_text(message) then return false, "message must be at most 2000 UTF-8 bytes" end
  if not s.verbose_chat then return false, "verbose mode is off" end
  s.narration_recent = s.narration_recent or {}
  local last = s.narration_recent[message]
  if last and game.tick - last < 1800 then return false, "repeated message suppressed" end
  if s.narration_last_tick and game.tick - s.narration_last_tick < 300 then return false, "rate limited" end
  game.print({"", "["..(storage.ai_player.label or "Partner").."] ", M.tag(message)}, {color = {r = 0.65, g = 0.85, b = 0.65}})
  s.narration_last_tick = game.tick
  s.narration_recent[message] = game.tick
  s.narration_recent_order = s.narration_recent_order or {}
  s.narration_recent_order[#s.narration_recent_order + 1] = {message = message, tick = game.tick}
  while #s.narration_recent_order > 64 do
    local old = table.remove(s.narration_recent_order, 1)
    if s.narration_recent[old.message] == old.tick then s.narration_recent[old.message] = nil end
  end
  return true
end
function M.rpc(request, message)
  local s = state()
  if s.requests[request.id] then return s.requests[request.id] end
  local said, reason = M.announce(message)
  return remember(request.id, {said = said, reason = reason, id = request.id, tick = game.tick})
end
local function label(name) return (name or "item"):gsub("-", " ") end
local function reference(kind, name)
  return name and ("[" .. kind .. "=" .. name .. "]") or kind
end
local function location(pos, surface)
  return string.format("[gps=%.1f,%.1f%s]", pos.x, pos.y, surface and ("," .. surface) or "")
end
local function quality(name) return name and name ~= "normal" and (label(name) .. " ") or "" end
-- Arguments here are executor-validated; facts carry resolved targets and actual
-- accepted/moved amounts, not the requested amount when only part succeeded.
function M.describe(p, facts)
  facts = facts or {}
  local pos = facts.position or p
  local target = reference("entity", facts.target or p.name)
  local n = facts.count or p.count or 1
  local item = quality(p.quality) .. reference("item", p.item)
  if p.action == "drive_to" then
    return "I'm driving toward " .. location(pos, facts.surface) .. "."
  elseif p.action == "enter_vehicle" then
    return "I got into " .. target .. " at " .. location(pos, facts.surface) .. "."
  elseif p.action == "exit_vehicle" then
    return "I got out of the car."
  elseif p.action == "walk_to" then
    return "I'm walking to " .. location(pos, facts.surface) .. "."
  elseif p.action == "mine" then
    return "I'm mining " .. target .. " at " .. location(pos, facts.surface) .. " (target: " .. n .. " × " .. reference("item", facts.item) .. ")."
  elseif p.action == "craft" then
    return "I'm crafting " .. reference("recipe", p.recipe) .. " (" .. n .. (n == 1 and " craft)." or " crafts).")
  elseif p.action == "place" then
    return "I placed " .. item .. " at " .. location(pos, facts.surface) .. " facing " .. (p.direction or "north") .. "."
  elseif p.action == "insert" or p.action == "take" then
    local verb = p.action == "insert" and "I put " or "I took "
    local prep = p.action == "insert" and " into " or " from "
    return verb .. n .. " × " .. item .. prep .. target .. " at " .. location(pos, facts.surface) .. " (" .. (p.slot or "chest") .. " inventory)."
  elseif p.action == "set_inserter_filter" then
    local change = p.item and ("filter " .. (p.filter_slot or 1) .. " to " .. item)
      or p.clear_filter and ("filter " .. (p.filter_slot or 1) .. " to empty")
      or p.filter_mode and ("filter mode to " .. p.filter_mode)
      or ("filtering " .. (p.use_filters and "on" or "off"))
    return "I set " .. target .. " at " .. location(pos, facts.surface) .. " " .. change .. "."
  elseif p.action == "transfer_inventory" then
    return "I moved " .. n .. " × " .. item .. " from my " .. p.source_inventory .. " inventory to my " .. p.destination_inventory .. " inventory."
  elseif p.action == "shoot_at" then
    return "I'm aiming at enemies near " .. location(pos, facts.surface) .. "."
  elseif p.action == "set_recipe" then
    return "I set " .. target .. " at " .. location(pos, facts.surface) .. " to craft " .. quality(p.quality) .. reference("recipe", p.recipe) .. "."
  elseif p.action == "set_chest_limit" then
    if p.limit_slots == facts.inventory_size then
      return "I cleared the storage limit on " .. target .. " at " .. location(pos, facts.surface) .. "."
    elseif p.limit_slots == 0 then
      return "I blocked all storage slots in " .. target .. " at " .. location(pos, facts.surface) .. "."
    end
    return "I limited " .. target .. " at " .. location(pos, facts.surface) .. " to " .. p.limit_slots .. " usable slots."
  end
end
function M.action(p, facts, surface)
  facts = facts or {}
  facts.surface = surface
  local line = M.describe(p, facts)
  if line then M.announce(line) end
end
return M
