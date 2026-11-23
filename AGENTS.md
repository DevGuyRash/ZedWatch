# ZedWatch

ZedWatch is a client-only Project Zomboid (Build 42) mod that keeps the survivor alive around zombies. The shipped mod is Lua because the game only runs mod code inside its Kahlua interpreter; a Steam Workshop subscription cannot install native code. Everything around the mod (build, packaging, the headless multiplayer lab, scenario runs) is Rust in `lab/`.

## Keep the design

- Pure decision modules (`Model`, `Threat`, `Gait`, `Planner`, `Trigger`) take plain Lua tables and never call the game. `Sense` is the only module that reads the world; `Motor` and `Tactics` are the only ones that act on it. Keep new logic on the pure side when it can be expressed over snapshots.
- `Model.lua` is the single source of truth for speeds and reach. Priors there come from lab measurements; online calibration refines them per session. Do not hard-code speeds elsewhere.
- `Rules.lua` is the single source of truth for the engine's close-combat rules: timings, reaches, rolls and the character formulas, each read from the game's bytecode or animation sets and checked against the lab's combat trace. Where the game varies, the doom, normal and happy profiles hold the worst, median and best measured cases; decisions use doom. `Sim.lua` models the engine with them and never decides; `Brain.lua` decides and never touches the game.
- Use the game's own mechanisms: `IsoZombie.getSpeedTypeFromWalkType` for speed classes, `PathFindBehavior2` for routes, vanilla timed actions (`ISOpenCloseWindow`, `ISSmashWindow`, `ISRemoveBrokenGlass`, `ISClimbThroughWindow`, `ISLockDoor`, `ISInventoryTransferAction`) for world actions, `hasRoomFor` for bag capacity. Never add server code, server commands, or anything that depends on another mod.
- Detect what the player is doing generically (any timed action, any seat). Do not special-case mod or action names.
- Every option lives in `Options.lua`. Lab and other code override through `Options.overrides`.
- Verify every Java method called from Lua exists in the installed build (`javap` against `projectzomboid.jar`); a missing method only fails at runtime in game.

## Verify

Build the whole change first, then test outside in:

1. `cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/<new-dir>` runs every scenario against a real loopback multiplayer server with a headless client and writes `report.md`. Use `--only <name>` and `--rounds N` to focus or repeat.
2. `cargo run -p zedwatch-lab --bin zw-lab -- arena` plays the doomsday scenarios ten rounds each in the hermetic Sim world with the real decision code and fails when a scenario survives fewer rounds than `tests/arena/baseline.lua` records. Judge any change to `Rules`, `Sim`, `Brain`, `Combat`, `Planner`, `Gait` or `Threat` by its survival over rounds, not by one run, and raise the record when a change earns it.
3. `cargo run -p zedwatch-lab --bin zw-lab -- unit` runs the pure-module tests in the game's Kahlua interpreter.

Derive expected results from the request, measurements or hand calculation, never from the implementation. The lab needs a local Project Zomboid install and a prior acceptance of the game's terms in your own game; it never accepts terms itself. Each session uses disposable caches under `.lab/` (ignored by Git) and never touches a running personal game. Stop stray sessions with `zw-lab stop --evidence <dir>`.

Frontend code (the HUD and any UI) must be written and reviewed by a Claude model, with a GPT review run in parallel as a supplement.

## Commit

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary` in the imperative, at most 100 characters, with types such as `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `style` and `revert`. Scopes name the module or area: `combat`, `fight`, `brain`, `sim`, `rules`, `planner`, `gait`, `tactics`, `climb`, `motor`, `threat`, `sense`, `hud`, `options`, `lab`, `arena`, `workshop`, `debug`.
