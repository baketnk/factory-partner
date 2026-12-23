-- Reach-checked configuration actions. Character logistics use one private,
-- anonymous section only; existing human/grouped sections are never edited.
local M={}
local function integer(n,lo,hi,label)
  if type(n)~='number' or n~=n or n%1~=0 or n<lo or n>hi then error(label..' out of bounds') end
  return n
end
local function point(c)
  return c.get_logistic_point(defines.logistic_member_index.character_requester)
end
local function owned(c)
  local p=point(c)
  if not p then return nil,nil end
  local section=storage.ai_player.logistic_section
  if not section then return p,nil end
  if not section.valid or section.owner~=c or not section.is_manual or section.group~='' or p.get_section(section.index)~=section then
    error('owned logistic section changed; refusing to edit another section')
  end
  return p,section
end
function M.logistics(c,p)
  -- Inspection is read-only even after a human changes/removes our section.
  -- The mutation path below still uses strict ownership validation.
  local lp,s,ownership_error
  local ok,a,b=pcall(owned,c)
  if ok then lp,s=a,b else lp=point(c); ownership_error=tostring(a) end
  local sections,budget={},256
  if lp then
    for i=1,math.min(lp.sections_count,16) do
      local section=lp.get_section(i)
      if section and section.valid then
        local filters={}
        local scanned=0
        for j=1,math.min(section.filters_count,64,budget) do
          local f=section.get_slot(j); scanned=scanned+1
          if f and f.value then filters[#filters+1]={slot=j,value=f.value,min=f.min,max=f.max} end
        end
        budget=budget-scanned
        sections[#sections+1]={index=section.index,manual=section.is_manual,group=section.group,active=section.active,
          multiplier=section.multiplier,owned=section==s,slots=filters,filter_count=section.filters_count,slots_truncated=scanned<section.filters_count}
        if budget==0 then break end
      end
    end
  end
  local rows={}
  if s then
    for i=1,64 do
      local f=s.get_slot(i)
      if f and f.value then rows[#rows+1]={slot=i,item=f.value.name,quality=f.value.quality or 'normal',min=f.min,max=f.max} end
    end
  end
  return {available=lp~=nil,section_index=s and s.index or nil,section_count=lp and lp.sections_count or 0,
    active=s and s.active or false,slots=rows,slot_limit=64,scope='actor_owned_section',
    sections=sections,sections_truncated=lp and #sections<lp.sections_count or false,ownership_error=ownership_error}
end
function M.check(c,p,e)
  if p.action=='set_logistic_request' then
    integer(p.request_slot,1,64,'request_slot')
    if p.clear_request~=nil and type(p.clear_request)~='boolean' then error('clear_request must be boolean') end
    if p.clear_request then
      if p.item or p.request_min~=nil or p.request_max~=nil or p.quality then error('clear_request accepts no item/stock settings') end
    else
      if not prototypes.item[p.item or ''] then error('unknown requested item') end
      if not prototypes.quality[p.quality or 'normal'] then error('unknown quality') end
      integer(p.request_min,0,1000000,'request_min')
      integer(p.request_max,0,1000000,'request_max')
      if p.request_max<p.request_min then error('request_max must be >= request_min') end
    end
    local lp=owned(c); if not lp then error('character logistic requests unavailable') end
    if not c.force.character_logistic_requests then error('personal logistic requests not researched') end
    return
  end
  if not e or e.force~=c.force then error('target must belong to your force') end
  if not c.can_reach_entity(e) then error('target is out of reach') end
  if p.action=='rotate_entity' then
    if p.reverse~=nil and type(p.reverse)~='boolean' then error('reverse must be boolean') end
    local allowed={['assembling-machine']=true,['inserter']=true,['transport-belt']=true,['pipe-to-ground']=true,['chemical-plant']=true}
    if not allowed[e.type] or not e.rotatable then error('unsupported or nonrotatable entity') end
  elseif p.action=='set_splitter_filter' then
    if e.type~='splitter' then error('target must be a splitter') end
    if p.clear_filter~=nil and type(p.clear_filter)~='boolean' then error('clear_filter must be boolean') end
    if p.item and p.clear_filter then error('provide item or clear_filter, not both') end
    if not p.item and not p.clear_filter and not p.input_priority and not p.output_priority then error('no splitter configuration requested') end
    if p.item and not prototypes.item[p.item] then error('unknown filter item') end
    if p.quality and not p.item then error('quality requires filter item') end
    if not prototypes.quality[p.quality or 'normal'] then error('unknown quality') end
    for _,k in ipairs{'input_priority','output_priority'} do
      if p[k] and p[k]~='none' and p[k]~='left' and p[k]~='right' then error('invalid splitter priority') end
    end
    if p.item and p.output_priority~='left' and p.output_priority~='right' then error('setting a splitter filter requires explicit left/right output_priority') end
  else error('unknown configuration action') end
end
function M.apply(c,p,e)
  M.check(c,p,e)
  if p.action=='set_logistic_request' then
    local lp,s=owned(c)
    if p.clear_request then
      if s then s.clear_slot(p.request_slot) end
    else
      if not s then
        s=lp.add_section(); if not s then error('cannot create logistic section') end
        storage.ai_player.logistic_section=s
      end
      local duplicate=s.set_slot(p.request_slot,{value={type='item',name=p.item,quality=p.quality or 'normal',comparator='='},min=p.request_min,max=p.request_max})
      if duplicate then error('item already requested in slot '..duplicate) end
      local f=s.get_slot(p.request_slot)
      if not f or not f.value or f.value.name~=p.item or f.min~=p.request_min or f.max~=p.request_max then error('engine did not retain logistic request') end
    end
    return {logistics=M.logistics(c,{})}
  elseif p.action=='rotate_entity' then
    local before=e.direction
    if not e.rotate{reverse=p.reverse or false} then error('engine rejected rotation') end
    return {entity=e.name,unit_number=e.unit_number,position=e.position,previous_direction=before,direction=e.direction}
  else
    if p.item then e.splitter_filter={name=p.item,quality=p.quality or 'normal',comparator='='}
    elseif p.clear_filter then e.splitter_filter=nil end
    if p.input_priority then e.splitter_input_priority=p.input_priority end
    if p.output_priority then e.splitter_output_priority=p.output_priority end
    local filter=e.splitter_filter
    return {entity=e.name,unit_number=e.unit_number,position=e.position,filter=filter,
      input_priority=e.splitter_input_priority,output_priority=e.splitter_output_priority}
  end
end
return M
