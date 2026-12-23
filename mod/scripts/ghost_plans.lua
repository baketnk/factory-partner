-- Shared native ghost planning. Ghosts are requests, never buildings or free stock.
local M = {}
local DIRECTIONS = {north=defines.direction.north,northeast=defines.direction.northeast,
 east=defines.direction.east,southeast=defines.direction.southeast,south=defines.direction.south,
 southwest=defines.direction.southwest,west=defines.direction.west,northwest=defines.direction.northwest}
local function fail(s) error(s,0) end
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<=1000000 end
local function pos(p) return {x=p.x,y=p.y} end
local function same(a,b) return math.abs(a.x-b.x)<0.01 and math.abs(a.y-b.y)<0.01 end
local function quality(name)
 name=name or 'normal'; if type(name)~='string' or not prototypes.quality[name] then fail('unknown quality: '..tostring(name)) end; return name
end
local function platform_target(force,id)
 if not finite(id) or id%1~=0 or id<1 then fail('platform must be a positive integer index') end
 local p=force.platforms[id]
 if not p or not p.valid then fail('platform not found for this force') end
 if p.scheduled_for_deletion>0 then fail('platform is scheduled for deletion') end
 if not p.hub or not p.hub.valid then fail('platform is not built; hub unavailable') end
 return p
end
local function charted(force,surface,proto,p)
 local b=proto.collision_box; if not b then fail('prototype collision footprint unavailable') end
 local hx=math.max(math.abs(b.left_top.x),math.abs(b.right_bottom.x)); local hy=math.max(math.abs(b.left_top.y),math.abs(b.right_bottom.y)); local r=math.sqrt(hx*hx+hy*hy)
 for cx=math.floor((p.x-r)/32),math.floor((p.x+r)/32) do for cy=math.floor((p.y-r)/32),math.floor((p.y+r)/32) do if not force.is_chunk_charted(surface,{x=cx,y=cy}) then return false end end end
 return true
