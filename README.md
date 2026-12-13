# Human AI for Assetto Corsa

A Custom Shaders Patch Lua app that makes Assetto Corsa's AI race more like people do.

It doesn't replace AC's AI driver, because the game doesn't allow that. Instead it steers the stock AI many times a second through CSP's `physics.setAI*` functions: aggression, caution, throttle limit, braking point, racing line offset, AI strength and mistakes.

## What it does

**Cleaner racing**
- **Race start:** cars hold their grid lane for the first ~120 m, then race. Slow starters get passed instead of the whole field queuing behind them.
- **Overtaking:** when a car catches a slower one, it pulls out to a free side and passes. It only lifts when both sides are blocked.
- **Fewer crashes:** cars lift or brake early when closing too fast, and slow down and steer around spun or stopped cars.
- **Side by side:** both cars hold a little room instead of squeezing into each other.
- **Protects the player:** every AI car gives your car extra room (adjustable) and brakes earlier behind you.

**Driver personalities**

Every AI driver gets a lasting personality, tied to their driver name, so the same driver acts the same way in every race. There are 15 types:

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
| Pace | the driver's share of AI strength |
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
- **Settings tab:** each feature can be switched on or off, and there are sliders for AI strength, aggression, following distance, extra room around the player and mistake frequency. Untick **Enabled** to give the cars back to the stock AI.

## License

MIT
