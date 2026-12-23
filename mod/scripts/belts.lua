-- Read-only diagnostics for Factorio 2.1 belt entities. These are snapshots,
-- not claims about throughput, blockage, or movement over time.
local M = {}
local MAX_LINES, MAX_ITEMS = 8, 64

local function ref(e)
  if not e or not e.valid then return nil end
  return {name=e.name, type=e.type, unit_number=e.unit_number,
    position={x=e.position.x, y=e.position.y}}
end
local function neighbour_ref(v) return ref(v) end

function M.describe(entity, detailed)
  if not entity or not entity.valid then return {} end
  local kind=entity.type
  if kind~='transport-belt' and kind~='underground-belt' and kind~='splitter'
      and kind~='loader' and kind~='loader-1x1' then return {} end
  local out={belt_tick=game.tick}
  if kind=='underground-belt' then
    out.belt_to_ground_type=entity.belt_to_ground_type
    out.underground_belt_neighbour=ref(entity.underground_belt_neighbour)
  end
  local bn=entity.belt_neighbours
  if bn then
    out.belt_input_neighbours={}
    out.belt_output_neighbours={}
    for _,n in ipairs(bn.inputs or {}) do
      local r=neighbour_ref(n); if r then out.belt_input_neighbours[#out.belt_input_neighbours+1]=r end
    end
    for _,n in ipairs(bn.outputs or {}) do
      local r=neighbour_ref(n); if r then out.belt_output_neighbours[#out.belt_output_neighbours+1]=r end
    end
  end
  if kind=='splitter' then
    out.input_priority=entity.splitter_input_priority
    out.output_priority=entity.splitter_output_priority
    out.filter=entity.splitter_filter
    if out.filter and type(out.filter)=='table' then
      out.filter={name=out.filter.name,quality=out.filter.quality,comparator=out.filter.comparator}
    end
  end
  if detailed then
    local total=entity.get_max_transport_line_index()
    local n=math.min(total,MAX_LINES)
    local lines={}
    for i=1,n do
      local line=entity.get_transport_line(i)
      local contents=line.get_contents()
      local items, count={}, 0
      for _,item in ipairs(contents) do
        items[#items+1]={name=item.name,quality=item.quality,count=item.count}
        count=count+item.count
      end
      table.sort(items,function(a,b) if a.name~=b.name then return a.name<b.name end return a.quality<b.quality end)
      local limited={}
      for j=1,math.min(#items,MAX_ITEMS) do limited[j]=items[j] end
      lines[#lines+1]={index=i,item_count=count,contents_count=#items,items=limited,truncated=#items>#limited}
    end
    out.transport_lines={tick=game.tick,lines=lines,line_count=total,
      truncated=total>#lines}
  end
  return out
end
return M
