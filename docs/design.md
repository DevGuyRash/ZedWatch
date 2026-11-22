# ZedWatch design

## Why Lua, and where Rust fits

Project Zomboid runs mod code only inside Kahlua, its Lua 5.1 interpreter on the JVM. A Workshop subscription can deliver Lua but cannot install or activate native libraries. [LuaBuddy](https://github.com/DevGuyRash/LuaBuddy) documents this gate for its own Rust runtime. A Rust decision engine would therefore break "subscribe and it works", so the shipped mod is Lua and Rust owns everything around it: packaging, the headless multiplayer lab, and the scenario suite (`lab/`). The decision code is cheap enough for Lua. A full plan scores about 80 candidates against at most 40 zombies, runs a few times per second, and refines line of sight only for the best dozen candidates.

## Layers

```
            game world
               │ read                       act │
        ┌──────▼──────┐                 ┌───────┴──────┐
        │   Sense     │ snapshot tables │    Motor     │ path finder, gait, doors, actions
        └──────┬──────┘                 └───────▲──────┘
               │                                │
   ┌───────────▼────────────────────────────────┴────────────┐
   │ Controller (per local player)                          │
   │  every frame: reclaim detection, gait assertion, path  │
   │  every 0.2 s: Threat → Trigger (armed) / Tactics (on)   │
   └───────────┬────────────────────────────────▲────────────┘
               │ plain tables                   │ decisions
   ┌───────────▼───────────────┐   ┌────────────┴────────────┐
   │ Model  Threat  Gait       │   │ Tactics: evade, hide,    │
   │ Planner  Trigger  Combat  │   │ lurk, standby, window,   │
   │ (pure)                    │   │ shelter, organize        │
   └───────────────────────────┘   │ Fight: fight, rest, arm  │
                                   └──────────────────────────┘
```

- **Model** holds speeds and reach. Priors come from lab measurements on Build 42.22: player walk 1.92, jog 3.70 and sprint at least 4.4 tiles/s; a chasing sprinter about 4.0, a fast shambler about 1.0 and a shambler about 0.5. Observed motion refines them online. Zombie estimates rise fast and fall slowly, because underestimating a pursuer is the dangerous error.
- **Threat** turns the snapshot into pursuers with a 25-second memory. A zombie is a pursuer when it targets you or sees you; for zombies simulated on another client, closing in also counts. It derives standing time-to-contact, pursuit speed, close coverage (6 tiles) and encirclement (12 tiles), the last-seen position and a level: calm, aware, threat, danger or critical. A pursuer one floor away counts with a six-tile stairs detour. Planning considers the nearest 60 zombies, which keeps cost bounded in hordes of hundreds.
- **Gait** picks the slowest gait whose closing time against every pursuer exceeds its horizon: walk 14 s, jog 5 s, sprint 0. An endurance reserve allows sprinting only when a jog would leave less than two seconds. It speeds up immediately and steps down from a jog or sprint only after the slower gait has held for 1.5 s.
- **Planner** scores ring and entry candidates on progress away from pursuers, route interception by any zombie (idle ones count less and need a moment to notice), crowding, forest drag, openness, travel time, detours, stickiness and building entries. Entries into a safehouse the player may use count double. It then refines the best two dozen with **enclosure**, the share of directions around each candidate blocked by zombies. Without enclosure a greedy planner takes short "safe" hops inside a closing ring until the ring closes. It then refines the best twelve with line of sight from the nearest dozen pursuers and from the last-seen spot. When hiding from unaware zombies, every nearby zombie counts as a watcher. Moving through trees also scratches the survivor (about every 1.3 s in Build 42), so forest cost stays high even when trees would break line of sight.
- **Trigger** decides automatic takeover from what the player is doing, detected generically, and the configured level. Asleep or away can engage at any distance. Sitting needs 14 s of lead, busy 11 s and idle 7 s. Moving engages only at the highest level and in danger. Fighting gets warnings, plus an optional pull-out when overwhelmed. Driving never engages.
- **Sense** builds snapshots. It reads speed classes with `IsoZombie.getSpeedTypeFromWalkType`, which replicates to clients. Velocities come from consecutive samples. Line of sight uses `LosUtil.lineClear`, compared by name because the inner enum cannot be indexed from Lua. Sense also finds building entries (doors and windows between inside and outside squares) and implements the planner's world interface with a per-plan cache.
- **Motor** steers through the engine's auto-walk input when the straight line to the goal is clear, bending around standing zombies within 2.2 tiles of the path (a collision at speed can knock the survivor over). Each frame it also drops a sprint to a jog when a tree is underfoot or just ahead, and a run or sprint to a walk at a fence when a running vault could trip. That responds the same frame; the input vector is screen-relative and converted from the world direction. Otherwise it drives `PathFindBehavior2` every player update, so doors, fences and open windows are handled natively. A pending path request is never restarted for a nearby goal: path requests queue behind every zombie's own path finding, and restarting them froze the survivor in a 30-zombie ring. It asserts gait every frame from `OnPlayerUpdate`, which runs before input processing; the engine clears forced run or sprint whenever there is no movement input. World actions are vanilla timed actions tagged `zedwatch = true`, and any tagged action in the queue counts as busy, because vanilla merges consecutive transfers.
- **Combat** (pure) decides every melee move from one rule: commit to a move only when no second zombie can reach the survivor before it is done. Each zombie gets a reach time: distance beyond grab reach over its speed, plus a delay to notice (idle), to get up (downed) or to climb in (window). A lunging zombie counts at lunge speed. In order, the moves are: shove anything inside bite range (0.95 tiles); at arm's length, swing when alone, shove when the next arrival is closer than a swing but further than a shove, otherwise step back; finish downed zombies (a weapon blow on the floor does at least five times the damage; bare hands stomp within the game's 0.6-tile stomp reach); strike the most imminent zombie in range; wait for a lone zombie to walk into range, or walk out to meet it when nobody else could reach the meeting point before the kill is done; step back when two would arrive together. `Combat.viable` decides whether to fight at all. It is a queue test over pursuers within 25 tiles: the k-th arrival must not come before k−1 kills are done, with slack for slow crowds that kiting spreads out. Several sprinters, a sprinter against bare hands, a ring, low endurance, or no stomping (the user's "auto prone attack" option is off and a mod cannot press the manual key) mean leave instead. Kill time comes from swings per kill and swing time, learned per weapon from the survivor's own fights, and scaled by the game's endurance damage table: ×0.5 below 0.75, ×0.2 below 0.5. Shoves needed per knock-down follow the game's roll, 35 + 2 × Strength percent.
- **Fight** carries Combat out through `DoAttack`, the call vanilla's attack handler makes. The engine picks swing, shove or stomp itself from the weapon, the range and whether the target is on the floor. A per-frame trigger fires a waiting strike the moment the zombie walks into range. Strikes start only when the previous move has finished and the melee delay has passed. A request the engine could not start leaves "attack started" set, which blocks every later attack, so it is cleared after 0.6 s of nothing happening. Fight also rests (sits on the ground below 0.75 endurance with nothing within 15 tiles; sitting recovers five times faster), arms (equips the best-scoring carried weapon when there are eight seconds of safety) and treats (bandages the worst unbandaged wound, bleeding first, when nothing is within six tiles and no pursuer is due for twelve seconds). With the "clear the area" level it also walks up to a lone idle zombie when nothing is chasing and endurance is above 0.75.
- **Tactics** chooses between fight, evade, shelter, hide, lurk, standby, window and organize. Sheltering behind closed doors comes first; a zombie that gets inside or to the window is fought where it comes in. While evading, a zombie at bite range is shoved, and the lone leader of a chasing line is hit when nothing else is close.
  - *Shelter* applies inside a building pursuers have not entered. It closes and locks doors from inside, nearest threat first and only when it can reach a door before the zombie, then waits out of sight, and leaves if the building is breached.
  - *Window* budgets the time to open, smash, clear glass and climb against the first zombie's arrival. It climbs through glass only in an emergency, confirms it ended up on the far side, and remembers windows that failed.
  - *Unstick* triggers when the survivor barely moves or paths keep failing. It vaults a fence or climbs a tall wall on the side away from pursuers, slowing from a sprint first because climbing is refused while sprinting.
  - *Gait* also has a route component: the slowest gait at which no zombie can cut the chosen route off. It escalates only when that lowers the risk, and it respects the endurance reserve.

## Taking and giving back control

The controller is **armed** until it **engages**: through the toggle key, or when Trigger decides. Once engaged it stays in control and cycles through evade, hide, lurk and standby. Control returns only on an explicit request: pressing the key again, holding a movement key for the configured time, or aiming for 0.6 s if enabled. After you take control back, it waits 20 s before taking over again unless you go away or fall asleep.

In multiplayer, Build 42 hands nearby zombies' AI to the closest client (`isRemoteZombie()` is false for them). Targets and states read on the client are therefore authoritative for the zombies that matter.

## Measured boundary facts

- `player:setForceRun` and `setForceSprint` are interface default methods, and Kahlua exposes them on `IsoPlayer`.
- The path finder moves the player by the animation's root motion, so the forced gait sets path speed.
- Zombie walk types: `sprintN` is a sprinter, `slowN` a shambler, a bare digit a fast shambler.
- `ISLockDoor` works without a key from any interior square.
- In multiplayer the client never sees `OnPlayerGetDamage`, and body damage is server-authoritative. Endurance and inventories are too: a client mod reads them and changes them only through vanilla timed actions.
- `DoAttack(0)` from Lua attacks in multiplayer (measured): an axe swing takes about 0.95 s and takes 0.3-0.4 off a 1.0-health zombie at skill 0; a shove about 0.65 s, pushing the zombie 1.6-2 tiles back and knocking it over about a third of the time; a stomp about 0.8 s, four kill; a knocked-down zombie stays down about 7 s.
- Fence vaults trip only at a run or sprint: 10 % for a sprint, plus 10 per endurance moodle level and 13 per heavy-load level. ZedWatch walks over fences when that chance is above zero and no zombie is within 2.5 s.
- Held and worn items weigh 30 % of their weight; a held bag also applies its weight reduction to its contents.
- Sprinting into a tree square, or onto a collapsed fence, always knocks the player over (`IsoPlayer`: `BumpFall`, obstacle "tree").
- A zombie climbing through a window can lunge and knock the player down: 30 % plus moodle and trait terms, at least 5 % (`attackFromWindowsLunge`). ZedWatch keeps 1.7 tiles from a climbing zombie.
- Three or more zombies attacking at once drag the player down to death unless the player sits on the ground (sandbox default). Combat never commits to a move that lets a second zombie arrive, and breaks away when two are at arm's length.
