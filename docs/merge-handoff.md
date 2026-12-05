# ZedWatch merge handoff

Notes for the agent that will merge ZedWatch into the Second Nature monorepo. They describe ZedWatch as it stands on `main` at the time of writing; they are not a plan for the merge and nothing here has been moved, renamed or restructured for it. Where this file and the code disagree, the code is right.

## Identity

- Mod ID: `ZedWatch` (`id=` in `mod/ZedWatch/mod.info`, `mod/ZedWatch/42/mod.info` and `mod/ZedWatch/common/mod.info`; all three must agree).
- Name in game: `ZedWatch`. Workshop title: `ZedWatch - Survival Autopilot [B42]`.
- Steam Workshop item: [3848782464](https://steamcommunity.com/sharedfiles/filedetails/?id=3848782464) (`id=` in `workshop/workshop.txt`). Never create another item for it.
- Version: `modversion=0.1.0` in the three `mod.info` files, `versionMin=42.22`. The version has not been bumped per release; there are no Git tags. Releases are identified by the commit on `main` and the Workshop change note.
- GitHub: `DevGuyRash/ZedWatch`, default branch `main`. Changes land as signed Conventional Commits straight on `main` (scopes in [AGENTS.md](../AGENTS.md#commit)); there are no pull requests or CI workflows.
- Client only. No server code ships; it must work on any server without the server having it.

### How a release is made

Every shipped change goes out three ways at once ([AGENTS.md, Release](../AGENTS.md#release)): installed locally, pushed to GitHub, published to the Workshop.

1. Verify (below): `zw-lab unit`, `zw-lab arena` (at or above `tests/arena/baseline.lua`), `zw-lab facts --check`, `zw-lab calibrate --check`, and for behaviour changes a scenario run in the real game.
2. Build: `cargo run -p zedwatch-lab --bin zw-lab -- build --out dist/ZedWatch`. This writes `dist/ZedWatch/Contents/mods/ZedWatch` (the mod, with `LICENSE` copied into it), `preview.png` and `workshop.txt` (the listing, from `workshop/`).
3. Install: `rsync -a --delete dist/ZedWatch/Contents/mods/ZedWatch/ ~/Zomboid/mods/ZedWatch/` and `rsync -a --delete dist/ZedWatch/ ~/Zomboid/Workshop/ZedWatch/`. The game prefers the `Zomboid/Workshop` copy when both hold the mod; a stale copy there once hid a whole day's releases. After the next launch the console shows the new build's `[ZedWatch] decision log` line.
4. Push `main` to `origin`.
5. Publish with the shared [steam-workshop-publisher](https://github.com/DevGuyRash/steam-workshop-publisher), from its checkout, through the signed-in desktop Steam client: `python3 folder.py <repo>/dist/ZedWatch --dry-run`, `python3 desktop.py probe --app-id 108600`, then `python3 folder.py <repo>/dist/ZedWatch --publish --backend desktop --notes-file <release notes>` (add `--description-file` only when the listing text changes). The publisher keeps the listing's preview; a new logo ([workshop/logo-prompt.md](../workshop/logo-prompt.md)) goes up only on purpose.

## Where the Lua lives

Repository layout of the mod (the build copies it into the Workshop layout `Contents/mods/ZedWatch/...`):

```
mod/ZedWatch/
  mod.info, 42/mod.info, common/mod.info
  common/media/lua/client/ZedWatch_Main.lua      entry point
  common/media/lua/client/ZedWatch/*.lua          modules, required as "ZedWatch/<Name>"
  common/media/textures/ZedWatch/*.png            HUD textures (band, cap, chevron, edge, outline, outline_cap, ping)
  (mod/ZedWatch/, 42/ and common/ each also hold poster.png; 42/ holds no Lua)
```

Every shipped Lua file is under `media/lua/client/`. There is no `shared/` or `server/` Lua in the mod.

Modules in `client/ZedWatch/` (each returns a local table; none sets a global): `Brain`, `Climb`, `Combat`, `Controller`, `Fight`, `Gait`, `GameFacts` (generated), `Hud`, `Log`, `Measured` (generated), `Model`, `Motor`, `Options`, `Order`, `Planner`, `Rollout`, `Route`, `Rules`, `Score`, `Sense`, `Sim`, `Tactics`, `Threat`, `Trigger`, `Tuned` (generated). [docs/design.md](design.md#layers) describes each layer.

Globals ZedWatch defines: exactly one, `ZedWatch` (in `ZedWatch_Main.lua`), holding the public API `ZedWatch.status(player)` and `ZedWatch.labCommand(player, args)` (see [README, For other mods](../README.md#for-other-mods)) and `ZedWatch.controllers`, the per-player controllers indexed by player number (read by the event code and the lab fixtures). `zw-lab unit` fails when the mod's Lua reads a global not listed in `tests/unit/globals.txt` (Lua's, the game's and `ZedWatch`), which catches misspelt names and functions used above their definition. It temporarily replaces `ISTimedActionQueue.add` inside `Motor.captured` (`Motor.lua:343-346`) to read a vanilla action's duration, and temporarily changes the function environment (`getfenv`/`setfenv`) of `ISInventoryTransferAction.new` (overriding `isClient`) and `ISHotbar.equipItem` (overriding `getPlayerData`) inside `Motor`'s `previewWith` (`Motor.lua:400-405`, used at `:418` and `:434`) to preview their timing; each is restored before returning. It overrides no other vanilla function. Because `previewWith` sets the environment of whatever function sits at those names, a wrapper another mod installs over either one receives the environment instead of the vanilla function, and the preview silently fails (the transfer is then timed as endless).

Path collisions in a merged `media/lua`: ZedWatch's files sit in `client/ZedWatch/` and `client/ZedWatch_Main.lua`, and its textures in `textures/ZedWatch/`. Several module names also exist in the other mods (`Controller`, `Options`, `Order`, `Route`, `Clock`, `Jobs`) but under their own folders (`AutoMindful/`, `LootBox/`, `KnoxAtlas/`), so as of today no path is shared. A merge that flattens folders or renames the `ZedWatch/` folder would break every `require "ZedWatch/..."`.

Game Lua it requires: `PZAPI/ModOptions` and `ISUI/ISUIElement`. Vanilla Lua it calls: the timed actions `ISOpenCloseWindow`, `ISSmashWindow`, `ISRemoveBrokenGlass`, `ISClimbThroughWindow`, `ISLockDoor`, `ISInventoryTransferAction`, `ISGrabItemAction` (with `isValid` and `checkQueueList`), `ISAddSheetRope`, `ISClimbSheetRopeAction`, `ISClimbLadderAction`, `ISApplyBandage`, `ISEquipWeaponAction`, `ISUnequipAction`, `ISSitOnGround`, `ISWalkToTimedAction`, `ISCloseVehicleDoor`, `ISSwitchVehicleSeat`; and `ISInventoryTransferUtil`, `ISWorldObjectContextMenu.grabItemTime` and `onGrabWItem`, `ISInventoryPaneContextMenu.equipWeapon`, `ISHotbar.equipItem`, `ISInventoryPage.GetFloorContainer`, `ISVehicleMenu.onExit` and `onExitAux`, `ISTimedActionQueue.add`, `clear`, `getTimedActionQueue` and `isPlayerDoingAction`.

## Everything saved

- No `modData` of any kind (player, item, square or global). No sandbox options of its own.
- Settings: the game's ModOptions under the options ID `ZedWatch` (saved by the game in `~/Zomboid/Lua/ModOptions.ini` as `<kind>|ZedWatch|<id>|<value>` lines). Option IDs, defined in `Options.lua`: `toggleKey` (keybind, default `Keyboard.KEY_INSERT`), `autoLevel`, `combatLevel` (combo boxes), `rest`, `decisionLog`, `swapWeapons`, `salvage`, `markDrops`, `dropBroken`, `aimRelease`, `fightTakeover`, `assist`, `hud`, `threatRing`, `allowSprint`, `allowSneak`, `closeDoors`, `climb`, `throw`, `windows`, `glassEmergency`, `organize` (tick boxes), `holdRelease`, `minSprintEndurance`, `afkSeconds` (sliders). Changing the options ID `ZedWatch` or any option ID resets that setting for every player. How values are saved: `autoLevel` and `combatLevel` as the 1-based position of their label in `Trigger.LEVELS` and `Combat.LEVELS` (default 3), so reordering or inserting a level changes what an existing setting means (append new levels at the end); `Options.values()` resets an invalid saved level to 3 with `setValue`, which writes the setting. `minSprintEndurance` is saved as a percent (0-80, default 25; divided by 100 in code), `holdRelease` and `afkSeconds` in seconds, `toggleKey` as a keycode (Insert is 210). Lab and other code override options for a session through `Options.overrides` / `labCommand {"opt", key, value}`, which saves nothing.
- Files under `~/Zomboid/Lua/` (the game's `getFileWriter` root): `ZedWatch/decisions.log` (the decision log, appended; `Log.PATH`) and `ZedWatch/decisions-check.txt` (a write-and-read-back check of the log's folder; `Log.CHECK`).
- Keybind: `toggleKey` above. It also listens to mouse and movement input to give control back (`holdRelease`, `aimRelease`).
- Nothing else is written. World markers for broken weapons' parts (`markDrops`) are the game's grid-square markers, not saved by ZedWatch.

## Events and game functions it hooks

All in `ZedWatch_Main.lua` unless noted:

- `Events.OnPlayerUpdate` (the one decision loop), `OnKeyPressed` (the toggle key), `OnMouseDown`, `OnRightMouseDown`, `OnMouseMove` (input noted for giving control back), `OnWeaponSwing`, `OnWeaponSwingHitPoint`, `OnHitZombie`, `OnZombieDead`, `OnPlayerDeath`.
- `Sense.lua`: `OnContainerUpdate`, `OnObjectAdded`, `OnObjectAboutToBeRemoved` (each only if the event exists), to invalidate its cache of the world.
- `Hud.lua`: per local player, two `ISUIElement` subclasses added to the UI manager, `ZedWatchHud` (the status line) and `ZedWatchRing` (the threat ring, sent to the back); the ring is drawn in world space through `isoToScreenX`/`isoToScreenY` with textured `drawPolygon` quads.
- `Tactics.lua`: `getWorldMarkers():addGridSquareMarker(...)` for `markDrops`.
- `Motor.lua`: the temporary `ISTimedActionQueue.add` swap and the `previewWith` environment swaps described above. To drive the survivor it sets `setAutoWalk`, `setAutoWalkDirection`, `setForceRun`, `setForceSprint` and `setSneaking` on the player (`Motor.lua:103-110`, `:159-167`).
- Engine reads: `IsoZombie.getSpeedTypeFromWalkType`, `PathFindBehavior2`, `getSandboxOptions()` / `SandboxVars` (zombie lore, `MultiHitZombies`, `EasyClimbing`, endurance regeneration), `getMPStatus`, `getServerFPS` / `getAverageFPS`. Every Java method called is checked with `javap` against the installed build ([AGENTS.md](../AGENTS.md#keep-the-design)).

On a server (when `isClient()` is true) it behaves differently in these places, all client side:

- `Controller.lua`: in single player it drops a fast-forward game speed to 1 when it takes control; on a server it cannot and does not.
- `Sense.lua`: zombies the client does not own are judged by the network's spotting rules (`NetworkZombieManager.canSpotted`'s distance), and the local ping is read for timing.
- `Motor.lua` / `Tactics.lua`: inventory transfers are timed with the server's round trip, and picking an item off the ground goes through `ISInventoryTransferUtil` instead of a grab.
- Endurance is paced by the server's frame rate instead of the client's.

The lab-only fixture mods `tests/fixtures/ZedWatchLabClient` (client Lua) and `tests/fixtures/ZedWatchLabServer` (server Lua) are loaded only by the lab's private server and client; they never ship.

## Tools and test harness

Everything outside the mod is Rust in `lab/` (crate `zedwatch-lab`, binary `zw-lab`) with helpers in `tools/`: `KahluaRunner.java` runs Lua in the game's own Kahlua interpreter, `FactsProbe.java` runs the game's code to read its combat configuration, and `hud_textures.py` regenerates the HUD textures (band, cap, outline, outline_cap, edge, ping; needs Python 3 with Pillow). Full commands and what each proves are in [docs/testing.md](testing.md); the outline:

- `zw-lab build` packages exactly what ships.
- `zw-lab unit` runs `tests/unit/test_*.lua` in Kahlua.
- `zw-lab arena` plays `tests/arena/` scenarios (the hermetic Sim world with the real decision code) and fails below `tests/arena/baseline.lua`; `--fast` runs it under LuaJIT for working turns, the Kahlua run is the judge.
- `zw-lab facts [--check | --accept-engine]` generates `GameFacts.lua` and `tests/arena/weapons.lua` from the game's files and bytecode; `lab/engine-fingerprints.txt` names engine code read by hand.
- `zw-lab calibrate [--check]` generates `Measured.lua` from the combat traces (`client.log`) of scenario runs under `.lab/`; `zw-lab conform`, `zw-lab replay --evidence <dir>`, `zw-lab tune --fast --write` (writes `Tuned.lua`), `zw-lab refresh` (everything after a game update).
- `zw-lab scenario --evidence .lab/<dir> [--only <name>] [--rounds N]` runs the scenario suite against a real loopback multiplayer server with a headless client and writes `report.md`; `zw-lab stop --evidence <dir>` ends a stray session.

Needs: Linux, a local Project Zomboid Build 42 install (default Steam library or `PZ_GAME_DIR`), the game's terms accepted once in your own game (the lab never accepts them), Rust/Cargo, a JDK (`javac`), `Xvfb` and `xdotool`, and `luajit` for `--fast`. The machine is its owner's: one JVM at a time on two cores (`taskset -c 0,1`, `ZEDWATCH_CORES`), one game session (server and client pair) at a time, and nothing heavy beside a game session. Real-game sessions outside the lab have also been driven with the separate `stagehand` tool (DevGuyRash/stagehand); it is not part of this repository.

`.lab/` is gitignored and local to one machine. `calibrate --check` reads every run under it.

## Its own future plans

These live in the repository and stay authoritative there; they are linked, not copied:

- [docs/direction.md](direction.md): what is built next and what is no longer built (one model, one objective, one planner), the order of work, where it stands, the known gaps in the model, and what is known and not.
- [docs/verification.md](verification.md): each development round's results, with its "What is not solved" and "Still open" sections.
- [docs/design.md](design.md) and [docs/testing.md](testing.md) (its "What the lab cannot show").
- [README.md](../README.md), "Limits".
- `tests/arena/baseline.lua` (each scenario's record) and `tests/arena/hunted.lua` (rounds still lost, marked as targets).

The rest existed only locally or in conversation until now and is written down here so it survives the merge. The user's own list of ideas for the survivor (shoving through rings, doors as stalls and traps, training and losing pursuers, noise makers as lures, killing through fences, learning) and the research audits made from it are copied verbatim into [merge-handoff-notes.md](merge-handoff-notes.md).

### Work on branches pushed to GitHub (not on main)

Both branches carry 87cee79 (`fix(rollout): an arrived way stands ...`), a fix commit that is on neither `main` nor anywhere else.

- `arenaworld` (bd9b316, on top of 87cee79): ground maps in the arena with doors, floors and stairs, and door-breach and stair-pursuit scenarios. Left: rebase on `main`, rerun `unit` and `arena`, assertions that the door breach and the stair pursuit actually happen (survival alone does not prove them), review.
- `decider` (88a34e3, on top of 87cee79): one pursuit model for every option, fed by sight and light, with updates to `direction.md` and `design.md`. Left: its arena regressions (last fast run 503/560, below the record in `town-wave` 5/10 against 9, `road-horde-limp` 0/10 against 1, `normal-fast-pair-limp-heavy` 9/10 against 10), the cost of hordes (about 213 ms CPU per decision in Kahlua with 200 zombies), safety under doom (the last review found an idle zombie's wander and a detour beyond the route search that doom misses, and a stale hold the controller can adopt), a rebase with large conflicts, review, and a check in the real game. Its review findings are in [merge-handoff-notes.md](merge-handoff-notes.md#the-decider-branch-review-findings-and-where-it-stopped).

### Commits still waiting for their GPT review

Copied verbatim from the local `.lab/gpt-review-queue.md`:

> GPT (gpt-6.2-sol high) has been out of usage since 2026-12-01 15:30 MST; the server says it returns on 2026-12-08 11:12. It last reviewed all of `main` up to 69039f9, and two rounds of the hiding change that became 10bff6b (its third round never ran). When usage returns it reviews everything after 69039f9: `git log 69039f9..main` plus any branch named below that is not merged yet. Each line is a commit or branch it still has to review.
>
> - 10bff6b feat(planner): judge hiding by the engine's spotting roll (wip; third review round never ran)
> - 955f7be feat(planner): shelter by the engine's pursuit (wip; shelter job's work plus Claude's fixes for the refuge horizon, cost cap and whole-building entries)
> - 504e0c5 fix(tactics): stay behind a shut room's doors as before; the refuge play is the building's (Claude)
> - d5af0ad feat(threat): know every zombie (detect job's work plus Claude's fixes: the engine's isMovingToPlayerSound for sound pursuit, stairs distance, lunges ahead of vetoes)
> - 02c7e1e feat(rollout): foretell what zombies hear (Claude's rebuild of the audio job: blow sounds, window, sounds elsewhere, facts)
> - 10684ec docs: describe the hearing model; raise shake-fast's record to 8, confirmed in Kahlua
> - 8a9bbac fix(planner): mend the review's findings: archways, moving refuges, sprinters, unsafe hides, sounds
> - c17dcca fix(rollout): mend the re-review: window sound origin, doors under a smash, air, sprinters, memory
> - 4a04193 fix(rollout): a sound cuts a zombie's noticing short, never the hold of the door it waits at
> - fb5bd6c fix(rollout): a door's queue and a waiting zombie's ear by its own place, not its noticing
> - cbc85c3 feat(threat): tell what each zombie is doing; rest for real pursuers; a threat ring; a decision log (reviewed by Sonnet 5.5 and GPT sol; second-round fixes inside)

Commits after that queue was last written (a563906 and later, through 0ef95be: the fight, rest and weapon fixes, the HUD ring a95905e, rest and tracking d4919a1) have had no GPT review either and wait for it too.

### In-flight work and known bugs

- **The fight flip-flop (open, top of the list).** In the user's words: "while hitting a zombie it got even closer to them and hit again, stepped away and hit again, then charged at them and shoved and was right on top of them for nor eason." Found so far: at contact range the planner (`Planner.decide` over `Rollout`'s coarse world) and close combat (`Brain` over the fine `Sim`) judge the same moment differently, so control alternates between fighting and leaving. Ranking the fight by what it deals was tried and rejected: the switches it was meant to stop dealt nothing, and it lost 4 arena rounds below the record (489/560). The mend belongs in the model, so that both judge the moment alike ([direction.md](direction.md), rules of work).
- **Kahlua's debug compiler.** The game's compiler limits a function to 200 declared locals when the game runs with `-debug`; `Rollout.play` exceeds it, so the mod fails to load only in a `-debug` game. Normal games are unaffected.
- **Weapon re-search.** Once the best weapon is already held, the weapon choice still searches again every 0.6 s; it costs time and changes nothing.
- **Resting with a wound.** During a long rest a scratch on the foot keeps draining health when the survivor carries no bandage or rags; rest does not weigh it.
- **The lab's rope scenario.** `trapped-upstairs-rope` fails to stage its upper floor in some rounds ("door ... open: no square", the floor not loaded yet); its staging needs to wait for the floor before the rope can be judged.
- **README.** The threat ring is described in `README.md` as arrows; since a95905e it is a crescent ring.
- **Arena records not yet raised.** On `main` at 0ef95be the fast arena (LuaJIT) scored 492/560 with every scenario at or above its record, and above it in `sprinter-behind` (10, recorded 9), `unarmed-sprinters` (10, 9), `road-horde` (10, 9) and `road-horde-hurt` (1, 0), with the hunted round `sprinter-pair#19` now survived. A record moves only after the game's interpreter confirms it (`zw-lab arena`), which has not been run for these.
- **Calibration traces lost.** `calibrate --check` needs the scenario runs `Measured.lua` was made from (its `runs` list: b1 … r10). Those `.lab/` runs were deleted in a cleanup during this preparation and cannot be restored, so `calibrate --check` now stops with "no traced runs". `Measured.lua` itself is unchanged. Getting the check back means fresh scenario runs and regenerating `Measured.lua` from them, which changes the model's measured values and needs the arena gate again.

## Overlap with the other mods

What I know from reading their repositories at the time of writing; notes for the merge, not a refactor.

- **Wrapping vanilla functions.** Second Nature (`AutoMindful/Fire.lua:323-329`) and LootBox (`LootBox/Act.lua:160-174`) swap `ISTimedActionQueue.add` temporarily, as ZedWatch's `Motor.captured` does. LootBox also replaces, for good, `ISTimedActionQueue.add` and `addAfter`, `ISInventoryTransferAction.new`, `ISInventoryPaneContextMenu.createMenu` and `getContainers`, `ISHotbar.attachItem` and `ISUIElement.addToUIManager` (`LootBox/Spotted.lua:834-903`). KnoxAtlas wraps, for good, `ISTimedActionQueue.addToQueue` and `resetQueue` (`KnoxAtlas/ActionLog.lua:67-77`) and `ISInventoryTransferAction` methods including `checkQueueList` (`KnoxAtlas/Watch.lua:655`, `:676`). ZedWatch's `previewWith` sets the environment of whatever sits at `ISInventoryTransferAction.new` and `ISHotbar.equipItem`, so LootBox's wrapper over `.new` defeats ZedWatch's transfer timing when both load; ZedWatch's own `ISTimedActionQueue.add` calls also pass through LootBox's filters. In one mod the wrappers have to stay chained and their load order decided.
- **Zombies near the player.** ZedWatch's `Sense`/`Threat` keep a picture of every zombie (pursuit state, sight, hearing, speed class). Second Nature reads `getZombieList` (`Shelter.lua`, `Outdoors.lua`), nearby moving objects (`RestroomCare.lua`) and `getNumChasingZombies`/`getNumVisibleZombies` (`Danger.lua`, `Snapshot.lua`) and calls trips off when a zombie is close; KnoxAtlas checks for zombies in `Game.lua`. These readings overlap.
- **Combat.** Only ZedWatch fights. LootBox pauses its jobs while the player aims, attacks or shoves (`AutoNeeds.lua`, `Act.lua`, `Native.lua`); Second Nature's danger levels come from the counts above.
- **Taking control of the survivor.** ZedWatch's `Controller` takes and gives back control, queues vanilla actions and drives the player through `setAutoWalk`, `setAutoWalkDirection`, `setForceRun`, `setForceSprint` and `setSneaking`; Second Nature's `AutoMindful/Controller.lua` runs its own jobs and sets `setForceRun`, `setForceSprint` and `setForceAim` (`AutoMindful/Movement.lua:129-186`). Both also path with `PathFindBehavior2`. When both run, both write the same player state. `ZedWatch.status(player)` is today the way another mod can see that ZedWatch is in control.
- **Item finding and hauling.** ZedWatch moves loose items into bags when over-encumbered (`organize`), picks up and swaps weapons, and salvages broken weapons' parts; LootBox and Second Nature move items between containers. Bag capacity (`hasRoomFor`) and transfer timing (`Motor.seconds`, the server round trip) are done in each.
- **Menus.** ZedWatch adds no context menu or window, only the HUD and its ModOptions page. It calls vanilla `ISInventoryPaneContextMenu.equipWeapon`; LootBox wraps that file's `createMenu` and `getContainers`.
- **Map and route data.** ZedWatch's `Route` (escape paths, a flood fill around tall fences) and KnoxAtlas's `Route`/`Travel` both plan paths, for different goals (escape versus travel).
- **World markers.** ZedWatch's `markDrops` uses grid-square markers; LootBox's `StorageView.lua` uses player homing points.
- **Settings.** Every mod registers its own `PZAPI.ModOptions` page; ZedWatch's ID is `ZedWatch`. KnoxAtlas's search box reacts to Insert while it has focus, the same key as ZedWatch's default `toggleKey`.
- **Logging.** ZedWatch writes `~/Zomboid/Lua/ZedWatch/decisions.log`; the others keep their own folders under `~/Zomboid/Lua/` (`AutoMindful`, `LootBox`, `KnoxAtlas`).
- **Shared design rules.** `Order.sort` (stable sorting so Kahlua and LuaJIT decide alike) and facts generated from the game's bytecode; KnoxAtlas has an `Order` module of its own.
- **Repository layout.** ZedWatch keeps the mod under `mod/ZedWatch/` and builds the Workshop layout; LootBox and KnoxAtlas keep `Contents/mods/<Mod>/42/` and Second Nature `mods/SecondNature/common/`.
