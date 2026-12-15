# Human AI for Assetto Corsa

A Custom Shaders Patch Lua app that makes Assetto Corsa's AI race more like people do.

It doesn't replace AC's AI driver, because the game doesn't allow that. Instead it steers the stock AI many times a second through CSP's `physics.setAI*` functions: aggression, caution, throttle limit, braking point, racing line offset, AI strength and mistakes.

## What it does

**Cleaner racing**
- **Race start:** cars hold their grid lane for the first ~120 m, then race at full aggression. A slow starter is just a slower car to pass, not a crash to brake and swerve for.
- **Overtaking:** when a car catches a slower one, it pulls out to a free side and passes. A car sitting right behind another at the same speed knows it is being held up and goes for the gap within a few seconds (patient drivers wait a little longer). Once a car length ahead, it takes the racing line back.
- **Fewer crashes:** cars brake when they are about to hit the car ahead (only a car actually in their path), and slow down and steer around spun or stopped cars. Ordinary following is left to AC's own AI, so cars can sit in the slipstream and outbrake each other.
- **Side by side:** each car drives as close to the racing line as the cars next to it allow, with room to spare, instead of squeezing in or drifting off to the edge. Boxed in three wide, the middle car drops back.
- **Protects the player:** every AI car gives your car extra room (adjustable) and brakes earlier behind you.
- **Corners:** a car won't dive into a gap that closes at the next corner. If it's alongside on the side where the track runs out, it backs out and tucks in behind. A car that is just following stays on its line and keeps its speed. Cars only rejoin the racing line when nobody is alongside.
- **Blue flags:** lapped cars move over and let the leaders through. A Gentleman moves over at once, a Hothead makes them wait a few seconds. Leaders lap backmarkers without a fight, and nobody defends against a car that's lapping them.
- **Pit stops:** a car slowing for the pit entry isn't mistaken for a crashed car.
- **Rain:** in the wet, drivers brake earlier, keep more distance and wait longer to pass. Safe drivers adapt most, and nervous drivers make more mistakes.

**Driver personalities**

Every AI driver gets a lasting personality, tied to their driver name, so the same driver acts the same way in every race. Content Manager may add the AI level to names ("Jean Ogier (93%)"); that part is ignored, so a driver keeps their personality when their level changes. Content Manager also picks random names for each race, so a driver only comes back when Content Manager reuses the name. There are 15 types:

| Type | Style |
|---|---|
| Charger | Flat out from lap one, attacks everything, gets wheelspin when pushing |
| Professor | Smooth and precise, rarely makes mistakes, waits for a clean pass |
| Veteran | Experienced, fair racer, gets stronger as the race goes on |
| Rookie | Quick but raw, makes mistakes under pressure, fades late on |
| Hothead | Hates being stuck behind, lunges when frustrated |
| Gentleman | Gives plenty of room, patient, a bit slower |
| Late Braker | Gains time on the brakes, locks a wheel now and then |
| Tyre Whisperer | Slow first laps, then one of the fastest cars on track |
| Defender | Hard to pass: covers the inside into every corner |
| Reckless | Goes for every gap, brakes too late, makes the most mistakes on the grid |
| Overtake Expert | Sets up the pass, takes the inside, clean and decisive |
| Metronome | Safe lap-time machine: same lap every lap, never takes a risk |
| Qualifier | Very fast on an empty track, lost in traffic |
| Opportunist | Strikes the moment someone slips or two cars are fighting |
| Wildcard | Brilliant one lap, terrible the next |

Within a type, every trait is varied at random, so no two drivers are the same:

| Trait | Effect on track |
|---|---|
| Pace | the driver's own speed around the AI strength setting (default 1.03, adjustable up to 1.15) |
| Aggression | AC's own aggression value |
| Patience | how big a speed advantage they need before trying a pass, and how soon they get frustrated |
| Nerves | how much someone close behind causes mistakes |
| Temper | how much frustration turns into aggression and later braking |
| Consistency | how rarely they make mistakes and how steady their lap times are |
| Risk taking | safe driver to risk taker: how tight a gap they go for, how late they brake when attacking, following distance |
| Overtaking | picks the inside of the next corner and commits from further back |
| Defending | one move to cover the inside going into the braking zone when attacked, never into a car alongside; the rest of the lap is driven on the normal line |
| Opportunism | attacks when the car ahead makes a mistake or is busy fighting someone else |
| Form swings | how much lap times change from lap to lap |
| Respect | how much room they leave when side by side |
| Braking point | brakes a little earlier or later than the car's default |
| Start reaction | 0.03 to 0.45 s reaction to the lights |
| Stint | fast early, builds up, fades, or steady |

