# Human AI for Assetto Corsa

A Custom Shaders Patch Lua app that makes Assetto Corsa's AI race more like people do.

It doesn't replace AC's AI driver, because the game doesn't allow that. Instead it steers the stock AI many times a second through CSP's `physics.setAI*` functions: aggression, caution, throttle limit, braking point, racing line offset, AI strength and mistakes.

## What it does

**Cleaner racing**
- **Race start:** cars hold their grid lane for the first ~120 m, then race. Slow starters get passed instead of the whole field queuing behind them.
- **Overtaking:** when a car catches a slower one, it pulls out to a free side and passes. It only lifts when both sides are blocked.
- **Fewer crashes:** cars brake when they are about to hit the car ahead, and slow down and steer around spun or stopped cars. Ordinary following is left to AC's own AI, so cars can sit in the slipstream and outbrake each other.
- **Side by side:** each car keeps its lane with room to the cars next to it, instead of squeezing in or drifting off to the edge. Boxed in three wide, the middle car drops back.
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
| Defending | one move to cover the inside when attacked, never into a car alongside |
| Opportunism | attacks when the car ahead makes a mistake or is busy fighting someone else |
| Form swings | how much lap times change from lap to lap |
| Respect | how much room they leave when side by side |
| Braking point | brakes a little earlier or later than the car's default |
| Start reaction | 0.03 to 0.45 s reaction to the lights |
| Stint | fast early, builds up, fades, or steady |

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

`tests/` holds an offline harness: it runs the app on [fengari](https://github.com/fengari-lua/fengari) (Lua in JavaScript) against mocked CSP functions and a simple simulated race. It checks a 16-car race with the UI (including how often the app lifts or brakes cars on its own), the start, following a car into a corner, two cars side by side, a stalled car, blue flags, passing the player, autopilot, a car entering the pits, rain, driver names, personality variety and handing cars back to the stock AI.

```
cd tests
npm install
npm test
```

The simulated cars are a rough stand-in for AC's AI, so passing tests mean the app makes sensible decisions, not that AC's real AI reacts exactly the same way.

## License

MIT
