-- Ordinary inserter configuration: no inventory gifts, teleportation or forced
-- delivery. Circuit-owned filters remain owned by their circuit controller.
local M = {}
local circuit_controls = require('scripts.circuit_controls')
local COMPARATORS = {['=']=true,['>']=true,['<']=true,['>=']=true,['<=']=true,['!=']=true,['≥']=true,['≤']=true,['≠']=true}
local function validate(p)
  if p.clear_filter ~= nil and type(p.clear_filter) ~= 'boolean' then error('clear_filter must be boolean') end
  if p.use_filters ~= nil and type(p.use_filters) ~= 'boolean' then error('use_filters must be boolean') end
  if p.filter_mode ~= nil and p.filter_mode ~= 'whitelist' and p.filter_mode ~= 'blacklist' then error('filter_mode must be whitelist or blacklist') end
  if p.item ~= nil and (type(p.item) ~= 'string' or not prototypes.item[p.item]) then error('unknown filter item') end
  if p.clear_filter and p.item ~= nil then error('provide item or clear_filter, not both') end
  local edit = p.item ~= nil or p.clear_filter == true
  if not edit and p.filter_mode == nil and p.use_filters == nil then error('provide item, clear_filter, filter_mode or use_filters') end
  if not edit and p.filter_slot ~= nil then error('filter_slot requires item or clear_filter') end
  if p.quality ~= nil and not p.item then error('filter quality requires item') end
  if p.comparator ~= nil and not p.item then error('filter comparator requires item') end
  local slot = p.filter_slot or 1
  if type(slot) ~= 'number' or slot ~= slot or slot % 1 ~= 0 or slot < 1 or slot > 65535 then error('filter_slot must be a positive integer') end
  local quality = p.quality or 'normal'
  if type(quality) ~= 'string' or not prototypes.quality[quality] then error('unknown filter quality') end
  local comparator = p.comparator or '='
  if not COMPARATORS[comparator] then error('invalid quality comparator') end
  return edit, slot, quality, comparator
end
function M.check(e, c, p)
  local edit, slot, quality, comparator = validate(p)
  if e.type ~= 'inserter' then error('target is not an inserter') end
  if e.force ~= c.force then error('inserter must belong to your force') end
  if e.filter_slot_count < 1 then error('inserter does not support item filters') end
  if edit and slot > e.filter_slot_count then error('filter_slot exceeds inserter filter capacity') end
  local cb = e.get_control_behavior()
  if cb and cb.circuit_set_filters then error('inserter filters are controlled by the circuit network') end
  return edit, slot, quality, comparator
end
function M.describe(e)
  if e.type ~= 'inserter' then return {} end
  local filters = {}
  for i = 1, math.min(e.filter_slot_count,64) do
    local f = e.get_filter(i)
    if f then
      if type(f) == 'string' then f = {name=f} end
      filters[#filters+1] = {index=i,item=f.name,quality=f.quality or 'normal',comparator=f.comparator or '='}
    end
  end
  local cb = e.get_control_behavior()
  local result = {filter_slot_count=e.filter_slot_count,use_filters=e.use_filters,
    inserter_filter_mode=e.inserter_filter_mode,filters=filters,filters_truncated=e.filter_slot_count>64,
    filters_from_circuit=cb and cb.circuit_set_filters or false,
    circuit=circuit_controls.condition_state(e),
    pickup_position=e.pickup_position,drop_position=e.drop_position}
  local hand = e.held_stack
  if hand and hand.valid_for_read then result.held_item={name=hand.name,count=hand.count,quality=hand.quality.name} end
  return result
end
function M.apply(e,c,p)
  local edit, slot, quality, comparator = M.check(e,c,p)
  if edit then
    local filter = p.item and {name=p.item,quality=quality,comparator=comparator} or nil
    e.set_filter(slot,filter)
  end
  if p.filter_mode ~= nil then e.inserter_filter_mode = p.filter_mode end
  if p.use_filters ~= nil then e.use_filters = p.use_filters
  elseif p.item ~= nil then e.use_filters = true end
  return M.describe(e)
end
return M
