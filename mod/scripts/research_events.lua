-- Bounded research edges; no repeated reminders while intentionally idle.
local M = {}
local function append(kind, force, technology)
  local s = storage.ai_player
  if not s then return end
  s.research_event_id = (s.research_event_id or 0) + 1
  s.research_events = s.research_events or {}
  s.research_events[#s.research_events + 1] = {id = s.research_event_id, tick = game.tick,
    kind = kind, force = force.name, technology = technology}
  while #s.research_events > 32 do table.remove(s.research_events, 1) end
end
function M.finished(event)
  local tech = event.research
  local s = storage.ai_player
  if s and tech.force.name == (s.force_name or 'player') then
    append('research_finished', tech.force, tech.name)
    s.research_was_idle = false
  end
end
function M.tick()
  local s = storage.ai_player
  if not s then return end
  local force = game.forces[s.force_name or 'player']
  if not force then return end
  local idle = force.current_research == nil
  if s.research_was_idle == false and idle then append('research_queue_empty', force) end
  s.research_was_idle = idle
end
function M.snapshot()
  local s = storage.ai_player
  return s.research_events or {}
end
return M
