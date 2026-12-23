-- Shared views render automatically on a connected co-op client, never headless.
-- Exact API: Factorio 2.1.22 LuaGameScript.take_screenshot / LuaHelpers.write_file.
local M = {}
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<=1000000 end
local function validate(surface,force,x,y,width)
  if not finite(x) or not finite(y) then error('finite view center required') end
  if not finite(width) or width<16 or width>128 then error('width_tiles must be 16–128') end
  local half=width/2
  -- Require current visibility too: rendering stale charted terrain would expose
  -- current entities behind fog. Never chart/generate terrain for a screenshot.
  for cx=math.floor((x-half)/32),math.floor((x+half)/32) do
    for cy=math.floor((y-half)/32),math.floor((y+half)/32) do
      if not force.is_chunk_charted(surface,{x=cx,y=cy}) or not force.is_chunk_visible(surface,{x=cx,y=cy}) then
        error('view includes unrevealed or fog-covered chunks; request a smaller visible area')
      end
    end
  end
  return {left_top={x=x-half,y=y-half},right_bottom={x=x+half,y=y+half}}
end
local function state() return storage.ai_player end
local try_capture
local function write_manifest(v,player)
  -- This is an API invocation, not client file-created confirmation. There is
  -- no completion callback in 2.1.22 for either screenshot or write_file.
  v.metadata_scheduled_tick=game.tick
  v.metadata_error=nil; v.metadata_error_tick=nil
  local ok,err=pcall(function()
    helpers.write_file(v.relative_path:gsub('%.png$','.json'),helpers.table_to_json(v),false,player.index)
  end)
  if not ok then
    v.metadata_scheduled_tick=nil
    v.metadata_error=tostring(err):sub(1,500)
    v.metadata_error_tick=game.tick
  else
    v.metadata_error=nil; v.metadata_error_tick=nil
  end
  return ok
end
function M.current()
  local v=state().view
  if not v then return nil end
  local result={}
  for k,value in pairs(v) do result[k]=value end
  result.request_age_ticks=math.max(0,game.tick-(v.request_tick or v.scheduled_tick or game.tick))
  if v.scheduled_tick then result.capture_age_ticks=math.max(0,game.tick-v.scheduled_tick) end
  return result
end
function M.request(p)
  local s=state()
  if p.view_id then
    if not s.view or s.view.view_id~=p.view_id then error('unknown view request') end
    try_capture()
    return M.current()
  end
  if s.view and s.view.status~='ready' and game.tick-s.view.request_tick<3600 then
    try_capture()
    return M.current()
  end
  if s.view_last_tick and game.tick-s.view_last_tick<600 then error('view request cooldown: 10 game seconds') end
  local c=AICharacter.get_character()
  if not c then error('character required') end
  local surface=p.surface and game.surfaces[p.surface] or c.surface
  if not surface then error('unknown surface') end
  local x,y=p.center_x or c.position.x,p.center_y or c.position.y
  local width=p.width_tiles or 64
  local bounds=validate(surface,c.force,x,y,width)
  if type(p.id)~='string' or not p.id:match('^[a-f0-9]+$') or #p.id~=32 then error('invalid view identity') end
  if type(p.purpose)~='string' or #p.purpose<1 or #p.purpose>500 then error('purpose must contain 1–500 bytes') end
  s.view={view_id=p.id,world_id=s.world_id,status='pending',automatic_capture=true,request_tick=game.tick,surface=surface.name,
    center={x=x,y=y},width_tiles=width,bounds=bounds,pixel_width=1024,pixel_height=1024,purpose=p.purpose}
  s.view_last_tick=game.tick
  try_capture()
  if s.view.status=='pending' then
    game.print('[Partner] View queued for a connected co-player. [gps='..x..','..y..','..surface.name..']')
  end
  return M.current()
end
function M.share(player,here)
  local s=state()
  if not s.enabled or not s.world_id then error('start Partner before sharing a view') end
  if not player or not player.connected or player.force~=AICharacter.get_force() then error('shared-force player required') end
  if s.view_capture_tick and game.tick-s.view_capture_tick<600 then error('view capture cooldown: 10 game seconds') end
  local v=s.view
  if here or not v or v.status~='pending' then
    -- IDs contain no filesystem components or user-provided path text.
    local id=string.format('%032x',game.tick)
    local bounds=validate(player.surface,player.force,player.position.x,player.position.y,64)
    v={view_id=id,world_id=s.world_id,status='pending',automatic_capture=false,request_tick=game.tick,surface=player.surface.name,
      center={x=player.position.x,y=player.position.y},width_tiles=64,bounds=bounds,pixel_width=1024,pixel_height=1024,purpose='Co-player shared area'}
  end
  local surface=game.surfaces[v.surface]
  validate(surface,player.force,v.center.x,v.center.y,v.width_tiles)
  local stem='partner-views/'..s.world_id..'-'..v.view_id
  game.take_screenshot{by_player=player,player=player,surface=surface,position=v.center,
    resolution={1024,1024},zoom=1024/(32*v.width_tiles),path=stem..'.png',show_gui=false,
    show_entity_info=true,force_render=true}
  -- scheduled_tick is not a promise about the exact rendered frame on a client
  -- catching up. The image is ready only when the bridge validates the PNG.
  v.status='awaiting_image'; v.scheduled_tick=game.tick; v.shared_by=player.name
  v.relative_path=stem..'.png'
  v.renderer_index=player.index
  v.capture_wait_reason=nil; v.capture_error=nil; v.capture_error_tick=nil
  s.view,s.view_capture_tick=v,game.tick
  write_manifest(v,player)
  player.print('[Partner] Sharing this view.')
  return v
end
try_capture=function()
  local s=state()
  local v=s.view
  if not v then return v end
  if v.status=='awaiting_image' and v.metadata_error then
    -- Retry only the manifest API, not the screenshot. Keep the same scheduled
    -- tick so a delayed PNG remains valid; never reschedule on file absence.
    for _,player in pairs(game.connected_players or {}) do
      if player.connected and player.index==v.renderer_index then
        write_manifest(v,player)
        break
      end
    end
    return v
  end
  if v.status~='pending' then return v end
  v.capture_attempt_tick=game.tick
  local force=AICharacter.get_force()
  if not force then v.capture_wait_reason='shared_force_unavailable'; return v end
  local chosen
  for _,player in pairs(game.connected_players or {}) do
    if player.connected and player.force==force and (not chosen or player.index<chosen.index) then chosen=player end
  end
  if not chosen then v.capture_wait_reason='no_connected_renderer'; return v end
  v.automatic_capture=true
  local ok,result=pcall(M.share,chosen,false)
  if not ok then
    -- Keep the request for retry after connection/cooldown/visibility changes.
    v.capture_error=tostring(result):sub(1,500)
    v.capture_error_tick=game.tick
    v.capture_wait_reason='capture_api_or_visibility_rejected'
    return v
  end
  v.capture_error=nil; v.capture_error_tick=nil; v.capture_wait_reason=nil
  return result
end
function M.tick()
  local s=state()
  -- One bounded attempt per invocation (control.lua calls this once/second).
  -- Reconnects after 60 seconds can recover a still-current pending request;
  -- a new request may still replace it after the original coalescing window.
  if s and s.enabled and s.view then try_capture() end
end
return M
