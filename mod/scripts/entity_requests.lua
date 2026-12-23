-- Shared entity requests: inspect all sections, edit only a retained anonymous
-- AI-owned section. Never adopt numeric human sections or rewrite global flags.
local M={}
local function integer(n,lo,hi,label)
  if type(n)~='number' or n~=n or n%1~=0 or n<lo or n>hi then error(label..' out of bounds') end
  return n
end
local function point(e)
  if e.type=='cargo-landing-pad' then
    return e.get_logistic_point(defines.logistic_member_index.cargo_landing_pad_requester)
  elseif e.type=='logistic-container' then
    local mode=e.prototype.logistic_mode
    if mode~='requester' and mode~='buffer' then error('target must be a requester or buffer chest') end
    return e.get_logistic_point(defines.logistic_member_index.logistic_container)
  end
  error('target must be a cargo landing pad, requester or buffer chest')
end
local function retained(e,lp)
  local records=storage.ai_player.entity_logistic_sections
  local record=records and records[e.unit_number]
  if not record then return nil end
  local s=record.section
  if record.entity~=e or not s.valid or s.owner~=e or not s.is_manual or s.group~='' or lp.get_section(s.index)~=s then
    return nil,'owned section changed; refusing to edit another section'
  end
  return s
end
local function circuit_owned(e)
  local cb=e.get_control_behavior() -- Never allocate behavior during a read.
  return cb and cb.set_requests or false
end
function M.supported(e)
  if e.type=='cargo-landing-pad' then return true end
  if e.type~='logistic-container' then return false end
  local mode=e.prototype.logistic_mode
  return mode=='requester' or mode=='buffer'
end
function M.read(e,p)
  p=p or {}
  local lp=point(e)
  if not lp then return {available=false,entity=e.name,unit_number=e.unit_number} end
  local own,ownership_error=retained(e,lp)
  local start=integer(p.section_start or 1,1,1000000,'section_start')
  local limit=integer(p.section_limit or 8,1,16,'section_limit')
  local slot_start=integer(p.slot_start or 1,1,65535,'slot_start')
  local slot_limit=integer(p.slot_limit or 32,1,64,'slot_limit')
  local rows,budget={},256
  for i=start,math.min(lp.sections_count,start+limit-1) do
    local s=lp.get_section(i)
    if s and s.valid then
      local filters,last={},math.min(s.filters_count,slot_start+slot_limit-1)
      for j=slot_start,last do
        if budget==0 then break end
        local f=s.get_slot(j); budget=budget-1
        if f and f.value then filters[#filters+1]={slot=j,value=f.value,item=f.value.name,quality=f.value.quality or 'normal',min=f.min,max=f.max} end
      end
      rows[#rows+1]={index=s.index,manual=s.is_manual,group=s.group,active=s.active,multiplier=s.multiplier,
        owned=s==own,filter_count=s.filters_count,slots=filters,slot_start=slot_start,
        slots_truncated=s.filters_count>last or budget==0}
      if budget==0 then break end
    end
  end
  local compiled,all={},lp.filters or {}
  for i=1,math.min(64,#all) do compiled[i]=all[i] end
  return {available=true,entity=e.name,unit_number=e.unit_number,surface=e.surface.name,position=e.position,
    compiled_requests=compiled,compiled_requests_truncated=#all>#compiled,sample_tick=game.tick,
    enabled=lp.enabled,circuit_owned=circuit_owned(e),owned_section_index=own and own.index,ownership_error=ownership_error,
    section_count=lp.sections_count,sections=rows,section_start=start,sections_truncated=start+#rows-1<lp.sections_count,
    editable_scope='ai_owned_anonymous_section',request_slot_limit=64}
end
function M.query(ctx,p)
  if type(p.x)~='number' or type(p.y)~='number' then error('x and y required') end
  local best,bestd
  local raw=ctx.surface.find_entities_filtered{position={p.x,p.y},radius=0.75,name=p.name,force=ctx.force,limit=257}
  if #raw>256 then error('request entity scan truncated; supply exact name') end
  for _,e in pairs(raw) do
    if e.valid and M.supported(e) then
      local d=(e.position.x-p.x)^2+(e.position.y-p.y)^2
      if not best or d<bestd then best,bestd=e,d end
    end
  end
  if not best then error('no shared-force request entity at coordinates') end
  return M.read(best,p)
end
function M.check(c,p,e)
  for k in pairs(p) do
    if not ({action=true,observed_tick=true,x=true,y=true,name=true,request_slot=true,item=true,quality=true,request_min=true,request_max=true,clear_request=true,request_active=true})[k] then error('unknown entity request field '..k) end
  end
  if not e or e.force~=c.force then error('target must belong to your force') end
  if not c.can_reach_entity(e) then error('target is out of reach') end
  if p.request_active~=nil and type(p.request_active)~='boolean' then error('request_active must be boolean') end
  if p.clear_request~=nil and type(p.clear_request)~='boolean' then error('clear_request must be boolean') end
  local edit=p.request_slot~=nil
  if edit then
    integer(p.request_slot,1,64,'request_slot')
    if p.clear_request then
      if p.item or p.quality or p.request_min~=nil or p.request_max~=nil then error('clear_request accepts no item/stock settings') end
    else
      if not prototypes.item[p.item or ''] then error('unknown requested item') end
      if not prototypes.quality[p.quality or 'normal'] then error('unknown quality') end
      integer(p.request_min,0,1000000,'request_min'); integer(p.request_max,0,1000000,'request_max')
      if p.request_max<p.request_min then error('request_max must be >= request_min') end
    end
  elseif p.request_active==nil or p.item or p.quality or p.request_min~=nil or p.request_max~=nil or p.clear_request~=nil then
    error('provide request_slot or request_active')
  end
  local lp=point(e)
  if not lp then error('entity requester unavailable') end
  if circuit_owned(e) then error('requests are circuit-owned; configure them in game first') end
  local s,err=retained(e,lp)
  if err then error(err) end
  if s and s.multiplier~=1 then error('owned section multiplier changed; refusing to edit') end
  if not c.force.character_logistic_requests then error('logistic requests not researched') end
  return lp,s
end
function M.apply(c,p,e)
  local lp,s=M.check(c,p,e)
  if not s and (not p.clear_request or p.request_active~=nil) then
    s=lp.add_section()
    if not s then error('cannot create entity logistic section') end
    storage.ai_player.entity_logistic_sections=storage.ai_player.entity_logistic_sections or {}
    storage.ai_player.entity_logistic_sections[e.unit_number]={entity=e,section=s}
  end
  if s and p.request_slot then
    if p.clear_request then s.clear_slot(p.request_slot)
    else
      local duplicate=s.set_slot(p.request_slot,{value={type='item',name=p.item,quality=p.quality or 'normal',comparator='='},min=p.request_min,max=p.request_max})
      if duplicate then error('item already requested in slot '..duplicate) end
      local f=s.get_slot(p.request_slot)
      if not f or not f.value or f.value.name~=p.item or f.value.quality~=(p.quality or 'normal') or f.min~=p.request_min or f.max~=p.request_max then error('engine did not retain entity logistic request') end
    end
  end
  if s and p.request_active~=nil then s.active=p.request_active end
  return {logistics=M.read(e,{section_start=s and s.index or 1})}
end
return M
