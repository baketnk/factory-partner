local M = {}

local function blocked(tech)
  if not tech then return "unknown technology" end
  if tech.researched then return "technology is already researched" end
  if not tech.enabled then return "technology is disabled" end
  for _, prerequisite in pairs(tech.prerequisites) do
    if not prerequisite.researched then return "unresearched prerequisite: " .. prerequisite.name end
  end
end

function M.describe(force, tech)
  local prerequisites, unlocks = {}, {}
  for _, prerequisite in pairs(tech.prerequisites) do
    prerequisites[#prerequisites + 1] = {name = prerequisite.name, researched = prerequisite.researched}
  end
  table.sort(prerequisites, function(a, b) return a.name < b.name end)
  for _, effect in ipairs(tech.prototype.effects) do
    if effect.type == "unlock-recipe" then unlocks[#unlocks + 1] = effect.recipe end
  end
  table.sort(unlocks)
  local reason = blocked(tech)
  local current = force.current_research
  return {name = tech.name, level = tech.level, researched = tech.researched,
    enabled = tech.enabled, prerequisites = prerequisites, available = reason == nil,
    selectable = reason == nil and tech.prototype.research_trigger == nil,
    blocked_reason = reason, trigger = tech.prototype.research_trigger,
    ingredients = tech.research_unit_ingredients, unit_count = tech.research_unit_count,
    unit_energy_ticks = tech.research_unit_energy, unlock_recipes = unlocks,
    progress = current and current.name == tech.name and force.research_progress or tech.saved_progress}
end

function M.inspect(force)
  local queue, available, triggers = {}, {}, {}
  for _, tech in ipairs(force.research_queue) do queue[#queue + 1] = tech.name end
  for _, tech in pairs(force.technologies) do
    if not blocked(tech) then
      local list = tech.prototype.research_trigger and triggers or available
      list[#list + 1] = tech.name
    end
  end
  table.sort(available)
  table.sort(triggers)
  local total, trigger_total = #available, #triggers
  while #available > 50 do table.remove(available) end
  while #triggers > 50 do table.remove(triggers) end
  local current = force.current_research
  return {current = current and M.describe(force, current) or nil, queue = queue,
    available = available, available_count = total, truncated = total > #available,
    ready_triggers = triggers, ready_trigger_count = trigger_total, triggers_truncated = trigger_total > #triggers}
end

function M.select(force, name, if_idle)
  if if_idle ~= nil and type(if_idle) ~= "boolean" then error("if_idle must be boolean") end
  if if_idle then
    if force.current_research or #force.research_queue > 0 then error("research is not idle") end
  end
  if type(name) ~= "string" or #name < 1 or #name > 200 then error("technology name required (1-200 characters)") end
  local tech = force.technologies[name]
  local reason = blocked(tech)
  if reason then error(reason) end
  if tech.prototype.research_trigger then error("trigger research completes automatically; inspect its trigger condition") end
  local current = force.current_research
  if current and current.name == name then return M.inspect(force) end
  -- Promote the choice while retaining all other queued research in order.
  -- The engine validates queue entries; never mark a technology researched or
  -- enabled, change progress, grant prerequisites, or fire research triggers.
  local previous, queue = force.research_queue, {name}
  for _, other in ipairs(previous) do
    if other.name ~= name then queue[#queue + 1] = other.name end
  end
  force.research_queue = queue
  current = force.current_research
  if not current or current.name ~= name then
    force.research_queue = previous
    error("game rejected research selection")
  end
  return M.inspect(force)
end

return M
