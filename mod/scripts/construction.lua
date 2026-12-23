-- Save-local, bounded one-off work. No scripts, mining, teleporting or free items.
-- Exact 2.1.22 API: request_path is asynchronous; can_place_entity/manual and
-- create_entity do not pay inventory or enforce reach, so placement.lua does both.
local M = {}
local placement=require('scripts.placement')
local UNSAFE_TYPES={character=true,car=true,['spider-vehicle']=true,locomotive=true,['cargo-wagon']=true,['fluid-wagon']=true,
  ['artillery-wagon']=true,['construction-robot']=true,['logistic-robot']=true,unit=true,projectile=true,resource=true,
  corpse=true,['item-entity']=true,['entity-ghost']=true,['tile-ghost']=true,
  ['straight-rail']=true,['half-diagonal-rail']=true,['curved-rail-a']=true,['curved-rail-b']=true,
  ['elevated-straight-rail']=true,['elevated-half-diagonal-rail']=true,['elevated-curved-rail-a']=true,
  ['elevated-curved-rail-b']=true,['rail-ramp']=true,['rail-support']=true}
local function safe_stationary(proto)
  return proto and proto.type and not UNSAFE_TYPES[proto.type]
end
local CARDINAL={north=true,east=true,south=true,west=true}
local OCTANTS={defines.direction.east,defines.direction.southeast,defines.direction.south,defines.direction.southwest,
  defines.direction.west,defines.direction.northwest,defines.direction.north,defines.direction.northeast}
local function pos(p) return {x=p.x,y=p.y} end
local function dist(a,b) return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2) end
local function store()
  local s=storage.ai_player
  s.construction_jobs=s.construction_jobs or {}; s.construction_order=s.construction_order or {}
  return s.construction_jobs,s.construction_order
end
local function get(id)
  local jobs=store(); local job=jobs[id or '']
  if not job then error('unknown construction job') end
  return job
end
local function context(c,job)
  if not c or not c.valid then error('character unavailable') end
  if c.surface.index~=job.surface_index or c.force.index~=job.force_index or c.unit_number~=job.character_id then error('construction character/surface/force changed') end
  if c.vehicle then error('exit the vehicle before construction') end
end
local function footprint(proto,p,direction)
  local w,h=proto.tile_width,proto.tile_height
  if direction==defines.direction.east or direction==defines.direction.west then w,h=h,w end
  return {left_top={x=p.x-w/2,y=p.y-h/2},right_bottom={x=p.x+w/2,y=p.y+h/2}},w,h
end
local function inspect(c,p)
  local proto,point,direction,quality=placement.spec(p)
  local box=footprint(proto,point,direction)
  local match=placement.match(c,p)
  if match then return {state='existing',entity=placement.describe(match),footprint=box} end
  local ghosts=c.surface.find_entities_filtered{area=box,type='entity-ghost',limit=8}
  local matching_ghosts={}
  for _,g in ipairs(ghosts) do
    local gb=g.bounding_box
    local overlaps=gb and gb.left_top.x<box.right_bottom.x and gb.right_bottom.x>box.left_top.x
      and gb.left_top.y<box.right_bottom.y and gb.right_bottom.y>box.left_top.y
    if overlaps then
      local matching=placement.ghost_matches(c,p,g)
      if not matching then return {state='blocked',reason='conflicting design ghost: '..tostring(g.ghost_prototype and g.ghost_prototype.name or g.name),footprint=box} end
      matching_ghosts[g.unit_number or g.name]=true
    end
  end
  local clear=c.surface.can_place_entity{name=proto.name,position=point,direction=direction,force=c.force,build_check_type=defines.build_check_type.manual}
  local result={footprint=box,obstructions={}}
  -- Manual placement can allow rotating/replacing an existing belt. This job
  -- promises not to replace anything, so engine can_place alone is insufficient.
  local found=c.surface.find_entities_filtered{area=box,limit=65}
  for _,e in ipairs(found) do
    local b=e.bounding_box
    local overlaps=b.left_top.x<box.right_bottom.x and b.right_bottom.x>box.left_top.x
      and b.left_top.y<box.right_bottom.y and b.right_bottom.y>box.left_top.y
    if e.valid and overlaps and e.type~='resource' and e.type~='corpse' and e.type~='item-entity' and e.type~='tile-ghost'
      and not (e.type=='entity-ghost' and matching_ghosts[e.unit_number or e.name])
      and (e.type~='character' or not clear) then
      clear=false
      if #result.obstructions<8 then result.obstructions[#result.obstructions+1]={name=e.name,type=e.type,position=pos(e.position),unit_number=e.unit_number} end
    end
  end
  if #found>64 then clear=false; result.scan_truncated=true end
  result.state=clear and 'clear' or 'blocked'
  if not clear then result.reason='placement blocked or wrong terrain' end
  return result
