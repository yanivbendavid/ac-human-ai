-- Human AI: a director that sits on top of Assetto Corsa's AI (needs CSP 0.2+, offline only).
-- It does not replace the AI driver; it adjusts it every frame through CSP's physics.setAI* calls.
--
-- Every AI driver gets a lasting personality (kept per driver name between races):
--   * one of 15 archetypes (Charger, Professor, Veteran, Rookie, Hothead, Gentleman, Late Braker, Tyre Whisperer,
--     Defender, Reckless, Overtake Expert, Metronome, Qualifier, Opportunist, Wildcard), each one varied at random
--   * traits: pace, aggression, patience, nerves, temper, consistency, braking point, respect, start reaction,
--     risk taking, overtaking skill, defending, opportunism, form swings
--   * a stint curve (fast early, builds up, fades, even) and lap-to-lap form
--   * moods: calm, attacking, defending, frustrated (stuck behind someone), under pressure (someone close behind)
--   * mistakes that fit the driver: late brakers lock up, aggressive drivers spin the wheels,
--     nervous ones hesitate, inconsistent ones run wide; more likely under pressure or frustrated
-- Racecraft on top of that:
--   * race start: grid lanes held briefly, slow starters get passed
--   * overtaking on a free side, timing depends on patience; tuck in behind when there is no room
--   * anti rear-end and stopped-car avoidance; extra room and earlier braking around the player
--   * backs out of a gap that closes at the next corner instead of getting squeezed into another car
--   * keeps a sensible gap into braking zones, rejoins the racing line only when that lane is free
--   * blue flags: lapped cars move over (each in their own time), leaders lap them without a fight
--   * cars heading for the pits are not mistaken for crashed cars
--   * optional mandatory pit stops: each car makes at least the set number, timed its own way;
--     any car may also stop for fuel or heavy damage
--   * rain: earlier braking, more distance, more patience, nervous drivers make more mistakes
--   * practice and qualifying: only each driver's pace; the driving is left to AC's AI
--   * Debug tab and optional 3D labels show what the app is doing with every car

local cfg = ac.storage({
  enabled = true,
  startSafety = true,     -- hold grid lanes briefly at the start
  startSeconds = 40,      -- how long the start phase lasts
  avoidance = true,       -- anti rear-end + stopped car avoidance
  sideBySide = true,      -- keep room when side by side
  paceOn = true,          -- override AI strength
  skill = 1.03,           -- AI strength (0.80 .. 1.15), each driver's own pace sits around it
  aggression = 0.7,       -- global aggression scale, 0.7 = as the personalities are
  caution = 1.0,          -- global following distance scale (1 = AC default)
  overtake = true,        -- pull out and pass instead of lifting behind a slower car
  playerMargin = 1.0,     -- extra room (m) every AI gives the player's car
  mistakes = true,        -- personality-based mistakes, only when nobody is close
  mistakeScale = 1.0,     -- global mistake frequency multiplier
  debugLabels = false,    -- show each AI car's current plan above it in 3D
  recorder = true,        -- write what the app does with every car to Documents/Assetto Corsa/logs
  pitStops = 0,           -- minimum pit stops each AI car makes in a race (0 = AC decides)
  seed = 1,               -- change to reshuffle personalities
  version = 1,
}, 'humanai_')

if cfg.version < 2 then
  if cfg.aggression == 0.45 then cfg.aggression = 0.7 end
  if cfg.caution == 1.3 then cfg.caution = 1.0 end
  cfg.version = 2
end
if cfg.version < 3 then
  -- 1.3.0: the field was too slow; the old default strength becomes the new one
  if cfg.skill == 1.0 then cfg.skill = 1.03 end
  cfg.version = 3
end

local sim = ac.getSim()
local carsCount = sim.carsCount
local cars = {}           -- per-car state
local base = {}           -- launcher AI values, read once before we change anything
local raceTime = 0        -- seconds since green
local wasStarted = false
local sessionIndex = -1
local stats = { contacts = 0, brakes = 0, mistakes = 0 }
local applied = false     -- did we touch the AI since last restore?
local status = 'Waiting'

local function clamp(x, a, b) if x < a then return a elseif x > b then return b else return x end end
local function wrap(d) if d > 0.5 then return d - 1 elseif d < -0.5 then return d + 1 else return d end end
local function sign(x) return x < 0 and -1 or 1 end

local function seededRandom(seed)
  local s = math.floor(seed) % 233280
  return function()
    s = (s * 9301 + 49297) % 233280
    return s / 233280
  end
end

local function hashString(str)
  local h = 5381
  for k = 1, #str do h = (h * 33 + str:byte(k)) % 2147483647 end
  return h
end

-- personalities ---------------------------------------------------------------

-- Traits (0..1 unless noted):
--   pace         share of AI strength (0.965 .. 1)
--   aggr         aggression
--   patience     how long they wait before trying a pass / getting frustrated
--   nerves       how much pressure from behind causes mistakes
--   temper       how much frustration turns into aggression and later braking
--   consistency  how rarely they make mistakes and how steady their lap times are
--   braking      multiplier on the car's BRAKE_HINT (higher = brakes later)
--   respect      room left to others when side by side (0.5 .. 1.6)
--   reaction     start reaction time in seconds
--   risk         0 = safe driver, 1 = takes every gap: tighter passes, later lunges, shorter following distance
--   overtaking   overtaking skill: picks the inside of the next corner, commits earlier, needs less of a speed advantage
--   defending    covers the inside when someone attacks from behind (one move, never into a car alongside)
--   opportunism  pounces when the car ahead makes a mistake or is busy fighting someone else
--   formSwing    how much lap times swing up and down from lap to lap
--   stint        'even' | 'early' (fast first laps) | 'builds' (strong later) | 'fades'
local archetypes = {
  { name = 'Charger', desc = 'Flat out from lap one, attacks everything, slides when pushed.',
    pace = 0.995, aggr = 0.85, patience = 0.25, nerves = 0.45, temper = 0.6, consistency = 0.65, braking = 1.02, respect = 0.75, reaction = 0.12, stint = 'early',
    risk = 0.75, overtaking = 0.65, defending = 0.4, opportunism = 0.5, formSwing = 0.6 },
  { name = 'Professor', desc = 'Smooth and precise, rarely wrong, picks the clean pass.',
    pace = 0.995, aggr = 0.45, patience = 0.8, nerves = 0.15, temper = 0.1, consistency = 0.95, braking = 1.0, respect = 1.05, reaction = 0.1, stint = 'even',
    risk = 0.2, overtaking = 0.8, defending = 0.5, opportunism = 0.4, formSwing = 0.15 },
  { name = 'Veteran', desc = 'Experienced, fair racer, gets stronger as the race goes on.',
    pace = 0.985, aggr = 0.6, patience = 0.7, nerves = 0.2, temper = 0.3, consistency = 0.9, braking = 1.0, respect = 1.15, reaction = 0.08, stint = 'builds',
    risk = 0.35, overtaking = 0.75, defending = 0.7, opportunism = 0.6, formSwing = 0.25 },
  { name = 'Rookie', desc = 'Quick but raw, cracks under pressure, fades late on.',
    pace = 0.982, aggr = 0.65, patience = 0.35, nerves = 0.85, temper = 0.5, consistency = 0.5, braking = 1.012, respect = 0.85, reaction = 0.3, stint = 'fades',
    risk = 0.6, overtaking = 0.3, defending = 0.25, opportunism = 0.3, formSwing = 0.8 },
  { name = 'Hothead', desc = 'Hates being stuck behind, lunges when frustrated.',
    pace = 0.99, aggr = 0.9, patience = 0.1, nerves = 0.35, temper = 0.95, consistency = 0.6, braking = 1.025, respect = 0.65, reaction = 0.12, stint = 'even',
    risk = 0.8, overtaking = 0.45, defending = 0.55, opportunism = 0.4, formSwing = 0.6 },
  { name = 'Gentleman', desc = 'Gives plenty of room, patient, a bit slower.',
    pace = 0.976, aggr = 0.3, patience = 0.9, nerves = 0.3, temper = 0.05, consistency = 0.85, braking = 0.99, respect = 1.4, reaction = 0.18, stint = 'even',
    risk = 0.1, overtaking = 0.5, defending = 0.15, opportunism = 0.2, formSwing = 0.3 },
  { name = 'Late Braker', desc = 'Wins it on the brakes, locks up now and then.',
    pace = 0.99, aggr = 0.75, patience = 0.45, nerves = 0.3, temper = 0.4, consistency = 0.7, braking = 1.035, respect = 0.9, reaction = 0.12, stint = 'even',
    risk = 0.65, overtaking = 0.8, defending = 0.5, opportunism = 0.5, formSwing = 0.4 },
  { name = 'Tyre Whisperer', desc = 'Slow first laps, then the fastest car on track.',
    pace = 0.984, aggr = 0.55, patience = 0.85, nerves = 0.2, temper = 0.15, consistency = 0.9, braking = 0.995, respect = 1.1, reaction = 0.14, stint = 'builds',
    risk = 0.3, overtaking = 0.6, defending = 0.45, opportunism = 0.4, formSwing = 0.2 },
  { name = 'Defender', desc = 'Hard to pass: covers the inside into every corner, makes you work for it.',
    pace = 0.986, aggr = 0.65, patience = 0.6, nerves = 0.15, temper = 0.35, consistency = 0.85, braking = 1.01, respect = 1.0, reaction = 0.1, stint = 'even',
    risk = 0.4, overtaking = 0.45, defending = 0.95, opportunism = 0.3, formSwing = 0.25 },
  { name = 'Reckless', desc = 'Goes for every gap, brakes too late, makes the most mistakes on the grid.',
    pace = 0.99, aggr = 0.95, patience = 0.05, nerves = 0.5, temper = 0.8, consistency = 0.4, braking = 1.035, respect = 0.55, reaction = 0.06, stint = 'early',
    risk = 0.98, overtaking = 0.4, defending = 0.6, opportunism = 0.7, formSwing = 0.9 },
  { name = 'Overtake Expert', desc = 'Master of racecraft: sets up the pass, takes the inside, clean and decisive.',
    pace = 0.988, aggr = 0.75, patience = 0.5, nerves = 0.2, temper = 0.25, consistency = 0.85, braking = 1.015, respect = 1.0, reaction = 0.1, stint = 'even',
    risk = 0.5, overtaking = 0.98, defending = 0.5, opportunism = 0.75, formSwing = 0.3 },
  { name = 'Metronome', desc = 'Safe lap-time machine: same lap every lap, never takes a risk.',
    pace = 0.993, aggr = 0.35, patience = 0.85, nerves = 0.05, temper = 0.05, consistency = 0.98, braking = 0.995, respect = 1.2, reaction = 0.12, stint = 'even',
    risk = 0.05, overtaking = 0.5, defending = 0.35, opportunism = 0.25, formSwing = 0.05 },
  { name = 'Qualifier', desc = 'Blisteringly fast on an empty track, lost in traffic.',
    pace = 1.0, aggr = 0.5, patience = 0.5, nerves = 0.75, temper = 0.4, consistency = 0.8, braking = 1.02, respect = 0.95, reaction = 0.15, stint = 'early',
    risk = 0.45, overtaking = 0.2, defending = 0.2, opportunism = 0.2, formSwing = 0.35 },
  { name = 'Opportunist', desc = 'Waits in the shadows, strikes the moment someone slips or two cars fight.',
    pace = 0.985, aggr = 0.6, patience = 0.75, nerves = 0.25, temper = 0.2, consistency = 0.85, braking = 1.005, respect = 1.0, reaction = 0.1, stint = 'builds',
    risk = 0.4, overtaking = 0.7, defending = 0.4, opportunism = 0.98, formSwing = 0.3 },
  { name = 'Wildcard', desc = 'Brilliant one lap, terrible the next. Nobody knows what you get.',
    pace = 0.99, aggr = 0.7, patience = 0.4, nerves = 0.55, temper = 0.6, consistency = 0.55, braking = 1.015, respect = 0.85, reaction = 0.2, stint = 'even',
    risk = 0.7, overtaking = 0.55, defending = 0.45, opportunism = 0.55, formSwing = 1.0 },
}

