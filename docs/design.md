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
   │ Planner  Trigger  (pure)  │   │ lurk, standby, window,   │
   └───────────────────────────┘   │ organize                 │
                                   └──────────────────────────┘
```

- **Model** holds speeds and reach. Priors come from lab measurements on Build 42.22: player walk 1.92, jog 3.70 and sprint at least 4.4 tiles/s; a chasing sprinter about 4.0, a fast shambler about 1.0 and a shambler about 0.5. Observed motion refines them online. Zombie estimates rise fast and fall slowly, because underestimating a pursuer is the dangerous error.
- **Threat** turns the snapshot into pursuers (a zombie targets you, sees you, or is closing in) with a 25-second memory. It derives standing time-to-contact, pursuit speed, how much of the circle around you is covered, the last-seen position and a level: calm, aware, threat, danger or critical.
- **Gait** picks the slowest gait whose closing time against every pursuer exceeds its horizon: walk 14 s, jog 5 s, sprint 0. An endurance reserve allows sprinting only when a jog would leave less than two seconds. It speeds up immediately and steps down from a jog or sprint only after the slower gait has held for 1.5 s.
- **Planner** scores ring and entry candidates on progress away from pursuers, route interception by any zombie (idle ones count less and need a moment to notice), crowding, forest drag, openness, travel time, detours, stickiness and building entries. It then refines the best twelve with line of sight from pursuers and from the last-seen spot. When hiding from unaware zombies, every nearby zombie counts as a watcher.
- **Trigger** decides automatic takeover from what the player is doing, detected generically, and the configured level. Asleep or away can engage at any distance. Sitting needs 14 s of lead, busy 11 s and idle 7 s. Moving engages only at the highest level and in danger. Fighting gets warnings, plus an optional pull-out when overwhelmed. Driving never engages.
- **Sense** builds snapshots. It reads speed classes with `IsoZombie.getSpeedTypeFromWalkType`, which replicates to clients. Velocities come from consecutive samples. Line of sight uses `LosUtil.lineClear`, compared by name because the inner enum cannot be indexed from Lua. Sense also finds building entries (doors and windows between inside and outside squares) and implements the planner's world interface with a per-plan cache.
- **Motor** drives `PathFindBehavior2` every player update, so doors, fences and open windows are handled natively. It asserts gait every frame from `OnPlayerUpdate`, which runs before input processing; the engine clears forced run or sprint whenever there is no movement input. World actions are vanilla timed actions tagged `zedwatch = true`.

## Taking and giving back control

The controller is **armed** until it **engages**: through the toggle key, or when Trigger decides. Once engaged it stays in control and cycles through evade, hide, lurk and standby. Control returns only on an explicit request: pressing the key again, holding a movement key for the configured time, or aiming for 0.6 s if enabled. After you take control back, it waits 20 s before taking over again unless you go away or fall asleep.

In multiplayer, Build 42 hands nearby zombies' AI to the closest client (`isRemoteZombie()` is false for them). Targets and states read on the client are therefore authoritative for the zombies that matter.

## Measured boundary facts

- `player:setForceRun` and `setForceSprint` are interface default methods, and Kahlua exposes them on `IsoPlayer`.
- The path finder moves the player by the animation's root motion, so the forced gait sets path speed.
- Zombie walk types: `sprintN` is a sprinter, `slowN` a shambler, a bare digit a fast shambler.
- `ISLockDoor` works without a key from any interior square.
- In multiplayer the client never sees `OnPlayerGetDamage`, and body damage is server-authoritative.
