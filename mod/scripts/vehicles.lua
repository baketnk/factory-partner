-- Physical car controls: no teleportation, speed/orientation writes or path cheats.
local M = {}
local hazard, obstacle
local CRUISE_SPEED, OVERSPEED = 0.12, 0.20 -- tiles/tick; normal braking, never velocity writes
local function distance(a,b) return ((a.x-b.x)^2+(a.y-b.y)^2)^0.5 end
function M.describe(v)
  if not v or not v.valid or (v.type ~= "car" and v.type ~= "locomotive") then return nil end
  local driver = v.get_driver()
  local passenger = v.type == "car" and v.get_passenger() or nil
  local result = {name=v.name, type=v.type, unit_number=v.unit_number, position={x=v.position.x,y=v.position.y},
    surface=v.surface.name, health=v.health, speed=v.speed, orientation=v.orientation,
    driver_occupied=driver ~= nil, passenger_occupied=passenger ~= nil}
  if v.type == "car" then
    local burner, fuel = v.burner, v.get_fuel_inventory()
    result.fuel = fuel and fuel.get_contents() or {}
    result.remaining_burning_fuel = burner and burner.remaining_burning_fuel or 0
  end
  return result
end
local function driven(c)
  local v = c.vehicle
  if not v or not v.valid or v.type ~= "car" or v.get_driver() ~= c then error("you must be the driver of a car") end
  if v.force ~= c.force then error("vehicle must belong to your force") end
  return v
end
function M.stop(c, controlled_vehicle)
  local v = controlled_vehicle or (c and c.valid and c.vehicle)
  -- A dead/ejected actor may no longer expose its car. Brake the task's car
  -- if empty, but never overwrite a replacement human driver's inputs.
  if v and v.valid and v.type == "car" then
    local driver = v.get_driver()
    if (c and c.valid and driver == c) or (controlled_vehicle and not driver) then
      v.riding_state = {acceleration=defines.riding.acceleration.braking,direction=defines.riding.direction.straight}
    end
  end
end
function M.check(c,p,target)
  if p.action == "enter_vehicle" then
    if c.vehicle then error("already in a vehicle") end
    if not target or (target.type ~= "car" and target.type ~= "locomotive") then error("target must be a car or locomotive") end
    if target.force ~= c.force then error("vehicle must belong to your force") end
    if target.type == "locomotive" then
      if p.seat and p.seat ~= "driver" then error("locomotive has no passenger seat; select its sole driver seat") end
      if target.get_driver() then error("driver seat is occupied") end
    else
      local seat = p.seat or "driver"
      if seat ~= "driver" and seat ~= "passenger" then error("seat must be driver or passenger") end
      if seat == "passenger" and target.get_passenger() then error("passenger seat is occupied") end
      if seat == "driver" and target.get_driver() then error("driver seat is occupied") end
      if seat == "driver" and target.get_passenger() then error("passenger seat is occupied; solo driving only") end
    end
    if math.abs(target.speed) > 0.001 then error("vehicle must be stationary") end
    return target
  end
  local v = c.vehicle
  if p.action == "exit_vehicle" then
    if not v or not v.valid or (v.type ~= "car" and v.type ~= "locomotive") then error("you must be in a car or locomotive") end
    if v.force ~= c.force then error("vehicle must belong to your force") end
    if math.abs(v.speed) > 0.001 then error("wait for the vehicle to stop before exiting") end
    return v
  end
  v = driven(c)
  if v.get_passenger() then error("passenger seat is occupied; solo driving only") end
  local seconds = p.seconds or 10
  if type(seconds) ~= "number" or seconds ~= seconds or seconds < 0.1 or seconds > 10 then error("drive_to seconds must be 0.1–10") end
  if distance(v.position,p) > 64 then error("drive destination exceeds 64 tiles; use short clear-route waypoints") end
  local fuel = v.get_fuel_inventory()
  if v.burner and v.burner.remaining_burning_fuel <= 0 and (not fuel or fuel.is_empty()) then error("car has no fuel") end
  if math.abs(v.speed) > OVERSPEED then error("car speed exceeds safe waypoint control; brake first") end
  local unsafe = hazard(c,v) or obstacle(c,v)
  if unsafe then error(unsafe) end
  return v, seconds
