-- Offline test harness for Human AI.
-- Mocks the parts of the CSP Lua API the app uses, simulates a simple race (a 2 km track with
-- three corners, cars with a crude version of AC's own AI), runs the app on it and checks results.
-- This catches Lua errors, bad values sent to the game and logic bugs. It is a rough model:
-- it can't tell how AC's real AI reacts to the app, only that the app asks for sensible things.

local APP = APP_PATH
local ONLY = ONLY_SCENARIO or ''

-- vectors and colors -----------------------------------------------------------
local vmt = {}
vmt.__index = vmt
vmt.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
function vec3(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, vmt) end
function vec2(x, y) return { x = x or 0, y = y or 0 } end
function rgbm(r, g, b, m) return { r = r, g = g, b = b, mult = m } end

local function finite(v) return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge end

-- world ------------------------------------------------------------------------
local W  -- current world, rebuilt per scenario

local TRACK_L = 2000
local CORNERS = { { apex = 350, dir = -1 }, { apex = 950, dir = 1 }, { apex = 1550, dir = 1 } }
local V_APEX = 24

local function fwd(a, b)  -- forward distance from a to b along the loop, 0..L
  return (b - a) % TRACK_L
end
local function signedWrap(x)
  x = x % TRACK_L
  if x > TRACK_L / 2 then x = x - TRACK_L end
  return x
end

local function lineBias(s)  -- where the racing line sits relative to the track centre
  local b = 0
  for _, c in ipairs(CORNERS) do
    local d = math.abs(signedWrap(s - c.apex))
    b = b + c.dir * 4 * math.max(0, 1 - d / 100)
  end
  return b
end

local function sidesAt(s)  -- distance from the racing line to the left and right edge
  local b = lineBias(s)
  return 6 + b, 6 - b
end

local function allowedSpeed(s)
  local v = 1e9
  for _, c in ipairs(CORNERS) do
    local d = fwd(s, c.apex)
    if d > TRACK_L - 30 then d = 0 end  -- just past the apex
    v = math.min(v, math.sqrt(V_APEX * V_APEX + 2 * 8 * math.max(0, d - 10)))
  end
  return v
end

-- mocked CSP API -----------------------------------------------------------------
local function check(cond, msg) if not cond then error(msg, 2) end end

local function physCall(name, i, ...)
  check(type(i) == 'number' and i >= 0 and i < W.n, name .. ': bad car index ' .. tostring(i))
  local args = { ... }
  for k = 1, select('#', ...) do
    local a = args[k]
    if type(a) == 'number' then check(finite(a), name .. ': non-finite value for car ' .. i) end
  end
  W.touched[i] = true
  W.calls[name] = (W.calls[name] or 0) + 1
  return W.cars[i]
end

physics = {
  allowed = function() return true end,
  setAILevel = function(i, v) physCall('setAILevel', i, v).ctrlLevel = v end,
  setAIAggression = function(i, v) check(v >= 0 and v <= 1, 'aggression out of range'); physCall('setAIAggression', i, v).ctrlAggr = v end,
  setAICaution = function(i, v) check(v >= 0 and v <= 16, 'caution out of range'); physCall('setAICaution', i, v).ctrlCaution = v end,
  setAIThrottleLimit = function(i, v) check(v >= 0 and v <= 1, 'throttle limit out of range'); physCall('setAIThrottleLimit', i, v).ctrlThrottle = v end,
  setAIStopCounter = function(i, t) physCall('setAIStopCounter', i, t).stopCounter = t end,
  setAISplineOffset = function(i, o, aw) local c = physCall('setAISplineOffset', i, o); check(o == 0, 'only 0 expected'); c.ctrlOffset = nil end,
  setAISplineAbsoluteOffset = function(i, o, aw) physCall('setAISplineAbsoluteOffset', i, o).ctrlOffset = o end,
  setAIBrakeHint = function(i, v) check(v > 0.5 and v < 1.5, 'brake hint out of range: ' .. v); physCall('setAIBrakeHint', i, v).ctrlBrake = v end,
  setAIBrakeMistake = function(i, t) physCall('setAIBrakeMistake', i, t).mistakeT = t end,
  setAITractionMistake = function(i, t, sev) physCall('setAITractionMistake', i, t, sev).mistakeT = t end,
  setAIPitStopRequest = function(i, v)
    local c = physCall('setAIPitStopRequest', i)
    check(v == true, 'only pit requests expected, never blocking AC\'s own stops')
    c.isRequestingPitStop, c.isAIGoingToPits = true, true
    W.pitRequests[#W.pitRequests + 1] = { car = i, t = W.sim.time }
  end,
}

ac = {
  SessionType = { Undefined = 0, Practice = 1, Qualify = 2, Race = 3, Hotlap = 4 },
  storage = function(layout, prefix)
    local t = {}
    for k, v in pairs(layout) do t[k] = v end
    for k, v in pairs(W.cfg or {}) do t[k] = v end
    W.cfgTable = t
    return t
  end,
  getSim = function() return W.sim end,
  getSession = function(idx)
    return { laps = W.laps or 0, isTimedRace = W.minutes ~= nil, durationMinutes = W.minutes or 0 }
  end,
  getCar = function(i) return W.cars[i] end,
  getDriverName = function(i) return W.cars[i] and W.cars[i].name end,
  worldCoordinateToTrack = function(pos)
    local l, r = sidesAt(pos.z)
    local x = pos.x < 0 and pos.x / l or pos.x / r
    return vec3(x, 0, pos.z / TRACK_L)
  end,
  getTrackAISplineSides = function(p) local l, r = sidesAt((p % 1) * TRACK_L); return vec2(l, r) end,
  getTrackUpcomingTurn = function(i)
    local car = W.cars[i]
    local s = car.s % TRACK_L
    local best, dir = 1e9, 0
    for _, c in ipairs(CORNERS) do
      local d = fwd(s, c.apex - 60)
      local inCorner = fwd(c.apex - 60, s) < 80
      if not inCorner and d < best then best, dir = d, c.dir end
    end
    return vec2(best, 90 * dir)
  end,
  INIConfig = { carData = function(i, f) return { get = function(self, s, k, d) return d end } end },
  FolderID = { ACDocuments = 3 },
  getFolder = function(id) return 'DOCS' end,
}

io = io or {}
io.saveAsync = function(name, data) check(type(data) == 'string', 'saveAsync needs a string'); W.saved[name] = data end

local uiStub = {
  slider = function(label, v) return v, false end,
  checkbox = function() return false end,
  button = function() return false end,
  itemHovered = function() return true end,
  setTooltip = function(t) check(type(t) == 'string', 'tooltip must be a string'); W.tooltips = W.tooltips + 1 end,
  text = function(t) check(type(t) == 'string', 'ui.text needs a string') end,
  textWrapped = function(t) check(type(t) == 'string', 'ui.textWrapped needs a string') end,
  textColored = function(t, c) check(type(t) == 'string' and type(c) == 'table', 'ui.textColored needs text and color') end,
  tabBar = function(id, fn) fn() end,
  tabItem = function(label, fn) fn() end,
}
ui = setmetatable(uiStub, { __index = function() return function() end end })

render = {
  debugText = function(pos, text, col, scale)
    check(type(pos) == 'table' and finite(pos.x) and finite(pos.y) and finite(pos.z), 'debugText: bad position')
    check(type(text) == 'string', 'debugText: text must be a string')
    W.labels = W.labels + 1
  end,
}

-- car model ------------------------------------------------------------------------
local function newCar(i, spec)
  local car = {
    index = i, name = spec.name or ('Driver ' .. i),
    s = spec.s or 0, lat = spec.lat or 0, v = spec.v or 0,
    vmax = spec.vmax or 60, level = spec.level or 0.9,
    player = spec.player or false, stop = spec.stop or false, pitSpeed = spec.pitSpeed, releaseAt = spec.releaseAt, exitS = spec.exitS,
    ctrlThrottle = 1, stopCounter = 0, ctrlCaution = 1,
    -- fields the app reads
    isActive = true, isRetired = false, isInPitlane = spec.pit or false, isInPit = spec.pit or false,
    isAIControlled = spec.autopilot or not spec.player, isUserControlled = spec.player and not spec.autopilot or false,
    isAIGoingToPits = spec.pitSpeed ~= nil, isRequestingPitStop = false,
    aabbSize = vec3(1.9, 1.3, 4.5),
    aiLevel = spec.player and -1 or (spec.level or 0.9), aiAggression = spec.player and -1 or 0.5,
    collidedWith = -1, gas = 0, brake = 0, racePosition = i + 1, lapCount = 0,
  }
  return car
end

local function updateCarFields(car)
  local sp = car.s % TRACK_L
  car.splinePosition = sp / TRACK_L
  car.lapCount = math.max(0, math.floor(car.s / TRACK_L))
  car.position = vec3(car.lat, 0, sp)
  car.speedKmh = car.v * 3.6
end

local function stepCars(dt)
  for i = 0, W.n - 1 do
    local car = W.cars[i]
    local level = car.ctrlLevel or car.level
    local target = math.min(car.vmax * level, allowedSpeed(car.s % TRACK_L))
    if car.isAIGoingToPits and not car.pitSpeed and not car.isInPitlane and (car.s % TRACK_L) > TRACK_L - 60 then
      car.isInPitlane, car.isInPit, car.pitTimer = true, true, 12
      W.pitVisits[#W.pitVisits + 1] = { car = i, lap = car.lapCount + 1, t = W.sim.time }
    end
    if car.releaseAt and W.sim.time >= car.releaseAt then
      car.releaseAt = nil
      car.isInPitlane, car.isInPit = false, false
      car.v, car.lat = W_exitV or 22, 4
      car.s = math.floor(car.s / TRACK_L) * TRACK_L + (car.exitS or 120)
    end
    if car.pitTimer then
      car.pitTimer = car.pitTimer - dt
      if car.pitTimer <= 0 then
        car.pitTimer = nil
        car.isInPitlane, car.isInPit, car.isRequestingPitStop, car.isAIGoingToPits = false, false, false, false
        car.s = math.floor(car.s / TRACK_L + 1) * TRACK_L + 20
        car.v = 15
        if car.damage then car.damage = { [0] = 0, 0, 0, 0, 0 } end
      end
    end
    if car.stop or car.isInPitlane then target = 0 end
    if car.pitSpeed then target = math.min(target, car.pitSpeed) end
    -- crude stand-in for AC's own awareness: match the speed of a car just ahead in the same lane
    for j = 0, W.n - 1 do
      local o = W.cars[j]
      if j ~= i and not o.isInPitlane then
        local d = signedWrap(o.s - car.s)
        if d > 0 and d < 10 * car.ctrlCaution and math.abs(o.lat - car.lat) < 2.2 then
          target = math.min(target, o.v)
        end
      end
    end
    local accel
    if car.stopCounter > 0 then
      car.stopCounter = car.stopCounter - dt
      accel = -9
    elseif car.v < target then
      accel = 4 * (car.player and 1 or car.ctrlThrottle)
    else
      accel = -math.min(9, (car.v - target) / dt)
    end
    car.gas = accel > 0 and 1 or 0
    car.brake = accel < -1 and 1 or 0
    car.v = math.max(0, car.v + accel * dt)
    car.s = car.s + car.v * dt
    -- lateral: the app's line if it set one, otherwise the racing line
    local l, r = sidesAt(car.s % TRACK_L)
    local latTarget = car.player and (car.playerLat or 0) or (car.ctrlOffset or 0)
    local dl = latTarget - car.lat
    car.lat = car.lat + math.max(-3 * dt, math.min(3 * dt, dl))
    car.lat = math.max(-l + 1, math.min(r - 1, car.lat))
    car.collidedWith = -1
  end
  -- contacts
  for i = 0, W.n - 1 do
    for j = i + 1, W.n - 1 do
      local a, b = W.cars[i], W.cars[j]
      local d = signedWrap(b.s - a.s)
      if a.isInPitlane or b.isInPitlane then d = 1e9 end
      local key = i .. '-' .. j
      if math.abs(d) < 4.5 and math.abs(a.lat - b.lat) < 1.9 then
        if not W.inContact[key] then
          W.contacts = W.contacts + 1
          local function pl(c) local x = W.hook and W.hook.cars and W.hook.cars()[c.index]; return x and (x.plan .. (x.liftWhy and ('/' .. x.liftWhy) or '')) or (c.player and 'player' or '-') end
          W.contactLog[#W.contactLog + 1] = string.format('t=%.1f %s (s=%.0f lat=%+.1f v=%.1f %s) / %s (s=%.0f lat=%+.1f v=%.1f %s)', W.sim.time,
            a.name, a.s % TRACK_L, a.lat, a.v, pl(a), b.name, b.s % TRACK_L, b.lat, b.v, pl(b))
        end
        W.inContact[key] = true
        a.collidedWith, b.collidedWith = j + 1, i + 1
        local back, front = a, b
        if d < 0 then back, front = b, a end
        back.v = math.min(back.v, front.v)
        back.s = front.s - 4.5
      else
        W.inContact[key] = nil
      end
    end
  end
  -- race order
  local order = {}
  for i = 0, W.n - 1 do order[#order + 1] = W.cars[i] end
  table.sort(order, function(x, y) return x.s > y.s end)
  for k, car in ipairs(order) do car.racePosition = k end
  for i = 0, W.n - 1 do updateCarFields(W.cars[i]) end
end

-- world setup and running ------------------------------------------------------------
local function newWorld(specs, opts)
  opts = opts or {}
  W = {
    n = #specs, cars = {}, touched = {}, calls = {}, contacts = 0, contactLog = {}, inContact = {},
    labels = 0, tooltips = 0, cfg = opts.cfg, saved = {}, pitRequests = {}, pitVisits = {},
    laps = opts.laps, minutes = opts.minutes,
    sim = {
      carsCount = #specs, isOnlineRace = false, isReplayActive = false, isPaused = false,
      raceSessionType = opts.session or 3, isSessionStarted = false, currentSessionIndex = 0,
      trackLengthM = TRACK_L, rainWetness = opts.wet or 0, rainWater = opts.wet or 0, time = 0,
    },
    startAt = opts.startAt or 1,
  }
  for k, spec in ipairs(specs) do
    W.cars[k - 1] = newCar(k - 1, spec)
    updateCarFields(W.cars[k - 1])
  end
  __HUMANAI_TEST = {}
  script = {}
  local chunk = assert(loadfile(APP))
  chunk()
  W.hook = __HUMANAI_TEST
  return W
end

local function run(seconds, dt, each)
  dt = dt or 0.05
  local steps = math.floor(seconds / dt + 0.5)
  for k = 1, steps do
    W.sim.time = W.sim.time + dt
    if W.sim.time >= W.startAt then W.sim.isSessionStarted = true end
    script.update(dt)
    if W.sim.isSessionStarted then stepCars(dt) end
    if each then each(k * dt) end
  end
end

local function appCars() return W.hook.cars() end

-- race metrics: AI distance covered and position swaps between AI cars
local function raceMetrics()
  local dist = 0
  for i = 1, W.n - 1 do dist = dist + W.cars[i].s end
  return dist / (W.n - 1)
end
local function countPasses(prevOrder)
  local order = {}
  for i = 0, W.n - 1 do order[i] = W.cars[i].racePosition end
  local swaps = 0
  if prevOrder then
    for i = 1, W.n - 1 do if order[i] < prevOrder[i] then swaps = swaps + (prevOrder[i] - order[i]) end end
  end
  return order, swaps
end

-- scenarios ----------------------------------------------------------------------------
local results, failures = {}, 0
local function scenario(name, fn)
  if ONLY ~= '' and ONLY ~= name then return end
  local ok, err = pcall(fn)
  if ok then
    print(string.format('PASS  %s', name))
  else
    failures = failures + 1
    print(string.format('FAIL  %s\n      %s', name, tostring(err)))
  end
end

local function gridSpecs(n, playerSlot)
  local names = { 'Jean Ogier (93%)', 'Russell Gill (89%)', 'Eleonora Gecchele (87%)', 'Maximilian Koch (90%)',
    'Dani Marti (92%)', 'Jorgen Thunstrom (91%)', 'Andreas Aasen (88%)', 'Juha-Pekka Laivola (93%)',
    'Lena Brandt (90%)', 'Marco Vitale (89%)', 'Sofia Lind (91%)', 'Tom Hayes (88%)', 'Akira Sato (92%)',
    'Paula Ruiz (90%)', 'Ivan Petrov (87%)', 'Nina Kowalski (93%)' }
  local specs = {}
  for k = 0, n - 1 do
    local row = math.floor(k / 2)
    specs[#specs + 1] = {
      name = (k == playerSlot) and 'Player' or names[k % #names + 1],
      s = -12 - row * 8, lat = (k % 2 == 0) and -2 or 2, v = 0,
      vmax = 58 + (k * 7 % 5), level = 0.87 + (k * 3 % 7) * 0.01,
      player = k == playerSlot,
    }
  end
  -- the harness expects the player as car 0, like AC
  if playerSlot and playerSlot ~= 0 then specs[1], specs[playerSlot + 1] = specs[playerSlot + 1], specs[1] end
  return specs
end

scenario('smoke race with UI', function()
  newWorld(gridSpecs(16, 7), { cfg = { debugLabels = true } })
  local movingAt8 = nil
  local order, passes = nil, 0
  local lifted, samples, forced, why, optional = 0, 0, 0, {}, 0
  run(180, 0.05, function(t)
    local sw
    order, sw = countPasses(order)
    passes = passes + sw
    if t > W.startAt + 40 then  -- after the start phase: how often does the app hold cars back?
      for i = 1, W.n - 1 do
        samples = samples + 1
        if W.cars[i].ctrlThrottle < 0.9 then
          lifted = lifted + 1
          local r = appCars()[i] and appCars()[i].liftWhy or '?'
          why[r] = (why[r] or 0) + 1
          -- lifts that are the app's own choice, not emergencies or the player's safety margin
          if not (r == 'emergency braking' or r:find('you') or r:find('stopped') or r == 'recovering') then optional = optional + 1 end
        end
        if W.cars[i].stopCounter > 0 then forced = forced + 1 end
      end
    end
    if math.floor(t * 20) % 40 == 0 then windowMain(0.05); draw3D() end
    if not movingAt8 and t > W.startAt + 8 then
      local slow = 0
      for i = 1, W.n - 1 do if W.cars[i].v < 12 then slow = slow + 1 end end
      movingAt8 = slow
    end
  end)
  local withApp, distApp, passesApp = W.contacts, raceMetrics(), passes
  if ONLY ~= '' then for _, l in ipairs(W.contactLog) do print('   ' .. l) end end
  print(string.format('      after the start: throttle cut %.1f%% of the time, forced braking %.1f%%', lifted / samples * 100, forced / samples * 100))
  local parts = {}
  for r, n in pairs(why) do parts[#parts + 1] = string.format('%s %.1f%%', r, n / samples * 100) end
  table.sort(parts)
  if #parts > 0 then print('      lift reasons: ' .. table.concat(parts, ', ')) end
  check(W.labels > 0, 'no 3D labels drawn')
  -- race recorder: a line per car per second, and a summary naming every driver
  local log, summary = W.saved['DOCS/logs/HumanAI-race.csv'], W.saved['DOCS/logs/HumanAI-race-summary.txt']
  check(log and summary, 'race recorder wrote nothing')
  local lines = select(2, log:gsub('\n', ''))
  check(lines > 15 * 150, 'race recorder has only ' .. lines .. ' lines')
  check(log:sub(1, 7) == 'time_s,', 'race recorder header missing')
  for i = 1, W.n - 1 do
    local nm = appCars()[i].p.name
    check(summary:find(nm, 1, true), 'summary is missing ' .. nm)
  end
  if ONLY ~= '' then print(summary) end
  check(W.tooltips > 0, 'no tooltips drawn')
  check(movingAt8 == 0, movingAt8 .. ' cars still crawling 8 s after the start')
  local plans = {}
  for _, c in pairs(appCars()) do plans[c.plan] = true end

  newWorld(gridSpecs(16, 7), { cfg = { enabled = false } })
  order, passes = nil, 0
  run(180, 0.05, function() local sw; order, sw = countPasses(order); passes = passes + sw end)
  local baseline = W.contacts
  print(string.format('      contacts in 3 min: %d with the app, %d with stock AI model', withApp, baseline))
  print(string.format('      average AI distance: %.0f m with the app, %.0f m stock (%.1f%%)', distApp, raceMetrics(), distApp / raceMetrics() * 100))
  print(string.format('      places gained by overtaking: %d with the app, %d stock', passesApp, passes))
  check(distApp > raceMetrics() * 0.97, 'the app makes the AI noticeably slower')
  check(withApp <= baseline, 'more contacts with the app than without')
  -- the stock AI stand-in here only matches speed with a car just ahead, so it rear-ends a lot
  -- (see the stock contact count); emergency braking covers for that and is not counted
  print(string.format('      optional lifts (passing, side by side, corners): %.1f%% of the time', optional / samples * 100))
  check(optional / samples < 0.04, string.format('the app lifts on its own %.1f%% of the time while racing', optional / samples * 100))
  check(forced / samples < 0.05, string.format('the app forces braking %.1f%% of the time while racing', forced / samples * 100))
end)

scenario('start: no pile-up in the first 20 s', function()
  newWorld(gridSpecs(16, 7))
  run(21, 0.05, function(t)
    if ONLY ~= '' and t > 13.0 and t < 15.6 and math.floor(t * 20 + 0.5) % 2 == 0 then
      local line = string.format('  t=%5.2f', t)
      for i = 0, W.n - 1 do
        local car, c = W.cars[i], appCars()[i]
        if car.name:find('Andreas') or car.name:find('Lena') or car.name:find('Player') then
          line = line .. string.format(' | %s s=%.0f v=%.1f lat=%+.1f thr=%.2f %s', car.name:sub(1, 4), car.s, car.v, car.lat,
            car.ctrlThrottle, c and c.plan or '')
        end
      end
      print(line)
    end
  end)
  check(W.contacts == 0, W.contacts .. ' contacts at the start: ' .. table.concat(W.contactLog, '; '))
end)

scenario('stopped car is avoided', function()
  newWorld({
    { name = 'Player', s = -800, v = 20, vmax = 25, player = true },
    { name = 'Stalled Car', s = 600, v = 0, stop = true },
    { name = 'Fast Car', s = 380, v = 30, vmax = 62, level = 1 },
  })
  local sawPlan = false
  run(40, 0.05, function() if appCars()[2] and appCars()[2].plan == 'avoiding stopped car' then sawPlan = true end end)
  check(W.contacts == 0, 'hit the stopped car: ' .. table.concat(W.contactLog, '; '))
  check(sawPlan, 'never planned to avoid the stopped car')
  check(W.cars[2].s > W.cars[1].s, 'never got past the stopped car')
end)

scenario('backmarker lets the leader by (blue flag)', function()
  newWorld({
    { name = 'Player', s = 0, v = 0, player = true, pit = true },
    { name = 'Leader', s = 3 * TRACK_L + 1100, v = 40, vmax = 70, level = 1 },
    { name = 'Backmarker', s = 2 * TRACK_L + 1220, v = 30, vmax = 52, level = 0.88 },
  })
  -- make the backmarker the hardest case: a strong defender
  run(0.5, 0.05)
  local bm = appCars()[2]
  bm.p.defending, bm.p.blueDelay, bm.p.archetype = 0.95, 1.0, 'Defender'
  local sawYield, defendedLeader, passed = false, false, false
  run(150, 0.05, function(t)
    local c = appCars()[2]
    if c.mood == 'letting by' then sawYield = true end
    local gap = signedWrap(W.cars[2].s - W.cars[1].s)
    if ONLY ~= '' and math.floor(t * 20 + 0.5) % 20 == 0 then  -- trace when run on its own
      local l, b = W.cars[1], W.cars[2]
      print(string.format('  t=%5.1f gap=%6.1f  leader v=%4.1f lat=%+.1f [%s]  back v=%4.1f lat=%+.1f [%s] blue=%.1f',
        t, gap, l.v, l.lat, appCars()[1].plan, b.v, b.lat, c.plan, c.blueTimer))
    end
    if c.mood == 'defending' and gap > 0 and gap < 60 then defendedLeader = true end
    if gap < -10 then passed = true end
  end)
  check(sawYield, 'backmarker never moved over')
  check(not defendedLeader, 'backmarker defended against the leader who was lapping it')
  check(passed, 'leader never got past the backmarker')
  check(W.contacts == 0, 'contact while lapping: ' .. table.concat(W.contactLog, '; '))
end)

scenario('following into a corner: no brake-check when the car ahead is a bit off line', function()
  newWorld({
    { name = 'Player', s = -600, v = 20, vmax = 22, player = true },
    { name = 'Car Ahead', s = 800, lat = -1.3, v = 40, vmax = 41, level = 1 },
    { name = 'Follower', s = 780, lat = 0, v = 41, vmax = 60, level = 1 },
  })
  local minThr, before = 1, nil
  run(3.6, 0.05, function(t)
    W.cars[1].ctrlOffset = -1.3   -- the car ahead stays a little left of the line
    if t < 1.6 then return end    -- skip the reaction to the start lights
    if before == nil then before = W.calls.setAIStopCounter or 0 end
    minThr = math.min(minThr, W.cars[2].ctrlThrottle)
  end)
  local brakes = (W.calls.setAIStopCounter or 0) - before
  print(string.format('      follower: lowest throttle %.2f, forced brakes %d, plan "%s"', minThr, brakes, appCars()[2].plan))
  check(brakes == 0, 'follower was forced to brake ' .. brakes .. ' times for nothing')
  check(minThr >= 0.7, string.format('follower lifted to %.2f for nothing', minThr))
end)

scenario('side by side: cars hold their lanes, no drift to the edges', function()
  newWorld({
    { name = 'Player', s = -600, v = 20, vmax = 22, player = true },
    { name = 'Left Car', s = 1100, lat = -1.5, v = 47, vmax = 48, level = 1 },
    { name = 'Right Car', s = 1100, lat = 1.5, v = 47, vmax = 48, level = 1 },
  })
  local maxLat = 0
  run(5, 0.05, function()
    local a, b = W.cars[1], W.cars[2]
    if math.abs(signedWrap(a.s - b.s)) < 6 then maxLat = math.max(maxLat, math.abs(a.lat), math.abs(b.lat)) end
    if ONLY ~= '' and math.floor(W.sim.time * 20 + 0.5) % 5 == 0 then
      print(string.format('  t=%4.2f ds=%5.1f L s=%5.0f lat=%+.2f %s | R lat=%+.2f %s', W.sim.time, signedWrap(a.s - b.s), a.s, a.lat, appCars()[1].plan, b.lat, appCars()[2].plan))
    end
  end)
  print(string.format('      furthest from the line while alongside: %.2f m', maxLat))
  check(W.contacts == 0, 'contact side by side')
  -- one car may keep the racing line and the other sit one safe lane (about 2.8 m) beside it;
  -- the edge of the track is 5 m away, so anything past 3.3 m is drifting
  check(maxLat < 3.3, string.format('cars drifted %.1f m off the line while alongside', maxLat))
  check(math.abs(W.cars[1].lat - W.cars[2].lat) > 1.9 + 0.5, 'cars squeezed together')
end)

scenario('held up behind a slower car: goes around it', function()
  -- the stand-in AI, like AC's, slows to the speed of a car just ahead in its lane, so there is
  -- no closing speed: the app has to notice it is being held up and go for the pass
  newWorld({
    { name = 'Player', s = 0, v = 0, player = true, pit = true },
    { name = 'Slow Car', s = 1030, v = 44, vmax = 46, level = 0.9 },
    { name = 'Quick Car', s = 1000, v = 44, vmax = 62, level = 1 },
  })
  local passedAt
  run(40, 0.05, function(t)
    if not passedAt and signedWrap(W.cars[2].s - W.cars[1].s) > 6 then passedAt = t end
    if ONLY ~= '' and math.floor(t * 20 + 0.5) % 20 == 0 then
      local q, c = W.cars[2], appCars()[2]
      local sl, sc = W.cars[1], appCars()[1]
      print(string.format('  t=%4.1f s=%5.0f gap=%5.1f | quick v=%4.1f lat=%+.1f thr=%.2f stop=%.2f lvl=%.3f %s [%s] | slow v=%4.1f lat=%+.1f thr=%.2f stop=%.2f lvl=%.3f %s [%s]', t, q.s % 2000, signedWrap(sl.s - q.s), q.v, q.lat, q.ctrlThrottle, q.stopCounter, q.ctrlLevel or 0, c.plan, c.liftWhy or '', sl.v, sl.lat, sl.ctrlThrottle, sl.stopCounter, sl.ctrlLevel or 0, sc.plan, sc.liftWhy or ''))
    end
  end)
  print(string.format('      quick car got past after %s', passedAt and string.format('%.1f s', passedAt) or 'never'))
  check(passedAt and passedAt < 15, 'quick car stayed stuck behind the slow car')
  check(W.contacts == 0, 'contact while passing: ' .. table.concat(W.contactLog, '; '))
end)

scenario('defending: one move into the braking zone, not a whole lap off line', function()
  newWorld({
    { name = 'Player', s = 0, v = 0, player = true, pit = true },
    { name = 'Defender Car', s = 1030, v = 44, vmax = 50, level = 1 },
    { name = 'Attacker Car', s = 1015, v = 44, vmax = 50, level = 1 },
  }, { cfg = { overtake = false } })
  run(0.5, 0.05)
  appCars()[1].p.defending = 0.95
  local off, samples = 0, 0
  run(100, 0.05, function()
    local gap = signedWrap(W.cars[1].s - W.cars[2].s)
    if W.sim.time > 42 and gap > 0 and gap < 40 then  -- after the start phase (no defending then)
      samples = samples + 1
      if math.abs(W.cars[1].ctrlOffset or 0) > 0.5 then off = off + 1 end
    end
    if ONLY ~= '' and math.floor(W.sim.time * 20 + 0.5) % 10 == 0 and W.sim.time > 40 and W.sim.time < 75 then
      local dc, ac2 = appCars()[1], appCars()[2]
      print(string.format('  t=%4.1f s=%5.0f gap=%5.1f def off=%+.2f lat=%+.1f %s | att lat=%+.1f %s', W.sim.time, W.cars[1].s % 2000, gap, W.cars[1].ctrlOffset or 0, W.cars[1].lat, dc.plan, W.cars[2].lat, ac2.plan))
    end
  end)
  print(string.format('      defender off its line %.0f%% of the time with the attacker close', off / math.max(samples, 1) * 100))
  check(samples > 200, 'attacker never stayed close')
  check(off / samples < 0.35, string.format('defender spent %.0f%% of the time off its line', off / samples * 100))
end)

scenario('start: the field gets away as quickly as stock AI', function()
  local function fieldDistance()
    local d = 0
    for i = 1, W.n - 1 do d = d + W.cars[i].s end
    return d / (W.n - 1)
  end
  newWorld(gridSpecs(16, 7), { cfg = { enabled = false } })
  run(26, 0.05)
  local stock = fieldDistance()
  newWorld(gridSpecs(16, 7))
  run(26, 0.05)
  local app = fieldDistance()
  print(string.format('      average distance 25 s after the start: %.0f m with the app, %.0f m stock (%.1f%%)', app, stock, app / stock * 100))
  check(app > stock * 0.98, 'the field is slower off the line with the app')
end)

scenario('player gets extra room when passed', function()
  newWorld({
    { name = 'Player', s = 420, v = 30, vmax = 40, player = true },
    { name = 'Quick AI', s = 200, v = 40, vmax = 64, level = 1 },
  })
  local minGap, passed = 1e9, false
  run(90, 0.05, function()
    local a, p = W.cars[1], W.cars[0]
    local d = signedWrap(a.s - p.s)
    if math.abs(d) < 5 then minGap = math.min(minGap, math.abs(a.lat - p.lat)) end
    if d > 10 then passed = true end
  end)
  check(W.contacts == 0, 'AI touched the player: ' .. table.concat(W.contactLog, '; '))
  check(passed, 'AI never passed the slow player')
  print(string.format('      closest side-by-side lateral distance to player: %.2f m (car width 1.9 m)', minGap))
  check(minGap >= 1.9 + 0.5, 'passed the player too tightly')
end)

scenario('autopilot player car is never controlled', function()
  local specs = gridSpecs(6, 0)
  specs[1].autopilot = true
  newWorld(specs)
  run(30, 0.05)
  check(not W.touched[0], 'the app sent commands to the player car')
end)

scenario('car slowing for the pits is not treated as a crash', function()
  newWorld({
    { name = 'Player', s = -900, v = 20, vmax = 22, player = true },
    { name = 'Pitting Car', s = 520, v = 20, vmax = 50, pitSpeed = 5 },
    { name = 'Follower', s = 420, v = 25, vmax = 60, level = 0.95 },
  })
  local swerved = false
  run(40, 0.05, function() if appCars()[2] and appCars()[2].plan == 'avoiding stopped car' then swerved = true end end)
  check(not swerved, 'swerved around a car that was only heading for the pits')
  check(W.contacts == 0, 'contact behind the pitting car: ' .. table.concat(W.contactLog, '; '))
end)

local function pitRace(cfg, opts)
  local specs = { { name = 'Player', s = 0, v = 0, player = true, pit = true } }
  local names = { 'Jean Ogier', 'Russell Gill', 'Eleonora Gecchele', 'Maximilian Koch', 'Dani Marti', 'Tom Hayes' }
  for k = 1, #names do
    specs[#specs + 1] = { name = names[k], s = -12 - k * 60, lat = 0, v = 0, vmax = 58, level = 0.9 }
  end
  opts.cfg = cfg
  newWorld(specs, opts)
  return #names
end

local function visitsBy(car)
  local laps = {}
  for _, v in ipairs(W.pitVisits) do if v.car == car then laps[#laps + 1] = v.lap end end
  return laps
end

scenario('pit stops: none set means the app never sends a car in', function()
  local n = pitRace({ pitStops = 0 }, { laps = 8 })
  run(330)
  check(#W.pitRequests == 0, 'the app asked for ' .. #W.pitRequests .. ' pit stops with none set')
  check(#W.pitVisits == 0, 'a car pitted with none set')
end)

scenario('pit stops: every car makes at least the minimum, spread over the race', function()
  local laps = 8
  local n = pitRace({ pitStops = 2 }, { laps = laps })
  local done = false
  run(600, 0.05, function()
    if done then return end
    local all = true
    for i = 1, n do if W.cars[i].s < laps * TRACK_L then all = false end end
    done = all
  end)
  check(done, 'the race did not finish in time')
  local firstLaps = {}
  for i = 1, n do
    local v = visitsBy(i)
    local c = appCars()[i]
    if ONLY ~= '' then print(string.format('      %-18s %-15s stops on lap %s', W.cars[i].name, c.p.archetype, table.concat(v, ', '))) end
    check(#v >= 2, W.cars[i].name .. ' made ' .. #v .. ' stops, 2 required')
    check(c.pits.done == #v, W.cars[i].name .. ': app counted ' .. c.pits.done .. ' stops, made ' .. #v)
    for _, l in ipairs(v) do check(l >= 2 and l <= laps - 1, W.cars[i].name .. ' stopped on lap ' .. l .. ' (not lap 1 or the last lap)') end
    check(v[2] > v[1], W.cars[i].name .. ' made both stops on the same lap')
    firstLaps[v[1]] = true
  end
  local distinct = 0
  for _ in pairs(firstLaps) do distinct = distinct + 1 end
  check(distinct >= 2, 'every driver stopped on the same lap, no personal timing')
  check(W.contacts == 0, 'contact around the stops: ' .. table.concat(W.contactLog, '; '))
  local summary = W.saved['DOCS/logs/HumanAI-race-summary.txt']
  W.hook.recSave()
  summary = W.saved['DOCS/logs/HumanAI-race-summary.txt']
  check(summary and summary:find('pit stops 2 of 2 required'), 'summary does not list the pit stops')
end)

scenario('pit stops: timed race gets its stop too', function()
  local n = pitRace({ pitStops = 1 }, { minutes = 5 })
  run(300)
  for i = 1, n do
    local v = visitsBy(i)
    check(#v >= 1, W.cars[i].name .. ' made no stop in a timed race with 1 required')
    check(#v <= 2, W.cars[i].name .. ' made ' .. #v .. ' stops, more than needed')
  end
end)

scenario('pit stops: a badly damaged car comes in for repairs, even with none required', function()
  local n = pitRace({ pitStops = 0 }, { laps = 8 })
  W.cars[2].damage = { [0] = 80, 0, 0, 0, 0 }
  run(160)
  local v = visitsBy(2)
  check(#v == 1, 'damaged car made ' .. #v .. ' stops, expected 1')
  for i = 1, n do if i ~= 2 then check(#visitsBy(i) == 0, W.cars[i].name .. ' pitted without a reason') end end
end)

-- qualifying: the whole field leaves the pits a second or two apart
local function qualiExit(cfg, session, exitV, tight)
  local specs = { { name = 'Player', s = 0, v = 0, player = true, pit = true } }
  local names = { 'Jean Ogier', 'Russell Gill', 'Eleonora Gecchele', 'Maximilian Koch', 'Dani Marti', 'Tom Hayes',
    'Lena Brandt', 'Marco Vitale', 'Sofia Lind', 'Akira Sato' }
  for k = 1, #names do
    specs[#specs + 1] = { name = names[k], s = 100, lat = 4, v = 0, vmax = 56 + k % 4, level = 0.88 + (k % 3) * 0.02,
      pit = true, releaseAt = tight and 12 or (1 + k * 1.2), exitS = tight and (200 - k * 9) or 120 }
  end
  W_exitV = exitV or 22
  newWorld(specs, { session = session or 2, cfg = cfg })
  local cut, stops, minThrottle = 0, 0, 1
  run(150, 0.05, function()
    for i = 1, #names do
      local car = W.cars[i]
      if not car.isInPitlane then
        if (car.ctrlThrottle or 1) < 0.95 then cut = cut + 1 end
        if car.stopCounter > 0 then stops = stops + 1; local x = appCars()[i]; local w = x and (x.liftWhy or x.plan) or '?'; W.why = W.why or {}; W.why[w] = (W.why[w] or 0) + 1 end
        minThrottle = math.min(minThrottle, car.ctrlThrottle or 1)
      end
    end
  end)
  return { contacts = W.contacts, cut = cut * 0.05, stops = stops * 0.05, minThrottle = minThrottle, dist = raceMetrics(),
    stopCalls = W.calls.setAIStopCounter or 0, log = W.contactLog, why = W.why or {},
    qualiLog = W.saved['DOCS/logs/HumanAI-qualify.csv'], qualiSummary = W.saved['DOCS/logs/HumanAI-qualify-summary.txt'] }
end

scenario('qualifying: cars leaving the pits are not braked or pushed into each other', function()
  local app = qualiExit({}, 2, 8, true)
  local stock = qualiExit({ enabled = false }, 2, 8, true)
  print(string.format('      app: %d contacts, throttle cut %.1f s, forced braking %.1f s, lowest throttle %.2f, distance %.0f m',
    app.contacts, app.cut, app.stops, app.minThrottle, app.dist))
  print(string.format('      stock: %d contacts, distance %.0f m', stock.contacts, stock.dist))
  if ONLY ~= '' then for _, l in ipairs(app.log) do print('      ' .. l) end end
  check(app.stopCalls == 0, 'the app forced braking ' .. app.stopCalls .. ' times in qualifying')
  check(app.minThrottle >= 0.95, string.format('the app cut the throttle to %.2f in qualifying', app.minThrottle))
  check(app.contacts <= stock.contacts, 'more contacts than stock AI: ' .. app.contacts .. ' vs ' .. stock.contacts)
  check(app.qualiLog and app.qualiSummary and app.qualiSummary:find('qualify recorder'), 'qualifying was not recorded to HumanAI-qualify.csv')
end)

scenario('race: a slow queue out of the pits is followed, not emergency-stopped for', function()
  local app = qualiExit({ startSafety = false }, 3, 6, true)
  local stock = qualiExit({ enabled = false }, 3, 6, true)
  print(string.format('      app: %d contacts, forced braking %.1f s, distance %.0f m; stock: %d contacts, distance %.0f m',
    app.contacts, app.stops, app.dist, stock.contacts, stock.dist))
  if ONLY ~= '' then for _, l in ipairs(app.log) do print('      ' .. l) end end
  check(app.contacts <= stock.contacts, 'more contacts than stock AI: ' .. app.contacts .. ' vs ' .. stock.contacts)
  if ONLY ~= '' then for k, v in pairs(app.why) do print('      why: ' .. k .. ' ' .. v) end end
  local wreck = (app.why['stopped car ahead'] or 0) * 0.05
  check(wreck < 0.5, string.format('braked for %.1f s for a slow car in the queue as if it had crashed', wreck))
  check(app.dist > stock.dist * 0.98, 'queue slower than stock AI')
end)

scenario('race: a car held up by a slow car is a queue, not a crash', function()
  newWorld({
    { name = 'Player', s = 0, v = 0, player = true, pit = true },
    { name = 'Slow Leader', s = 700, v = 6, vmax = 6, level = 1 },
    { name = 'Train Car', s = 685, v = 6, vmax = 6, level = 1 },
    { name = 'Arriving Car', s = 150, v = 20, vmax = 58, level = 0.9 },
  }, { startAt = 0 })
  W.cars[1].lat, W.cars[2].lat, W.cars[3].lat = 0, 0, 0
  local wreckT, queuedSeen, leaderQueued = 0, 0, 0
  run(25, 0.05, function(t)
    local c = appCars()[3]
    if ONLY ~= '' and c and math.floor(t*2) ~= math.floor((t-0.05)*2) then print(string.format('      t=%.1f s=%.0f v=%.1f lat=%.1f %s / %s | train s=%.0f lead s=%.0f', t, W.cars[3].s, W.cars[3].v, W.cars[3].lat, c.plan, tostring(c.liftWhy), W.cars[2].s, W.cars[1].s)) end
    local fr = W.hook.frame()
    if fr[2].queued then queuedSeen = queuedSeen + 1 end
    if fr[1].queued then leaderQueued = leaderQueued + 1 end
    if t > 10.5 and c and (c.plan == 'avoiding stopped car' or c.liftWhy == 'stopped car ahead') then wreckT = wreckT + 0.05 end
  end)
  print(string.format('      arriving car avoided the slow leader for %.1f s', wreckT))
  check(queuedSeen > 400, 'the car right behind the slow leader was not seen as queued')
  check(leaderQueued == 0, 'the slow leader, with nobody ahead, was seen as queued')
  check(W.contacts == 0, 'contact: ' .. table.concat(W.contactLog, '; '))
end)

scenario('rain: earlier braking and more distance', function()
  local function measure(wet)
    newWorld({ { name = 'Player', s = -900, v = 20, player = true }, { name = 'Jean Ogier', s = 100, v = 30 } }, { wet = wet })
    run(10, 0.05)
    return W.cars[1].ctrlBrake, W.cars[1].ctrlCaution
  end
  local dryB, dryC = measure(0)
  local wetB, wetC = measure(1)
  print(string.format('      brake hint dry %.4f wet %.4f, caution dry %.2f wet %.2f', dryB, wetB, dryC, wetC))
  check(wetB < dryB, 'does not brake earlier in the wet')
  check(wetC > dryC, 'does not keep more distance in the wet')
end)

scenario('names: level suffix does not change the personality', function()
  newWorld({ { name = 'Player', player = true } })
  local clean = W.hook.cleanName
  check(clean('Jean Ogier (93%)') == 'Jean Ogier', 'suffix not stripped: ' .. clean('Jean Ogier (93%)'))
  check(clean('Jean Ogier') == 'Jean Ogier', 'plain name changed')
  check(clean('Team (B) Driver') == 'Team (B) Driver', 'other brackets removed')
  local function archetypeFor(name)
    newWorld({ { name = 'Player', s = -500, player = true }, { name = name, s = 100 } })
    run(0.2, 0.05)
    local c = appCars()[1]
    return c.p.archetype .. string.format('/%.4f', c.p.aggr)
  end
  check(archetypeFor('Jean Ogier (93%)') == archetypeFor('Jean Ogier (88%)'), 'personality changed with the level suffix')
end)

scenario('variety: personalities spread across types', function()
  local first = { 'Anna', 'Ben', 'Carla', 'Dev', 'Eli', 'Fay', 'Gus', 'Hana', 'Ivo', 'Jo' }
  local last = { 'Moreau', 'Silva', 'Nakamura', 'Okafor' }
  local specs = { { name = 'Player', s = -900, player = true } }
  for a = 1, #first do for b = 1, #last do specs[#specs + 1] = { name = first[a] .. ' ' .. last[b], s = #specs * 30 } end end
  newWorld(specs)
  run(0.2, 0.05)
  local seen, count = {}, 0
  for _, c in pairs(appCars()) do if not seen[c.p.archetype] then seen[c.p.archetype] = true; count = count + 1 end end
  print(string.format('      %d drivers got %d of %d types', #specs - 1, count, #W.hook.archetypes))
  check(count >= 12, 'only ' .. count .. ' different types')
end)

scenario('disabling hands cars back to stock AI', function()
  newWorld(gridSpecs(6, 0))
  run(30, 0.05)
  W.cfgTable.enabled = false
  run(1, 0.05)
  for i = 1, W.n - 1 do
    local car = W.cars[i]
    check(car.ctrlThrottle == 1 and car.ctrlOffset == nil and car.ctrlCaution == 1, 'car ' .. i .. ' not restored')
  end
end)

print(failures == 0 and 'All scenarios passed.' or (failures .. ' scenario(s) failed.'))
TEST_FAILURES = failures
