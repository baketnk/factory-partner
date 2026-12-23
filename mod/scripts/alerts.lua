-- Bounded, read-only snapshot of the force's player alert inboxes.
local M = {}
local MAX_PLAYERS, MAX_ALERTS, MAX_ENTRIES = 128, 4096, 64
local function fail(s) error(s, 2) end
local function utf8_prefix(s, limit)
  if #s <= limit then return s end
  local last = limit
  while last > 0 and s:byte(last + 1) >= 128 and s:byte(last + 1) < 192 do last = last - 1 end
  return s:sub(1, last)
end
local function data(v, depth, budget)
  if type(v) == 'string' then
    budget.nodes = budget.nodes + 1
    local limit = math.min(256, 1024 - (budget.bytes or 0))
    if #v > limit then budget.truncated = true; v = utf8_prefix(v, limit) end
    budget.bytes = (budget.bytes or 0) + #v
    return v
  end
  local t = type(v)
  if t == 'number' or t == 'boolean' then budget.nodes = budget.nodes + 1; return v end
  if t ~= 'table' then budget.truncated = true; return nil end
  if depth >= 6 or budget.nodes >= 128 or (budget.bytes or 0) >= 1024 then budget.truncated = true; return nil end
  local out = {}
  for k, value in pairs(v) do
    if budget.nodes >= 128 then budget.truncated = true; break end
    if type(k) == 'string' or (type(k) == 'number' and k % 1 == 0) then
      local key = tostring(k)
      if #key <= 128 then
        budget.nodes = budget.nodes + 1
        local child = data(value, depth + 1, budget)
        if child ~= nil then out[key] = child end
      else budget.truncated = true end
    else budget.truncated = true end
  end
  return out
end
local function pos(v)
  if type(v) ~= 'table' or type(v.x) ~= 'number' or type(v.y) ~= 'number' then return nil end
  if v.x ~= v.x or v.y ~= v.y or math.abs(v.x) == math.huge or math.abs(v.y) == math.huge then return nil end
  return {x=v.x,y=v.y}
end
local function symbol(value)
  for k,v in pairs(defines.alert_type or {}) do if v == value then return k end end
  return tostring(value)