**Practice and qualifying:** nobody is racing, so the app only sets each driver's pace and braking point. The driving is AC's own AI, with a bit more following distance and calmer aggression so a queue leaving the pits doesn't push into itself. There's no forced braking, no throttle cuts and no line changes. (Up to 1.5.0 the race rules also ran in qualifying, and a queue leaving the pits could brake one car after another until AC retired the stuck cars.) In races, a slow car with another car right ahead of it counts as a queue, not a crash.

**Mandatory pit stops (optional):** in Settings, set "Mandatory pit stops" from none to 5. Every AI car then makes at least that many stops in a race, timed in its own way: patient drivers run long, impatient ones stop early, and no stop falls on the first or last lap. AC's pit crew does the service (fuel, tyres, repairs), the same as for AC's own stops, and stops AC makes on its own count toward the minimum. With none set, AC decides. Either way a car can still come in for fuel it can't finish on or for heavy damage. The Drivers tab shows each car's stops, and the race summary lists the laps they were made on. This works in races with a set number of laps and in timed races.

**Session recorder:** during every race the app writes `Documents/Assetto Corsa/logs/HumanAI-race.csv` (once a second for every AI car: speed, throttle limit, line, what the app was doing and why) and `HumanAI-race-summary.txt` (per driver: places gained, contacts, hard brakes, how often the throttle was cut and what the car spent its time doing). It's saved every 15 seconds, so a race you quit early is still recorded. Qualifying and practice are recorded the same way to `HumanAI-qualify.csv` / `HumanAI-practice.csv` with their own summaries. Each session replaces the last one of its kind. It can be switched off in the Settings tab.

**Moods and mistakes:** drivers get frustrated when stuck behind someone and come under pressure when someone is close behind. Mistakes match the driver: late brakers lock up, aggressive drivers get wheelspin, nervous ones hesitate and inconsistent ones run wide. For safety, mistakes only happen with space around the car and the player at least 40 m away.

## Install

Needs Custom Shaders Patch (built and tested on 0.3.2-preview2). Works in offline races only.

1. Download the release zip and extract it into your Assetto Corsa folder, so you end up with `assettocorsa/apps/lua/HumanAI/HumanAI.lua`.
2. Start an offline race. The app runs by itself.
3. To open its window, choose **Human AI** from the in-game app list.

## The window

- **Drivers tab:** every AI driver in race order, with their type, what they're doing right now and their mistakes. Hover over a name to see all their traits. **Reshuffle personalities** hands out new ones.
- **Debug tab:** what the app is doing with every car right now ("overtaking on the left", "letting faster car by", "backing out, no room at the corner"), its line, throttle limit, aggression and following distance. Tick **Show each car's plan above it on track** to see the same as labels above the cars.
- **Settings tab:** each feature can be switched on or off, and there are sliders for AI strength, aggression, following distance, extra room around the player and mistake frequency. Untick **Enabled** to give the cars back to the stock AI.

## Tests

`tests/` holds an offline harness: it runs the app on [fengari](https://github.com/fengari-lua/fengari) (Lua in JavaScript) against mocked CSP functions and a simple simulated race. It checks a 16-car race with the UI (including how often the app lifts or brakes cars on its own), the start, following a car into a corner, two cars side by side, being held up behind a slower car, defending, how fast the field gets away at the start, a stalled car, blue flags, passing the player, autopilot, a car entering the pits, a qualifying pit-exit queue, a slow queue in a race, mandatory pit stops (none, two in a lap race, one in a timed race, a damaged car coming in), rain, driver names, personality variety and handing cars back to the stock AI.

```
cd tests
npm install
npm test
```

The simulated cars are a rough stand-in for AC's AI, so passing tests mean the app makes sensible decisions, not that AC's real AI reacts exactly the same way.

## License

MIT
