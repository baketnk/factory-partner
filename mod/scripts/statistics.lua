-- Native force/surface production history. Never writes statistics or world state.
local M = {}
local WINDOWS = {['5s']={'five_seconds',5}, ['1m']={'one_minute',60},
  ['10m']={'ten_minutes',600}, ['1h']={'one_hour',3600}, ['10h']={'ten_hours',36000},
  ['50h']={'fifty_hours',180000}, ['250h']={'two_hundred_fifty_hours',900000},
  ['1000h']={'one_thousand_hours',3600000}}
function M.query(ctx,p)
  local kind, window, quality = p.kind or 'item', p.window or '1m', p.quality or 'normal'
  if kind~='item' and kind~='fluid' then error('kind must be item or fluid') end
  local spec=WINDOWS[window]; if not spec then error('unknown statistics window') end
  if not prototypes.quality[quality] then error('unknown quality') end
  if kind=='fluid' and quality~='normal' then error('fluid statistics have no quality') end
  if p.name and not prototypes[kind][p.name] then error('unknown '..kind..' prototype') end
  local limit=p.limit or 20
  if limit%1~=0 or limit<1 or limit>64 then error('limit must be an integer from 1 to 64') end
  if p.sample_index and (p.sample_index%1~=0 or p.sample_index<1 or p.sample_index>300) then
    error('sample_index must be an integer from 1 to 300')
  end
  local surface=ctx.surface
  if p.surface then surface=game.surfaces[p.surface] end
  if not surface then error('unknown surface') end
  local stats
  if kind=='item' then stats=ctx.force.get_item_production_statistics(surface)
  else stats=ctx.force.get_fluid_production_statistics(surface) end
  local names,seen={},{}
  local function add(name) if not seen[name] then seen[name]=true; names[#names+1]=name end end
  if p.name then add(p.name)
  elseif kind=='item' then
    for name in pairs(stats.input_quality_counts[quality] or {}) do add(name) end
    for name in pairs(stats.output_quality_counts[quality] or {}) do add(name) end
  else
    for name in pairs(stats.input_counts) do add(name) end
    for name in pairs(stats.output_counts) do add(name) end
  end
  table.sort(names)
  local rows={}
  for i=1,math.min(#names,4096) do
    local name=names[i]
    local id=kind=='item' and {name=name,quality=quality} or name
    local function flow(category,count)
      return stats.get_flow_count{name=id,category=category,precision_index=defines.flow_precision_index[spec[1]],
        sample_index=p.sample_index,count=count}
    end
    local produced,consumed=flow('input',false),flow('output',false)
    rows[#rows+1]={name=name,quality=kind=='item' and quality or nil,
      produced_per_minute=produced,consumed_per_minute=consumed,net_per_minute=produced-consumed,
      produced_count=flow('input',true),consumed_count=flow('output',true),
      total_produced=stats.get_input_count(id),total_consumed=stats.get_output_count(id)}
  end
  table.sort(rows,function(a,b)
    local av,bv=a.produced_per_minute+a.consumed_per_minute,b.produced_per_minute+b.consumed_per_minute
    if av~=bv then return av>bv end
    return a.name<b.name
  end)
  while #rows>limit do rows[#rows]=nil end
  local duration=p.sample_index and spec[2]/300 or spec[2]
  return {tick=game.tick,force=ctx.force.name,surface=surface.name,scope='force_surface',kind=kind,
    quality=kind=='item' and quality or nil,window=window,window_seconds=spec[2],
    sample_index=p.sample_index,sample_seconds=duration,
    sample_offset_seconds=p.sample_index and (p.sample_index-1)*duration or 0,
    units=kind=='item' and 'items' or 'fluid_units',rate_unit='per_minute',
    entries=rows,matched_count=#names,returned_count=#rows,scanned_count=math.min(#names,4096),
    truncated=#names>#rows,scan_truncated=#names>4096}
end
return M
