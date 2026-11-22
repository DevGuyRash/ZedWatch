# ZedWatch verification

All results come from the headless multiplayer lab described in [testing](testing.md): a loopback dedicated server and a headless client of Project Zomboid `42.22.2 3d39148846` (Linux x86-64, bundled Java 25), started with `-nosteam`, using disposable caches. A run passes only with zero zombie damage and no death, and only if ZedWatch actually took control. The handover runs instead check who holds control.

## How the suite evolved

Each round ran the complete catalog on the code of that moment. Failures were diagnosed from ZedWatch's decision log and the lab's position samples, fixed, and covered by the next round.

| Round | Code | Result | What the failures showed |
|---|---|---|---|
| 1 | first complete brain | 13/20 | In a 30-zombie ring the survivor never moved: every new goal restarted an asynchronous path request that queued behind the zombies' own path finding. Indoors it stood still while exits kept failing. Wandering zombies were mistaken for pursuers. Learned zombie speeds were inflated by lunges. |
| 2 | direct steering, route-aware gait, shelter, local-target trust, 1 s speed windows | 15/20 | Inside a closing ring the planner took short "safe" hops until the ring closed. After a breach the survivor got stuck in a fenced yard. Some recorded "hits" were Build 42 vegetation scratches with no zombie within 22 tiles. |
| 3 | enclosure scoring, encirclement-aware takeover, fence vaulting and wall climbing, safehouse preference | 21/22 | Every survival scenario passed, including indoor start and breach. Forcing aim from Lua does not reach the engine, so the fight check needed the swing event. |
| 4 | swing-event fight check, inventory cleanup (stopped after 6/6 passes) | 6/6 | Superseded by the audit fixes before it finished. |
| 5 | audit fixes (stopped after 4/4 passes) | 4/4 | Superseded by the reviewed HUD and bag packing before it finished. |
| 6 | reviewed HUD, bag packing | 7/8, then lab errors | Town-mixed died pressed against a house wall: the planner kept choosing walkable rooms behind a locked door. After that death and respawn, the lab missed server acknowledgements because redirected server stdout is buffered. Both were fixed: from outdoors, buildings are entered only through door and window candidates, and the lab reads the server's own console file. |
| 7 | final code | see below | |

Between rounds 4 and 5, an independent audit of the core logic found 13 defects. All are fixed. The main ones:

- Broken windows never had their glass cleared, because `isSmashed()` and `isDestroyed()` read the same engine flag.
- Taking control manually while already moving gave it straight back.
- Gamepad players were treated as away from the keyboard.
- Vanilla merges inventory transfers, which hid them from cancellation.
- Window and shelter state leaked across engagements.

The HUD was written, then reviewed by a Claude model and in parallel by a GPT model, then reworked and reviewed again by both. The rework added a zero-size hit box because the engine hit-tests top-level elements for hover and drag-and-drop. It also added text fitted to each split-screen viewport, layout that follows viewport changes, and a release hint built from the options in effect.

## Final round

Filled in from `report.md` of the final run.

## Other checks

- Real key input through `xdotool` on the lab display: Insert engages ("engaged: key pressed"); holding W for 2.5 s releases ("released: movement held"); a 0.3 s tap keeps control; Insert again releases.
- Options are registered in game with their defaults: toggle key 210 (Insert), takeover level "Busy, sitting or idle", hold 1.5 s, sprint reserve 25 %, away after 60 s.
- 51 unit cases pass in the game's Kahlua interpreter (`zw-lab unit`), with expected values derived by hand.
- Every Java method the mod calls was checked against the installed `projectzomboid.jar` with `javap`.
- The rounds ran from the 9 AM start into the night (the default day length is one real hour), so the suite covered both daylight and darkness.

## Limits of this evidence

One client at about 25 fps in software rendering on Linux. Windows, macOS, other frame rates, other mods, other maps and server settings were not tested. Aiming is not injected, so the fight check uses the swing event. The "forest" location has a tree on about 10 % of squares (only a tree's root square counts as a tree; that is several times the field's 2 %), and no deeper woodland was surveyed. Vehicles are out of scope. A finite suite cannot show that every situation is survivable; the [README](../README.md) lists what ZedWatch cannot do.