end
local function existing(surface,force,name,p,dir,q,proto)
 local found=surface.find_entities_filtered{position=p,radius=16,limit=4097}; if #found>4096 then fail('local collision scan truncated; target refused') end
 local actual,ghost,conflict
 local rx,ry=0.5,0.5
 if proto then
  local b=proto.collision_box
  local hx=math.max(math.abs(b.left_top.x),math.abs(b.right_bottom.x));local hy=math.max(math.abs(b.left_top.y),math.abs(b.right_bottom.y))
  local cosine,sine=math.cos(dir*math.pi/8),math.sin(dir*math.pi/8)
  rx,ry=math.abs(cosine)*hx+math.abs(sine)*hy,math.abs(sine)*hx+math.abs(cosine)*hy
 end
 for _,e in pairs(found) do if e.valid and e.surface==surface then
  local n=e.type=='entity-ghost' and e.ghost_prototype.name or (e.type=='tile-ghost' and e.ghost_name or e.name)
  local ep=e.position
  if e.force==force and n==name and same(ep,p) and (not dir or e.direction==dir) and (not e.quality or e.quality.name==q) then
   if e.type=='entity-ghost' or e.type=='tile-ghost' then ghost=e else actual=e end
  elseif (proto and (e.type=='entity-ghost' or (e.prototype.items_to_place_this and #e.prototype.items_to_place_this>0)) or not proto and e.type=='tile-ghost') and e.bounding_box then
   local b=e.bounding_box; if b.left_top.x<p.x+rx and b.right_bottom.x>p.x-rx and b.left_top.y<p.y+ry and b.right_bottom.y>p.y-ry then conflict=e end
  end
 end end
 return actual,ghost,conflict
end
local function validate(c,item)
 if type(item)~='table' or not finite(item.x) or not finite(item.y) then fail('placement requires finite bounded x and y') end
 local count=(item.entity~=nil and 1 or 0)+(item.tile~=nil and 1 or 0); if count~=1 then fail('placement requires exactly one entity or tile') end
 if item.tile~=nil then
  if item.tile~='space-platform-foundation' then fail('only space-platform-foundation tile ghosts are supported') end
  if item.x%1~=0 or item.y%1~=0 then fail('tile coordinates must be integers') end
  if item.direction~=nil or item.quality~=nil and item.quality~='normal' or item.recipe~=nil or item.underground_type~=nil then fail('tile placements accept normal quality only and no machine metadata') end
  if not prototypes.tile[item.tile] then fail('unknown tile prototype') end
  return 'tile',item.tile,nil,'normal'
 end
 if type(item.entity)~='string' then fail('entity prototype name required') end
 local proto=prototypes.entity[item.entity]
 if not proto or proto.type=='character' or proto.type=='resource' or proto.type=='tree' or proto.type=='cliff' or proto.type=='item-entity' or proto.type=='entity-ghost' or proto.type=='tile-ghost' or not proto.items_to_place_this or #proto.items_to_place_this==0 then fail('prototype is not a supported placeable structure with a defined item cost') end
 local d=item.direction or 'north'; d=type(d)=='string' and DIRECTIONS[d] or nil; if not d then fail('direction must be cardinal or eight-way name') end
 local q=quality(item.quality)
 if item.underground_type~=nil then
  if proto.type~='underground-belt' or (item.underground_type~='input' and item.underground_type~='output') then fail('underground_type is only input/output for underground belts') end
  if item.underground_type=='output' then fail('this Factorio runtime does not expose output-end metadata when creating entity ghosts') end
 end
 if item.recipe~=nil then
  if proto.type~='assembling-machine' or type(item.recipe)~='string' then fail('recipe is supported only for assembling machines') end
  local r=prototypes.recipe[item.recipe]; if not r or not c.force.recipes[item.recipe] or not c.force.recipes[item.recipe].enabled then fail('recipe is unknown or not unlocked for this force') end
  local supported=false
  for _,category in ipairs(r.categories or {}) do if proto.crafting_categories and proto.crafting_categories[category] then supported=true end end
  if not supported then fail('recipe category is not supported by the machine') end
 end
 return 'entity',proto,d,q
end
local function blueprint_ghost(surface,force,proto,p,dir,q,recipe)
 local inv=game.create_inventory(1); if not inv then fail('temporary blueprint inventory unavailable') end
 local ghost
 local ok,res=pcall(function()
  local bp=inv[1]; if not bp.set_stack{name='blueprint'} then fail('native blueprint stack unavailable') end
  bp.set_blueprint_entities{{entity_number=1,name=proto.name,position={x=0,y=0},direction=dir,recipe=recipe,quality=q}}
  -- Native normal mode creates ghosts only where all placements are buildable;
  -- this is one entry, and the blueprint is always destroyed below.
  -- skip_fog_of_war=true SKIPS fog-covered targets, it is not a bypass.
  -- The host gate checks charting on planets and force ownership on platforms.
  return bp.build_blueprint{surface=surface,force=force,position=p,direction=defines.direction.north,build_mode=defines.build_mode.normal,skip_fog_of_war=false,raise_built=true}
 end)
 inv.destroy()
 if not ok then fail('native entity blueprint failed: '..tostring(res)) end
 for _,e in pairs(res or {}) do if e and e.valid and e.type=='entity-ghost' and e.ghost_prototype.name==proto.name and e.force==force and same(e.position,p) and e.direction==dir and e.quality.name==q then ghost=e end end
 if not ghost then
  local positions={}
  for _,e in pairs(res or {}) do if e and e.valid and e.type=='entity-ghost' and e.force==force then positions[#positions+1]={x=e.position.x,y=e.position.y,name=e.ghost_name};e.destroy() end end
  fail('native entity blueprint did not create the exact requested ghost; new ghosts removed: '..helpers.table_to_json(positions))
 end
 return ghost
end
function M.place(c,p)
 if not c or not c.valid or c.type~='character' then fail('character unavailable') end
 if type(p)~='table' or type(p.placements)~='table' or #p.placements<1 or #p.placements>24 then fail('placements must contain 1..24 entries') end
 local platform
 if p.platform~=nil then platform=platform_target(c.force,p.platform) end
 local surface,force=platform and platform.surface or c.surface,c.force
 if not surface or not surface.valid then fail('target surface unavailable') end
 local out={results={}}
 for i,item in ipairs(p.placements) do
  local ok,result=pcall(function()
   local kind,v,dir,q=validate(c,item); local name=kind=='tile' and v or v.name; local target={x=item.x,y=item.y}
   if platform then
    local hp=platform.hub.position
    if (target.x-hp.x)^2+(target.y-hp.y)^2>256^2 then fail('target exceeds 256-tile platform-hub bound') end
   else
    if kind=='tile' then fail('tile ghosts require a built remote platform') end
    if (target.x-c.position.x)^2+(target.y-c.position.y)^2>256^2 then fail('target exceeds 256-tile reach bound') end
    if not charted(force,surface,v,target) then fail('target footprint is not charted by shared force') end
   end
   local matchpos=kind=='tile' and {x=target.x+0.5,y=target.y+0.5} or target
   if kind=='tile' and surface.get_tile(target).name==name then return {status='existing_actual',index=i,desired={name=name,position=target},entity={name=name,position=target}} end
   local actual,ghost,conflict=existing(surface,force,name,matchpos,dir,q,kind=='entity' and v or nil)
   if conflict then fail('target overlaps a conflicting structure or ghost; existing plan preserved') end
   if actual then
    if item.recipe then
     local ok,r=pcall(function() return actual.get_recipe() end)
     if not ok or not r or r.name~=item.recipe then fail('existing structure has conflicting recipe; preserved') end
    end
    return {status='existing_actual',index=i,desired={name=name,position=target,direction=dir,quality=q,recipe=item.recipe,underground_type=item.underground_type},entity={unit_number=actual.unit_number,name=actual.name,position=pos(actual.position)}}
   end
   if ghost then
    if item.recipe and (not ghost.tags or not ghost.tags.partner_plan or ghost.tags.partner_plan.recipe~=item.recipe) then fail('existing ghost has conflicting recipe metadata') end
    return {status='existing_ghost',index=i,desired={name=name,position=target,direction=dir,quality=q,recipe=item.recipe,underground_type=item.underground_type},entity={unit_number=ghost.unit_number,name=name,position=pos(ghost.position),direction=ghost.direction,quality=ghost.quality and ghost.quality.name or 'normal'}}
   end
   if kind=='entity' and not platform then
    local check={name=name,position=target,direction=dir,force=force,build_check_type=defines.build_check_type.manual}
    if not surface.can_place_entity(check) then fail('manual placement blocked by entity or terrain') end
   end
   local made
   if kind=='tile' then
    made=surface.create_entity{name='tile-ghost',inner_name=name,position=matchpos,force=force,raise_built=true,preserve_ghosts_and_corpses=true}
   elseif item.recipe or platform then
    made=blueprint_ghost(surface,force,v,target,dir,q,item.recipe)
    if made.valid then made.tags={partner_plan={entity=name,direction=dir,quality=q,recipe=item.recipe,underground_type=item.underground_type}} end
   else
    made=surface.create_entity{name='entity-ghost',inner_name=name,position=target,direction=dir,force=force,quality=q,raise_built=true,preserve_ghosts_and_corpses=true,tags={partner_plan={entity=name,direction=dir,quality=q,underground_type=item.underground_type}}}
   end
   if not made or not made.valid then fail('engine refused ghost creation') end
   local expected=kind=='tile' and matchpos or target
   local actualname=kind=='tile' and made.ghost_name or made.ghost_prototype.name
   if actualname~=name or made.force~=force or not same(made.position,expected) or (kind=='entity' and made.direction~=dir) then made.destroy(); fail('engine ghost did not match requested placement; new ghost removed') end
   return {status='created',index=i,desired={name=name,position=target,direction=dir,quality=q,recipe=item.recipe,underground_type=item.underground_type},entity={unit_number=made.unit_number,name=name,position=pos(made.position),direction=made.direction,quality=made.quality and made.quality.name or 'normal'}}
  end)
  if ok then out.results[#out.results+1]=result else local safe=type(item)=='table' and item or {}; out.results[#out.results+1]={status='blocked',index=i,error=tostring(result),desired={name=safe.entity or safe.tile,position={x=safe.x,y=safe.y},direction=safe.direction,quality=safe.quality or 'normal',recipe=safe.recipe}} end
 end
 return out
end
return M