end
local function stands(c,p)
  local list={}
  local proto,point,direction=placement.spec(p)
  local building=footprint(proto,point,direction)
  local actor=c.prototype.collision_box
  local margin=0.4 -- walking arrival tolerance plus engine coordinate precision
  -- Fixed samples, not an unbounded nearest-position search. Avoid belt drift
  -- at work stands. Reach and collisions are rechecked when the actor arrives.
  for _,radius in ipairs{2,4,6} do
    for i=0,7 do
      local angle=i*math.pi/4
      local q={x=math.floor((p.x+radius*math.cos(angle))*2+0.5)/2,y=math.floor((p.y+radius*math.sin(angle))*2+0.5)/2}
      local outside=q.x+actor.right_bottom.x+margin<=building.left_top.x or q.x+actor.left_top.x-margin>=building.right_bottom.x
        or q.y+actor.right_bottom.y+margin<=building.left_top.y or q.y+actor.left_top.y-margin>=building.right_bottom.y
      if outside and dist(q,p)<=c.reach_distance-1 and dist(q,c.position)<=256
        and c.surface.can_place_entity{name=c.name,position=q,force=c.force,build_check_type=defines.build_check_type.manual}
        and #c.surface.find_entities_filtered{position=q,radius=0.65,type={'transport-belt','underground-belt','splitter'},limit=1}==0 then
        list[#list+1]=q
      end
    end
  end
  return list
end
function M.summary(job)
  if type(job)=='string' then job=get(job) end
  return {job_id=job.id,status=job.status,total=#job.placements,completed=job.next_index-1,placed=job.placed,existing=job.existing,
    next_index=job.next_index,remaining=#job.placements-job.next_index+1,created_tick=job.created_tick,updated_tick=job.updated_tick,
    error=job.error,action_id=job.action_id,surface=job.surface,approaches=job.approaches}
end
function M.status(p)
  local job=get(p.job_id)
  local offset,limit=p.offset or 1,p.limit or 24
  if type(offset)~='number' or offset%1~=0 or offset<1 or offset>#job.placements+1 then error('invalid construction offset') end
  if type(limit)~='number' or limit%1~=0 or limit<1 or limit>64 then error('construction limit must be 1–64') end
  local out=M.summary(job); out.entries={}
  for i=offset,math.min(#job.placements,offset+limit-1) do
    out.entries[#out.entries+1]={index=i,placement=job.placements[i],preview=job.preview[i],receipt=job.receipts[i]}
  end
  out.next_offset=offset+#out.entries<=#job.placements and offset+#out.entries or nil
  out.cost=job.cost; out.blocked=job.blocked; out.blocked_count=job.blocked_count; out.blocked_truncated=job.blocked_count>#job.blocked
  out.bounds=job.bounds; out.work_stands=job.work_stands; out.ordered_distance=job.ordered_distance
  return out
end
function M.preview(c,id,p)
  local jobs,order=store()
  if type(p.placements)~='table' or #p.placements<1 or #p.placements>256 then error('construction needs 1–256 placements') end
  local canonical=helpers.table_to_json(p.placements)
  if jobs[id] then
    if jobs[id].canonical~=canonical then error('construction ID reused with different placements') end
    return M.status{job_id=id}
  end
  if not c then error('character unavailable') end
  local job={id=id,canonical=canonical,placements=p.placements,preview={},receipts={},next_index=1,placed=0,existing=0,approaches=0,
    created_tick=game.tick,updated_tick=game.tick,status='previewed',surface=c.surface.name,surface_index=c.surface.index,
    force_index=c.force.index,character_id=c.unit_number,cost={},blocked={},blocked_count=0,work_stands={},ordered_distance=0}
  local seen,costs={},{}
  for i,q in ipairs(p.placements) do
    for key in pairs(q) do
      if key~='item' and key~='x' and key~='y' and key~='direction' and key~='quality' and key~='underground_type' then error('unknown construction placement field') end
    end
    local proto,point,direction,quality=placement.spec(q)
    if not safe_stationary(proto) then error('placement '..i..' uses unsupported construction entity type '..tostring(proto.type)..' ('..tostring(proto.name)..')') end
    if not CARDINAL[q.direction or 'north'] then error('unsupported construction direction: '..tostring(q.direction)) end
    local box,w,h=footprint(proto,point,direction)
    if (point.x-w/2)%1~=0 or (point.y-h/2)%1~=0 then error('construction positions must align to entity tile grid') end
    if dist(c.position,point)>256 then error('construction exceeds 256 tiles from character') end
    local key=q.x..':'..q.y
    if seen[key] then error('duplicate construction position') end; seen[key]=true
    local detail=inspect(c,q); job.preview[i]=detail
    -- Proposed solids can overlap each other even when the current world is
    -- empty. Report that before approval; execution will still check afresh.
    for previous=1,i-1 do
      local other=job.preview[previous].footprint
      if box.left_top.x<other.right_bottom.x and box.right_bottom.x>other.left_top.x
        and box.left_top.y<other.right_bottom.y and box.right_bottom.y>other.left_top.y then
        detail.state,detail.reason,detail.conflicts_with='blocked','planned footprints overlap',previous
        break
      end
    end
    if proto.type=='transport-belt' then
      local delta=({north={0,-1},east={1,0},south={0,1},west={-1,0}})[q.direction or 'north']
      detail.output_position={x=point.x+delta[1],y=point.y+delta[2]}
    elseif proto.type=='underground-belt' then
      detail.underground_type=q.underground_type or 'input'
      detail.max_underground_distance=proto.max_underground_distance
    end
    if detail.state=='blocked' then
      job.blocked_count=job.blocked_count+1
      if #job.blocked<32 then job.blocked[#job.blocked+1]={index=i,position=point,reason=detail.reason,obstructions=detail.obstructions} end
    end
    if detail.state~='existing' then
      local k=q.item..':'..quality
      costs[k]=costs[k] or {item=q.item,quality=quality,count=0}; costs[k].count=costs[k].count+1
    end
    if i>1 then job.ordered_distance=job.ordered_distance+dist(p.placements[i-1],point) end
    local b=job.bounds
    if not b then job.bounds={left_top=pos(box.left_top),right_bottom=pos(box.right_bottom)}
    else
      b.left_top.x=math.min(b.left_top.x,box.left_top.x); b.left_top.y=math.min(b.left_top.y,box.left_top.y)
      b.right_bottom.x=math.max(b.right_bottom.x,box.right_bottom.x); b.right_bottom.y=math.max(b.right_bottom.y,box.right_bottom.y)
    end
    if (i-1)%16==0 then
      local candidates=stands(c,q)
      job.work_stands[#job.work_stands+1]={index=i,candidate=candidates[1],candidates=#candidates,path_verified=false}
    end
  end
  local by_position={}
  for i,q in ipairs(job.placements) do by_position[q.x..':'..q.y]=i end
  for _,detail in ipairs(job.preview) do
    if detail.output_position then
      local q=detail.output_position; detail.planned_output_index=by_position[q.x..':'..q.y]
    end
  end
  local keys={}; for k in pairs(costs) do keys[#keys+1]=k end; table.sort(keys)
  for _,k in ipairs(keys) do local cost=costs[k]; cost.available=c.get_main_inventory().get_item_count{name=cost.item,quality=cost.quality}; cost.missing=math.max(0,cost.count-cost.available); job.cost[#job.cost+1]=cost end
  jobs[id]=job; order[#order+1]=id
  while #order>16 do
    local remove
    for i,key in ipairs(order) do if jobs[key].status~='running' then remove=i; break end end
    if not remove then break end
    jobs[table.remove(order,remove)]=nil
  end
  return M.status{job_id=id}
end
function M.start(c,task,p)
  local job=get(p.job_id); context(c,job)
  if job.status=='running' then error('construction job is already running') end
  if p.resume then
    if job.status~='failed' and job.status~='cancelled' then error('resume requires a failed or cancelled construction job') end
  elseif job.status~='previewed' then error('start requires a previewed construction job; use resume for unfinished work') end
  job.status,job.error,job.action_id,job.updated_tick='running',nil,task.id,game.tick
  task.job_id,task.phase,task.deadline=job.id,'constructing',game.tick+10800
  task.approach_attempts=0; task.tried_stands={}
end
function M.finish(task,status,detail)
  local job=get(task.job_id)
  job.status,job.updated_tick=status,game.tick
  job.error=status~='completed' and detail or nil
  return M.summary(job)
end
local function path_request(c,task)
  task.path_request=c.surface.request_path{bounding_box=c.prototype.collision_box,collision_mask=c.prototype.collision_mask,
    start=c.position,goal=task.goal,force=c.force,radius=0.2,can_open_gates=true,entity_to_ignore=c}
  task.phase='finding_work_stand'; task.path=nil; task.retry_tick=nil
  task.last_position=pos(c.position); task.last_progress_tick=game.tick
end
function M.path_finished(task,event)
  if event.try_again_later then task.retry_tick=game.tick+60; return end
  task.path_request=nil
  if not event.path then task.phase='constructing'; task.path=nil; return end
  task.path,task.waypoint,task.phase=event.path,1,'approaching'
end
local function approach(c,task,job,p)
  if task.approach_attempts>=4 then return 'failed','no reachable work stand after four approaches' end
  local best,score
  for _,q in ipairs(stands(c,p)) do
    local key=q.x..':'..q.y
    if not task.tried_stands[key] then
      local count=0
      for i=job.next_index,math.min(#job.placements,job.next_index+23) do
        if dist(q,job.placements[i])>c.reach_distance-1 then break end
        count=count+1
      end
      local rank=count*10-dist(c.position,q)
      if not score or rank>score then best,score=q,rank end
    end
  end
  if not best then return 'failed','no collision-free off-belt work stand within build reach' end
  task.approach_attempts=task.approach_attempts+1; job.approaches=job.approaches+1
  task.tried_stands[best.x..':'..best.y]=true; task.goal=best
  path_request(c,task)
end
function M.tick(c,task,tick)
  local job=get(task.job_id); context(c,job)
  if task.retry_tick and tick>=task.retry_tick then path_request(c,task) end
  if task.phase=='finding_work_stand' then return end
  if task.path then
    local point=task.path[task.waypoint]
    while point and dist(c.position,point.position)<0.35 do task.waypoint=task.waypoint+1; point=task.path[task.waypoint] end
    if not point then
      c.walking_state={walking=false,direction=defines.direction.north}; task.path=nil; task.phase='constructing'
    else
      if tick-task.last_progress_tick>=120 then
        if dist(c.position,task.last_position)<0.1 then
          c.walking_state={walking=false,direction=defines.direction.north}; task.path=nil; task.phase='constructing'; return
        end
        task.last_position=pos(c.position); task.last_progress_tick=tick
      end
      local angle=math.atan2(point.position.y-c.position.y,point.position.x-c.position.x)
      c.walking_state={walking=true,direction=OCTANTS[math.floor(angle/(math.pi/4)+0.5)%8+1]}; return
    end
  end
  -- At most eight fresh checks/placements per tick. Walking and building share
  -- this one executor task, removing the stale arrival -> next planner gap.
  for _=1,8 do
    local p=job.placements[job.next_index]
    if not p then return 'completed','construction finished' end
    if dist(c.position,p)>256 then return 'failed','remaining construction is beyond 256 tiles' end
    local detail=inspect(c,p)
    if detail.state=='blocked' then
      -- The actor itself may occupy a solid building footprint: move first.
      local actor_blocks=false
      for _,e in ipairs(detail.obstructions or {}) do if e.unit_number==c.unit_number then actor_blocks=true end end
      if not actor_blocks then return 'failed','step '..job.next_index..': '..detail.reason end
      return approach(c,task,job,p)
    end
    local result
    if detail.state=='existing' then result=detail.entity; result.outcome='existing'; job.existing=job.existing+1
    else
      if not placement.reachable(c,p) then return approach(c,task,job,p) end
      -- Cost/collision/reach are checked together at the actual placement tick.
      result=placement.place(c,{action='place',item=p.item,x=p.x,y=p.y,direction=p.direction,quality=p.quality,underground_type=p.underground_type})
      result.outcome='placed'; result.spent={item=p.item,quality=p.quality or 'normal',count=1}; job.placed=job.placed+1
    end
    result.index,result.tick=job.next_index,tick
    job.receipts[job.next_index]=result; job.next_index=job.next_index+1; job.updated_tick=tick
    task.approach_attempts=0; task.tried_stands={}
  end
end
return M