-- Content Manager can append the AI level to names ("Jean Ogier (93%)"); drop it so the same
-- driver keeps the same personality when their level changes
local function cleanName(name)
  name = name:gsub('%s*%(%d+%%%)%s*$', '')
  return name
end

local function makePersonality(i)
  local name = cleanName(ac.getDriverName(i) or ('car' .. i))
  local rnd = seededRandom(hashString(name) + cfg.seed * 7919)
  local a = archetypes[1 + math.floor(rnd() * #archetypes) % #archetypes]
  local function jit(v, amount) return clamp(v + (rnd() - 0.5) * 2 * amount, 0, 1) end
  local p = {
    name = name,
    archetype = a.name,
    desc = a.desc,
    pace = clamp(a.pace + (rnd() - 0.5) * 0.008, 0.965, 1.0),
    aggr = jit(a.aggr, 0.1),
    patience = jit(a.patience, 0.12),
    nerves = jit(a.nerves, 0.12),
    temper = jit(a.temper, 0.12),
    consistency = jit(a.consistency, 0.08),
    braking = a.braking + (rnd() - 0.5) * 0.01,
    respect = clamp(a.respect + (rnd() - 0.5) * 0.2, 0.5, 1.6),
    reaction = clamp(a.reaction + (rnd() - 0.5) * 0.12, 0.03, 0.45),
    stint = a.stint,
    risk = jit(a.risk, 0.1),
    overtaking = jit(a.overtaking, 0.1),
    defending = jit(a.defending, 0.1),
    opportunism = jit(a.opportunism, 0.1),
    formSwing = jit(a.formSwing, 0.1),
  }
  -- derived racecraft numbers
  p.passClosing = (0.2 + p.patience * 1.6) * (1.3 - p.overtaking * 0.8)  -- m/s speed advantage needed to pull out
  p.passGap = 35 + (1 - p.patience) * 30 + p.overtaking * 15 + p.risk * 10 -- how far back the move can start (m)
  p.patienceTime = 8 + p.patience * 40            -- seconds stuck behind before frustration peaks
  p.mistakeRate = 0.25 * (1 - p.consistency) * 2 * (1 + p.risk * 0.5)  -- base mistakes per minute when alone
  p.blueDelay = clamp((1.3 - p.respect) * 3 + p.temper * 1.5, 0, 4)    -- seconds before letting a faster, lapping car by
  return p, rnd
end

local function stintBonus(p, lap)
  if p.stint == 'early' then return lap <= 3 and 0.006 or -0.004
  elseif p.stint == 'builds' then return -0.006 + math.min(lap, 8) * 0.0015
  elseif p.stint == 'fades' then return 0.003 - math.min(lap, 10) * 0.0012
  end
  return 0
end

local function readBrakeHint(i)
  local ok, v = pcall(function() return ac.INIConfig.carData(i, 'ai.ini'):get('PEDALS', 'BRAKE_HINT', 1) end)
  if ok and type(v) == 'number' and v > 0 then return v end
  return nil
end

local function initCar(i)
  local car = ac.getCar(i)
  local size = car.aabbSize
  if not base[i] then
    base[i] = {
      level = car.aiLevel >= 0 and car.aiLevel or 1,
      aggr = car.aiAggression >= 0 and car.aiAggression or 0.5,
      brake = readBrakeHint(i),
    }
  end
  local p, rnd = makePersonality(i)
  local c = {
    index = i,
    p = p,
    rnd = rnd,
    length = (size and size.z > 2) and size.z or 4.5,
    width = (size and size.x > 1) and size.x or 1.9,
    gridLat = nil,
    travelled = 0,
    throttle = 1,
    offset = 0, offsetActive = false, offsetHold = 0,
    brakeCooldown = 0,
    mistakeCooldown = 30 + rnd() * 60,
    mistakeKind = nil, mistakeTime = 0, mistakeDir = 0,
    lastMistake = '', mistakes = 0,
    passSide = 0, passTarget = -1,
    stuck = 0, frustration = 0, pressure = 0,
    mood = 'calm',
    form = 0, formLap = -1,
    brakeTimer = 0,
    blueTimer = 0, yieldDir = 0, yieldAgainst = -1,
    plan = '', lineTarget = 0, aggrNow = 0, cautionNow = 1,
    inContact = false,
  }
  cars[i] = c
  return c
end

local function reshuffle()
  for i, c in pairs(cars) do
    local p, rnd = makePersonality(i)
    c.p, c.rnd = p, rnd
    c.brakeTimer = 0
  end
end

local function restoreAll()
  if not applied then return end
  for i = 0, carsCount - 1 do
    local car = ac.getCar(i)
    local b = base[i]
    if b and car and car.isAIControlled then
      physics.setAICaution(i, 1)
      physics.setAIThrottleLimit(i, 1)
      physics.setAISplineOffset(i, 0, false)
      physics.setAIAggression(i, b.aggr)
      physics.setAILevel(i, b.level)
      if b.brake then physics.setAIBrakeHint(i, b.brake) end
    end
  end
  applied = false
end

-- track helpers ---------------------------------------------------------------

-- lateral position in meters from the AI line (negative = left), plus room to each edge
local function lateralMeters(pos, progress)
  local tc = ac.worldCoordinateToTrack(pos)
  local sides = ac.getTrackAISplineSides(progress)
  local x = tc.x
  local l, r = sides.x, sides.y
  if x < 0 then return x * l, l, r else return x * r, l, r end
end

local frame = {}  -- reused per-frame snapshot

local function snapshot()
  local trackLen = sim.trackLengthM > 0 and sim.trackLengthM or 3000
  for i = 0, carsCount - 1 do
    local car = ac.getCar(i)
    local f = frame[i] or {}
    frame[i] = f
    f.valid = car ~= nil and car.isActive and not car.isRetired
    if f.valid then
      f.car = car
      f.prog = car.splinePosition
      f.speed = car.speedKmh / 3.6
      f.lat, f.sideL, f.sideR = lateralMeters(car.position, f.prog)
      f.pit = car.isInPitlane
      -- the player's car is car 0 (or any user-controlled car), even when AC's autopilot drives it
      f.player = i == 0 or car.isUserControlled
      f.ai = car.isAIControlled and not f.player
      f.pitBound = car.isAIGoingToPits or car.isRequestingPitStop
      -- race distance in laps; cars still behind the line on the grid count as slightly negative
      local lp = f.prog
      if car.lapCount == 0 and lp > 0.5 then lp = lp - 1 end
      f.dist = car.lapCount + lp
    end
  end
  -- a slow car with another car just ahead of it in its lane is in a queue (pit exit, a train behind
  -- a slow car, a pile-up ahead), not a wreck: the cars behind follow it, they don't emergency-stop for it
  for i = 0, carsCount - 1 do
    local f = frame[i]
    f.queued = false
    if f.valid and not f.pit then
      for j = 0, carsCount - 1 do
        local o = frame[j]
        if j ~= i and o.valid and not o.pit then
          local d = wrap(o.prog - f.prog) * trackLen
          if d > 0 and d < 25 and math.abs(o.lat - f.lat) < 2.5 and o.speed < f.speed + 3 then f.queued = true break end
        end
      end
    end
  end
  return trackLen
end

-- is the lane at lateral position `target` clear from just behind car i to past the car it wants to pass?
-- `spare` is the extra clearance wanted (risk takers accept less, never less for the player)
-- `behind` (default 12 m) is how far back a car still counts; the player always counts from 12 m back.
local function laneFree(i, blocker, target, halfW, gapAhead, trackLen, spare, behind)
  local f = frame[i]
  spare = spare or 0.5
  for k = 0, carsCount - 1 do
    local q = frame[k]
    if k ~= i and k ~= blocker and q.valid and not q.pit then
      local dk = wrap(q.prog - f.prog) * trackLen
      local back = q.player and 12 or (behind or 12)
      if dk > -back and dk < gapAhead + 20 then
        local qW = cars[k] and cars[k].width or 1.9
        local m = halfW + qW * 0.5 + (q.player and (0.5 + cfg.playerMargin) or spare)
        if math.abs(q.lat - target) < m then return false end
      end
    end
  end
  return true
end

-- which side is the inside of the next corner? -1 left, 1 right, 0 straight/unknown.
-- The AI line hugs the inside edge at the apex, so the edge closest to the line there is the inside.
-- Also returns the distance to that corner in meters (1e9 if none within 220 m) and the room from
-- the racing line to the left and right edge there.
local function cornerInside(i, prog, trackLen)
  local t = ac.getTrackUpcomingTurn(i)
  if not t or t.x < 0 or t.x > 220 then return 0, 1e9, 99, 99 end
  local s = ac.getTrackAISplineSides((prog + (t.x + 15) / trackLen) % 1)
  local l, r = s.x, s.y
  if math.abs(l - r) < 0.8 then return 0, t.x, l, r end
  return (l < r) and -1 or 1, t.x, l, r
end

local wetness = 0  -- 0 dry .. 1 soaked, updated every frame

-- per-car logic ---------------------------------------------------------------

local function updateCar(i, dt, trackLen, startPhase, isRace)
  local f = frame[i]
  local c = cars[i] or initCar(i)
  local p = c.p
  local car = f.car

  -- contact statistics (edge triggered, car vs car only)
  local touching = car.collidedWith > 0
  if touching and not c.inContact then
    stats.contacts = stats.contacts + 1
    c.contactsN = (c.contactsN or 0) + 1
  end
  c.inContact = touching

  if f.pit then
    physics.setAIThrottleLimit(i, 1)
    c.throttle = 1
    if c.offsetActive then
      c.offsetActive, c.offset = false, 0
      physics.setAISplineOffset(i, 0, false)
    end
    c.mood, c.plan = 'in pits', 'in pit lane'
    return
  end

  c.travelled = c.travelled + f.speed * dt
  c.brakeCooldown = math.max(0, c.brakeCooldown - dt)
  local plan = nil   -- what the app is doing with this car right now, for the debug view
  local wet = wetness

  -- pace: own speed, stint curve and lap-to-lap form
  local lap = car.lapCount
  if lap ~= c.formLap then
    c.formLap = lap
    local swing = (1 - p.consistency) * 0.02 * (0.4 + p.formSwing * 1.6)
    c.form = clamp(c.form * 0.6 + (c.rnd() - 0.5) * swing, -0.015, 0.015)
  end
  if cfg.paceOn then
    physics.setAILevel(i, clamp(cfg.skill * (p.pace + c.form + stintBonus(p, lap)), 0.7, 1.15))
  end

  -- braking point (refreshed twice a second): frustration and attacking make drivers brake later,
  -- rain makes them brake earlier (safe drivers more so)
  c.brakeTimer = c.brakeTimer - dt
  if c.brakeTimer <= 0 and base[i].brake then
    c.brakeTimer = 0.5
    local attackLunge = (c.mood == 'attacking') and p.risk * 0.012 or 0
    local rainCare = wet * 0.04 * (1 - p.risk * 0.5)
    physics.setAIBrakeHint(i, base[i].brake * (p.braking + c.frustration * p.temper * 0.01 + attackLunge - rainCare))
  end

  if not isRace then
    -- practice and qualifying: nobody is racing, so no racecraft. Each driver keeps their own pace and
    -- braking point; the driving is AC's own AI, with a little more room and calmer aggression so a
    -- queue leaving the pits doesn't push into itself. No forced braking, no throttle cuts, no line changes.
    if c.throttle < 1 then c.throttle = 1; physics.setAIThrottleLimit(i, 1) end
    if c.offsetActive then
      c.offsetActive, c.offset = false, 0
      physics.setAISplineOffset(i, 0, false)
    end
    local qAggr = math.min(base[i].aggr, 0.5)
    local qCaution = math.max(1.2, cfg.caution)
    physics.setAIAggression(i, qAggr)
    physics.setAICaution(i, qCaution)
    c.aggrNow, c.cautionNow, c.liftWhy, c.followGap = qAggr, qCaution, nil, nil
    c.mood = 'calm'
    c.plan = 'own pace (practice/qualifying)'
    c.tally = c.tally or {}
    c.tally[c.plan] = (c.tally[c.plan] or 0) + dt
    c.driveTotal = (c.driveTotal or 0) + dt
    return
  end

  local aggr = clamp((0.3 + p.aggr * 0.65) * (cfg.aggression / 0.7) + c.frustration * p.temper * 0.25, 0, 0.95)
  if c.mood == 'attacking' then aggr = clamp(aggr + p.overtaking * 0.1, 0, 0.95) end
  local caution = cfg.caution * (1.1 - p.aggr * 0.4) * (1.1 - p.risk * 0.25) * (1 + wet * 0.5 * (1 - p.risk))
  -- a little more room in the first-lap pack (AC's own following distance), but no less aggression
  if startPhase and cfg.startSafety then caution = math.max(caution, 1.1) end

  -- next corner: which side is the inside and how far away
  local inside, cornerDist, cornerL, cornerR = cornerInside(i, f.prog, trackLen)
  local squeezed = false

  -- look around
  local throttleTarget = 1
  local nearest, nearestPlayer = 1e9, 1e9
  local pushTarget, pushPriority, pushReason = nil, 0, nil   -- lateral target in meters; higher priority wins
  local hazardBrake = false
  local halfW = c.width * 0.5
  local edgeL = -f.sideL + halfW + 0.4
  local edgeR = f.sideR - halfW - 0.4
  local follow, followGap, followClosing = -1, 1e9, 0
  local pressure = 0
  local attacker, attackerDist, attackerLat, attackerAlongside = -1, 1e9, 0, false
  local lapper, lapperDist, lapperLat = -1, 1e9, 0   -- a car a lap (or more) ahead, coming up behind

  local function want(target, prio, reason)
    if prio > pushPriority then pushTarget, pushPriority, pushReason = target, prio, reason end
  end
  local sideLo, sideHi = -1e9, 1e9   -- lateral limits from cars alongside
  local liftWhy = nil
  local function lift(v, why)
    if v < throttleTarget then throttleTarget, liftWhy = v, why end
  end

  for j = 0, carsCount - 1 do
    local o = frame[j]
    if j ~= i and o.valid and not o.pit then
      local d = wrap(o.prog - f.prog) * trackLen
      local ad = math.abs(d)
      if ad < nearest then nearest = ad end
      local oc = cars[j]
      local oLen = oc and oc.length or 4.5
      local oW = oc and oc.width or 1.9
      local isPlayer = o.player
      if isPlayer and ad < nearestPlayer then nearestPlayer = ad end
      local extra = isPlayer and cfg.playerMargin or 0
      local latDiff = o.lat - f.lat
      local sameLane = math.abs(latDiff) < halfW + oW * 0.5 + 0.3 + extra

      if d < 0 and d > -60 then
        -- a car at least a lap ahead closing from behind: blue flag
        if isRace and raceTime > 20 and o.dist - f.dist > 0.5 and ad < lapperDist then
          lapper, lapperDist, lapperLat = j, ad, latDiff
        elseif d > -40 and o.speed > 10 then
          -- someone close behind: pressure, and maybe an attacker to defend against
          local headway = -d / math.max(o.speed, 1)
          if headway < 1.0 then pressure = math.max(pressure, 1 - headway) end
          if headway < 0.9 and o.speed - f.speed > -0.5 and ad < attackerDist then
            attacker, attackerDist, attackerLat = j, ad, latDiff
            attackerAlongside = ad < (c.length + oLen) * 0.5 + 2
          end
        end
      end

      if cfg.avoidance and d > 0 and d < 220 then
        local gap = d - (c.length + oLen) * 0.5
        local closing = f.speed - o.speed

        -- stopped or very slow car ahead (spin, crash, stall). A car slowing down for the pit
        -- entry is not a hazard: it's handled like any slower car below.
        local stopped = f.speed > 8 and not (o.pitBound and o.speed > 3) and not o.queued
          and ((raceTime > 10 and o.speed < 8) or o.speed < 3)
        if stopped then
          if math.abs(latDiff) < halfW + oW * 0.5 + 1.5 + extra then
            local leftRoom = f.sideL + o.lat
            local rightRoom = f.sideR - o.lat
            local dir = rightRoom > leftRoom and 1 or -1
            want(o.lat + dir * (halfW + oW * 0.5 + 1.0 + extra), 4, 'avoiding stopped car')
            local safeV = math.sqrt(2 * (7 - wet * 2.5) * math.max(gap - 8, 0)) + 6
            if f.speed > safeV then lift(0, 'stopped car ahead') ; hazardBrake = gap < 60 end
          elseif gap < 80 and math.abs(latDiff) < 6 then
            lift(0.8, 'stopped car beside the line')  -- a little care passing a wreck, like a yellow flag
          end
        elseif (sameLane or (closing > 3 and math.abs(latDiff) < halfW + oW * 0.5 + 0.8 + extra)) and gap < 90 then
          if gap < followGap then follow, followGap, followClosing = j, gap, closing end
          -- right behind the player and still closing going into a braking zone: back off, never
          -- risk a tap on the gearbox. Between AI cars, AC's own following is left alone so they
          -- can slipstream and outbrake each other.
          local brakingZone = cornerDist < f.speed * f.speed / 14 + 40
          if isPlayer and brakingZone and gap < 0.45 * (1 + wet * 0.5) * f.speed and closing > 1 then
            lift(0.5, 'too close to you into the braking zone')
            caution = math.max(caution, 1.8)
          end
          local inLine = math.abs(latDiff) < halfW + oW * 0.5 + 0.3 + extra   -- would actually hit it
          if closing > 0.3 and inLine then
            local ttc = gap / closing
            -- emergency brake when the gap is about to be smaller than the distance needed to
            -- scrub off the speed difference (plus a margin, bigger behind the player and in the wet)
            local decel = 7 - wet * 2.5
            local needed = closing * closing / (2 * decel)
            if isPlayer then needed = (needed + 6) * 1.15 else needed = needed * 1.1 + 1.5 end
            if gap < needed then
              lift(0, 'emergency braking')
              if isPlayer or closing > 4 or gap < 1.5 then hazardBrake = true end
            end
            if isPlayer then
              local headway = gap / math.max(f.speed, 1)
              if ttc < 1.8 then
                lift(0.2, 'closing fast on you')
              elseif ttc < 3 or headway < 0.4 then
                lift(0.6, 'closing on you')
              end
              if gap < 30 then caution = math.max(caution, 2.0) end
            end
          end
        end
      end

      -- side by side: overlapping longitudinally and close laterally; respectful drivers leave more room
      -- Every car alongside sets a limit on how far we may move towards it; we keep within those
      -- limits and otherwise hold our line (no drifting off to the edges, no swerving towards a
      -- car on the other side).
      local room = 0.5 + 0.4 * p.respect + extra
      local overlap = ad < (c.length + oLen) * 0.5 + 1.5
      local need = halfW + oW * 0.5 + room
      if cfg.sideBySide and overlap and math.abs(latDiff) < need + 0.8 then
        local onRight = latDiff > 0
        if math.abs(latDiff) < 0.3 then onRight = i < j end
        if onRight then sideHi = math.min(sideHi, o.lat - need)
        else sideLo = math.max(sideLo, o.lat + need) end
      end

      -- will we still fit at the next corner? Only matters when we are actually alongside: then,
      -- on the side where the track runs out at the corner, back out and tuck in behind unless
      -- clearly ahead (and always when the other car is the player). A car merely behind is
      -- handled by the pass logic, which never picks a lane that runs out at the corner.
      if cfg.sideBySide and cornerDist < 120 and math.abs(latDiff) > 1.0 and d > -(c.length * 0.6) and d < 30 then
        local mySide = (f.lat < o.lat) and -1 or 1
        local edge = mySide < 0 and -cornerL or cornerR
        local needRoom = halfW * 2 + oW * 0.5 + 0.7 + extra
        if math.abs(edge - o.lat) < needRoom then
          if overlap and (d > -(c.length * 0.3) or isPlayer) then
            squeezed = true
            lift(0.35, 'backing out, no room at the corner')
            caution = math.max(caution, 1.8)
            -- level or behind and not slower: lifting isn't enough, brake to drop back
            if f.speed > o.speed - 0.5 then hazardBrake = true end
          end
        end
      end
    end
  end

  -- side by side: drive as close to the racing line as the cars alongside allow. When the line
  -- itself leaves them their room, AC keeps driving its own line (holding a fixed spot across the
  -- track would make the car slow through the corners). Boxed in between two cars: take the
  -- middle and drop back out of the sandwich.
  if sideLo > -1e8 or sideHi < 1e8 then
    if sideLo <= sideHi then
      local target = clamp(0, sideLo, sideHi)
      if math.abs(target) > 0.05 or c.offsetActive then want(target, 3, 'side by side, giving room') end
    elseif sideLo - sideHi < 0.8 then
      want((sideLo + sideHi) * 0.5, 3, 'three wide, keeping to the middle')  -- tight, still a safe gap each side
    else
      want((sideLo + sideHi) * 0.5, 3, 'boxed in, dropping back')
      lift(0.6, 'boxed in, dropping back')
    end
  end

  -- blue flag: being lapped. After a personal delay (a gentleman moves over at once, a hothead
  -- makes them wait a few seconds) move off the racing line to the side away from the faster car.
  local yielding = false
  if lapper >= 0 then
    c.blueTimer = c.blueTimer + dt
    if c.blueTimer > p.blueDelay then
      if c.yieldAgainst ~= lapper or not c.yieldDir or c.yieldDir == 0 then
        local dir = -sign(lapperLat)
        if math.abs(lapperLat) < 0.5 then dir = (inside ~= 0) and -inside or ((f.sideR - f.lat > f.sideL + f.lat) and 1 or -1) end
        c.yieldDir, c.yieldAgainst = dir, lapper
        c.yieldLat = f.lat + dir * 2.5  -- one move to a fixed line, no drifting to the edge
      end
      local target = clamp(c.yieldLat or f.lat, edgeL, edgeR)
      if laneFree(i, lapper, target, halfW, 15, trackLen, 0.5) then
        want(target, 2.5, 'letting faster car by')
        yielding = true
        -- once it's close, lift a little so it gets through on the straight (polite drivers lift more)
        if lapperDist < 25 and cornerDist > 60 then
          lift(clamp(1.05 - p.respect * 0.2, 0.75, 0.95), 'letting faster car by')
        end
      end
    end
  else
    c.blueTimer = 0
    c.yieldDir, c.yieldAgainst = 0, -1
  end

  -- frustration builds while stuck behind the same car
  if follow >= 0 and followGap < 30 and followClosing > -1.5 and not frame[follow].pitBound then
    c.stuck = c.stuck + dt
  else
    c.stuck = math.max(0, c.stuck - dt * 0.5)
  end
  c.frustration = clamp(c.stuck / p.patienceTime, 0, 1)
  c.pressure = c.pressure + (pressure - c.pressure) * clamp(dt * 2, 0, 1)

  -- catching a slower car: pass it on a free side (when the driver's patience allows), or tuck in behind.
  -- No racing moves while heading for the pits or letting a leader by.
  local hunting, lapping = false, false
  local racing = not f.pitBound and not yielding
  if follow >= 0 then
    local o = frame[follow]
    local oW = cars[follow] and cars[follow].width or 1.9
    local isPlayer = o.player
    local extra = isPlayer and cfg.playerMargin or 0
    local needClosing = p.passClosing * (1 - c.frustration * 0.8) * (1 + wet * (1 - p.risk))
    local passGap = p.passGap
    -- opportunists strike when the car ahead slips up or is busy fighting someone else
    local oc = cars[follow]
    if oc and (oc.mistakeKind or oc.mood == 'attacking' or oc.mood == 'under pressure' or oc.mood == 'defending') then
      needClosing = needClosing * (1 - p.opportunism * 0.9)
      passGap = passGap + p.opportunism * 20
    end
    -- lapping a backmarker (or passing a car heading for the pits): just go, no duel
    if isRace and (f.dist - o.dist > 0.5 or o.pitBound) then
      needClosing, passGap, lapping = 0, passGap + 20, true
    end
    -- held up: sitting right behind at the same speed means they are slower than we would go
    -- (AC's AI matches the speed of the car ahead, so there is no closing speed to go by)
    if followGap < 25 and math.abs(followClosing) < 2 then c.heldT = (c.heldT or 0) + dt
    else c.heldT = math.max(0, (c.heldT or 0) - dt * 2) end
    local heldUp = c.heldT > 0.8 + p.patience * 2.5 * (1 + wet)
    local wantsPass = (followClosing > needClosing and followGap < passGap) or (heldUp and followGap < 25)
      or (c.frustration > 0.5 and followGap < 20)
    local side = 0
    if cfg.overtake and racing and wantsPass and not squeezed then
      -- safe drivers want a full car width plus room; risk takers squeeze through tighter gaps (never against the player)
      local laneGap = (0.3 + 0.4 * p.respect) * (1 - p.risk * 0.45) + extra
      local spare = 0.75 - p.risk * 0.45
      local function laneFor(s) return o.lat + s * (halfW + oW * 0.5 + laneGap) end
      local function usable(s)
        local t = laneFor(s)
        if t < edgeL or t > edgeR then return false end
        if cornerDist < 100 and (t < -cornerL + halfW + 0.3 or t > cornerR - halfW - 0.3) then return false end
        return laneFree(i, follow, t, halfW, followGap, trackLen, spare)
      end
      if c.passTarget == follow and c.passSide ~= 0 and usable(c.passSide) then
        side = c.passSide  -- stick to the chosen side, no dithering
      else
        local first
        if p.overtaking >= 0.5 and inside ~= 0 then
          first = inside  -- good overtakers set the pass up on the inside of the next corner
        else
          local roomL = o.lat + f.sideL
          local roomR = f.sideR - o.lat
          first = roomR > roomL and 1 or -1
        end
        if usable(first) then side = first elseif usable(-first) then side = -first end
      end
      -- going round the outside into a corner: only risk takers keep it up close to the turn-in
      if side ~= 0 and inside ~= 0 and side == -inside and followGap > 3
        and cornerDist < 40 + (1 - p.risk) * 40 and p.risk < 0.7 and not lapping then
        side = 0
      end
      if side ~= 0 then
        want(laneFor(side), 2, lapping and 'lapping a slower car' or (side < 0 and 'overtaking on the left' or 'overtaking on the right'))
        hunting = true
      end
    end
    c.passTarget, c.passSide = follow, side
    -- about to run into them before we're out of their lane: a short lift (the emergency rule
    -- above handles real danger; AC's own AI handles ordinary following)
    if followClosing > 0.3 and not isPlayer then
      local ttc = followGap / followClosing
      local stillBehind = math.abs(f.lat - o.lat) < halfW + oW * 0.5 + 0.2
      if ttc < 1.0 and followGap < 15 and stillBehind then lift(0.6, 'closing in, no room yet') end
    end
  else
    c.passTarget, c.passSide = -1, 0
    c.heldT = 0
  end

  -- defending: one move to cover the inside of the next corner when someone attacks from behind.
  -- Never when the attacker is already alongside, never into an occupied lane, never against a car
  -- that is lapping us, and against the player only when the move is made early (player more than 15 m back).
  local defending = false
  local defendZone = cornerDist > 15 and cornerDist < f.speed * f.speed / 14 + 60
  if attacker >= 0 and racing and not hunting and not startPhase and p.defending > 0.35 and defendZone then
    local isPlayer = frame[attacker].player
    if attackerAlongside or (isPlayer and attackerDist < 15) then
      c.defendDir = c.defendDir or 0  -- keep whatever line we already have, no more moves
    else
      if not c.defendDir or c.defendDir == 0 or c.defendAgainst ~= attacker then
        local dir = inside
        if dir == 0 and p.defending > 0.7 then dir = sign(attackerLat) end  -- strong defenders cover the side they're lining up on
        c.defendDir, c.defendAgainst = dir, attacker
        c.defendLat = clamp(f.lat + dir * (0.8 + p.defending * 2.0), edgeL, edgeR)  -- one move, fixed line
      end
      if c.defendDir ~= 0 and c.defendLat then
        local target = clamp(c.defendLat, edgeL, edgeR)
        if laneFree(i, -1, target, halfW, 10, trackLen, 0.6) then
          want(target, 1.5, c.defendDir < 0 and 'defending the left' or 'defending the right')
          defending = true
        end
      end
    end
  else
    c.defendDir, c.defendAgainst = 0, -1
  end

  -- start: each driver reacts to the lights differently; hold the grid lane briefly
  if startPhase and raceTime < p.reaction then lift(0, 'reacting to the lights') end
  if startPhase and cfg.startSafety and c.gridLat and not pushTarget then
    local hold = 1 - clamp((c.travelled - 120) / 120, 0, 1)
    if hold > 0 then
      c.offset = clamp(c.gridLat * hold, edgeL, edgeR)
      c.offsetActive = true
      c.offsetHold = 0.5
      plan = plan or 'holding grid lane'
    end
  end

  -- mistakes ------------------------------------------------------------------
  local safeForMistake = nearest > 12 and nearestPlayer > 40 and (follow < 0 or followGap > 30)
  if c.mistakeKind then
    -- an ongoing mistake: hesitation lifts the throttle, running wide drifts off line
    c.mistakeTime = c.mistakeTime - dt
    if c.mistakeTime <= 0 or not safeForMistake then
      c.mistakeKind = nil
    elseif c.mistakeKind == 'hesitated' then
      lift(0.6, 'mistake: hesitated')
    elseif c.mistakeKind == 'ran wide' then
      -- a moment off line (about a metre and a half), not a trip to the edge of the track
      want(clamp(c.mistakeLat or f.lat, edgeL, edgeR), 1, 'mistake: ran wide')
    end
  elseif cfg.mistakes and not startPhase and raceTime > 45 then
    c.mistakeCooldown = c.mistakeCooldown - dt
    if c.mistakeCooldown <= 0 then
      c.mistakeCooldown = 1  -- check once a second
      if safeForMistake and f.speed > 20 then
        local perMin = p.mistakeRate * cfg.mistakeScale
          * (1 + c.pressure * p.nerves * 3 + c.frustration * p.temper * 2)
          * (1 + wet * (1 + p.nerves))        -- the wet catches nervous drivers out
          * (1 + math.min(lap, 30) * 0.01)    -- a little tired late on
        if c.rnd() < perMin / 60 then
          -- pick a mistake that fits the driver
          local wLock = (car.brake > 0.3) and (0.3 + math.max(0, p.braking - 1) * 30) or 0
          local wSpin = (car.gas > 0.5) and (0.3 + p.aggr * 0.6) or 0
          local wHes = 0.2 + p.nerves * 0.6
          local wWide = 0.2 + (1 - p.consistency) * 0.8
          local roll = c.rnd() * (wLock + wSpin + wHes + wWide)
          local severity = 0.6 + (1 - p.consistency) * 0.8   -- inconsistent drivers make bigger ones
          if roll < wLock then
            physics.setAIBrakeMistake(i, 0.15 + 0.35 * severity * c.rnd())
            c.lastMistake = 'locked up'
          elseif roll < wLock + wSpin then
            physics.setAITractionMistake(i, 0.15 + 0.25 * severity * c.rnd(), clamp(0.4 + severity * 0.25, 0.4, 0.8))
            c.lastMistake = 'wheelspin'
          elseif roll < wLock + wSpin + wHes then
            c.mistakeKind, c.mistakeTime = 'hesitated', 0.5 + severity * 0.6
            c.lastMistake = 'hesitated'
          else
            c.mistakeKind, c.mistakeTime = 'ran wide', 0.8 + severity * 0.8
            c.mistakeDir = (f.sideR - f.lat > f.sideL + f.lat) and 1 or -1
            c.mistakeLat = f.lat + c.mistakeDir * (1 + severity * 0.5)
            c.lastMistake = 'ran wide'
          end
          c.mistakes = c.mistakes + 1
          stats.mistakes = stats.mistakes + 1
          c.mistakeCooldown = 40 + c.rnd() * 40
          plan = 'mistake: ' .. c.lastMistake
        end
      end
    end
  end

  -- apply lateral target
  if pushTarget then
    if not c.offsetActive then c.offset = f.lat end
    local target = clamp(pushTarget, edgeL, edgeR)
    local rate = pushPriority <= 2.5 and 2.5 or 4
    c.offset = c.offset + clamp(target - c.offset, -rate * dt, rate * dt)
    c.offsetActive = true
    c.offsetHold = 1.2
    c.lineTarget = target
    plan = pushReason
  elseif c.offsetActive then
    c.offsetHold = c.offsetHold - dt
    -- close to a corner, let go sooner so the car can take its proper line through it
    if cornerDist < 50 then c.offsetHold = math.min(c.offsetHold, 0.2) end
    if c.offsetHold <= 0 then
      local back = (cornerDist < 50) and 2.5 or 1.0
      local nextOffset = c.offset - clamp(c.offset, -back * dt, back * dt)
      if laneFree(i, -1, nextOffset, halfW, -12, trackLen, 0.3, c.length + 1) then  -- only cars beside us block it
        c.offset = nextOffset  -- ease back to the racing line
        plan = plan or 'back to racing line'
      elseif cornerDist < 120 and (c.offset < -cornerL + halfW + 0.3 or c.offset > cornerR - halfW - 0.3) then
        -- our lane runs out at the corner and the line is taken: drop back behind and rejoin there
        squeezed = true
        lift(0.5, 'backing out, no room at the corner')
        if f.speed > 15 then hazardBrake = true end
      else
        plan = plan or 'waiting for room to rejoin the line'
      end
    end
    c.lineTarget = 0
  end
  if c.offsetActive then
    if math.abs(c.offset) < 0.05 and c.offsetHold <= 0 then
      c.offsetActive = false
      c.offset = 0
      physics.setAISplineOffset(i, 0, false)
    else
      physics.setAISplineAbsoluteOffset(i, c.offset, false)
    end
  end

  -- backing out lasts a moment, not just the frames the squeeze is detected
  if squeezed then c.squeezeT = 0.8 elseif (c.squeezeT or 0) > 0 then
    c.squeezeT = c.squeezeT - dt
    lift(0.5, 'backing out, no room at the corner')
    squeezed = true
  end

  -- throttle: drop instantly, recover smoothly
  if throttleTarget < c.throttle then c.throttle = throttleTarget
  else c.throttle = math.min(throttleTarget, c.throttle + 3 * dt) end
  physics.setAIThrottleLimit(i, c.throttle)
  if squeezed then plan = 'backing out, no room at the corner'
  elseif not plan and c.throttle < 0.95 then plan = hazardBrake and 'emergency braking' or (liftWhy or 'lifting') end
  c.liftWhy = (c.throttle < 0.9) and (liftWhy or 'recovering') or nil

  if hazardBrake and c.brakeCooldown <= 0 then
    physics.setAIStopCounter(i, 0.25)
    c.brakeCooldown = 0.3
    stats.brakes = stats.brakes + 1
    c.brakesN = (c.brakesN or 0) + 1
  end

  physics.setAIAggression(i, aggr)
  physics.setAICaution(i, clamp(caution, 0, 16))
  c.aggrNow, c.cautionNow = aggr, caution

  -- mood for the driver list
  if c.mistakeKind then c.mood = c.mistakeKind
  elseif yielding then c.mood = 'letting by'
  elseif f.pitBound then c.mood = 'pitting'
  elseif lapping and hunting then c.mood = 'lapping'
  elseif c.frustration > 0.5 then c.mood = 'frustrated'
  elseif hunting then c.mood = 'attacking'
  elseif defending then c.mood = 'defending'
  elseif c.pressure > 0.5 then c.mood = 'under pressure'
  elseif follow >= 0 and followGap < 40 then c.mood = 'following'
  else c.mood = 'calm' end
  if c.pitWhy and not plan then plan = 'heading for the pits (' .. c.pitWhy .. ')' end
  c.plan = plan or 'AC driving on its own'
  c.followGap = follow >= 0 and followGap or nil
  -- totals for the race recorder
  c.tally = c.tally or {}
  c.tally[c.plan] = (c.tally[c.plan] or 0) + dt
  c.driveTotal = (c.driveTotal or 0) + dt
  if c.throttle < 0.9 then c.liftTotal = (c.liftTotal or 0) + dt end
end

-- pit stops ----------------------------------------------------------------------
-- With "Mandatory pit stops" above 0, every AI car makes at least that many stops in a race, spread
-- over the race in its own way (patient drivers stop later). Stops AC makes on its own count too.
-- Any car may also come in for fuel it cannot finish on, or for heavy damage. AC's pit crew does the
-- service (fuel, tyres, repairs) as it does for its own stops.
local function raceLength()
  if not ac.getSession then return nil end
  local ok, s = pcall(ac.getSession, sim.currentSessionIndex)
  if not ok or not s then return nil end
  if s.isTimedRace and (s.durationMinutes or 0) > 0 then return nil, s.durationMinutes * 60 end
  if (s.laps or 0) > 0 then return s.laps, nil end
  return nil
end

local function pitPlan(c)
  local need = math.floor((cfg.pitStops or 0) + 0.5)
  local pp = c.pits
  if pp and pp.need == need then return pp end
  pp = { need = need, done = pp and pp.done or 0, extra = pp and pp.extra or 0, wasIn = pp and pp.wasIn or false,
    stopped = false, enterT = 0, askT = 0, lastDist = pp and pp.lastDist, laps = pp and pp.laps or {}, targets = {} }
  -- each driver's own timing: patient drivers run long, impatient ones stop early
  local rnd = seededRandom(hashString(c.p.name) + cfg.seed * 131 + 17)
  local bias = (c.p.patience - 0.5) * 0.5
  for k = 1, need do
    pp.targets[k] = clamp((k + bias + (rnd() - 0.5) * 0.5) / (need + 1), 0.08, 0.95)
  end
  table.sort(pp.targets)
  c.pits = pp
  return pp
end

local function pitTick(i, dt)
  local f, c = frame[i], cars[i]
  if not c then return end
  local car = f.car
  local pp = pitPlan(c)
  -- count stops: a visit to the pit lane that included a stop (a car that started from the pits does not count)
  if f.pit then
    if not pp.wasIn then pp.wasIn, pp.stopped, pp.enterT = true, false, raceTime end
    if car.isInPit or f.speed < 0.5 then pp.stopped = true end
    c.pitWhy = nil
    return
  elseif pp.wasIn then
    pp.wasIn = false
    if pp.stopped and pp.enterT > 2 then
      pp.done = pp.done + 1
      pp.lastDist = f.dist
      pp.laps[#pp.laps + 1] = car.lapCount + 1
    end
  end

  local laps, duration = raceLength()
  local progress, lapsLeft
  if laps then
    progress, lapsLeft = f.dist / laps, laps - f.dist
  elseif duration then
    local lapTime = (car.bestLapTimeMs or 0) > 0 and car.bestLapTimeMs / 1000 or 120
    progress, lapsLeft = raceTime / duration, (duration - raceTime) / lapTime
  else
    c.pitWhy = nil
    return
  end
  local sinceLast = pp.lastDist and (f.dist - pp.lastDist) or 99
  local why = nil
  if pp.done < pp.need and sinceLast > 1 and f.dist > 0.5 then
    -- due by this driver's plan, or no later than it takes to still fit every stop before the flag
    if progress >= pp.targets[pp.done + 1] or lapsLeft < (pp.need - pp.done) + 1.5 then
      why = string.format('mandatory stop %d of %d', pp.done + 1, pp.need)
    end
  end
  if not why and lapsLeft > 2 and sinceLast > 2 and pp.extra < 2 then
    local dmg = 0
    if car.damage then for z = 0, 3 do dmg = math.max(dmg, tonumber(car.damage[z]) or 0) end end
    if dmg > 45 then
      why = 'repairs'
    elseif (car.fuelPerLap or 0) > 0 and car.fuel and car.fuel < car.fuelPerLap * 1.5 then
      why = 'fuel'
    end
  end
  if why and why ~= c.pitWhy and (why == 'repairs' or why == 'fuel') then pp.extra = pp.extra + 1 end
  c.pitWhy = why
  if why then
    pp.askT = pp.askT - dt
    if pp.askT <= 0 and physics.setAIPitStopRequest then
      physics.setAIPitStopRequest(i, true)
      pp.askT = 2
    end
  end
end

-- race recorder -----------------------------------------------------------------
-- Once a second, one line per AI car to Documents/Assetto Corsa/logs/HumanAI-race.csv, plus a
-- per-driver summary in HumanAI-race-summary.txt. Saved every 15 s, so a race that was quit
-- early is still there. Qualifying and practice go to HumanAI-qualify.csv and HumanAI-practice.csv; each session replaces the last one of its kind.
local VERSION = '1.5.1'
local rec = { lines = {}, t = 0, saveT = 0, kind = 'race' }
local recHeader = 'time_s,car,driver,type,lap,position,kmh,throttle_limit,line_m,plan,lift_reason,mood,gap_ahead_m,held_up_s,contact'

local function recFolder()
  if not (ac.getFolder and ac.FolderID and io and io.saveAsync) then return nil end
  local ok, dir = pcall(ac.getFolder, ac.FolderID.ACDocuments)
  if not ok or type(dir) ~= 'string' or dir == '' then return nil end
  return dir .. '/logs/'
end

local function csv(v)
  v = tostring(v == nil and '' or v):gsub('"', "'")
  if v:find(',') then return '"' .. v .. '"' end
  return v
end

local function recSave()
  local dir = recFolder()
  if not dir or #rec.lines == 0 then return end
  pcall(io.saveAsync, dir .. 'HumanAI-' .. rec.kind .. '.csv', recHeader .. '\n' .. table.concat(rec.lines, '\n') .. '\n')
  local list = {}
  for i, c in pairs(cars) do if c.driveTotal and c.driveTotal > 0 then list[#list + 1] = { i = i, c = c } end end
  table.sort(list, function(a, b) return (a.c.lastPos or 99) < (b.c.lastPos or 99) end)
  local out = { string.format('Human AI %s ' .. rec.kind .. ' recorder: %d cars, %.0f s of racing, %d car contacts, %d hard brakes, %d mistakes',
    VERSION, #list, raceTime, stats.contacts, stats.brakes, stats.mistakes), '' }
  for _, e in ipairs(list) do
    local c = e.c
    local plans = {}
    for k, v in pairs(c.tally or {}) do plans[#plans + 1] = { k, v } end
    table.sort(plans, function(a, b) return a[2] > b[2] end)
    local top = {}
    for k = 1, math.min(5, #plans) do top[#top + 1] = string.format('%s %.0f%%', plans[k][1], plans[k][2] / c.driveTotal * 100) end
    out[#out + 1] = string.format('P%-2d %-24s %-15s places gained %d, contacts %d, hard brakes %d, throttle cut %.0f%% of the time, mistakes %d',
      c.lastPos or 0, c.p.name, c.p.archetype, c.gained or 0, c.contactsN or 0, c.brakesN or 0,
      (c.liftTotal or 0) / c.driveTotal * 100, c.mistakes or 0)
    if c.pits and (c.pits.done > 0 or c.pits.need > 0) then
      top[#top + 1] = string.format('pit stops %d%s%s', c.pits.done, c.pits.need > 0 and (' of ' .. c.pits.need .. ' required') or '',
        #c.pits.laps > 0 and (' (lap ' .. table.concat(c.pits.laps, ', ') .. ')') or '')
    end
    out[#out + 1] = '      ' .. table.concat(top, ', ')
  end
  pcall(io.saveAsync, dir .. 'HumanAI-' .. rec.kind .. '-summary.txt', table.concat(out, '\n') .. '\n')
end

local function recTick(dt)
  if not cfg.recorder then return end
  rec.t = rec.t + dt
  if rec.t >= 1 then
    rec.t = rec.t - 1
    for i, c in pairs(cars) do
      local f = frame[i]
      if f and f.valid and f.ai and f.car then
        local car = f.car
        local pos = car.racePosition
        if c.lastPos and pos and pos > 0 and pos < c.lastPos then c.gained = (c.gained or 0) + (c.lastPos - pos) end
        if pos and pos > 0 then c.lastPos = pos end
        if #rec.lines < 100000 then
          rec.lines[#rec.lines + 1] = table.concat({
            string.format('%.0f', raceTime), i, csv(c.p.name), csv(c.p.archetype), car.lapCount, pos or '',
            string.format('%.0f', f.speed * 3.6), string.format('%.2f', c.throttle),
            c.offsetActive and string.format('%.1f', c.offset) or 'own', csv(c.plan), csv(c.liftWhy or ''), csv(c.mood),
            c.followGap and string.format('%.0f', c.followGap) or '', string.format('%.1f', c.heldT or 0), c.inContact and 1 or 0,
          }, ',')
        end
      end
    end
  end
  rec.saveT = rec.saveT + dt
  if rec.saveT >= 15 then rec.saveT = 0; recSave() end
end


function script.update(dt)
  if sim.isOnlineRace then status = 'Off: online race' return end
  if sim.isReplayActive then status = 'Paused: replay' return end
  if not physics.allowed() then status = 'Off: physics not allowed here' return end
  if sim.isPaused then return end

  if not cfg.enabled then
    restoreAll()
    status = 'Disabled'
    return
  end

  if sim.currentSessionIndex ~= sessionIndex then
    if #rec.lines > 0 then recSave() end
    rec.lines, rec.t, rec.saveT = {}, 0, 0
    sessionIndex = sim.currentSessionIndex
    raceTime = 0
    wasStarted = false
    cars = {}
    stats = { contacts = 0, brakes = 0, mistakes = 0 }
  end

  local trackLen = snapshot()
  local isRace = sim.raceSessionType == ac.SessionType.Race
  wetness = clamp(math.max(sim.rainWetness or 0, sim.rainWater or 0), 0, 1)

  if not sim.isSessionStarted then
    -- on the grid: remember each car's lane
    if wasStarted then stats = { contacts = 0, brakes = 0, mistakes = 0 }; rec.lines = {} end  -- restart
    raceTime = 0
    wasStarted = false
    for i = 0, carsCount - 1 do
      local f = frame[i]
      if f.valid and f.ai then
        local c = cars[i] or initCar(i)
        c.gridLat = f.lat
        c.pits, c.pitWhy = nil, nil
        c.travelled = 0
        c.mistakes, c.lastMistake, c.stuck, c.frustration = 0, '', 0, 0
        if cfg.startSafety and isRace then
          physics.setAICaution(i, 1.1)
          physics.setAIAggression(i, clamp((0.3 + c.p.aggr * 0.65) * (cfg.aggression / 0.7), 0, 0.95))
          applied = true
        end
      end
    end
    status = isRace and 'On the grid' or 'Waiting for session start'
    return
  end

  if not wasStarted then wasStarted = true; raceTime = 0 end
  raceTime = raceTime + dt
  local startPhase = isRace and raceTime < cfg.startSeconds

  for i = 0, carsCount - 1 do
    local f = frame[i]
    if f.valid and f.ai then
      updateCar(i, dt, trackLen, startPhase, isRace)
      if isRace then pitTick(i, dt) end
    end
  end
  rec.kind = isRace and 'race' or (sim.raceSessionType == ac.SessionType.Qualify and 'qualify' or 'practice')
  recTick(dt)
  applied = true
  status = startPhase and string.format('Start phase (%.0fs left)', cfg.startSeconds - raceTime) or 'Racing'
  if wetness > 0.05 then status = status .. string.format(' (wet %d%%)', math.floor(wetness * 100 + 0.5)) end
end

-- window ----------------------------------------------------------------------

local function slider(label, key, min, max, fmt)
  local v, changed = ui.slider(label, cfg[key], min, max, fmt)
  if changed then cfg[key] = v end
end

local function check(label, key)
  if ui.checkbox(label, cfg[key]) then cfg[key] = not cfg[key] end
end

local moodColors = {
  calm = rgbm(0.75, 0.75, 0.75, 1),
  following = rgbm(0.8, 0.8, 0.6, 1),
  attacking = rgbm(0.4, 0.9, 0.4, 1),
  defending = rgbm(0.45, 0.7, 1, 1),
  ['letting by'] = rgbm(0.3, 0.6, 1, 1),
  lapping = rgbm(0.6, 0.9, 1, 1),
  pitting = rgbm(0.7, 0.7, 0.9, 1),
  ['in pits'] = rgbm(0.6, 0.6, 0.6, 1),
  frustrated = rgbm(1, 0.55, 0.2, 1),
  ['under pressure'] = rgbm(1, 0.85, 0.3, 1),
  ['locked up'] = rgbm(1, 0.3, 0.3, 1),
  wheelspin = rgbm(1, 0.3, 0.3, 1),
  hesitated = rgbm(1, 0.3, 0.3, 1),
  ['ran wide'] = rgbm(1, 0.3, 0.3, 1),
}

local function pct(v) return string.format('%d%%', math.floor(v * 100 + 0.5)) end

local function driversTab()
  local list = {}
  for i, c in pairs(cars) do list[#list + 1] = c end
  if #list == 0 then
    ui.textWrapped('Drivers show up here once a session with AI cars is loaded.')
    return
  end
  table.sort(list, function(a, b)
    local pa, pb = ac.getCar(a.index).racePosition, ac.getCar(b.index).racePosition
    return pa < pb
  end)
  ui.columns(5, false, 'drivers')
  ui.setColumnWidth(0, 130)
  ui.setColumnWidth(1, 105)
  ui.setColumnWidth(2, 95)
  ui.text('Driver') ui.nextColumn()
  ui.text('Style') ui.nextColumn()
  ui.text('Now') ui.nextColumn()
  ui.text('Mistakes') ui.nextColumn()
  ui.text('Pits') ui.nextColumn()
  for _, c in ipairs(list) do
    local p = c.p
    ui.text(p.name)
    if ui.itemHovered() then
      ui.setTooltip(string.format(
        '%s: %s\n\nPace %s   Aggression %s   Patience %s\nNerves %s   Temper %s   Consistency %s\nRisk taking %s (%s)   Overtaking %s   Defending %s\nOpportunism %s   Form swings %s   Respect for space %s\nBraking point %+.1f%%   Start reaction %.2fs   Stint: %s\nForm this lap %+.1f%%',
        p.archetype, p.desc, pct(p.pace), pct(p.aggr), pct(p.patience), pct(p.nerves), pct(p.temper),
        pct(p.consistency), pct(p.risk), p.risk < 0.3 and 'safe driver' or (p.risk > 0.7 and 'risk taker' or 'balanced'),
        pct(p.overtaking), pct(p.defending), pct(p.opportunism), pct(p.formSwing), pct(p.respect),
        (p.braking - 1) * 100, p.reaction, p.stint, c.form * 100))
    end
    ui.nextColumn()
    ui.text(p.archetype) ui.nextColumn()
    ui.textColored(c.mood, moodColors[c.mood] or moodColors.calm) ui.nextColumn()
    ui.text(c.mistakes > 0 and string.format('%d (%s)', c.mistakes, c.lastMistake) or '-') ui.nextColumn()
    local pp = c.pits
    ui.text(pp and (pp.need > 0 and string.format('%d/%d', pp.done, pp.need) or tostring(pp.done)) or '-') ui.nextColumn()
  end
  ui.columns(1)
  ui.separator()
  ui.textWrapped('Hover a name to see that driver\'s traits. Personalities stay with each driver name between races.')
  if ui.button('Reshuffle personalities') then
    cfg.seed = cfg.seed + 1
    reshuffle()
  end
end

-- debug view: what the app is doing with every AI car right now
local function debugTab()
  check('Show each car\'s plan above it on track', 'debugLabels')
  ui.separator()
  local list = {}
  for _, c in pairs(cars) do list[#list + 1] = c end
  if #list == 0 then
    ui.textWrapped('Cars show up here once a session with AI cars is running.')
    return
  end
  table.sort(list, function(a, b) return ac.getCar(a.index).racePosition < ac.getCar(b.index).racePosition end)
  ui.columns(4, false, 'debug')
  ui.setColumnWidth(0, 120)
  ui.setColumnWidth(1, 175)
  ui.setColumnWidth(2, 70)
  ui.text('Driver') ui.nextColumn()
  ui.text('Plan') ui.nextColumn()
  ui.text('Line') ui.nextColumn()
  ui.text('Throttle / Aggr / Caution') ui.nextColumn()
  for _, c in ipairs(list) do
    ui.text(c.p.name) ui.nextColumn()
    ui.text(c.plan ~= '' and c.plan or '-') ui.nextColumn()
    ui.text(c.offsetActive and string.format('%+.1f m', c.offset) or 'own') ui.nextColumn()
    ui.text(string.format('%d%%  %.2f  %.2f', math.floor(c.throttle * 100 + 0.5), c.aggrNow or 0, c.cautionNow or 1)) ui.nextColumn()
  end
  ui.columns(1)
  ui.separator()
  ui.textWrapped('Line is the lateral target from the racing line in meters (negative = left), or "own" when AC drives its own line.')
end

local function settingsTab()
  check('Enabled', 'enabled')
  ui.separator()
  check('Clean race start (hold grid lanes briefly)', 'startSafety')
  slider('##start', 'startSeconds', 10, 120, 'Start phase: %.0f s')
  check('Avoid rear-ending and stopped cars', 'avoidance')
  check('Give room when side by side', 'sideBySide')
  check('Overtake slower cars (pull out and pass)', 'overtake')
  slider('##pm', 'playerMargin', 0, 2.5, 'Extra room around you: %.1f m')
  slider('##caution', 'caution', 0.8, 3, 'Following distance: %.2f')
  ui.separator()
  check('Override AI strength', 'paceOn')
  slider('##skill', 'skill', 0.8, 1.15, 'AI strength: %.2f')
  slider('##aggr', 'aggression', 0, 1, 'Aggression: %.2f')
  ui.separator()
  do
    local n = math.floor((cfg.pitStops or 0) + 0.5)
    local v, changed = ui.slider('##pits', n, 0, 5, n == 0 and 'Mandatory pit stops: none' or 'Mandatory pit stops: at least %.0f')
    if changed then cfg.pitStops = math.floor(v + 0.5) end
    if ui.itemHovered() then
      ui.setTooltip('Races only. Each AI car makes at least this many pit stops (fuel, tyres, repairs by AC\'s pit crew),\neach driver timing them their own way. With none, AC decides. Cars may still stop more often\nfor fuel they cannot finish on or for heavy damage.')
    end
  end
  ui.separator()
  check('Personality mistakes (only when nobody is close)', 'mistakes')
  slider('##mist', 'mistakeScale', 0, 3, 'Mistake frequency: x%.1f')
  ui.separator()
  check('Record sessions (Documents/Assetto Corsa/logs/HumanAI-race.csv etc.)', 'recorder')
  ui.separator()
  ui.textWrapped('Changes apply live. Untick Enabled to give the cars back to the stock AI.')
end

function windowMain(dt)
  ui.text('Status: ' .. status)
  ui.text(string.format('Car contacts: %d   Emergency brakes: %d   Mistakes: %d', stats.contacts, stats.brakes, stats.mistakes))
  ui.separator()
  ui.tabBar('tabs', function()
    ui.tabItem('Drivers', driversTab)
    ui.tabItem('Settings', settingsTab)
    ui.tabItem('Debug', debugTab)
  end)
end

-- 3D labels above each AI car (registered in manifest.ini as a transparent render callback)
local labelUp = vec3(0, 1.8, 0)
function draw3D()
  if not cfg.debugLabels or not cfg.enabled then return end
  for i, c in pairs(cars) do
    local car = ac.getCar(i)
    if car and car.isActive and c.plan ~= '' then
      local col = moodColors[c.mood] or moodColors.calm
      render.debugText(car.position + labelUp, c.p.name .. ': ' .. c.plan, col, 0.8)
    end
  end
end

-- test hook: only used by the offline test harness (tests/harness.lua), never set inside the game
if __HUMANAI_TEST then
  __HUMANAI_TEST.recSave = recSave
  __HUMANAI_TEST.cars = function() return cars end
  __HUMANAI_TEST.frame = function() return frame end
  __HUMANAI_TEST.cleanName = cleanName
  __HUMANAI_TEST.archetypes = archetypes
end