end
function M.enter(c,v,p)
  p = p or {}
  if v.type == "car" and (p.seat or "driver") == "passenger" then
    v.set_passenger(c)
    if v.get_passenger() ~= c or c.vehicle ~= v then error("could not enter passenger seat") end
  else
    -- Locomotives expose only a driver seat in Factorio 2.1.22. This only
    -- boards/exits; the executor never applies train controls.
    v.set_driver(c)
    if v.get_driver() ~= c or c.vehicle ~= v then error("could not enter vehicle seat") end
  end
  M.stop(c)
end
function M.exit(c,v)
  -- The engine chooses an ordinary collision-safe dismount location.
  c.driving = false
  if c.vehicle then error("could not exit vehicle; dismount space may be blocked") end
end
hazard = function(c,v)
  local enemies = v.surface.find_entities_filtered{position=v.position,radius=24,limit=129,type={"unit","turret","unit-spawner"}}
  if #enemies >= 129 then return "hostile scan saturated" end
  for _, e in pairs(enemies) do
    if e.valid and e.force ~= c.force and not c.force.get_friend(e.force) and not c.force.get_cease_fire(e.force) then
      return "nearby hostile " .. e.name
    end
  end
end
-- Conservative near-field corridor over the car's actual heading; steering is
-- not route planning. Tiles/water and unlisted mod obstacles still rely on the
-- engine collision rules and the damage/stall watchdog below.
obstacle = function(c,v)
  local length = 2 + math.abs(v.speed)*40
  local dx,dy = math.sin(v.orientation*2*math.pi), -math.cos(v.orientation*2*math.pi)
  local entities = v.surface.find_entities_filtered{position=v.position,radius=length+3,limit=128,
    type={"tree","simple-entity","cliff","wall","gate","furnace","assembling-machine","container","logistic-container","lab","mining-drill","car","character","electric-pole"}}
  if #entities >= 128 then return "obstacle scan saturated" end
  for _, e in pairs(entities) do
    if e.valid and e ~= c and e ~= v then
      local ex,ey = e.position.x-v.position.x,e.position.y-v.position.y
      local along, across = ex*dx+ey*dy, math.abs(ex*dy-ey*dx)
      local box = e.bounding_box
      local radius = math.max(box.right_bottom.x-box.left_top.x,box.right_bottom.y-box.left_top.y)/2
      if along > 0 and along < length+radius and across < 1+radius then return "obstacle ahead: " .. e.name end
    end
  end
end
function M.start(c,p,task)
  local v, seconds = M.check(c,p)
  task.vehicle, task.goal = v, {x=p.x,y=p.y}
  task.deadline = game.tick + math.ceil(seconds*60)
  task.last_position, task.last_progress_tick = {x=v.position.x,y=v.position.y}, game.tick
  task.vehicle_health, task.phase = v.health, "driving"
end
function M.tick(c,task,tick)
  local v = c.vehicle
  if not v or not v.valid or v ~= task.vehicle or v.get_driver() ~= c then return "failed", "driver or vehicle changed" end
  if v.get_passenger() then return "failed", "passenger entered; solo driving only; braking" end
  if math.abs(v.speed) > OVERSPEED then return "failed", "car exceeded safe waypoint speed; braking" end
  local threat = hazard(c,v)
  if threat then return "failed", threat end
  if v.health < task.vehicle_health then return "failed", "vehicle took damage; braking" end
  local blocked = obstacle(c,v)
  if blocked then return "failed", blocked .. "; braking" end
  local d, speed = distance(v.position,task.goal), math.abs(v.speed)
  if d <= 2 then
    M.stop(c)
    task.phase = "braking"
    if speed <= 0.001 then return "completed", "arrived within 2 tiles and stopped" end
    return
  end
  local desired = (math.atan2(task.goal.x-v.position.x, -(task.goal.y-v.position.y))/(2*math.pi)) % 1
  local delta = (desired-v.orientation+0.5)%1-0.5
  -- Steer using the engine's normal turn rate. Brake while sharply misaligned,
  -- near the goal or above a deliberately modest cruise speed (tiles/tick).
  local braking = (math.abs(delta)>0.12 and speed>0.025) or speed>CRUISE_SPEED or d<2+speed*40
  v.riding_state = {acceleration=braking and defines.riding.acceleration.braking or defines.riding.acceleration.accelerating,
    direction=math.abs(delta)<0.008 and defines.riding.direction.straight or delta>0 and defines.riding.direction.right or defines.riding.direction.left}
  if tick-task.last_progress_tick>=120 then
    if distance(v.position,task.last_position)<0.25 then return "failed", "vehicle blocked or unable to turn; braking" end
    task.last_position,task.last_progress_tick = {x=v.position.x,y=v.position.y},tick
  end
end
return M