end
local function stable(v)
  if type(v) ~= 'table' then return type(v) .. ':' .. string.format('%q', tostring(v)) end
  local keys={}; for k in pairs(v) do keys[#keys+1]=k end; table.sort(keys,function(a,b)return tostring(a)<tostring(b) end)
  local out={}; for _,k in ipairs(keys) do out[#out+1]=stable(k)..'='..stable(v[k]) end
  return '{'..table.concat(out,',')..'}'
end
local function signal(icon)
  if type(icon) ~= 'table' then return nil end
  local out={}
  for _,k in ipairs{'type','name','quality'} do if type(icon[k])=='string' then out[k]=utf8_prefix(icon[k],128) end end
  if out.name then out.type=out.type or 'item'; out.quality=out.quality or 'normal'; return out end
  return nil
end
function M.read(force, options)
  options=options or {}
  if type(options)~='table' then fail('options must be an object') end
  for k in pairs(options) do if k~='surface' and k~='type' and k~='limit' then fail('unsupported alert option '..tostring(k)) end end
  if options.surface~=nil and (type(options.surface)~='string' or not game.surfaces[options.surface]) then fail('surface must name an existing surface') end
  if options.type~=nil and (type(options.type)~='string' or defines.alert_type[options.type]==nil) then fail('type must be a symbolic defines.alert_type name') end
  local limit=options.limit or 32
  if type(limit)~='number' or limit%1~=0 or limit<1 or limit>MAX_ENTRIES then fail('limit must be an integer from 1 to 64') end
  local players={}
  for _,p in pairs(force.players or {}) do if p and p.valid~=false and p.force==force then players[#players+1]=p end end
  table.sort(players,function(a,b)return tostring(a.name)<tostring(b.name) end)
  local source_total=#players
  while #players>MAX_PLAYERS do players[#players]=nil end
  local result={tick=game.tick,alerts={},source_players=#players,source_players_total=source_total,source_players_truncated=source_total>#players,scanned_count=0,returned_count=0,truncated=source_total>#players,scan_truncated=false}
  local found, scanned={},0
  for _,player in ipairs(players) do
    local inbox=player.get_alerts{}
    local surface_ids={}; for id in pairs(inbox or {}) do surface_ids[#surface_ids+1]=id end; table.sort(surface_ids)
    for _,sid in ipairs(surface_ids) do
      local s=game.surfaces[sid]
      if s and (not options.surface or s.name==options.surface) then
        local groups=inbox[sid] or {}; local types={}; for typ in pairs(groups) do types[#types+1]=typ end; table.sort(types,function(a,b)return symbol(a)<symbol(b) end)
        for _,typ in ipairs(types) do
          if not options.type or symbol(typ)==options.type then
            for _,a in ipairs(groups[typ] or {}) do
              if scanned>=MAX_ALERTS then result.scan_truncated=true; break end
              scanned=scanned+1
              local target=a.target; if target and target.valid==false then target=nil end
              -- Engine feeds are force-scoped; also reject foreign targets if a
              -- mod/fixture supplies one. Invalid targets retain prototype data.
              if not target or not target.force or target.force == force then
              local prototype=(target and target.name) or (a.prototype and (a.prototype.name or a.prototype))
              local position=pos((target and target.position) or a.position)
              local entry={type=symbol(typ),surface=s.name,surface_index=sid,tick=tonumber(a.tick) or 0,
                age_ticks=math.max(0,game.tick-(tonumber(a.tick) or game.tick)),position=position,entity=type(prototype)=='string' and prototype or nil,
                unit_number=target and target.unit_number or nil,icon=signal(a.icon)}
              if a.message~=nil then local b={nodes=0}; entry.message=data(a.message,0,b); entry.message_truncated=b.truncated or nil end
              local key=entry.type..'|'..tostring(sid)..'|'..tostring(entry.entity)..'|'..stable(position)..'|'..stable(entry.icon)..'|'..stable(entry.message)
              local old=found[key]
              if old then
                if entry.tick>old.tick then old.tick=entry.tick; old.age_ticks=entry.age_ticks end
                if old.reported_by[#old.reported_by] ~= player.name then old.reported_by[#old.reported_by+1]=player.name end
              else entry.reported_by={player.name}; found[key]=entry; result.alerts[#result.alerts+1]=entry end
              end
            end
          end
          if result.scan_truncated then break end
        end
      end
      if result.scan_truncated then break end
    end
    if result.scan_truncated then break end
  end
  local priority = {entity_under_attack=1, entity_destroyed=2, custom=3}
  result.counts_by_type = {}
  for _, entry in ipairs(result.alerts) do result.counts_by_type[entry.type] = (result.counts_by_type[entry.type] or 0) + 1 end
  table.sort(result.alerts,function(a,b)
    local ap, bp = priority[a.type] or 4, priority[b.type] or 4
    if ap ~= bp then return ap < bp end
    if a.surface_index~=b.surface_index then return a.surface_index<b.surface_index end
    if a.type~=b.type then return a.type<b.type end
    if (a.position and a.position.x or 0)~=(b.position and b.position.x or 0) then return (a.position and a.position.x or 0)<(b.position and b.position.x or 0) end
    if (a.position and a.position.y or 0)~=(b.position and b.position.y or 0) then return (a.position and a.position.y or 0)<(b.position and b.position.y or 0) end
    if (a.entity or '')~=(b.entity or '') then return (a.entity or '')<(b.entity or '') end
    return stable(a.message)<stable(b.message)
  end)
  result.scanned_count=scanned
  result.total_count=#result.alerts
  while #result.alerts>limit do result.alerts[#result.alerts]=nil end
  result.returned_count=#result.alerts
  result.sample_truncated=result.total_count>result.returned_count
  result.truncated=result.truncated or result.scan_truncated or result.sample_truncated
  return result
end
return M
