-- Native blueprint capture and read-only layout previews.
-- All state is save-local. No world entities or player inventories are changed.
local M = {}
local deepcopy = require('util').table.deepcopy
local MAX_ENTITIES, MAX_SPAN, MAX_DEFS = 256, 64, 32
local MAX_DISTANCE = 256
local function fail(s) error(s, 0) end
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<=1000000 end
local function catalog()
  storage.ai_player = storage.ai_player or {}
  storage.ai_player.blueprints = storage.ai_player.blueprints or {}
  return storage.ai_player.blueprints
end
local function stack_new()
  local inv=game.create_inventory(1)
  if not inv then fail('temporary blueprint inventory unavailable') end
  local stack=inv[1]
  if not stack.set_stack{name='blueprint'} then inv.destroy(); fail('native blueprint stack unavailable') end
  return inv,stack
end
local function check_area(a)
  if type(a)~='table' or not finite(a.left_top_x) or not finite(a.left_top_y) or not finite(a.right_bottom_x) or not finite(a.right_bottom_y) then fail('finite capture bounds required') end
  if a.right_bottom_x<=a.left_top_x or a.right_bottom_y<=a.left_top_y or a.right_bottom_x-a.left_top_x>MAX_SPAN or a.right_bottom_y-a.left_top_y>MAX_SPAN then fail('capture bounds must be positive and at most 64 tiles per side') end
end
local function charted(force,surface,chunk)
  return force.is_chunk_charted(surface,chunk)
end
local function charted_area(force,surface,x1,y1,x2,y2)
  for cx=math.floor(x1/32),math.floor(x2/32) do for cy=math.floor(y1/32),math.floor(y2/32) do
    if not charted(force,surface,{x=cx,y=cy}) then return false end
  end end
  return true
end
local function clone(rows) return deepcopy(rows) end
local function turn(x,y,n) for _=1,n do x,y=-y,x end return x,y end
local function transform(rows,anchor,rotation)
  if type(anchor)~='table' or not finite(anchor.x) or not finite(anchor.y) then fail('explicit finite stamp anchor required') end
  if type(rotation)~='number' or rotation%90~=0 or rotation<0 or rotation>270 then fail('rotation must be 0, 90, 180, or 270 degrees') end
  if type(rows)~='table' or #rows<1 or #rows>MAX_ENTITIES then fail('invalid blueprint entity count') end
  local n=rotation/90; local out={}
  for i,e in ipairs(rows) do
    if type(e)~='table' or type(e.name)~='string' or type(e.position)~='table' or not finite(e.position.x) or not finite(e.position.y) then fail('invalid stored native entity') end
    local r=deepcopy(e); local x,y=turn(e.position.x,e.position.y,n)
    r.position={x=anchor.x+x,y=anchor.y+y}
    r.direction=((r.direction or 0)+n*4)%16
    out[i]=r
  end
  return out
end
local function get(id)
  if type(id)~='string' or #id<1 or #id>128 then fail('blueprint id required') end
  local d=catalog()[id]
  if not d then fail('unknown blueprint id') end
  return d
