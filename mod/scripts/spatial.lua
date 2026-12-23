-- Bounded local detail, separate from factory-wide production summaries.
-- API verified against installed Factorio 2.1.22 runtime-api.json. Connectivity
-- uses belt_neighbours plus underground_belt_neighbour, never tile adjacency.
local M = {}
local BELTS = {['transport-belt']=true, ['underground-belt']=true, splitter=true}
local INFRA = {['transport-belt']='belt', ['underground-belt']='belt', splitter='belt',
  pipe='pipe', ['pipe-to-ground']='pipe', ['electric-pole']='poles', wall='walls', gate='walls'}
local CATEGORIES = {
  {name='containers', budget=12, scan=1024, types={'container','logistic-container'}},
  {name='machines', budget=12, scan=1024, types={'furnace','assembling-machine','mining-drill','lab','boiler','generator',
    'solar-panel','accumulator','reactor','beacon','rocket-silo','agricultural-tower','lightning-attractor','fusion-reactor','fusion-generator'}},
  {name='actors', budget=8, scan=128, types={'character','car','spider-vehicle','locomotive'}},
  {name='interactables', budget=12, scan=1024, types={'inserter','offshore-pump','pump','storage-tank','lamp','display-panel',
    'constant-combinator','arithmetic-combinator','decider-combinator','selector-combinator','roboport','radar','item-entity','entity-ghost','corpse',
    'ammo-turret','electric-turret','fluid-turret','artillery-turret','rail-ramp','train-stop'}},
  {name='natural', budget=4, scan=256, types={'tree','simple-entity','cliff'}},
  {name='infrastructure', budget=6, scan=1024, types={'transport-belt','underground-belt','splitter','pipe','pipe-to-ground','electric-pole','wall','gate'}},
}
-- Retain a small budget for engine/mod entity types not classified above.
-- Resources already have their own grouped perception and never consume detail.
local covered={resource=true}
for _,spec in ipairs(CATEGORIES) do for _,t in ipairs(spec.types) do covered[t]=true end end
local other={}
for t in pairs(defines and defines.prototypes and defines.prototypes.entity or {}) do
  if not covered[t] then other[#other+1]=t end
end
table.sort(other)
if #other>0 then CATEGORIES[#CATEGORIES+1]={name='other',budget=4,scan=256,types=other} end
local function position(e) return {x=e.position.x,y=e.position.y} end
local function bounds(rec, p)
  if not rec.bounds then rec.bounds={min_x=p.x,max_x=p.x,min_y=p.y,max_y=p.y}
  else
    rec.bounds.min_x=math.min(rec.bounds.min_x,p.x); rec.bounds.max_x=math.max(rec.bounds.max_x,p.x)
    rec.bounds.min_y=math.min(rec.bounds.min_y,p.y); rec.bounds.max_y=math.max(rec.bounds.max_y,p.y)
  end
end
local function sorted(list, center)
  table.sort(list,function(a,b)
    local da=(a.position.x-center.x)^2+(a.position.y-center.y)^2
    local db=(b.position.x-center.x)^2+(b.position.y-center.y)^2
    if da~=db then return da<db end
    if a.position.x~=b.position.x then return a.position.x<b.position.x end
    if a.position.y~=b.position.y then return a.position.y<b.position.y end
    if a.name~=b.name then return a.name<b.name end
    return (a.unit_number or 0)<(b.unit_number or 0)
  end)
end
local function scan(surface, center, radius, spec, extra)
  local filter={position=center,radius=radius,type=spec.types,limit=spec.scan+1}
  if extra then for k,v in pairs(extra) do filter[k]=v end end
  local found=surface.find_entities_filtered(filter)
  local truncated=#found>spec.scan
  if truncated then found[#found]=nil end
  sorted(found,center)
  return found,truncated
end
local function belt_components(entities, scan_truncated)
  local nodes, order={},{ }
  for _,e in ipairs(entities) do
    if BELTS[e.type] and e.unit_number then
      nodes[e.unit_number]={entity=e,edges={},inputs=0,outputs=0,boundaries={}}
      order[#order+1]=e.unit_number
    end
  end
  local function edge(from,to)
    if not from or not to or not from.valid or not to.valid then return end
    local a,b=nodes[from.unit_number],nodes[to.unit_number]
    if a then
      a.outputs=a.outputs+1
      if b then a.edges[to.unit_number]=true
      else a.boundaries[#a.boundaries+1]={direction='output',position=position(to),name=to.name} end
    end
    if b then
      b.inputs=b.inputs+1
      if a then b.edges[from.unit_number]=true
      else b.boundaries[#b.boundaries+1]={direction='input',position=position(from),name=from.name} end
    end
  end
  -- Outputs are authoritative once per node. Inputs are only needed for
  -- incoming edges whose source is outside our bounded local set.
  for _,id in ipairs(order) do
    local e=nodes[id].entity
    local n=e.belt_neighbours
    for _,target in ipairs(n.outputs) do edge(e,target) end
    for _,source in ipairs(n.inputs) do if not nodes[source.unit_number] then edge(source,e) end end
    if e.type=='underground-belt' then
      local other=e.underground_belt_neighbour
      if other and other.valid then
        if e.belt_to_ground_type=='input' then edge(e,other)
        elseif not nodes[other.unit_number] then edge(other,e) end
      end
    end
  end
  local visited,components={},{}
  local component_count=0
  for _,id in ipairs(order) do
    if not visited[id] then
      component_count=component_count+1
      local rec={count=0,representative=position(nodes[id].entity),names={},inputs={},outputs={},boundary_connections={},
        input_count=0,output_count=0,boundary_connection_count=0,underground_count=0,splitter_count=0}
      local queue,head={id},1; visited[id]=true
      while head<=#queue do
        local node=nodes[queue[head]]; head=head+1
        local e=node.entity; rec.count=rec.count+1; bounds(rec,e.position)
        rec.names[e.name]=(rec.names[e.name] or 0)+1
        if e.type=='underground-belt' then rec.underground_count=rec.underground_count+1 end
        if e.type=='splitter' then rec.splitter_count=rec.splitter_count+1 end
        if node.inputs==0 then
          rec.input_count=rec.input_count+1
          if #rec.inputs<8 then rec.inputs[#rec.inputs+1]=position(e) end
        end
        if node.outputs==0 then
          rec.output_count=rec.output_count+1
          if #rec.outputs<8 then rec.outputs[#rec.outputs+1]=position(e) end
        end
        for _,b in ipairs(node.boundaries) do
          rec.boundary_connection_count=rec.boundary_connection_count+1
          if #rec.boundary_connections<8 then rec.boundary_connections[#rec.boundary_connections+1]=b end
        end
        local adjacent={}; for key in pairs(node.edges) do adjacent[#adjacent+1]=key end; table.sort(adjacent)
        for _,key in ipairs(adjacent) do if not visited[key] then visited[key]=true; queue[#queue+1]=key end end
      end
      rec.endpoints_truncated=rec.input_count>#rec.inputs or rec.output_count>#rec.outputs
      rec.boundary_connections_truncated=rec.boundary_connection_count>#rec.boundary_connections
      rec.open_boundary=rec.boundary_connection_count>0 or scan_truncated
      if #components<16 then components[#components+1]=rec end
    end
  end
  return components,component_count
end
function M.observe(surface,center,radius,character,force,describe)
  local nearby,meta,infra_entities,emitted={},{},{},{}
  for _,spec in ipairs(CATEGORIES) do
    local list,truncated=scan(surface,center,radius,spec)
    local unique,seen={},{ }
    local function add(e)
      local key=e.unit_number or e
      if e.valid and e~=character and not seen[key] then seen[key]=true; unique[#unique+1]=e end
    end
    for _,e in ipairs(list) do add(e) end
    if spec.name=='actors' then
      local enemies,more=scan(surface,center,radius,{scan=128},{force='enemy'})
      for _,e in ipairs(enemies) do add(e) end
      truncated=truncated or more
      sorted(unique,center)
    end
    local take=0
    for _,e in ipairs(unique) do
      local key=e.unit_number or e
      if not emitted[key] and take<spec.budget then
        nearby[#nearby+1]=describe(e,force); emitted[key]=true; take=take+1
      end
    end
    meta[spec.name]={count=#unique,included=take,budget=spec.budget,scan_truncated=truncated,truncated=truncated or #unique>take}
    if spec.name=='infrastructure' then infra_entities=unique end
  end
  sorted(nearby,center)
  local infrastructure={local_only=true,radius=radius,center={x=center.x,y=center.y},scan_limit=1024,
    scan_truncated=meta.infrastructure.scan_truncated,belt={count=0},pipe={count=0},poles={count=0},walls={count=0}}
  for _,e in ipairs(infra_entities) do
    local key=INFRA[e.type]
    if key then local r=infrastructure[key]; r.count=r.count+1; bounds(r,e.position) end
  end
  local belt=infrastructure.belt
  belt.components,belt.component_count=belt_components(infra_entities,infrastructure.scan_truncated)
  belt.components_truncated=belt.component_count>#belt.components
  belt.connectivity='weakly_connected_local_components_with_directed_endpoints'
  return nearby,meta,infrastructure
end
return M
