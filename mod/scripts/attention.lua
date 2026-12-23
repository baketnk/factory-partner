-- Controller-local evidence. Never samples another surface or grants visibility.
local M = {}
local WINDOW = 5 * 3600
local function distance(a,b) return (a.x-b.x)^2 + (a.y-b.y)^2 end

function M.transfer(c,target,p,count)
  local s=storage.ai_player
  local list=s.transfers or {}
  s.transfers=list
  if #list>=256 then table.remove(list,1); s.last_eviction=game.tick end
  list[#list+1]={tick=game.tick,unit=target.unit_number,surface=c.surface.index,
    at=target.position,name=target.name,action=p.action,item=p.item,count=count}
  local w=s.watch
  if w and not w.result.finished and w.surface==c.surface.index and distance(target.position,w.result.center)<=100 then
    w.result.transfer_attempts=w.result.transfer_attempts+1
  end
end

function M.summary(c)
  local s=storage.ai_player
  local out={attempts=0,with_items=0,repeated={},truncated=(s.last_eviction or -WINDOW)>game.tick-WINDOW}
  local counts={}
  for _,r in ipairs(s.transfers or {}) do
    if game.tick-r.tick<WINDOW and r.surface==c.surface.index then
      out.attempts=out.attempts+1
      if r.count>0 then out.with_items=out.with_items+1 end
      local key=r.unit..':'..r.action..':'..r.item
      local row=counts[key] or {at=r.at,name=r.name,action=r.action,item=r.item,calls=0,items=0}
      row.calls=row.calls+1; row.items=row.items+r.count; counts[key]=row
    end
  end
  for key,row in pairs(counts) do
    if row.calls>1 then row.key=key; out.repeated[#out.repeated+1]=row end
  end
  table.sort(out.repeated,function(a,b) if a.calls==b.calls then return a.key<b.key end return a.calls>b.calls end)
  while #out.repeated>4 do out.repeated[#out.repeated]=nil end
  for _,r in ipairs(out.repeated) do r.key=nil end
  return out
end

function M.start(c,p)
  if not c or type(p.x)~='number' or type(p.y)~='number' or distance(c.position,p)>100 then error('start within 10 tiles of cell') end
  local s=storage.ai_player
  if s.watch and not s.watch.result.finished then error('cell watch already running; see brief') end
  local center={x=p.x,y=p.y}
  local machines=c.surface.find_entities_filtered{position=center,radius=10,force=c.force,type={'assembling-machine','lab'},limit=65}
  if #machines>64 or #machines==0 then error('expected 1..64 labs or assemblers') end
  local result={center=center,surface=c.surface.name,started=game.tick,seconds=0,away_seconds=0,
    lab_seconds_away=0,crafts_away={},transfer_attempts=0,finished=false}
  local w={result=result,surface=c.surface.index,force=c.force.index,units={},away=false}
  for _,e in ipairs(machines) do
    w.units[#w.units+1]={entity=e}
  end
  s.watch=w
  return result
end

function M.tick(c)
  local w=storage.ai_player.watch
  if not w then return end
  local r=w.result
  if r.finished or (game.tick-r.started)%60~=0 then return end
  if not c or c.surface.index~=w.surface or c.force.index~=w.force then
    r.finished=true; r.interrupted=true; w.units=nil; return
  end
  r.seconds=r.seconds+1
  local away=distance(c.position,r.center)>20^2
  local interval=away and w.away
  if interval then r.away_seconds=r.away_seconds+1 end
  for _,m in ipairs(w.units) do
    local e=m.entity
    if not e.valid or e.force~=c.force or e.surface~=c.surface or distance(e.position,r.center)>100 then
      r.layout_changed=true; m.previous=nil
    elseif e.type=='lab' then
      if interval and e.status==defines.entity_status.working then r.lab_seconds_away=r.lab_seconds_away+1 end
    else
      local recipe=e.get_recipe()
      local n=e.products_finished
      if interval and recipe and m.recipe==recipe.name and m.previous and n>m.previous then
        r.crafts_away[m.recipe]=(r.crafts_away[m.recipe] or 0)+n-m.previous
      end
      m.recipe=recipe and recipe.name; m.previous=n
    end
  end
  w.away=away
  if r.seconds>=300 then r.finished=true; w.units=nil end
end
return M