end
function M.run(c,p)
  if not c or not c.valid or c.type~='character' then fail('character unavailable') end
  if type(p)~='table' then fail('blueprint parameters required') end
  local operation=p.operation
  if operation=='capture' then
    check_area(p.area)
    if type(p.id)~='string' or #p.id~=32 or not p.id:match('^%x+$') then fail('host deterministic 32-hex capture id required') end
    if catalog()[p.id] then
      local prior=catalog()[p.id]
      return {id=prior.id,count=prior.count,entities=clone(prior.entities),surface=prior.surface}
    end
    if type(p.anchor)~='table' or not finite(p.anchor.x) or not finite(p.anchor.y) or p.anchor.x%1~=0 or p.anchor.y%1~=0 then fail('explicit integer-tile anchor required') end
    if p.surface~=nil and p.surface~=c.surface.name then fail('capture restricted to character current surface') end
    local a=p.area; local s,f=c.surface,c.force
    if p.anchor.x<a.left_top_x or p.anchor.x>a.right_bottom_x or p.anchor.y<a.left_top_y or p.anchor.y>a.right_bottom_y then fail('capture anchor must lie within explicit bounds') end
    for _,point in ipairs({{a.left_top_x,a.left_top_y},{a.left_top_x,a.right_bottom_y},{a.right_bottom_x,a.left_top_y},{a.right_bottom_x,a.right_bottom_y}}) do
      if (point[1]-c.position.x)^2+(point[2]-c.position.y)^2>MAX_DISTANCE^2 then fail('capture area exceeds 256-tile character distance bound') end
    end
    if not charted_area(f,s,a.left_top_x,a.left_top_y,a.right_bottom_x,a.right_bottom_y) then fail('capture area is not fully charted by shared force') end
    -- Avoid silent capture truncation and foreign-force metadata.
    local found=s.find_entities_filtered{area={{a.left_top_x,a.left_top_y},{a.right_bottom_x,a.right_bottom_y}},force=f,limit=MAX_ENTITIES+1}
    if #found<1 or #found>MAX_ENTITIES then fail('capture requires 1..256 shared-force entities') end
    local inv,bp=stack_new()
    local ok,mapping=pcall(function() return bp.create_blueprint{surface=s,force=f,area={{a.left_top_x,a.left_top_y},{a.right_bottom_x,a.right_bottom_y}},include_entities=true,include_modules=true,include_station_names=true,include_trains=false,include_fuel=true} end)
    if not ok then inv.destroy(); fail('native capture failed: '..tostring(mapping)) end
    local rows=bp.get_blueprint_entities() or {}
    if #rows<1 or #rows>MAX_ENTITIES then inv.destroy(); fail('native blueprint entity count unsupported') end
    -- Native records are blueprint-origin-relative. Use the returned source-index
    -- map, not entity enumeration/order assumptions, to normalize to the requested anchor.
    local by_number={}; for _,row in ipairs(rows) do
      if type(row.entity_number)~='number' or by_number[row.entity_number] then inv.destroy(); fail('native capture entity numbers are invalid') end
      by_number[row.entity_number]=row
    end
    local mapped=0
    for index,source in pairs(mapping or {}) do
      local row=by_number[index]
      if not row or not source or not source.valid or not source.position then inv.destroy(); fail('native capture source mapping incomplete') end
      row.position={x=source.position.x-p.anchor.x,y=source.position.y-p.anchor.y}
      mapped=mapped+1
    end
    if mapped~=#rows then inv.destroy(); fail('native capture omitted source mapping; refusing lossy definition') end
    -- Preserve the unmodified native export for future placement work. Native
    -- build_blueprint recenters independently of these inspection coordinates;
    -- stamping must remain unavailable until that anchor transform is verified.
    local serialized,native=pcall(function() return bp.export_stack() end)
    inv.destroy()
    if not serialized then fail('native blueprint normalization failed: '..tostring(native)) end
    if #native>65536 or #helpers.table_to_json(rows)>65536 then fail('blueprint metadata exceeds 64 KiB limit') end
    local cat=catalog()
    local count=0; for _ in pairs(cat) do count=count+1 end
    if not cat[p.id] and count>=MAX_DEFS then fail('blueprint catalog full (32 definitions)') end
    local definition={id=p.id,entities=rows,native=native,count=#rows,captured_tick=game.tick,surface=s.name,anchor={x=p.anchor.x,y=p.anchor.y}}
    cat[p.id]=definition
    return {id=p.id,count=#rows,entities=clone(rows),surface=s.name}
  elseif operation=='inspect' then
    local d=get(p.id)
    return {id=d.id,count=d.count,entities=clone(d.entities),surface=d.surface,captured_tick=d.captured_tick}
  elseif operation=='preview' then
    local d=get(p.id); local rows=transform(d.entities,p.anchor,p.rotation or 0)
    if p.anchor.x%1~=0 or p.anchor.y%1~=0 then fail('preview anchor must use integer tile coordinates') end
    local s,f=c.surface,c.force
    local blocked,checks={},{}
    local bounds={left_top={x=math.huge,y=math.huge},right_bottom={x=-math.huge,y=-math.huge}}
    -- Conservative, read-only footprint checks. Existing matches are reported
    -- blocked too; no settings comparison or blueprint pasting is performed.
    for i,row in ipairs(rows) do
      local x,y=row.position.x,row.position.y
      local reason
      bounds.left_top.x=math.min(bounds.left_top.x,x); bounds.left_top.y=math.min(bounds.left_top.y,y)
      bounds.right_bottom.x=math.max(bounds.right_bottom.x,x); bounds.right_bottom.y=math.max(bounds.right_bottom.y,y)
      if (x-c.position.x)^2+(y-c.position.y)^2>MAX_DISTANCE^2 then reason='target exceeds 256-tile reach bound' end
      local proto=prototypes.entity[row.name]
      if not proto or not proto.collision_box or not proto.items_to_place_this or #proto.items_to_place_this==0 then reason='unsupported placeable prototype'
      elseif proto.type:find('rail') or proto.type=='locomotive' or proto.type:find('wagon') or proto.type=='car' or proto.type=='spider-vehicle' then reason='rail-grid and vehicle blueprints are not supported' end
      if not reason then
        local b=proto.collision_box
        local radius=math.sqrt(math.max(math.abs(b.left_top.x),math.abs(b.right_bottom.x))^2+math.max(math.abs(b.left_top.y),math.abs(b.right_bottom.y))^2)
        bounds.left_top.x=math.min(bounds.left_top.x,x-radius); bounds.left_top.y=math.min(bounds.left_top.y,y-radius)
        bounds.right_bottom.x=math.max(bounds.right_bottom.x,x+radius); bounds.right_bottom.y=math.max(bounds.right_bottom.y,y+radius)
        if not charted_area(f,s,x-radius,y-radius,x+radius,y+radius) then reason='target footprint is not charted by shared force' end
        local near=s.find_entities_filtered{area={{x-radius,y-radius},{x+radius,y+radius}},limit=4097}
        if #near>4096 then reason='collision scan truncated' end
        for _,e in pairs(near) do if e.valid then
          local box=e.bounding_box
          if box and box.left_top.x<x+radius and box.right_bottom.x>x-radius and box.left_top.y<y+radius and box.right_bottom.y>y-radius then
            reason='existing object or ghost in footprint; preserved'; break
          end
        end end
        if not reason and not s.can_place_entity{name=row.name,position={x=x,y=y},direction=row.direction or 0,force=f,quality=row.quality or 'normal',build_check_type=defines.build_check_type.manual} then reason='manual placement blocked' end
      end
      checks[i]={index=i,status=reason and 'blocked' or 'placeable',error=reason,position=row.position}
      if reason then blocked[#blocked+1]={index=i,error=reason} end
    end
    return {id=d.id,count=#rows,rotation=p.rotation or 0,preview_kind='geometric',entities=rows,
      bounds=bounds,checks=checks,blocked=#blocked,placeable=#rows-#blocked}
  end
  fail('operation must be capture, inspect, or preview')
end
return M
