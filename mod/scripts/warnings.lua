-- A snapshot of the engine's current warning lights. Not a repair policy.
local M = {}
local types = {'mining-drill','furnace','assembling-machine','lab','inserter','boiler','generator','ammo-turret','electric-turret','pump','radar','rocket-silo'}
local flags = {'no_minable_resources','no_power','no_fuel','no_ammo','low_power','not_plugged_in_electric_network'}
local names = {}
for _,name in ipairs(flags) do
  local code = defines.entity_status[name]
  if code then names[code]=name end
end
local function target(e)
  if e and e.valid then return {name=e.name,at={e.position.x,e.position.y}} end
end
function M.query(ctx,p)
  local center=p.x and {x=p.x,y=p.y} or (ctx.character and ctx.character.position)
  if not center then error('no character; specify a center') end
  local entities=ctx.surface.find_entities_filtered{force=ctx.force,position=center,radius=96,type=types,limit=2049}
  local out={tick=game.tick, surface=ctx.surface.name, center=center, radius=96,
    scanned=math.min(2048,#entities), scan_truncated=#entities>2048, counts={}, total=0, examples={}}
  local groups={}
  for i=1,out.scanned do
    local e=entities[i]
    local flag=names[e.status]
    if flag then
      out.total=out.total+1
      out.counts[flag]=(out.counts[flag] or 0)+1
      local group=groups[flag] or {}
      groups[flag]=group
      group[#group+1]=e
    end
  end
  -- Keep each fault class visible even during a widespread outage.
  for _,flag in ipairs(flags) do
    local group=groups[flag]
    if group then
      table.sort(group,function(a,b)
        local da=(a.position.x-center.x)^2+(a.position.y-center.y)^2
        local db=(b.position.x-center.x)^2+(b.position.y-center.y)^2
        if da~=db then return da<db end
        return a.unit_number<b.unit_number
      end)
      for j=1,math.min(3,#group) do
        local e=group[j]
        local entry=target(e)
        entry.status=flag
        if e.type=='inserter' then
          entry.pickup=target(e.pickup_target)
          entry.drop=target(e.drop_target)
        end
        out.examples[#out.examples+1]=entry
      end
    end
  end
  out.omitted=out.total-#out.examples
  return out
end
return M
