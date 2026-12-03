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
| 7 | planner and server-log fixes | 26/26 (first pass; stopped) | Every scenario passed. The decision log showed one remaining flaw: once stuck, recording the stuck goal made every later step count as stuck, so the survivor hopped and climbed walls back and forth (26 climbs in one run, though it survived). Packing was never exercised because the lab's test backpack was worn at the wrong body location. Both were fixed. |
| 8 | unstick-loop fix, bag packing exercised (first pass; stopped) | 24/26 | Packing ran in the live game ("moving 9 loose item(s) into bags") and wall climbs fell from 26 to 2. Crawlers bit a lurking survivor: Build 42 crawlers are "on the floor", and floored zombies were treated as downed and ignored (fixed: crawlers and fake-dead zombies are always threats). Indoor breach took one hit: two fast shamblers spawned 1.6 tiles away inside a small room, 0.4 s from contact at takeover. The survivor sprinted out, closed the door behind it and got clear; this scenario passed in rounds 3 and 7. |
| 9 + 10 | final code (mod files unchanged since commit bea7fe2) | 50 of 52 scenario passes, plus one re-run | See below. Round 9's second pass broke the lab after a death. The server fixture kept addressing the dead character, so later runs had no zombies at all. Those runs are discarded, the lab was fixed (living player, heals on both sides, runs without zombies are lab errors), and round 10 re-ran them. |

Between rounds 4 and 5, an independent audit of the core logic found 13 defects. All are fixed. The main ones:

- Broken windows never had their glass cleared, because `isSmashed()` and `isDestroyed()` read the same engine flag.
- Taking control manually while already moving gave it straight back.
- Gamepad players were treated as away from the keyboard.
- Vanilla merges inventory transfers, which hid them from cancellation.
- Window and shelter state leaked across engagements.

The HUD was written, then reviewed by a Claude model and in parallel by a GPT model, then reworked and reviewed again by both. The rework added a zero-size hit box because the engine hit-tests top-level elements for hover and drag-and-drop. It also added text fitted to each split-screen viewport, layout that follows viewport changes, and a release hint built from the options in effect.

## Round 7, first pass (commit 9ad3591)

| Scenario | Round | Result | Hits | Closest | Took control after | Gaits | Tactics | End endurance | Terrain (r=10) |
|---|---|---|---|---|---|---|---|---|---|
| field-shamblers | 1 | PASS survived untouched | 0 | 11.2 | 1.7s | sneak, stop, walk | hide, lurk, evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| field-fast-ring | 1 | PASS survived untouched | 0 | 0.2 | 1.7s | run, sprint, walk, stop | evade | 0.54 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| field-sprinter | 1 | PASS survived untouched | 0 | 26.5 | 1.7s | run, walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| field-sprinter-pack | 1 | PASS survived untouched | 0 | 22.7 | 1.7s | run, walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| horde-surround | 1 | PASS survived untouched | 0 | 5.9 | 1.7s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| horde-center | 1 | PASS survived untouched | 0 | 5.1 | 1.7s | run, walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| horde-with-sprinters | 1 | PASS survived untouched | 0 | 5.7 | 1.7s | run, walk, stop | evade, standby, lurk | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| town-mixed | 1 | PASS survived untouched | 0 | 7.7 | 1.7s | walk, run, stop | evade, standby | 0.94 | trees=0% bushes=4% buildings=1% loaded=100% here=outdoors |
| indoor-start | 1 | PASS survived untouched | 0 | 4.9 | 1.7s | sneak, stop | shelter, lurk | 1.00 | trees=0% bushes=2% buildings=17% loaded=100% here=indoors |
| forest-few | 1 | PASS survived untouched | 0 | 8.2 | 1.7s | walk, stop | evade, lurk | 1.00 | trees=9% bushes=2% buildings=0% loaded=100% here=outdoors |
| forest-horde | 1 | PASS survived untouched | 0 | 5.5 | 1.7s | run, walk, stop | evade, standby | 1.00 | trees=9% bushes=2% buildings=0% loaded=100% here=outdoors |
| close-emergency | 1 | PASS survived untouched | 0 | 7.9 | 1.7s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| sprinter-close | 1 | PASS survived untouched | 0 | 10.5 | 1.7s | sprint, run, walk, stop | evade, standby, shelter | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| horde-massive | 1 | PASS survived untouched | 0 | 2.2 | 1.7s | run, sprint, walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| crawlers-and-shamblers | 1 | PASS survived untouched | 0 | 6.4 | 1.7s | walk, stop | evade, standby, lurk | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| busy-autotrigger | 1 | PASS survived untouched | 0 | 12.4 | 1.7s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| sitting-autotrigger | 1 | PASS survived untouched | 0 | 11.4 | 1.8s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| away-autotrigger | 1 | PASS survived untouched | 0 | 12.4 | 3.4s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| stealth-unaware | 1 | PASS survived untouched | 0 | 8.5 | 1.7s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| encumbered | 1 | PASS survived untouched | 0 | 19.4 | 1.7s | walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| low-endurance-sprinters | 1 | PASS survived untouched | 0 | 27.1 | 1.7s | run, walk, stop | evade, standby | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| indoor-breach | 1 | PASS survived untouched | 0 | 5.7 | 1.7s | walk, stop, sneak | evade, shelter, lurk | 1.00 | trees=0% bushes=2% buildings=17% loaded=100% here=indoors |
| fighting-stays-manual | 1 | PASS stayed hands-off while fighting | 9 | 0.2 | - |  |  | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| reclaim-tap-ignored | 1 | PASS survived untouched | 0 | 12.0 | 1.7s | stop | lurk | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| reclaim-hold-releases | 1 | PASS survived untouched | 0 | 17.3 | 1.7s | stop, walk | evade | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |
| toggle-key | 1 | PASS survived untouched | 0 | 15.7 | 5.1s | walk | evade | 1.00 | trees=3% bushes=3% buildings=0% loaded=100% here=outdoors |

## Final results (final mod code)

Two passes of all 26 scenarios: pass 1 uses the canonical layouts, pass 2 rotates every spawn pattern by a deterministic per-round angle. Pass 1 and the first nine scenarios of pass 2 come from round 9. The other seventeen pass-2 scenarios, plus a re-run of indoor-start, come from round 10.

| Scenario | Pass 1 (canonical layout) | Pass 2 (rotated layout) |
|---|---|---|
| field-shamblers | PASS | PASS |
| field-fast-ring | FAIL (1 hit) | PASS |
| field-sprinter | PASS | PASS |
| field-sprinter-pack | PASS | PASS |
| horde-surround | PASS | PASS |
| horde-center | PASS | PASS |
| horde-with-sprinters | PASS | PASS |
| town-mixed | PASS | PASS |
| indoor-start | PASS | FAIL (1 hit) -> re-run: PASS |
| forest-few | PASS | PASS |
| forest-horde | PASS | PASS |
| close-emergency | PASS | PASS |
| sprinter-close | PASS | PASS |
| horde-massive | PASS | PASS |
| crawlers-and-shamblers | PASS | PASS |
| busy-autotrigger | PASS | PASS |
| sitting-autotrigger | PASS | PASS |
| away-autotrigger | PASS | PASS |
| stealth-unaware | PASS | PASS |
| encumbered | PASS | PASS |
| low-endurance-sprinters | PASS | PASS |
| indoor-breach | PASS | PASS |
| fighting-stays-manual | PASS (hands-off) | PASS (hands-off) |
| reclaim-tap-ignored | PASS | PASS |
| reclaim-hold-releases | PASS | PASS |
| toggle-key | PASS | PASS |

**50 of 52 scenario passes, plus a pass on re-run.** Every scenario passed in at least one layout. Survival scenarios ended with no zombie damage and no death, and the handover scenarios ended with control where required. The two misses were one hit each:

- **field-fast-ring, pass 1.** Eight fast shamblers evenly spaced around the survivor leave about six tiles between neighbours. The planner rated its best route "contested", meaning no zero-risk route existed. The survivor sprinted through a gap, a zombie connected on the way past (contact briefly slows the player), and it broke free. The same scenario passed cleanly in rounds 3, 7, 8 and in pass 2.
- **indoor-start, pass 2 (first try).** Zombies broke a window beside the sheltering survivor and the glass cut it (two wounds with the nearest zombie 8.5 tiles away). It then left through the back door and was caught once by zombies circling the house. The re-run of the same layout passed.

Both point at the same remaining gap: contact that is already unavoidable can land one hit, because ZedWatch evades but does not shove or fight. Neither run came close to death from zombies.

## Other checks

- Real key input through `xdotool` on the lab display: Insert engages ("engaged: key pressed"); holding W for 2.5 s releases ("released: movement held"); a 0.3 s tap keeps control; Insert again releases.
- Options are registered in game with their defaults: toggle key 210 (Insert), takeover level "Busy, sitting or idle", hold 1.5 s, sprint reserve 25 %, away after 60 s.
- 51 unit cases pass in the game's Kahlua interpreter (`zw-lab unit`), with expected values derived by hand.
- Every Java method the mod calls was checked against the installed `projectzomboid.jar` with `javap`.
- The rounds ran from the 9 AM start into the night (the default day length is one real hour), so the suite covered both daylight and darkness.

## Fighting back (second development round)

The second round added fighting, resting, arming, bandaging, trip avoidance and the "clear the area" level, plus 16 scenarios: 5 fights, 4 five-minute wave runs, and one each for no-bag encumbrance, clearing, bandaging and resting. Probes in the live game came first. `DoAttack` from Lua swings, shoves and stomps in multiplayer, and the timings in [design](design.md) were measured there. Each run then exposed a failure, which was traced in ZedWatch's decision log and fixed:

| Run | Result | What the failures showed |
|---|---|---|
| f1 | 5/8 | The bare-handed fight never stomped: the game stomps only within 0.6 tiles, and the survivor stopped at 0.7. A downed zombie was not counted as a threat, so fights ended with zombies on the floor. The lab set endurance on the client, where the server overwrote it. |
| f2 | 3/10 | Wave runs died. One zombie stayed latched on at half a tile while the survivor tried to run or step back. Several zombies created in one server tick never reached the client. |
| f3, f4 | partial (stopped) | A shove lock: the survivor stood still, shoving the zombie in front while others bit from the sides. Sprinting into a tree square always knocks the player over (`BumpFall`), as does a hedge. A zombie climbing through a window can lunge and knock the player down. |
| f5 | full suite, stopped at 32 of 41 | Three escape runs regressed. Bare-handed fights started when only one of several nearby zombies had noticed the survivor. |
| f6 | 13/16 | All five fights and all four regressed escape runs passed. Field and forest waves survived; the town wave died starting a seven-second window escape with a zombie at hand. |
| f7 | 33/39 (full suite, final code but for the last two fixes below) | See below. |
| f8 | 0/2 (stopped) | Leaving crowds closing from several sides sooner made both wave runs worse. The waves always spawn relative to the survivor's current position, so running never shakes them and they build up. The change was reverted. |

### Final full suite (f7)

All 26 escape and handover scenarios from the first round passed but one, each with no zombie damage. The exception was `indoor-breach`. It died starting in the middle of a get-up animation: the previous scenario had ended with ZedWatch resting, and the lab only cleared the sitting flag. The lab now stands the survivor up properly between scenarios. In `encumbered`, health fell to 89 with no wound and no zombie near, while the survivor carried 16 kg against a 12 kg limit. The run counts as passed because no zombie touched the survivor; Build 42 appears to injure a badly overloaded survivor on the move.

| Scenario | Result | Hits | Kills |
|---|---|---|---|
| fight-lone-shambler (axe) | PASS | 0 | 1 |
| fight-unarmed-shambler | PASS | 0 | 1 |
| fight-shambler-trio (bat) | PASS | 0 | 3 |
| fight-fast-pair (axe) | PASS | 0 | 2 |
| fight-crawlers (crowbar) | PASS | 0 | 2 |
| encumbered-no-bag | PASS | 0 | 0 |
| treat-wounds | PASS | 0 | 0 |
| rest-recovers | PASS | 0 | 0 |
| clear-lone-idle | FAIL, 1 hit | 1 | 1 |
| waves-field | FAIL, survived with 3 hits | 3 | 3 |
| waves-house | FAIL, survived untouched, 2 of 3 kills | 0 | 2 |
| waves-forest | FAIL, died | 6 | 0 |
| waves-town | FAIL, died | 4 | 0 |

`clear-lone-idle` swung at an unaware zombie from the very edge of the axe's range and missed. Sneak attacks now strike from 0.3 tiles inside weapon range. ### Confirmation on the final code (f9)

This run covered `clear-lone-idle`, `indoor-breach`, the five fights and bandaging; 6 of 8 passed.
- `clear-lone-idle` killed its zombie untouched.
- `indoor-breach` took no zombie damage, but climbing out through a window cost two glass cuts (health 66).
- The lone shambler (axe and bare hands), fast pair and bandaging runs passed with every required kill.
- The trio killed two of three; the third lost interest and wandered off to 16 tiles.
- `fight-crawlers` was a lab error: one status acknowledgement timed out.

### What is not solved

The five-minute wave runs are not reliably survived. Over runs f6 and f7 on comparable code, the field and house waves always survived and the forest survived once, but the town waves died both times, and the forest once. Every death follows the same chain. A fight is judged winnable while more pursuers converge; when it is given up, a zombie is already within a tile or two; a bite also knocks the survivor down; and with three or more around, the game's drag-down kills. Fighting less makes it worse in this scenario (f8), because reinforcements keep arriving wherever the survivor goes. The next step is a better way to thin a growing crowd: lead it in a loop so it strings out, and fight only the head of the line. A tighter rule for when to start a fight was tried and did not do it.

## Ropes, ladders and crawlers (third round)

The third round added sheet-rope and ladder escapes and mixed crawlers into the scenarios. The live game confirmed the mechanics first:
- Climbing a rope from the ground took about 2.5-4 s for one floor (Strength 5, Fitness 5).
- Climbing out of an upstairs window with a rope tied went straight into climbing down, about 5 s from window to ground.
- The railroad car ladder took about 4 s.

The scenarios use a two-storey town house, whose upstairs window takes the lab's rope, and a railroad car with a ladder. Over the runs, each exposed failure was fixed:

| Problem | Fix |
|---|---|
| Rope tying never triggered upstairs, because building entries pair a window with the outside square, which is open air upstairs. | Upper windows are found from the window objects. |
| The tie scenario carried no hammer and nails, which a window without a tie-off point needs. | Added to the scenario. |
| A climb was dropped when the path finder failed toward a roped window. | Steering, then vanilla's walk-to. |
| A pending strike from a fight step cancelled a queued climb. | No strikes during a climb. |
| A ladder approach stalled short of a railroad car's square. | Vanilla's walk-to within 4.5 tiles. |
| After tying a rope and climbing down, the survivor climbed straight back up into the zombies. | Every climb checks its far end. |
| The refuge filter hid the zombies below from that check. | The check reads every floor. |
| Bare-handed survivors fought one zombie and walked away from a rope while two more arrived. | Climbs are taken over fights when unarmed or against a crowd, counting zombies about to notice. |

Last two layouts of each climb scenario (runs c13, plus c10 for rope-down):

| Scenario | Result |
|---|---|
| rope-up-escape | both untouched, ending upstairs with 9-11 zombies below |
| ladder-escape | both reached the car roof; one took a hit on the way |
| rope-down-escape | c10: 3 of 3 untouched and down on the ground; c13: untouched both times, once by rope and once by the stairs ("never used the climb tactic") |
| tie-rope-escape | both untouched; the rope was tied and climbed down both times. It sometimes climbs back up once the zombies upstairs have moved away from the window |

With crawlers mixed in, the following passed untouched: the 120-zombie horde, town, indoor start, and a three-type fight (crawler, shambler, fast shambler: all three killed). `horde-surround` died once with its two crawlers and then passed untouched in two layouts. With crawlers in every third wave, all four five-minute wave runs survived for the first time (run c5): the field with 5 hits, the house with 1, the forest untouched with 4 kills, and the town untouched but with no kills, after running about 200 tiles.

### Full suite on the final code (f10, 44 runs)

36 of 44 passed.
- **Escape and handover:** all 26 passed untouched, crawlers included. That covers the 120-zombie horde, town, woods, indoor start and breach, exhaustion, encumbrance, automatic takeover, and handover by real key presses. In four of these runs, ZedWatch found a real ladder in the map near (10675, 10632) and climbed it out of reach on its own; none of the scenarios scripts that.
- **Fights:** passed for the lone shambler with an axe and with bare hands, and for the crawlers. The bat trio took one hit (2 kills), the mixed-type fight took one hit but killed all three, and the fast pair killed one of two untouched. Every fight scenario had passed untouched with all kills in earlier runs, so these are now intermittent rather than solid.
- **Climbs:** rope-up and tie-rope passed untouched. The ladder reached the roof but took one hit on the way. Rope-down escaped untouched by the stairs instead of the rope.
- **Clear the area, bandaging, resting and no-bag encumbrance:** passed.
- **Five-minute waves:** the forest survived untouched; the house survived with 2 hits; the field and town died. The waves remain the unsolved case described above.

## All four kinds, road hordes and bigger hordes (fourth round)

None of the earlier scenarios mixed all four kinds, and sprinters never met crawlers. Every failure in the previous full run was traced in the decision log. The fixes:

| Finding | Fix |
|---|---|
| Swings from the very edge of weapon reach missed; the zombie closed in during the recovery and bit. | Strike from 0.1 tiles inside reach, earlier for a zombie closing in (it walks into the blow during the 0.35 s windup). |
| A fight judged "10 manageable" because the ten were strung out in time. | Winnable fights take on at most five nearby zombies (seven when clearing). |
| Waiting for a leader while a second fast shambler closed. | Pursuers within three tiles are expected to lunge. |
| Cornered by nineteen, the fight chose to wait for the next zombie. | A fight is judged winnable first; a cornered fight only strikes at arm's length and otherwise breaks away. |
| A house wave run sheltered while the crowd outside passed a dozen, then was pinned when they broke in. | Beyond six pursuers, leave while an escape route nobody can cut off exists. |
| A ladder approach stalled while the path request waited behind the zombies' own path finding. | Path latency counts in a climb's walk time; a climb not yet started is dropped when a zombie reaches arm's length. |
| The options menu threw while building ZedWatch's sliders: the game's translator treats `%` in a label as a format placeholder, so every option after "endurance before sprinting (%)" was missing from the menu, ever since the first release. | Relabelled "(percent)"; verified in game that all 19 options get their rows. |

Results of the runs on this code:
- `mix-all-field`, `mix-all-town`, `mix-all-forest`, `mix-all-house` and `horde-all-four` (150 zombies, all four kinds) survived untouched, and the bat trio, fast pair and mixed-type fights passed untouched with every kill (run g1).
- On the final code (run g2):
  - The mixed-type fight, `horde-all-four`, `road-cornfield` and `ladder-escape` survived untouched.
  - The field, forest and town waves, `road-fenced`, `road-forest` and `rope-down-escape` survived with one hit each.
  - `fight-all-four` took no zombie damage and killed three of four.
  - Three died: `waves-house` (run before the shelter fix), `road-open` (about 117 zombies on open ground), and `horde-all-four-xl`. In the 250-zombie run the ring was closed on every side by the time all were alerted, and no direction gave the planner real progress.

## Fight entry, cornered fights and horde breakout (fifth round)

Every hit and death in the fourth round's full run was traced in the decision log. Most followed one pattern: a fight started while fast zombies chased in a line, waited for the leader, and was given up only once the second one was a tile or two away, too late to outrun a lunge. The fixes:

| Finding | Fix |
|---|---|
| The fight queue test counted the second arrival from now, not from the first kill's start: two fast shamblers 0.8 s apart passed as winnable whenever the first was close. | Fast zombies (1.2 tiles/s or more) are counted from the first arrival. Slow ones keep the kiting allowance, because walking backwards spaces them out. |
| Cornered, the fight drove its own short step back at a walk or jog, and with nowhere to step it stood still while a crowd closed in. | A cornered fight only strikes what is at arm's length; movement stays with the escape planner and its gait. A step back with nowhere to go also hands movement to the planner. |
| In big hordes, planning saw only the nearest 60 zombies and destinations up to 22 tiles out, all inside the closing ring. | The whole horde within 40 tiles is counted by bearing. Against 30 or more, the planner adds destinations 30 and 38 tiles out, charges each bearing for the horde behind it, and judges routes at a jog. Zombies that cannot reach any part of a route are skipped in the interception check, which leaves its value unchanged. |
| Kahlua's `%` keeps a negative dividend's sign (Java semantics), so the enclosure term counted bins −3..−1 apart from 33..35. | Wrap indices explicitly. |
| The new queue rule indexed an empty list when every pursuer was beyond 25 tiles; the error repeated every think step and hung the client in run i2. | Handle the empty queue; a unit case covers it. |

Results on this code:
- `road-fenced`, `road-open`, `road-forest` and `road-cornfield` all survived untouched (run i3). In the fourth round, `road-open` died and `road-fenced` and `road-forest` took one hit each.
- The field, house and forest five-minute waves took no zombie hits, but killed fewer than the three required. The town waves took one hit (run i2).
- `horde-all-four` (150) survived untouched. `horde-all-four-xl` (250, bare hands) still died: all 250 noticed the survivor within a second, with the nearest 3.8 tiles away, and no bearing was open by then.
- `fight-fast-pair` survived untouched in both rounds but killed neither zombie. The stricter queue test declines two fast shamblers arriving close together, so the survivor escapes instead of fighting (run i4).
- `fight-shambler-trio` survived untouched with all three kills in the canonical layout. In the rotated round-2 layout it took three hits, after a sprint past a tree knocked the survivor down with the nearest zombie two tiles off (run i4).
- `fight-all-four` killed one of four with no zombie damage. `rope-down-escape` took four hits: the rope was rejected because the walk plus 2.2 s at the sill came 1.2 s too late against the fast zombies, and the survivor was knocked down repeatedly in the small room.

### Splitting fast pairs (run j1)

The queue test above declined any fight in which a second fast zombie arrived before the first kill was done, counted from the first arrival, so two fast shamblers from opposite sides were never fought. The win test may now also walk out to meet the first one, away from the second, using the same meeting point and margin as the fight's "advance: meet it while it is alone" move. A pair coming in a line still counts as too close. Run j1 ran five fight scenarios twice (round 2 in rotated layouts), and 6 of the 10 runs passed:
- `fight-fast-pair` survived untouched with both kills in both rounds (in run i4: untouched, no kills). Each time the survivor walked out to the first fast shambler ("advance: meet it while it is alone"), shoved it down and finished it, then met the second. No fight was given up.
- `fight-all-four` survived untouched with all four kills in both rounds (one of four in run i2, three of four in run g2).
- `fight-mixed-types` passed untouched with all three kills in round 1. In round 2 it took no damage but killed only two of three: after the second kill, the last zombie stayed 5.6 tiles away without moving for the remaining 85 s, and the fight waited for it ("none: nothing standing") instead of going to it. No fight was declined.
- `fight-shambler-trio` survived untouched with all three kills in round 2. In round 1 it took three hits and killed one, the reverse of run i4. The fight waited about four seconds for the leader, which stayed 2.3 tiles away, then gave up as the other two closed in ("3 arrive faster than 3.8s per kill"). The survivor fell four times before the third hit, once when a fight stopped from a sprint with nothing within 3.4 tiles. The bites came during the shove-and-sprint escapes in between. The three shamblers are slow, so the new rule does not apply to them.
- `waves-field` took one hit with two of the three required kills in round 1, and ten hits with five kills in round 2 (run i2: no hits, no kills; run g2: one hit, three kills).
  - Round 1: a fight against five was abandoned when a sixth came within range ("too many to fight (6)"). The sprint escape that followed had two falls, the second with nothing within 3.4 tiles, and the nearest zombie reached the survivor while it got up.
  - Round 2: a fight against four fast zombies was dropped three times in eight seconds and taken up again twice in between ("4 arrive faster than 3.6s per kill"), the last drop coming with the leader 0.4 tiles away. A fall during the escape near trees let it bite. This pattern fits the new allowance: it applies only while the first zombie is more than 1.5 tiles beyond weapon range, so it holds when the fight starts and lapses as the leader closes in.
  - Round 2, the other eight hits: one 22-second stretch against four pursuers, with endurance at 0.85. Cornered fights and escapes alternated about every second ("fighting: cornered", then "fight over: 4 arrive faster than 6.7s per kill"), and bites landed during four get-ups.

Against the baselines, the fast pair and the four-kind fight are now won without damage, and the field waves kill more. Hits did not fall: the trio and the field waves still fail, mostly through falls during escapes and fights that start and are then dropped within seconds.

### Still open

- Mixed fights: when the last zombie stops short of the survivor, the fight waits for it instead of going to it (run j1, round 2). Fast pairs from opposite sides are now split (run j1).
- Sprint falls near trees during fights: the gait downgrade near trees applies to the escape route, not to a fight's stop from a sprint.
- A 250-zombie ring that closes all at once around a bare-handed survivor.
- The upstairs rope escape against fast zombies when the climb's timing is marginal.

## The doomsday arena (sixth round)

Close combat moved into three pure modules: Rules (the engine's combat facts and the doom, normal and happy profiles), Sim (a hermetic model of the engine, deciding nothing) and Brain (decisions, played forward in Sim under doom). The arena plays whole fights in Sim with the real decision stack, so a change can be judged over many rounds in a minute instead of one game run. One arena round per scenario said 13 of 13 survived; ten rounds each, reseeded and rearranged, said 118 of 130. Decision paths are chaotic: one arrangement can be survived by luck of timing, so every step below was judged over the same 130 rounds.

| Change | Rounds survived |
|---|---|
| Ten rounds of the code that survived one round of each | 118 of 130 |
| A closing ring of pursuers makes the planner look past it and weigh enclosure three times; a zombie too close for a blow to land is shoved | 125 |
| Blows are checked where zombies are at the blow's exact moment, not at the 0.1 s step's start; a bite too near for a shove to stop is answered with a guarding swing | 128 |
| The engine's answer delay is honoured inside a step (it was rounded away, so the doom latency never applied) | 114 |
| The ambush trigger and the game's ambush range count that delay; the reflex counts only bites not yet landed | 119 |
| The planner's interception follows zombies along their pursuit curves; the gait judges flight in the best direction | 128 |

Tried and rejected on the same rounds:
- Looking 2.5 or 3 seconds ahead instead of 2: 113 and 112 (the closing ring was the planner's trap, not short sight).
- Doubling or tripling the weight of end-of-horizon danger: 116 both times.
- Penalising zombies that arrive faster than they can be answered one at a time (weights 100 to 400): no change, so it stays off.
- Counting lunges in the planner's interception, on top of its 1.6 s safety margin: 117. Nearly every way out looked cut off; close combat plays lunges out already.
- Thinking with the whole simulation at the moment the survivor is free again, instead of the frame reflex: 116. A fast, certain strike at the zombie at hand beat a planned move at that moment.

The two rounds still lost: a tight file of three shamblers walked into two at once (`shambler-file`, round 1), and the endless minute (round 0). Close-quarters decisions take 1-6 ms on average and 4-30 ms at the 95th percentile in the arena's fresh interpreter, down from 2-10 and up to 30 before Sim's inner loop, the candidate set and the planner's route checks were reworked (the reworks left every arena fingerprint unchanged).

### In the game (run m1)

Run m1 put this code through fifteen scenarios in the real game: 9 passed.
- Every escape passed untouched: `field-sprinter-pack`, `horde-surround`, `close-emergency`, `sprinter-close`, `low-endurance-sprinters` and `road-open`, with the chase-based interception and the best-direction gait.
- `fight-lone-shambler` (1 kill), `fight-fast-pair` (both kills) and `fight-crawlers` (both kills) passed untouched; in run k3 the first two took one and three hits.
- On the eight fight and wave scenarios run k3 also ran, zombie hits fell from 30 (and a death in `fight-all-four`) to 7, and passes rose from two to three. `fight-shambler-trio` took two hits (k3: ten), `fight-all-four` one with one kill (k3: died), `waves-field` three with four kills (k3: two with four), and `fight-mixed-types` none but killed only one of the three required (k3: one hit, three kills).
- `fight-unarmed-shambler` took a hit (k3: untouched), and so did a bare-handed fight with a lone fast shambler at the end of `field-fast-ring`. In both, the combat trace shows the zombie starting its bite 0.62-0.66 tiles away, beyond the 0.6 tiles inside which the doom rules let a shove connect, so the reflex waited until the zombie had crept closer and pressed the shove 80-170 ms into the bite: too late. In run k3 the same fight shoved the zombie while it was still 1.11-1.18 tiles away, and the shoves connected at 0.77-0.84 tiles. The engine works out a shove's hit list again when the blow lands (`CombatManager.attackCollisionCheck`), within BareHands' 1.1-tile reach (0.2 more on a zombie lunging at the survivor), so Rules' "within 0.6 tiles when pressed" was measured at the wrong moment.
- In `fight-shambler-trio` and `waves-field`, swings started at zombies still 0.9-1.2 tiles away, timed to land as they arrived, did not connect, and the zombies bit from 0.60-0.64 tiles, at the weapons' 0.61-tile MinRange.

### Shoves judged where they land (run m2)

Rules, Sim and Brain now take a shove's target where the blow lands: the nearest zombie in its 60-degree cone within 0.85 tiles (doom; normal 1.0, happy 1.1), not 0.6 tiles from where it was pressed. Bare hands press the shove ahead of a zombie coming in so that it lands as it arrives; armed, the reflex still prefers a shove to a swing only within 0.6 tiles (0.5 and 0.7 survived 125 and 123 of 130 arena rounds against 126). The arena's record was measured again in the corrected world: 126 of 130, with one round lost each in `shambler-file`, `window-breach`, `endless-minute` and `happy-veteran-pair`.

Run m2 ran the seven fight scenarios and `field-fast-ring` on this code, and the survivor took no zombie damage in any of them (run m1: five hits on the same eight).
- `field-fast-ring` and `fight-unarmed-shambler` passed untouched; both took a hit in m1. The combat trace shows shoves pressed 0.8-1.41 tiles from an approaching zombie staggering it as it arrived, 0.44-0.55 tiles away.
- `fight-lone-shambler`, `fight-fast-pair` and `fight-crawlers` passed again with all their kills.
- `fight-shambler-trio` was untouched but killed two of the three required (m1: two hits, no kills), and `fight-all-four` was untouched with one of four (m1: one hit, one kill).
- `fight-mixed-types` was a lab error: no zombie reached the survivor's area.

Run m3 ran `fight-shambler-trio` once more with the combat trace's new bearing field (each zombie's position against the survivor's facing): it passed untouched with all three kills. The bat's blows landed with the zombie dead ahead (dot 1.00) at 1.01-1.63 tiles, beyond the bat's 1.25-tile MaxRange and its 0.2 lunging bonus, so the doom rules' 1.2 tiles is on the safe side.

### Still open after the sixth round

- Swings started at an approaching zombie 0.9-1.2 tiles away, timed to land as it arrives, missed in game (run m1) while the arena's model says they hit. The engine checks a swing's reach and cone when it lands; whether these missed on the cone (the zombie coming in off the facing) or on reach is not yet known. The lab's combat trace now also records each zombie's bearing against the survivor's facing.
- The combat-speed formula in Rules leaves out three terms of `calculateCombatSpeed`: an axe swings at the chop speed, which is 0.8 without the Axeman trait; a bag in the off hand slows the swing by a twentieth; and heavy two-handed weapons (swing animation "Heavy") swing a fifth faster after the 0.8-1.6 limits. With all three, the lab's survivor (no Axeman) would swing the axe in 1.12-1.23 s against 0.95-0.97 s measured, so the swing's 1.0 s clip cannot be the whole story either. Brain relies on this prior only until it has timed the survivor's own swings, which limits the error to the first blows of a fight.
- The arena's two lost rounds: a tight file of three shamblers (`shambler-file`, round 1) and the endless minute (round 0), where a forced shove left two zombies recovering at the same moment beside the survivor.

## Weapons and timing from the game's own files (seventh round)

Strike timing came from one measured axe and a guessed fraction: a swing took 0.95 s over the weapon's base speed and its blow landed 0.4 of the way in (doom), and a shove took 0.67 s with a weapon in hand. `zw-lab facts` now reads the game's animation sets and clips: every melee type's blow is checked a quarter of the way into its clip, the clip plays at the character's combat speed (1.0 s for most types, 2.5 s for heavy weapons and chainsaws), and every shove plays 0.83 s whatever the character, checked 15 % in. Predictions from these files match the combat traces of runs m1-m3: the axe's blow 295 ms in against 313-319 measured, the bat's 243 against 251, the bare shove's 125 against 140-160, and the survivor free again after 0.80-0.83 of the clip. With the engine's full combat-speed formula (the 0.8 chop speed without Axeman, the bag and heavy-weapon terms), the doom axe's blow lands 0.35 s in, not 0.40, and a sledgehammer's 0.62 s into a 1.96 s swing, where the old prior gave about 1.06 s for the whole swing. Every melee weapon (354 in Build 42.22) is described from its item in game and from its script in the arena, and damage follows the engine's skill multiplier (0.3 + 0.1 a level).

The doom profile planned for a late blow, the worst case against a zombie already biting; against one coming in, an early blow is worse, finding it not yet in reach, which fits the pre-swings that missed in run m1. Plans now require a blow to reach both at the soonest moment it could land (answered at once, the engine's fastest roll) and at the latest. Each step on the arena's 130 rounds:

| Change | Rounds survived |
|---|---|
| Strikes timed from the animation facts; blows must reach at both ends of their window; the world rolls each swing in it | 122 of 130, with no kills in the normal-luck lone shambler |
| Plans assume the latest answer the world can give (latency and all its jitter) | 125, kills still rare |
| An ambush strikes at the moment within the step the zombie comes into reach, as the game's per-frame trigger does; doom jitter one frame (0.02 s, the attack event fires in the frame of the request) | 121, kills back (the lone shambler killed in all ten rounds) |
| A blow that kills too late to stop a bite lets the bite land first (blows were resolved before bites in a step, so a bite due just before a blow was lost); the floor trigger fires the moment a crawler comes into reach | 120 |
| Doom plans count only a swing's nearest target as hit | 127 |

The arena's record was measured again in this world: 127 of 130. The hunt (`--hunt 20`) then played 220 arrangements past the recorded rounds and lost 5 (97.7 %, the rate of the recorded rounds): `crawler-underfoot` round 23, `shambler-file` round 11 and `window-breach` rounds 11, 12 and 28. They are in `tests/arena/hunted.lua`, and every ratchet run plays them. The guard against shared state passed every round: no fight changed any of the 6,657 shared values.

### Every game weapon in the arena

`zw-lab arena --weapons` fights the five weapon checks (`shambler-file`, `crawler-underfoot`, `sprinter-pair`, `window-breach`, `normal-lone-shambler`) with every class of the game's 354 melee weapons (143 classes: weapons alike in type, reach, cone, targets, speed and damage fight alike), two rounds each. On the code above, 1325 of 1430 rounds survived: knives 128 of 130, one-handers 585 of 620, two-handers 432 of 450, spears 68 of 70, and heavy weapons 112 of 160, the weak spot.

A heavy weapon's swing commits the survivor for about 2.2 s (its 2.5 s clip at the average character's combat speed). The traces showed the frame reflex swinging at the zombie at hand while the next ones of a file walked into contact, where a heavy blow cannot land, and the planner looking two seconds ahead, less than one swing. The reflex now strikes only when no other zombie could bite before the strike is over and answered, and plans look past a swing and the answer to what follows. What to do when a swing is not clear and the zombie is beyond 0.6 tiles was judged on the heavy weapons (four rounds a check), the recorded 130 rounds and rounds 10-29 (260):

| When a swing is not clear | Heavy weapons | Recorded rounds | Rounds 10-29 |
|---|---|---|---|
| Swing anyway, plans looking two seconds ahead | 112 of 160 (two rounds a check) | 127 | |
| Swing anyway | 265 of 320 | 127 (a `sprinter-pair` round lost) | 255 |
| Shove, swing if the shove is not clear either | 120 of 160 (two rounds a check) | 128 | 254 |
| Shove if clear, otherwise leave it to the next think step | 260 of 320 | 129 | 253 |
| Shove if clear, otherwise think again within half a think step (kept) | 264 of 320 | 129 | 255 |

The kept rule survives 129 of the 130 recorded rounds (127 before) and three of the five hunted arrangements (`crawler-underfoot` round 23, `window-breach` rounds 11 and 28). A guarding swing at a biting zombie too close to shove, even with another coming, lost two `sprinter-pair` rounds (127): that moment is also the planner's. The whole sweep on this code: 1341 of 1430 (1325): heavy weapons 127 of 160 (112), one-handers 592 of 620 (585), knives 130 of 130 (128), two-handers 427 of 450 (432) and spears 65 of 70 (68), the last two within two rounds a check of noise or a small cost.

### In the game (run m4)

Run m4 ran this round's code before the heavy-weapon change through the seven fight scenarios, `field-fast-ring` and `waves-field`: 6 of 9 passed.
- `fight-shambler-trio` passed with all three kills (m2: two of three), `waves-field` passed untouched with five kills (m1: three hits), and `field-fast-ring`, `fight-lone-shambler`, `fight-unarmed-shambler` and `fight-crawlers` passed again.
- `fight-fast-pair` was untouched but killed neither (m2: both): after three blows and two shoves the verdict turned to escaping, the survivor ran 26 tiles and the pair lost it.
- `fight-all-four` was untouched with one kill of four (m2: one).
- `fight-mixed-types` took three hits. A crawler 0.7 tiles away attacked seven times in a row; each attack put the survivor into a 1.7 s hit reaction (the fifth wounded), leaving windows of 0.3-0.6 s in which no strike came: the reflex strikes only standing zombies and leaves a crawler to the think step. In this multiplayer run the survivor's reaction started about 0.9 s after each crawler attack began, a tenth into the crawler's success clip.

### What the traces say about damage

Over the lab's 100 traced blows on zombies that lived, an axe did 0.02-0.80 (median 0.31) and a baseball bat 0.01-0.58 (median 0.24), at weapon level 0. Rules then expected the mean roll times the weapon-level factor, 0.42 for the axe and 0.285 for the bat, and doom plans counted 0.85 of that. The engine's damage (CombatManager.getDamage and getHitDamage) rolls between the weapon's least and greatest damage, multiplies by the weapon's damage modifier for the character and the character's hitting modifier, divides by pain, and splits the result by panic, stress, endurance and tiredness and against the zombie's clothing; Rules had none of these. The tenth round (below) gives Rules the formula and measures what is left out of it. Kills came slower than the doom profile assumed, which matters most when deciding whether to take a fight on.

### Values from the game instead of from hand

Every value the decision code takes from the game now comes from the game by a command, or is read live, rather than typed in:
- The game's files: `zw-lab facts` reads the melee attack and shove animations per weapon type, every melee weapon's script, and now the zombies' bite animations (start, success and fail clips, where the bite lands, how long a zombie must watch its target). Rules' bite timings come from them: decided 0.3205 s in, landing at 0.5128 s, over at 1.282 s (1.084 s after a miss), where it had rounded 0.32, 0.51, 1.28 and 1.08. The arena's record held at 129 of 130.
- The game's own code: `tools/FactsProbe.java` runs in the game's JVM and lists the engine's combat configuration, all 60 keys with their shipped defaults, so a game update that changes one fails `zw-lab facts --check`. Rules' weapon-level damage factors (0.3 and 0.1) come from it. The probe also reads, with the JDK's class-file API, the twelve float constants `IsoGameCharacter.calculateCombatSpeed` loads (0.8, 0.77, 0.07, 0.07, 0.03, 0.02, 0.95, 1.1, 1.2, 1.6, 0.8, 1.2), and Rules' combat speed and the profiles' per-swing rolls take them by position; `zw-lab facts` refuses to regenerate when their count changes. It also lists keys Rules does not use yet, such as `GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER` (0.15) and the head and leg hit damage-split modifiers (3 and 0.05), whose effect on a blow has not been traced through the engine.
- Play: `zw-lab calibrate` reads the combat traces of the lab runs made by the installed game's build (23 runs of 42.22.2, with m5) and writes how long a zombie reels from a blow (76 readings: 1.641-3.357 s, median 1.831), from a shove (144: 0.65-0.858 s, median 0.686) and how long a bite leaves the survivor reeling (65: 1.411-2.941 s, median 1.52) to `Measured.lua`, setting aside readings under half or over twice the median as another event cutting in (one, three and two). The profiles take their ends: doom the worst reading, normal the median, happy the best. The typed values were off in both directions: doom had zombies recovering from blows and shoves sooner than the game ever showed (1.6 and 0.62 s), normal had a blow holding a zombie off 2.5 s against a measured median of 1.828, and doom's recoil (2.0 s) was shorter than the longest seen.
- Live in game: Sense multiplies a blow's expected damage by the engine's own weapon-skill and Strength multipliers (`HandWeapon.getDamageMod`, `IsoGameCharacter.getHittingMod`) and the combat speed by the body temperature's modifier (`Thermoregulator.getCombatModifier`), all public and exposed to Lua in this build. Clothing and arm injuries slow swings through values the engine keeps private; the survivor's own swing times, learned as they happen, already correct for them.

In the measured world the arena survives all 130 recorded rounds and four of the ten hunted arrangements; a new hunt (`--hunt 20`) lost 6 of 220 (`sprinter-pair` rounds 19 and 27, `window-breach` rounds 10, 12, 16 and 25), kept in `hunted.lua` as open targets. The weapon sweep in this world: 1326 of 1430 (1341 in the world before). Heavy weapons rose to 140 of 160, but `sprinter-pair` round 1 is now lost with nearly every class (55 of the sweep's 104 losses), which moves knives to 119 of 130 and one-handers to 579 of 620; with two rounds a check one arrangement weighs half a check. Sprinter pairs are this world's weak point.

### In the game (run m5)

Run m5 ran the heavy-weapon change and the live reads through the same nine scenarios as m4: 4 of 9 passed.
- `fight-fast-pair` passed with both kills (m4: neither), and `field-fast-ring`, `fight-shambler-trio` (all three kills) and `fight-crawlers` (both) passed again.
- `fight-lone-shambler` and `fight-unarmed-shambler` each took one hit (m4: untouched). In both the traces show strikes that did not connect: with the axe a swing pressed 1.8 tiles from a lunging zombie, one inside the axe's least reach, a shove and a turned swing; bare-handed two shoves at 0.68 tiles from a zombie cycling through the bite's grace period.
- `waves-field` stayed untouched but killed none of the three required (m4: five): its zombies mostly stayed 12-26 tiles off, and the survivor never had one in reach. `fight-all-four` killed one of four, as in m4. `fight-mixed-types` was a lab error again (no zombie reached the survivor).
- The live reads answered in every one of the 244 status reports: damage 0.420 a blow with the engine's multipliers at 1.0 for this survivor, body temperature 1.0, and the engine's own combat speed (`calculateCombatSpeed`, rolled) at 0.80-0.87 against the formula's 0.814-0.888: within about 2 % (a private factor such as clothing), and once held at the engine's 0.8 floor.

Across all 23 traced runs, a strike pressed with no zombie in range yet (the engine plays its "miss" attack) still connected 84 of 194 times for swings and 94 of 174 for shoves, against 108 of 110 swings pressed with a target in range. Pre-strikes timed to land as a zombie arrives fail more often in the game than the model allows, and they are what failed in m5's two single-zombie fights.

### Less to keep by hand

A second pass on the same aim:
- Bare hands' item script gives the shove's cone (MinAngle 0.5) and its best reach (MaxRange 1.1, the happy profile's); traced shoves connected at up to 1.36 tiles (median 0.44 of 167), within that reach and the engine's 0.2 more against a lunging zombie.
- `lab/engine-fingerprints.txt` holds a hash of the instructions of the 23 engine methods and state classes Rules' values and the live reads came from (the bite reach in `IsoZombie.getShouldAttack`, the lunge, attack, stagger and hit-reaction states, `calculateCombatSpeed`, the guard's `testDotSideEnum`, the damage functions, and so on), with what depends on each. `zw-lab facts` stops when one changes and names it; tested by altering the lunge state's fingerprint, which `facts --check` named with its note.
- In game, Sense takes the weapon-level damage factors from the running game's combat configuration (`getCombatConfig`, a global the game gives Lua), so a server or mod that changes them is followed; the shipped defaults stand in when the game does not answer. Run m7 read 0.3 and 0.1 in all 69 status reports.
- In game, Fight checks `calculateCombatSpeed` against Rules' formula every ten seconds of fighting at most (each call rolls the game's dice). In run m6 every check fell inside the formula's range for the axe (0.838 within 0.814-0.888) and the bat (1.0-1.073 within 0.99-1.08), and none drifted.
- `zw-lab calibrate` also times bumps: one the survivor stays on its feet through halts it 0.443-0.49 s (20 readings), one that ends in a fall keeps it down 2.622-3.166 s (23 readings, median 2.7) from the bump to standing again. The typed fall time (doom 1.6 s) had counted only the getting up. No arena round bumps, so the record is unchanged.
- `zw-lab calibrate` leaves out runs whose game ran under 15 frames a second, measured from each trace's frame counter and stamps: runs k3 and m1-m6 ran at 21-25, run m7 (played while the machine was saturated) at 5, with a zombie's hit reaction stretched to 6.8 s. M7 is named in `Measured.lua` as starved.
- Not automated: the delay between ZedWatch's request and the engine's swing (the trace's swing event and attack type change land in the same millisecond, so it cannot show it) and the lunge speed (the trace logs distances only at state changes: estimates ran from 0.4 to 6.8 tiles/s; it needs positions sampled during a lunge).

Run m6 played four fight scenarios on this code: `fight-fast-pair` and `fight-crawlers` passed with all their kills, `fight-shambler-trio` was untouched but killed two of three, and `fight-lone-shambler` took a hit again (m5 too). Its trace shows two swings pressed at a zombie two tiles off that was finding its way round rather than lunging, and a third turned on it as it came in, landing too soon: the ambush distance assumes a zombie within lunge range comes at full lunge speed, so a blow pressed ahead of one that pauses, turns or paths round lands early and misses. M6 ran while six tuning processes shared the machine (23 frames a second, dipping to 13). On a quiet machine (run m8, three rounds) the same scenario passed all three untouched with its kill, so the miss is real but rarer than m5 to m7 suggested.

### Tuning ZedWatch's own constants

`zw-lab tune` searched the 23 constants `tests/arena/tunable.lua` lists (the planner's weights, when close combat starts, the reflex's distances, the fight verdict's margins) from the current values, playing every one-step move on rounds 10-29 of all 13 scenarios (260 rounds a candidate, 46 candidates a pass) and keeping a move only if it survived at least 3 more rounds. The current values survived 254 of 260. No move cleared the margin, so the search stopped after one pass and the values stand. The nearest were `Brain.CLOSE` 4.5 to 5, `Combat.MAX_FIGHT` 5 to 4 and the fight effort weight 0.5 to 0.65, each 256. On rounds the search never played the current values survived the recorded 130 of 130 and rounds 40-69 376 of 390, and lost all six open hunted arrangements. `Brain.CLOSE` 5 alone on rounds 40-69 survived 379 of 390 with 111 bites against 107: five rounds more over 650, inside one standard error (about six), so it was not taken. Telling such a change apart needs more rounds a candidate than one search pass affords.

### Strikes timed for what the zombie is doing

The ambush and shove distances assumed that any zombie within lunge range was coming at the doom lunge speed, 2.7 tiles/s. In run m6 the survivor swung twice at a zombie two tiles off that was finding its way round (PathFindState) and missed both. `Brain.closingSpeed` now reads what the game shows: a lunging zombie closes at the speed Sense measured (the lunge speed until one is measured), one coming on otherwise at its measured speed, one finding its way round, idling or turning not at all, so nothing is pressed ahead of it. In game a pending strike follows its zombie's state every frame and the latest snapshot's speed; measuring the speed frame by frame instead (run m10) was noisier, since positions in multiplayer arrive in bursts. Bite timing and the fight verdict still assume the fastest arrival.

The Sim can make a zombie stop and go round the survivor (a zombie spec's `pause`), and the arena plays it in `hesitant-shambler` and `hesitant-pair`. There the change shows in the trace (with the old timing the blow was pressed at the standing zombie and missed; now none is pressed until it comes on, and the blow lands), not in survival: both scenarios survive 30 of 30 and 28 of 30 either way, because in the Sim the swing's guard voids the bite that follows a miss. All 150 recorded rounds survive with it.

In the game, runs m9, m10 and m12 (quiet machine, five fight scenarios two rounds each) passed 6, 6 and 7 of 10, against 6 of 9 in m4. Strikes pressed before a zombie was in range connected 46 of 88 times, against 28 of 58 before the change: within noise. Strikes pressed with one in range connected 98 of 102. So the change removes the misses m6 showed without making pre-strikes measurably surer; the rest of their misses come from elsewhere. Two traces show one cause the Sim does not have: a bite from the front landed during a swing that should have guarded it (m6, and run m12's four-zombie fight), so the guard holds less surely in the game than the Sim's rule.

Run m10 lost `fight-crawlers` once to the crawler stun-lock first seen in m4 (two crawlers attacking in turn, each putting the survivor into a 1.7 s reaction); four more rounds of it on this code (m10 round 2, m11) passed.

## The guard, from the engine and in game (eighth round)

The guard had been read as "a bite from within 45.6 degrees of the facing does nothing during a weapon swing; a shove does not guard; turning, the guard covers a new direction 0.05-0.15 s later". In game it failed twice where that rule said it should hold (runs m6 and m12). Reading the engine code behind it, and tracing where the survivor looks, corrected four parts of it.

### What the engine does

- `AttackState`'s collision event (the moment a bite lands) voids the bite when the zombie is in front of where the survivor looks (`testDotSideEnum`: a dot over 0.7), the survivor is not aiming at the floor, and its attack type is set. `CombatManager.pressedAttack` sets the attack type at the press (a weighted pick of the weapon type's attacks, or "miss" with nothing in range), and `SwipeStatePlayer` clears it as the swing state ends: a swing guards from its press to its end.
- Bare hands' only attack type is none (`WeaponType`), so a shove passes that test. `triggerPlayerReaction` then voids a bite from the front during a shove (the shove flag, set at the press and cleared with the swing state), and one from a side (neither in front nor behind, under -0.5) when `Rand.Next(100)` comes out over 75: 24 times in 100. A shove guards too, and the Rules note that it did not ("measured: bites landed during shoves") was wrong.
- `triggerPlayerReaction` also lets a bite through only if a standing zombie is within 1.0 tiles of its target as it lands (a crawler or a fake-dead one within 1.3), on the same level and with a clear line. A bite decided in reach (0.72) can still be outrun before it lands.
- `testDefense` rolls a defence for a frontal bite from a standing zombie with at most three attackers (3 per weapon level, 2 per Fitness and Strength level, less 5 per attacker and 2-3 per endurance, heavy-load, tired and drunk moodle level). Its "Defend" event sends the zombie into its own reaction. Doom never counts on it.
- Where the survivor looks is `getLookAngleRadians`: its animated body angle and twist, not its facing. Each frame the body steps toward the facing by 0.15 times the frame's time multiplier (0.8 × 60 per second) times the turn rate (1.0, running 0.8, sprinting 0.75) times one less half the move delta (`AnimationPlayer.doAnglesInternal`, `IsoGameCharacter.applyDeltas`), and the twist adds up to 15 degrees. A blow's cone, by contrast, follows the facing (`calculateHitListWeapon`): a strike turned on a zombie hits it at once, but guards it only once the look has come round.

`zw-lab facts` now reads the guard's front and behind dots (0.7 and -0.5) from `testDotSideEnum`, and the landing reaches (1.0 and 1.3) and the side roll (100 and 75) from `triggerPlayerReaction`, by running a probe over every numeric constant those two methods load. Six more engine methods are fingerprinted (the attack press, each weapon type's attack types, the look angle, the body's turn and its step, the turn rates), 29 in all.

### Measured in game

Run m13 played the seven fight scenarios three rounds each on the code before this round (14 of 21 passed), with a trace that now gives, every frame, the angle between where the survivor looks and its facing, each zombie's place against the look as well as against the facing, and every frame of a bite that got through. `zw-lab calibrate` reads three new things from it:
- How fast the look closes on a new facing during a strike: 2.19-6.06 radians a second (27 turns of more than 30 degrees outside the cone in m13 and m14, median 3.41), timed from a frame before the turn shows. Idle or walking, frame steps of 300-550 degrees a second showed it turning about twice as fast. The profiles take the slowest (doom), the median and the fastest.
- When a bite lands: the survivor is seen hurt 0.482-0.688 s after the bite starts (67 bites across the traced runs, median 0.598), or by the moment its zombie left the attack if that was sooner, where the clips say 0.5128. The outcome is decided on time (0.32-0.37 s). Doom asks the guard to last 0.175 s past the clips' landing, normal 0.085 s.
- How the guard held, for every bite that got through, counted where it landed (`Measured.guard`). In m13, all 4 from the front of a swing's look and all 3 from the front of a shove's were voided. The 1 from the front of a strike's facing but not yet of its look hurt. The 1 from the side of a shove was voided. Of the 20 with no guard up, 14 hurt; the other 6 did no damage (the engine's damage roll or the survivor's defence).

The two earlier failures fit. In m12 the survivor had turned about 180 degrees 0.28 s before the bite landed, during its swing, and its look had not come round. In m6 the swing state ended 28 ms after the clips' landing, and the survivor was seen hurt 94 ms after it, inside the lateness now measured.

### In the model

- The Sim keeps where the survivor looks apart from its facing. The look closes on the facing at the profile's turn rate, and the guard covers a bite only if it covers it from the clips' landing to the latest measured one. A shove guards as a swing does, and voids a side bite on the engine's roll (the profile's share of it: doom none). A bite misses a survivor out of its landing reach. A shove too late to stop a bite lets it land first, as a blow does, before pushing the zombie back.
- Brain's commitment test answers another zombie only once the look has turned to it (`Sim.turnTime`, by the angle between the target and that zombie), not after a flat 0.15 s. The reflex no longer swings "to guard" a bite too near for a shove to stop (a shove guards too). A zombie too close for a blow is shoved only when the shove is clear; otherwise the planner weighs it, since a swing that only guards guards longer.
- In game, Sense reads where the survivor looks (`getLookAngleRadians`) and whether a strike's guard is up (the attack type, the shove flag, the floor aim), and Brain plans from them. The recoil and bump times Sense counts down are now the measured medians.

### The arena

The model changed, so the arena's record was measured again. Before the last calibration (the turn rate still a typed prior), the corrected model survived 146 of 150 recorded rounds and 8 of the 10 hunted ones, against 149 and 4 under the old model. Setting doom's bite lateness to none brought `shambler-file` and `window-breach` back to 10 and 9, while instant turning did not help (7 and 8): the rounds were lost to the guard ending before a late bite, not to the look. The trace of one showed the reflex shoving a zombie too close for a blow while another's bite could still land after the shove was over; a swing's longer guard would have covered it. With such a zombie handed to the planner whenever a shove is not clear, the corrected model survived 148 of 150 and all 10 hunted rounds. That trade cost one `sprinter-pair` round and won two of `shambler-file`, one of `window-breach` and two hunted ones. Changing the reflex's shove distance (0.6, 0.45 or none) changed no round in the four scenarios tried.

Calibrated from runs m13 and m14 (doom: the look turning at 2.19 radians a second, a bite up to 0.175 s late), the record is 148 of 150: `window-breach` loses rounds 4 and 6, every other scenario survives all ten, and of the hunted rounds `sprinter-pair` round 27 is lost again, the other nine survived.

### In the game (run m14)

Run m14 played the seven fight scenarios twice on this code: 11 of 14 passed. Both rounds of `fight-all-four` were lab errors (no zombie reached the survivor's area). `fight-crawlers` round 1 took five hits in the crawler stun-lock seen in m4 and m10, and its second round passed untouched. Every other fight passed untouched with all its kills, `fight-shambler-trio` with all three both times (m13, on the old code: died once, failed its kills once). The client log has no Lua errors from the new reads.

The look is often not where the survivor faces: at 42 of the 234 changes of the survivor's state traced in m14 it was more than the guard's half-angle off the facing, and in the crawler fight it stayed about 90 degrees off for over a second while the survivor stood idle. Plans now start from the look Sense reads.

Still typed rather than read: the lunge range (3.5, inside an animation-variable callback whose compiled name the probe cannot rely on), the window lunge, the floor bonus, the shove's too-close distance, the gap zombies close to, the stomp's values, the zombie strength's drag-down count and a fresh zombie's health, and the get-up, fall and knock-down times Sense counts down.

### The look standing idle and in floor strikes

The look that run m14 showed 90 degrees off the facing for over a second was not idle: it was a swing at a crawler, aimed at the floor, and the engine turns the body during no attack aimed at the floor (`IsoGameCharacter.shouldBeTurning`); the swing's own animation even carried the body further off. Frame by frame across runs m13 and m14, with the look outside the guard's cone, it closed at a median 208 degrees a second during a standing strike, 259 standing idle, 373 walking and 0 during a floor strike.

- `zw-lab calibrate` now measures the idle turn apart (29 turns, 2.57-6.05 radians a second, median 4.66; the strike's, floor strikes left out, are 28 turns, 2.19-6.06, median 3.41), and how long a body that comes to stand with its look off waits before it turns. Below a turn-around (110 degrees of twist, `shouldBeTurningAround`, now read from its bytecode, with it and `shouldBeTurning` fingerprinted) it never waited (26 readings); turning about, at most 0.086 s (65 readings, median none). A first count had found waits of up to 0.57 s. Those were timed from coming to stand to a turn that began later, when the facing jumped; the measurement now starts only from a look already off as the survivor comes to stand, and ends at a new facing.
- The Sim turns the look by what the survivor is doing: the strike pace during a strike, a recoil or a move, the idle pace standing idle after that wait, and not at all until a floor strike is over. Plans start from how long the survivor has stood idle (Sense, every frame) and whether a floor strike is under way.
- The arena, on the recorded rounds and 20 unseen ones a scenario (rounds 10-29): 144 of 150, 9 of the 10 hunted, 292 of 300 unseen, 436 of 450 in all. With idle at the strike pace and only floor strikes frozen it was 148, 9 and 293 (441): on the unseen rounds the two differ by one, within the arena's spread. The record is measured again in this world: `sprinter-behind` 9, `window-breach` 6, `hesitant-pair` 9.
- Run m15 played the fight scenarios once on this code, until the app was quit during the seventh: 5 of 6 passed untouched, `fight-shambler-trio` with all three kills. `fight-mixed-types` took two hits from a crawler biting the survivor while it stood idle 0.35 tiles off: the crawler weakness, since a blow at a crawler aims at the floor and no strike guards one. The client log has no Lua errors, and one more bite from the front of a shove's look was voided (`Measured.guard`: all 4 during shoves).

## Timed strikes under the engine's dice (ninth round)

Plans that timed a blow for a zombie's arrival lost arena rounds when the dice moved the blow by a few hundredths of a second. In game such pre-strikes (the engine plays its "miss" attack: nothing in reach at the press) connected in 41-70 % of cases in runs m9-m15 (m13: 19 of 39), against 94-98 % for swings at a zombie in reach. Tracing the arena's lost rounds blow by blow found two faults in the Sim's own step, not in the engine, and one gap in planning. (The lab passes only `TRACE`, `ARENA`, `WEAPON` and `HUNTED` lines from the arena through, so a debug line needs one of those prefixes.)

- A blow is resolved as the step it lands in starts, with each zombie projected to where it will be at the blow's moment. A zombie that had just come within its bite reach was projected still closing (0.69 to 0.46 tiles, inside the blow's least reach), although the Sim's own step stops it there to bite at once, and the engine's zombie stands at 0.69 to attack. So the blow missed or hit depending on which step the dice put it in. It is now held where it stops, to bite or to find its way round.
- A blow or a shove landing part way into a step set the zombie reeling as from the step's start. The zombies' step then took the whole step off, so it came on again up to 0.1 s early, while the planner, counting from the blow, expected it later. Reeling and a knock-down now count from their blow's moment.
- Planning counted a blow timed for a zombie's arrival as long as it landed with the zombie coming at the Sim's lunge, doom's fastest. In game a zombie often comes on slower: in run m16 a swing pressed at a shambler 1.71 tiles off, timed for the lunge, landed before it arrived, and its bite then landed after the swing was over. A timed blow now counts only if it lands at both ends: coming at the lunge, and at the slow end, the closing speed measured in game (none for a zombie reeling, biting, idling or finding its way round, which may stay where it is). An ambush or a close-in, which strikes only as a zombie comes into reach, still counts.

The arena, on the recorded rounds and 20 unseen ones a scenario (rounds 10-29):

| | Recorded | Hunted | Unseen | In all |
|---|---|---|---|---|
| Before | 144 of 150 | 9 of 10 | 292 of 300 | 436 of 450 |
| Zombie held where it stops | 148 | 10 | 298 | 446 |
| Reeling timed from the blow too | 149 | 10 | 299 | 448 (99.6 %) |
| And the slow end in planning | 149 | 10 | 299 | 448 |

The planning rule changed no arena round: the arena's zombies come on at exactly the lunge the Sim plans with, so the slow end is the fast one there; it guards against what only the game does. The two rounds still lost (`sprinter-pair` rounds 1 and 20) are escapes that relied on moving just out of a sprinter's landing reach, with the dice deciding by a hundredth of a second. The record is raised: every scenario survives all ten rounds except `sprinter-pair` (9), and all ten hunted rounds survive.

Run m16 played the fight scenarios on this code with an earlier form of the planning rule (a zombie seen neither lunging nor closing counted only when in reach), stopped after seven fights; 3 of 7 passed. `fight-lone-shambler` found ten zombies about instead of the one it sets up, a lab fault, and ZedWatch rightly left. `fight-shambler-trio` took the two hits from the timed swing above, which led to the slow end. `fight-mixed-types` killed two of its three untouched, and `fight-all-four` took one hit. Swings pressed with no zombie in reach connected 5 times of 10 (m13: 19 of 39, m14: 8 of 15, m15: 7 of 10), and with one in reach 17 of 18.

### In the game (run m17)

Run m17 played the fight scenarios twice on the final code: 8 of 14 passed. `fight-shambler-trio`, which m16 lost to the early timed swing, passed both rounds untouched, as did the lone and the unarmed shambler and the fast pair. `fight-crawlers` took one hit in round 1 and in round 2 met no zombies (a lab fault), `fight-mixed-types` took one hit and then killed two of its three, and `fight-all-four` killed one of its four both times. Swings pressed with no zombie in reach connected 11 times of 20, with one in reach 42 of 42. Both hits came after swings pressed while the survivor's look was far off its new facing. Two were at a crawler, the look 73 and about 112 degrees off: the engine played them standing, its press finding nothing ("miss"), and both missed before the crawler's bite landed. The third was an axe swing at a lunging fast shambler with the look 86 degrees off: it missed, and its guard ended 80 ms before the bite.

### A blow's cone is around the look

What the engine does, read from its bytecode:

- `IsoGameCharacter.getDotWithForwardDirection`, despite its name, takes `getLookVector`: the animated body and twist, not the facing. Both where the press looks for a target (`CombatManager.calcValidTargets`) and where a blow or a shove lands (`getNearestMeleeTargetPosAndDot`, from `calculateHitListWeapon` and `calcHitListShove`) take a zombie's dot with it, from its nearest bone. The dot must reach the weapon's MinAngle, divided by 1.5 for a zombie on the floor (the method's constant, which `zw-lab facts` now reads), and `isMeleeAttackRange` must hold.
- The press aims a blow at the floor (`calculateAttackVars`) only at a zombie on the floor that it finds, with no better standing one; bare hands stomp only within 0.6 tiles, and otherwise shove. A standing blow hits no zombie on the floor, and one aimed at the floor no standing one, except the zombie the press found. `IsoZombie.isProne` says which zombies are on the floor: down, crawling, eating, feigning death, or sitting against a wall.

In game, the swings of runs m13-m17 by how far the look was off the facing as each was pressed:

| The look off the facing | Pressed with no zombie in reach | With one in reach |
|---|---|---|
| Under 10 degrees | 32 of 41 connected | 179 of 179 |
| 10-30 degrees | 2 of 3 | 8 of 9 |
| 30-60 degrees | 8 of 10 | 3 of 3 |
| 60-90 degrees | 5 of 10 | 0 of 2 |
| 90-180 degrees | 3 of 30 | 1 of 3 |

The Sim judged blows and shoves by the facing, which turns at once, so it counted on blows thrown before the body had come round: 33 of these 290 swings were pressed with the look 90 degrees or more off, and 4 of them connected. In the model now:

- Blows, shoves and stomps land only in their cone around where the survivor looks as they land, and planning without dice, also as they could have landed soonest.
- The press decides a floor blow: a zombie on the floor within the floor blow's reach and the look's cone then. Otherwise the blow is a standing one. Bare hands stomp under the same rule, or shove.
- The press stops the survivor where it has got to and turns it to its zombie, as `Motor.strike` does, and the engine starts the strike up to 0.07 s later. Planning without dice holds the look at its worst for whenever the engine answers: still for the wait a body just come to stand takes before it turns (a turn-about's 0.119 s under doom), then at a strike's pace, slower than standing idle.
- The Sim's ambush and close-in triggers, the game's per-frame trigger and the reflex press a strike only once the look can come round to its zombie in time (`Sim.inCone`: by the soonest the blow lands, at doom's turn rate). A zombie on the floor can be waited for, facing it, until the look is on it.

The arena, on the recorded rounds and 20 unseen ones a scenario (rounds 10-29):

| | Recorded | Hunted | Unseen | In all |
|---|---|---|---|---|
| Blows judged by the facing (as above) | 149 of 150 | 10 of 10 | 299 of 300 | 448 of 450 |
| Judged by the look | 146 | 8 | 294 | 440 |
| Shoves and floor presses at their soonest too | 147 | 9 | 295 | 442 |
| The press stops and turns the survivor | 147 | 10 | 292 | 439 |
| The look at its worst while the engine answers | 150 | 10 | 299 | 449 (99.8 %) |

The rounds lost along the way were plans that counted on a strike or a guard by a few degrees of look. Planning took the engine's answer at its latest, which gave the look more time to turn than an earlier answer would, and none at all when the body waits before turning about. The record is raised: every scenario survives all ten recorded rounds, and all ten hunted rounds survive. The one unseen round lost is `shambler-file` round 26.

### In the game (run m18)

Run m18 played the fight scenarios twice on this code: 8 of 14 passed. Every second-round fight that met its zombies passed untouched, `fight-crawlers` and `fight-mixed-types` among them. Swings pressed with no zombie in reach connected 10 times of 12 (m17: 11 of 20), and with one in reach 38 of 38. Only 2 of 50 swings were pressed with the look 60 degrees or more off the facing (m13-m17: 45 of 290). One was a planned swing that turned the survivor to a zombie behind it for its guard, not its blow. The other, in `fight-all-four`, came before the run's one hit: the trigger pressed with the look 76 degrees off, counting on doom's slowest turn to bring it within the axe's cone by the blow, but the look first kept turning toward the facing of the step before, and the blow missed. The other failures were not strikes. In round 1 the lone shambler never noticed the survivor, and the unarmed scenario's zombie had the survivor in sight but stood 3.8 tiles off and did not come (corrected; the first write-up said neither noticed); the survivor waited for both to walk into range until the scenario ended. And `fight-crawlers` and `fight-mixed-types` met no zombies (lab faults). In round 2 only two of `fight-all-four`'s zombies reached the client, and neither came on.

Recalibrated with runs m17 and m18, the look's measured paces barely moved (medians 3.38 radians a second during a strike and 4.66 standing idle; the slowest unchanged), but a body just come to stand was seen to wait up to 0.088 s before it turns (doom's `idleWait`, 0 before). On these values the arena survives all 150 recorded rounds, all ten hunted ones and 298 of the 300 unseen ones (448 of 450; `shambler-file` rounds 12 and 14 are lost), and `calibrate --check` and `facts --check` pass.

## Unaware zombies, carried-on turns, blow damage and crawlers (tenth round)

Four things the game showed that the model did not have: a zombie that never notices the survivor (run m18), a body that carries on a turn it had begun when its facing jumps across its look, how much a blow really does, and a crawler's own attack clock (run m4's stun-lock).

A first write-up of this round claimed more than it had checked. Every claim below was checked against the traces afterwards, and what that changed is marked "Correction".

### A zombie that never notices

In run m18's round 1 two scenarios failed because the survivor waited for a zombie that did not come until the scenario ended. The lone shambler never noticed the survivor: its target-seen time stayed 0.0 in PathFindState and ZombieIdleState, 1.9 tiles off at the nearest. `Combat.coming` now says whether a zombie is coming for the survivor, by the engine's own evidence: it lunges or bites, closes in, or targets the survivor with it in sight. `Combat.position` walks up to and strikes one that is not coming, when nobody else could bite before the kill is done; the close combat's candidates engage such a zombie as soon as the strike would reach. `unaware-shambler` (a shambler two tiles behind that never notices, which must be killed) survives all 10 recorded rounds and 20 unseen ones. In run m19 (below) the lab aggroes the zombies it sets up and the lone shambler noticed the survivor in all three rounds (it lunged each time; in the first it attacked three times, none of which landed), so the never-notices case itself was not seen in game; only the arena plays it.

Correction: the other failed round is not that case. The unarmed scenario's zombie (6670) had the survivor in sight for 75.8 s and stood 3.8 tiles off, switching between PathFindState and ZombieIdleState about every 70 ms (it kept failing to come). It targets the survivor, in sight, so `Combat.coming` calls it coming and the survivor still waits for it. The same thing came up in run m19: in round 2 of `fight-mixed-types` one zombie (the crawler, by elimination: it was never within the four tiles the trace covers) stood 4.1 tiles off for 80 s while ZedWatch held an ambush for it, and the round failed with two of three killed. Six zombies in the traces were last seen standing idle with the survivor in sight. This is not fixed.

### A body that carries on its turn

The look closes on a new facing at a measured pace (round 8). Measured frame by frame, when a strike is pressed while the body is still turning about (over 45 degrees of twist, the engine's `shouldBeTurningAround`, and its new facing across the look), the look first carries on the old turn: it came no nearer its facing for 0.026-0.432 s (51 readings, median 0.04) and got up to 0.796 radians farther off (`Measured.turnCarry`, `turnCarryAngle`). Pressed with the look 65-110 degrees off its facing the frame before, 12 of 25 strikes carried on (over 2 degrees farther off); at 45-65 degrees, 1 of 11; over 110, 3 of 15; under 45, 3 of 26, by up to 22.6 degrees. So the engine's own threshold is taken as the condition, though it is not airtight. The Sim turns the body on with that carry-on, and `Sim.strikeLands` counts it where a strike would start one. The arena's own loop had also been replacing the survivor's step under way at every think step, which the game's controller does not do (`Fight.execute` lets a move finish); it now continues one like the game.

Correction: this change did not meet its own acceptance, "the arena not below the baseline on recorded plus 20 unseen rounds". The recorded score fell from 159 to 158 of 160 and the unseen one from 320 to 315 of 320, and the record was lowered (`shambler-file` to 8) instead.

### What a blow does

The engine's blow on a zombie, read from `CombatManager.getDamage`, `getHitDamage` and `applyOneHandedDamagePenalty`, `IsoGameCharacter.processHitDamage` and `hitConsequences`, and `CombatManager.getRangeDel`, whose constants `zw-lab facts` now reads from the methods' bytecode (and which stop `facts` from regenerating when their shape changes), and the combat configuration:

- the weapon rolls between its least and greatest damage (mean counts), times its skill's and Strength's multipliers (read live), less MinDamage for a two-hander in one hand, divided by the arms' pain over ten (at most 30), times the traits' multiplier;
- divided by 0.5 per place in the hit list (the first zombie hit takes its roll twice, a second as much as once, a third two thirds of it), less 0.1 a level of panic and of stress (each over its first level, never under 0.1), and a cut of the endurance and tired moodles: 0.5, 0.2, 0.1 or 0.05;
- by the part it hits: a blow on the head does three times and one on the legs a twentieth (only a floor blow decides these; a standing blow picks one of ten parts at random, hands to neck), less what the zombie's clothes keep off that part (at most `zombiesMaxDefense`, scaled by the zombies' armor factor);
- times 2 x its distance over the weapon's MaxRange (or 1 when that is under 0.3), 1.5 when the zombie faces away, 1.5 as the zombies take (0.4 a survivor), 0.3 plus 0.1 a level of the weapon's skill, 5, or the weapon's own critical multiplier if that is more, when the press aims at the floor (or the larger of 2 and that multiplier on a critical hit, whose chance is the weapon's crit rate, the survivor's skill, moodles and the zombies' toughness, between 10 and 90 percent), and 0.15 of it all by the melee reduction.

Rules has the roll, its multipliers, the split, the moodles, the reach, the zombie's and the melee factors, the one-handed penalty and the floor bonus, each constant read from the code; what else lessens a blow (arm pain, panic, stress, tiredness, traits) is read live. Critical hits, the part hit and the clothes are not in it. `GameFacts.lua` now also holds the moodle thresholds and the body parts `getDamage` counts (read by `zw-lab facts`), and `Rules.enduranceLevel` takes the thresholds from it.

The live reads were checked in the game, not only against the code. In a probe session, pain of 50 in the left hand made the divisor 5.0 while pain of 40 in the head changed nothing (the engine counts Hand_L to UpperArm_R, parts 0 to 5), raised panic, stress and fatigue read as levels 3, 3 and 2, no live read went unanswered, and the trait multiplier, the weapon's and Strength's read 1. A trait that lowers the multiplier (underweight and worse, 0.8 to 0.4 by the bytecode) was not put on, so that one read is confirmed only as far as the engine answers it.

Doom is judged on kills, as the brief asked. `zw-lab calibrate` takes every weapon blow of a zombie that died, if each of its blows hit it alone, standing, not aimed at the floor, by a survivor fresh enough (the engine's first endurance threshold, read from its code) not to cut it, and the trace shows the death: 70 kills (11 in one blow, 8 in two, 24 in three, 27 in four). A zombie's health over what the formula expects of all its blows was 0.689-3.342 (median 0.975); the killing blow's excess counts against it, so doom, the least (`Rules.doom.damage` 0.689; normal 0.975, happy 3.342), is a cautious one: with it the model predicts at least the blows each of these kills took. The one-blow kills are the top of the range (2.2-3.3, over the 1.43 times its mean the axe's best roll gives, so most likely critical hits); several-blow kills ran 0.689-1.528.

One zombie did not die and has no kill to go by: run m13's 30364 took three axe blows, at 0.44-0.69 tiles, that did 0.222 of what the formula expects of them, and was alive at 0.77 of its health when its trace ended. Nothing in the traces says why (clothing or the part hit are the likely causes, unmeasured). Doom by that zombie would be 0.222; whether doom should count it is for the user to decide.

Correction: the first version of this measure judged doom on the blows that did not kill, on zombies that took several of them. Leaving out the killing blow left out the blow that did most, so it read low, and it counted bare-handed pushes as blows. It set three readings aside and called one of them heavily dressed, with nothing to show it. They were two low ones (0.222, above, and 0.454, the first two blows of run m19's 9771, which died at its third blow, its kill 1.048 of the formula) and one high one (3.364, run m19's 9761, most of it a single blow of 0.81 where 0.14 was expected). The low one was set aside only after the arena under it had fallen to 144 of 160.

Blow by blow, weapon blows that did not kill did, at the median, 0.320 against 0.324 predicted for 129 axe blows (0.96 of it; tenth to ninetieth percent 0.60-1.33) and 0.240 against 0.226 for 52 baseball bat blows (1.08; 0.79-1.87, criticals included).

| | Blows | Traced (median) | Predicted (median) | Ratio (median) |
|---|---|---|---|---|
| Axe | 129 | 0.320 | 0.324 | 0.96 |
| Baseball bat | 52 | 0.240 | 0.226 | 1.08 |

### A crawler's repeated attacks

Run m4's crawler, 0.7 tiles off, attacked seven times running; each attack put the survivor into a hit reaction 1.7 s long, the windows between 0.3 to 0.6 s, and the reflex struck only standing zombies. The traces of runs m14-m19 hold 90 crawler attacks, of which 38 put the survivor into a hit reaction (the calibration's count). In 37 of them the survivor reels 0.833-0.906 s after the attack starts (median 0.854), in one 1.687 s after; it reels for 1.653-1.725 s (median 1.692), and the crawler attacks again 1.189-2.269 s after the attack began (median 2.194; `Measured`). In 8 of the 38 the survivor was hurt too, always as the reaction started (seven of them 0.75-0.9 s in, one at 1.687 s, whose reaction came then), never later. The crawler staggers where it is: in all 43 attacks traced that ended in StaggerBackState, its distance moved at most 0.01 tiles. The brief asked the model to push the crawler away: no such push is in these traces, so the Sim has none.

Whether a guard keeps a crawler's attack off is not in the traces. 8 of the 90 attacks met a strike under way 0.85 s in: seven were aimed at the floor and one had the crawler behind, and none of the 38 that took hold did so during a strike. The engine's code has a check (`AttackState.animEvent`: a strike not aimed at the floor, with the attacker in front of where the survivor looks, returns before the reaction; crawlers are not excepted) that would void the reaction and the wound, but the animation set puts that check 1.667 s into the attack, while 37 of 38 traced reactions came 0.75 s or more sooner, and what triggers those is not known. The model counts on no guard: the reaction and the wound both come whatever the survivor's strike.

In the Sim a crawler's attack in reach takes hold `crawlerReact` after it starts: the survivor reels for `crawlerReel`, is wounded with the share `crawlerWound` (doom every time, normal 8 of 38, happy never), and the crawler attacks again `crawlerAgain` after its start. `Sim.eta` counts a crawler by the reaction, the sooner harm.

Corrections. A first version wounded at the clips' 1.667 s, after the attack would be over under doom, so doom crawlers never wounded at all, which flattered the arena. A second voided the wound, but not the reaction, for a guard that was not shown to work on either.

The frame reflex strikes a crawler at hand (`Brain.floorAction`, with no standing zombie at hand) only under the commitment test of standing zombies (`Brain.clearFor`), the blow landing before the crawler's attack takes hold (`Sim.eta`) and being expected to kill it under the rules (`Sim.floorBlow`): one that would not leaves the survivor under the attack, which the planner may step away from. The reflex as first written (any blow that lands in time) lost every doom round of m4's scene (0 of 30, against 13 of 30 with the planner alone, and in normal luck took 56 bites against 23), a scene it had been judged on over ten normal-luck rounds before doom; those numbers are from the crawler model of that time. Corrected, with the kill condition, it gives the planner's own result in every crawler scenario (below); it exists for the frame-rate game, not the arena's steps.

What a floor blow does a crawler was wrong at first too. `Sim.floorBlow` took it at the standing kills' share (0.689 of the formula), at which a crowbar's best blow, 0.81 of a crawler's health, kills none in one, so under a doom where every attack that takes hold wounds, stepping away was best. The arena then showed what the game had (run m20, below): with two crawlers at four tiles and a crowbar (`crawler-pair`) the survivor kept clear for all ten rounds and killed 0 of 20. The traces say otherwise: of 26 traced floor blows on crawlers 24 killed outright, all 18 by crowbar, and two did not (a leg hit, 0.04 of the formula, and 1.01 of it). A crawler's head is toward the survivor (`CombatManager.calculateHitData` decides the part by which bone the weapon meets), and a head hit triples the damage. So a blow on a crawler counts the formula's own damage, with no share taken off; the leg hit, seen once, stays a risk the model does not carry. The kills come back: `crawler-pair` 20 of 20 crawlers, `crawler-stunlock` all ten rounds (8 before) with 20 of 20 kills.

Not modelled, and for the next round of work: a crawler that lives through a floor blow reels 0.71-0.72 s (two traced cases, the clip `zombie-crawler/hitreaction/hitReact_onback` at 0.694 s) and its attack is over, which the Sim does not know; a floor strike on a crawler that stops at its 1.3 tile attack reach, farther than an axe reaches (1.25), is pressed as if the crawler came on, so an axe against two crawlers loses rounds (`crawler-pair` played with an axe survives 5 of 10); and a floor blow on a zombie lying down hits its legs about half the time with a bat (13 of 27 traced did under 0.3 of the formula; axe 2 of 16, crowbar 0 of 9), which the model counts at the standing share. A first try at the reel and at a stricter press time (the start of the survivor's walk counted in) made the axe pair survive 10 of 10 but lost a hunted round, so it is left out.

`crawler-stunlock` (doom) and `normal-crawler-stunlock` play m4's scene: a crawler at 0.7 tiles attacking over and over while a shambler comes, the doom one for survival and the normal-luck one for a kill of either.

### The arena

On the recorded rounds (ten a scenario), the hunted rounds and 20 unseen ones a scenario (rounds 10-29):

| | Recorded | Hunted | Unseen |
|---|---|---|---|
| Blows judged by the look (the record before this round) | 150 of 150 | 10 of 10 | 298 of 300 |
| Finishing a step under way, as the game's controller does | 159 of 160 | 10 of 10 | 320 of 320 |
| A body carrying on its turn | 158 of 160 | 10 of 10 | 315 of 320 |
| A blow's damage measured (first version: doom 0.633 of the formula, was 0.85 a typed prior) | 155 of 160 | 10 of 10 | 312 of 320 |
| Crawlers on their own clock (wounds at 1.667 s) and the reflex at any blow that lands in time, flawed | 166 of 170 | 10 of 10 | 330 of 340 |
| Corrected: crawlers wound with their reaction, doom damage 0.689, the reflex only where it kills | 175 of 180 | 10 of 10 | 351 of 360 |
| And no guard counted on against a crawler | 175 of 180 | 10 of 10 | 350 of 360 |
| A floor blow on a crawler doing the formula's own damage (final; `crawler-pair` added) | 188 of 190 | 10 of 10 | 375 of 380 |

The rows are not all comparable: `unaware-shambler`, `crawler-stunlock` and then `normal-crawler-stunlock` add rounds (160, 170, 180), and the row before "Corrected" plays doom crawlers that never wound, which flatters it, while the rows above that have crawlers bite on the standing zombies' clock. Without the last row's change (the row above it) the recorded losses were `sprinter-behind` 9, `crawler-stunlock` 8, `window-breach` 9 and `hesitant-pair` 9 of 10, and the unseen ones `shambler-file` 19, `crawler-underfoot` 18, `crawler-stunlock` 18, `sprinter-pair` 19, `window-breach` 17 and `endless-minute` 19 of 20 (the rest all). On the last row the recorded losses are `sprinter-behind` 9 and `hesitant-pair` 9 of 10 (the rest 10), and the unseen ones `shambler-file`, `sprinter-pair`, `window-breach`, `endless-minute` and `hesitant-pair` 19 of 20 each (the rest 20); `crawler-pair` (the lab's `fight-crawlers` scene, needing a kill) survives 10 of 10 and 20 of 20 unseen, killing all 40 crawlers of the unseen rounds. The record in `tests/arena/baseline.lua` is measured again in this world: `crawler-stunlock` is 10 (it played doom at 8, and the flawed first version had played it in normal luck at 10), `crawler-pair` 10 and `window-breach` 10 (8 before).

The frame reflex on crawlers changes no scenario's result on the corrected code. Over 30 rounds each, on and off alike, `crawler-underfoot` survives 28, `crawler-stunlock` 26 and `normal-crawler-stunlock` 30.

Doom damage was tried in the arena when it was first measured (recorded rounds, before the crawler model, so only the differences between these three mean anything): 0.85, the old typed prior, 157 of 160; 0.5, 156; and 0.22, the resisting zombie, 144, and in that last one the survivor killed nothing it had to (`unaware-shambler` none of its ten, `sprinter-behind` none, `crawler-underfoot` none of its 20).

### In the game (run m19)

Run m19 played `fight-lone-shambler`, `fight-crawlers` and `fight-mixed-types` three rounds each, on the code before the corrections above (runs m20 and m21, below, play the corrected one); 7 of 9 passed and no round took a hit or a reaction. The lone shambler was killed each time. `fight-crawlers` killed two, none and one of its crawlers: in the second round the survivor never struck (two crawlers came to 1.1 tiles at the nearest and it stepped away from them, 76 s), in the third only one of the two crawlers reached the client (the lab's fault seen in m18 too), and it was killed. `fight-mixed-types` killed three, two and one: in round 2 the last zombie stood off 80 s (above); in round 3 two of its three zombies did not reach the client. The client log has no Lua errors (its one line with the word is a settings warning), and the status reports show the axe's damage as 0.362 a blow at the reach edge (`damageAt`).

Correction: a first write-up of this run counted repeated debug lines as strikes ("the reflex struck crawlers 7 times"), called the crawler reactions of earlier runs a comparison (m18's three were to standing zombies, so m18 had none to crawlers out of 12 attacks; m14 had 28 of 42), said every zombie reached the client, and left out the stand-off. What it holds: five crawler attacks started, and none of them took hold. The reflex struck crawlers twice and the plan twice; all four blows (three with a crowbar, one with an axe) killed the crawler in one blow, and in three of the four the crawler only began its attack 0.12-0.34 s after the strike was pressed. That does not show the reflex is why no attack took hold, nor how often it would be needed. None of its 31 swings was pressed with the look 60 degrees or more off the facing (m18: 4 of 61, counted the same way): too few to tell the two apart.

Not modelled, and seen in this run: an axe blow at a downed zombie lands on its head or its legs. Two axe blows aimed at a shambler on the ground at 1.10 tiles, 1.73 of damage expected of each by the floor bonus, did 0.03 and 0.33 (the engine's leg hits, a twentieth of the blow, are the likely cause).

### In the game (runs m20 and m21)

Runs m20 and m21 played `fight-crawlers` and `fight-mixed-types` twice each. m20 was on the corrected model with the floor-blow error still in it: 1 of 4 passed and no round took a hit. In both `fight-crawlers` rounds the survivor killed neither crawler and pressed no strike (the trace has no swing): it kept them off by stepping away, 194 and 136 of its decisions that kind, its closest 3.1 tiles in the first round and 1.1 (at 58 s) in the second. m21 was on the final code, the same four rounds: 3 of 4 passed and no round took a hit or a reaction. `fight-crawlers` killed both crawlers in both rounds with one crowbar blow each, with four crawler attacks started and none taking hold; `fight-mixed-types` killed three of three and two of three. Both runs' status lines have no read left unanswered (`unread=-`), the live panic moodle read 0, 1 and 2, and no Lua errors were logged.

In the round that failed in m21, as in m20's and m19's round 2 of `fight-mixed-types`, the last zombie (the crawler, by elimination) stayed off, at 5.1, 5.8 and 4.1 tiles, and was never approached: in m20 and m21 the fight decided `none: nothing standing`, because a crawler more than four tiles away is no target of its own (in m19 it was the ambush above). The stand-off above and this one are the open gaps of this round's work.

Runs m20 and m21 were added to the calibration. They changed no doom value (m20's slower idle turns moved `turnIdle`'s least from 2.566 to 2.537 rad/s, which is in the arena's last rows).

## What a zombie is, what the press does and where a blow reaches (eleventh round)

This round set out to close the gaps the tenth left open (two kinds of stand-off, run m13's resisting zombie, floor blows that hit legs, a crawler that lives through a blow) and to take what was still typed by hand from the game. Each gap led into the engine's code, and each time the code showed that the model, and in two places the lab itself, had been wrong. Everything below is read by `zw-lab facts`, measured by `zw-lab calibrate` or read live; what the lab's traces say of it is given with it.

### The lab's own zombies were not the game's

The lab made every zombie with a health of 1.0, a parameter of `addZombiesInOutfit`, and the model took that for the game's. The engine gives one 1.8-2.1 under normal toughness, 3.5-3.8 under tough, 0.5-0.8 under fragile and 0.5-3.8 under random (`IsoZombie.resetForReuse`), and random is what the Apocalypse and Outbreak presets and the lab's own server have. Zombies of the old lab were weaker than most of the game's, so every kill count in the rounds above is of zombies of 1.0 health. The server fixture now makes each as the engine would, and the arena's have the same health, drawn apart from the fight's dice.

Two other faults of the lab's are mended. A zombie made in a tree's square stands in it, where nothing walks and few blows reach: the fixture now looks for an open square. And zombies were put on alert by the server's word alone, which some never acted on: the client now sets their target and has them path to the survivor, again every eight seconds in a hunt. Staging is checked (the client must have seen every zombie; the lab spawns again when it has not, and plays a round whose staging failed again), so a fight now requires the kills of everything it set up.

### What the engine does

Each of these was read from the bytecode, and those the traces can show were checked against them.

- **Repeated blows.** From the fourth damaging blow a zombie takes (stomps count, shoves do not, and the engine never forgets one), a blow does (how many it has taken by then, less 2) times 1.5: three times as much, four and a half, six (`IsoGameCharacter.Hit`). Run m22 shows it: of an unarmed survivor's stomps on one zombie, all 0.15 tiles off, the second did as much as the first (0.237 of its health), the third, a critical one, twice that, and the fourth, fifth and sixth 2.9, 2.9 and 4.1 times, where the rule has 3, 4.5 and 6 and its clothes kept 28 percent off three of the ten parts a stomp on the body picks from. Fourth weapon blows traced since, set against their distance, did 1.8 to 3.2 times the ones before (an axe rolls 0.57 to 1.43 of its mean). The count is read live (`getHitTime`). Eight fourth blows in the older traces, which do not give the engine's count, did not show it; what they were is not known, and the calibration leaves such kills out.
- **Clothes.** A zombie's clothes keep half their scratch and all their bite defence off a blow on the part it hits, times the sandbox's `ZombiesArmorFactor` (2 on the lab's server), at most its `ZombiesMaxDefense` (`calculateTotalDefense`). A standing blow picks one of ten parts (hands to neck). The client can read it (`getBodyPartClothingDefense`), and ZedWatch does, for zombies within eight tiles. This and the repeated blows explain most of run m13's resisting zombie, which took three blows at close range (the reach factor below) in an outfit the old trace does not give; the question the tenth round left to the user is answered by reading the game rather than by a doom that covers for it.
- **Where a floor blow lands.** The first bone of head, spine, calves and feet that is within 0.28, 0.28, 0.13 and 0.23 tiles of a line along the survivor's facing, as long as the weapon and half a tile more (a stomp's 0.3), in tenths (`calculateHitData`, `DoSwingCollisionBoneCheck`); none of them and the blow does nothing. The bones' places come from the lying clips, times the model's scale in the world, 1.5. A bat's line meets a body feet first from 1.19 tiles (traced hits on the body at 1.18 and 1.19), and a downed zombie's head only from 0.76 (an axe's from 0.64: traced, 0.64 the head and 0.73, 0.76 and 0.86 the body); a stomp's head from 0.11 (traced: at 0.04 four of four, at 0.15 none of seven).
- **How fast zombies go.** Their clips' root motion, times the node's speed, times the animation sets' motion scale of 1.6. Shamblers 0.42-0.64 tiles/s, fast ones 1.05-1.46, a crawler 0.68 (the model had 0.35), a lunge 1.52 for most (the doom model had 2.7) and a sprinter's 4.08.
- **How far a blow reaches.** To the nearest of a standing zombie's head, pelvis and own place (`getNearestTargetPosAndDot`), and 0.2 tiles farther to one lunging at the survivor (`isMeleeAttackRange`). A lunging zombie's head leans 0.29-0.35 tiles forward, one that bites up to 0.55 as its bite lands, one reeling from a blow 0.23-0.30 over the last part of it, from the clips. So an axe of MaxRange 1.2 reaches a lunging zombie whose place is 1.69 tiles off (the model had 1.15), a shove one 1.59 off (it had 0.85, with everything inside 0.35 missed: shoves hit at 0.02).
- **MinRange is the press's.** Nothing at the collision asks for a least distance (the model had 0.5). At the press, a standing zombie found with its nearest part inside the weapon's MinRange (0.61 for 295 of 354 melee weapons) turns the swing into a shove (`calculateAttackVars`): of 119 swings ZedWatch chose in runs m22 and m23, 16 were shoves in the end, all at zombies within 0.9 tiles.
- **No blow at the floor past a standing zombie.** While a standing zombie with a target is within 1.5 tiles in front (`shouldIgnoreProneZombies`, the player's "ignore prone zombies" option), or in the weapon's own reach and cone, the press aims at no zombie on the floor.
- **Sight.** A blow passes only where the line of squares to its zombie is clear (`LosUtil.lineClear`). A big tree's square blocks sight, and with it every diagonal past it: 10 of some 170 traced strikes were lost to that, eight of them one after another at a zombie lying 0.99 tiles away.
- **The melee delay.** After a swing the engine lets no strike be pressed until a delay of 12 thirtieths of a second has run down, 8 after a shove, 5 after a stomp (the animations' `SetMeleeDelay`, at 30 a second). The model had none. The survivor may move meanwhile, which ZedWatch did not: it stood still. A shove after a weapon's blow waits only 2 (the shove key's own rule in `IsoPlayer`), which ZedWatch now uses.
- **Several hits.** A blow hits one zombie unless the sandbox's `MultiHitZombies` is on (off by default and in most presets); then a swing the weapon's hit count and a shove three.
- **Endurance.** `processWeaponEndurance` and `applyMeleeEnduranceLoss`, from the weapon's weight, the moodles and the traits, all read live.


### What run m24's traces showed next

- **A reel starts over with every blow.** The state a zombie reels in stays the same when it is struck again, but its reaction begins anew: ten zombies struck a second time while reeling, and let be, came on 1.78-1.95 s after the second blow, as long as after a first (1.63-1.97 s for all but three of 100). ZedWatch timed reeling from when the state began, so from the second blow on it took the zombie to be free again and shoved it: of the 25 strikes it pressed in m24 at a reeling zombie within a tile, six were shoves for that, and the stun-lock an axe can hold (a blow every 1.5 s, a reel of 1.6) was never held. What every zombie near is doing is now watched each frame, and a reel is timed from the last blow (`Sense.watch`, `Threat.watched`).
- **Where a reeling zombie's head is.** Thrown back at first (it is then at most 0.10 tiles nearer than its place), it leans in again, 0.19 at 0.8 s, 0.25 at 0.9, 0.30 at 1.1 and steadily 0.23-0.26 from 1.5 s (`GameFacts.leans.hit`, the melee reactions' clips every tenth of a second). The traces agree wherever they say anything: pressed 0.80-0.95 s after the last blow, swings at zombies 0.75 and 0.80 off were swings, one at 0.76 was a shove, and 18 pressed 1.0-1.3 s after it at 0.92-1.03 were all swings. The model had 0.30 for the whole last half.
- **What counts as on the floor.** A knocked-down zombie does from 0.32-1.38 s into its fall (its nodes' SetOnFloor; the end of the fall for those without) until 1.25-1.98 s into getting up; before and after it is struck as a standing one. The 41 readings in the traces taken during a fall or getting up agree (not on the floor up to 0.50 s into a fall from a blow, on it from 0.54 s; from 1.1 s in a shove's; on it up to 0.81 s into getting up, not from 1.32 s), and run m25 had one of the falls without it: a zombie shoved down critically was still no target for a stomp 1.07 s later. The model had every knocked-down zombie on the floor throughout, its last 0.8 s included, when it takes a standing blow and reels.
- **Which of several a floor blow takes.** One getting up before a crawler before the others, the nearest of its kind (`MeleeTargetComparator`), whichever it was meant for. And it is the press that decides whether it is a floor blow at all: a swing timed for a zombie still out of reach goes to a crawler at hand and guards nothing, a shove with nobody standing in reach stomps one at the feet.
- **Knives.** While no more than one zombie is after the survivor, a knife's swing inside its MinRange is a stab and not a shove (`closeKill`).
- **Motion.** Plans began every move as if the survivor stood still. A survivor already walking goes on for 0.12 s as it stops to strike, a quarter of a tile, and one just sent off is under way only when it has set off: both are in the plans now, and the reflex judges where it would come to a stand.

### What normal luck showed

Run m25 played eight fights of nine as they should, with 44 strikes and 44 hits and not one bite begun, and then ran from `fight-all-four` for 150 seconds, untouched, with one of its four zombies dead. The verdict had flapped: a fight taken up, three seconds later judged too dense (a kill now counts the melee delay: 6.9 s where it had been 5.4), run from, taken up again. Run m26, with the first fixes, stayed in the fight and stood there undecided for 48 s: wait, step back, walk up, each for a second. The arena had shown neither, because it only had doom, where running is right.

So the arena got the lab's fights under normal luck (three shamblers, two fast ones, a crawler with a shambler and a fast one, one of each, and six stragglers), each zombie with a walk type of its own class, and the engine's critical blows, which knock a zombie down (27 % of m24's blows were critical). They had to be won. Played twenty rounds each they brought 289 bites in a world no plan should lose to, since every plan is made for worse luck than it has. Each bite traced back to a place where the plan and the world differed, or where the worst case was not the worst:

- a blow timed for a reeling zombie coming on, taken to recover at the soonest; reeling on it stood out of reach, and the survivor had committed for nothing (bites 289 to 61);
- "a step under way is finished": the survivor walked on with its old step when the planner had just chosen to run from a bite (bites 61 to 0 of 540 rounds);
- walking up to a downed zombie past one standing at hand: planned with a slow start, a fast one ran into it;
- a strike on the way in pressed with the quarter tile the survivor goes on, before it was under way at all;
- a strike timed for the arrival of a zombie standing still in its bite;
- no move on offer that ran for longer than 0.6 s, so that getting away looked as dangerous at its end as staying;
- close combat beginning 4.5 tiles off, where the only thing the next two seconds could show was that farther is safer, so that three shamblers were stepped back from for as long as they came; stepping back "to space them out" from zombies of one pace, which never does; and every threshold of the positioning layer crossed and recrossed from one think step to the next.

And the planner's own short sight: at arm's length of one zombie under doom, a shove buys exactly the time for the next shove, for ever (40 seconds of it). What the survivor could strike at the end of a plan now counts (an opening: a swing pressed before the zombie is inside MinRange), and it makes room instead.

### What the planner lacked

The same rounds showed what was not a mismatch but short sight. At arm's length of one zombie under doom a shove buys exactly the time for the next shove: the survivor shoved one for 40 seconds. A plan's end now counts what the survivor could strike then (an opening: a swing pressed before the zombie that comes first is inside MinRange), and it makes room instead; a zombie that may not come opens nothing, or standing and watching it would be worth as much as striking it. And the escape planner had no reason not to run through zombies at its heels: with a sprinter on it every way is as cut off as any other and ends as far from it, so once it ran straight over them. Ways that lead past a zombie at hand now count (`Planner.through`).

### What the damage really is

The tenth round's share of a blow's damage (doom 0.462 of the formula's) was mostly an artefact: a kill's last blow does more than the zombie has left, so judging a kill by what it took at least counts every overkill as weakness. `zw-lab calibrate` now bounds it from both sides: the kills whose blows but the last are all traced put the share between a least (under which some kill would have come sooner than it did) and a greatest (criticals): 0.879 and 6.201 from 71 kills, the median 1.013, and, with runs m32 to m34, 0.602 and 6.201 from 95, the median 1.029. The formula was right all along; what had looked like resisting zombies was the reach factor, clothes and overkill.

The same look at the reactions showed 23 of 621 traced hit reactions and 211 of 578 staggers that follow no blow of the survivor's: a zombie whose bite is fended off staggers too. Only those within 0.4 s of a blow of ours now count.

### Where plan and world still differed

Every lost arena round was traced until the plan that lost it and the world that followed agreed. Each of these was a place where they did not:

- A blow's soonest landing was taken as its latest with everything moved back; now what it would have found at its soonest is looked up then, and a blow counts only on who it finds both times, for the lesser damage of the two.
- A press that may or may not find its zombie on the floor, depending on how far the look has come round, counts for nothing (it guards no bite and hits nobody) unless it is the same either way.
- The survivor lost what it had gone in the moment it changed its mind; a crawler's attack was decided at a place it had already left, or, coming to a stand, had not yet reached.
- A strike fired by an ambush could be pressed before that ambush had begun, with the look still on its way.
- A reeling or downed zombie counted in the fight verdict as coming later, not as something to be struck at once, so a fight was dropped after its first blow.
- In the lab, kills and bites while a scenario was still being staged were not counted.

### Zombies that climb (runs m29 and m30)

A zombie that comes over a low fence, or in through an open or broken window, goes by one clip, set as it starts and read live (`ClimbFenceOutcome`, `ClimbWindowOutcome`): `GameFacts.climbs` has each outcome's clip from the game's files, when it lies on the floor, how far it comes and, lunging, when its hand is checked and how far that reaches. The traces (115 readings of lying down, standing up and being done, of climbs within six tiles and seen from their start) run -0.06 to 0.49 s later than the clips, median 0.063. Two in three lunge of those that start within 3.9 tiles of their target; the hand is checked once, within a tile of it the survivor staggers for 2.08 s or falls.

The Sim's zombies climb by those clips, the planner plays a zombie behind a fence both coming over it and round it, strikes one where it lies, and keeps out of a lunge's reach. In the lab's two new fence fights (`fight-fence-shamblers`, `fight-fence-fast`: run m30) the survivor killed 10 of 10 over four rounds, untouched.

### What a plan leaves to no answer

Plans end after two seconds or so, and a bite that lands just after that was nobody's. One `window-breach` round was lost to a plan that stepped back from three zombies: it had only begun to step, its survivor counted as on the move and so as safe, and the bite landed 0.2 s after the plan's end. Now a plan is played on for as long as something can no longer be answered: for each zombie whose bite is due before the survivor could guard against it, strike it or be out of its reach (`answerIn`: free, the melee delay over, answered, the look turned), the bite counts as the plan's if it lands, the survivor going on as it goes; and a lunging climber's hand counts against a survivor on the move unless its way takes it out of reach. `window-breach` went from 56 of 60 rounds with 28 bites to 60 of 60 with none.

### Running into zombies

The model had a survivor that comes within 0.65 tiles of a standing zombie ahead of it, at any pace, stopped for half a second, under doom always on the ground. None of that is what the engine does (`IsoMovingObject.separate`, read in full):

- only a survivor on the run (a jog or a sprint) bumps, within the two bodies' widths (0.24 and 0.3 tiles), whichever way it goes: past a zombie at its back too;
- the zombie reels (`BumpedState`): its clip runs 2.08 s from the front and 2.29 s from behind, and whatever it was at, a bite too, is over;
- the survivor falls for certain if it sprints; otherwise only if its last bump is under 1.5 s ago, one time in (10 + Fitness + Strength, less 3 for every bump in a row, and by its build and drunkenness); and since it bumps two that are within reach at once in turn, frame after frame, it falls between two for certain;
- if it does not fall it goes on, bumping (it can do nothing else for half a second), the way its body faces.

The old traces agree: of 19 bumps at a jog 18 ended on the feet, of 45 at a sprint 34 on the ground, and of 95 bumped zombies 81 had been biting. An experiment in the lab (b1: a survivor driven past, through and away from one zombie, 45 times) settled it:

| | Trials | Bumped | Fell | Bitten |
|---|---|---|---|---|
| Jogging away from one biting at 0.49-0.56 tiles | 10 | 10 (nine 33-92 ms after setting off) | 0 | 0 |
| Jogging through one from 2.2 tiles | 10 | 10, at 0.35-0.51 | 0 | 0 |
| Jogging past one, 0.45 tiles aside | 5 | 5 | 0 | 0 |
| Walking away, walking through | 10 | 0, as near as 0.22 | 0 | 5 (through) |
| Sprinting away | 5 | 5 | 5 | 0 |

(Sprinting through it never came to: facing away, the sprint carried it off.) `zw-lab calibrate` takes from all the traces how soon a survivor setting off bumps what is at hand (52 readings: 0.026-0.092 s), how long it is bumping (112: 0.386-0.643 s), how fast it goes on (74: 1.5-3.3 tiles/s, median 2.8) and how long the zombie is out (118: 2.016 s at the least, median 2.107).

So a jog is the surest answer to a zombie at hand: it ends its bite and puts it out three times as long as a shove does. The planner plays it as any other move (each zombie within two tiles may be run into), never counts on a bump it is not well inside the reach of, and counts every fall the dice allow; nobody sprints with a zombie on its feet within 1.04 tiles, and `Motor`'s steering, which bent every way round zombies, lets a run through one be a run through it. The Sim also looks for zombies passed between two of its steps.

### Where a bite begins, and turning back

Two more readings of the traces changed the world. A zombie stops to bite as soon as it has the survivor within its 0.72 tiles, 0.046 s of its pace late (222 readings; a shambler 0.66 tiles off, a sprinter 0.48), not a body's width away; checked after the survivor's own step, as the Sim had it, a sprinter at a runner's heels never bit at all. And a survivor on its way that turns back takes 0.17-0.68 s (445 readings, median 0.32) to be under way again, where the Sim had it turn at once: plans that doubled back under a sprinter's nose were chosen and lost.

The escape route, whose next point is often only a second away, is played on past it where the ground allows (it used to be judged as if the survivor stopped there), and beside a sprint along it a jog is on offer.

### Durations from the game's own actions

The seconds ZedWatch allowed for window steps, packing a bag and bandaging were typed. They are now what the game's own timed actions say for this survivor as it is (`Motor.seconds`: the ticks of `ISSmashWindow`, `ISRemoveBrokenGlass`, `ISInventoryTransferAction`, `ISApplyBandage` and the others, with what moods, pain and temperature add, at the engine's 48 a second) and the animations their states play (`GameFacts.windows`).

### Ways round walls and over fences (runs r0 and r1)

The escape planner judged every goal by the straight line to it, and the game's path finder then took whatever way there was. In run m33's `waves-house` the survivor had come over the tall fence into a back yard whose gate was locked, with ten zombies coming down the yard: no goal it chose had a way to it, each was given up as the path finder failed, and for seven seconds it turned this way and that while they closed from 6.4 tiles to 2.4, and one bit. In run m32 the path finder led away from the goal, toward the pursuers, in 66 of 2313 escape moves, seven times for over half a second.

Now the ground within 12 tiles is flooded once a plan (`Route`), from what lies between neighbouring squares as the engine has it: nothing, a door that opens as it is walked into (a locked one only from inside: the yard's locked gate does not open), a low fence or an open window at its animation's length, and a tall fence the engine would let the survivor climb (`canClimbOverWall`'s own tests, from its bytecode) at its climb's length over the odds it succeeds (one try in four fails for an average survivor: `getClimbingFailChanceInt`, read live). A goal the straight line does not lead to is judged along its way, one nothing leads to is all but given up, and in a pocket whose every way out the pursuers cut off, what stays in it counts as caught. While the path finder works out a route, the survivor already goes along the way; over a tall fence it goes to its foot and climbs it with the game's own climb.

The lab's new `yard-fast` puts the survivor at the end of that yard, eight fast shamblers coming down it. With the planner of before (run r0, the same code otherwise) it died in both rounds, against the locked gate, having never tried the fence; with the ways (run r1) it got out in all three rounds untouched, over the fence or out round the house, and `indoor-breach` passed three rounds of three.

### Smaller things the game showed

- A strike pressed while escaping was turned away by the escape steering on before the blow landed: 4 of 20 such strikes missed in runs m24 to m33, against 16 of 324 in fights. A strike under way now holds everything else until it is over.
- On a railroad car's roof the survivor stepped back from three zombies, came to a stand past the edge and fell a floor. Steps above the ground floor now keep room to stop before an edge (`TreatAsSolidFloor`).
- Among trees the survivor walks at 0.32 of its pace on open ground and jogs at 0.24 (its in-trees clips' pace over its plain ones', at the engine's `WalkSpeedTrees`); close combat now plans its moves there at that pace.
- The lab counted every wound with a zombie within 2.5 tiles as a hit: a scratch from a bush while running from them was one. Only wounds while a zombie at hand is biting count now (all 68 traced bites hurt in the frame they landed).
- When the game started its console log anew, an acknowledgement written just before was lost and the round thrown away as a lab error; the lab now finds it in the client's own output. The calibration leaves out ten-second stretches in which the game ran under 15 frames a second, and climbs farther than six tiles off (their clips ran up to twice as late there) or not seen from their start.

### The arena

Unseen rounds (10 on), twenty a scenario unless said; every step is measured on the code of its moment, and steps that correct the world (the first, the fourth and the fifth row, and the normal-luck scenarios) make it harder, not the survivor worse:

| | Survived | Bites |
|---|---|---|
| The engine's reaches, presses and melee delay (23 scenarios, 40 rounds) | 910 of 920 | 72 |
| Reel leans, shoves that take the place of a reel, bites that cut a strike, going on as it stops, kills counting the delay | 427 of 460 | 16 |
| What counts as on the floor, and the engine's choice of target there | 426 of 460 | 16 |
| An open swing valued at a plan's end | 453 of 460 | 13 |
| The survivor's motion in the plans | 450 of 460 | 30 |
| Run m24's measurements and a reeling zombie's lean over time (40 rounds) | 875 of 920 | 140 |
| The lab's fights added, in normal luck (27 scenarios) | 505 of 540 | 289 |
| A blow at a reeling zombie only if it reaches it reeling on | 509 of 540 | 61 |
| The step under way weighed like any other move | 511 of 540 | 0 |
| Close combat from the lunge's range in fights, stepping back only where it spaces, going on counted only once under way (40 rounds) | 1030 of 1080 | 54 |
| A longer run on offer, positions kept on looser terms, six stragglers added (28 scenarios) | 543 of 560 | 32 |
| No strike timed for one standing in its bite; a reel worth a third less | 550 of 560 | 32 |
| How far the survivor still goes as it stops; ways past zombies at hand | 552 of 560 | 0 |

| A blow's damage bounded from both sides (28 scenarios, 40 rounds) | 1107 of 1120 | 21 |
| Blows judged at their soonest where zombies are then, for the lesser damage | 1111 of 1120 | 0 |
| What is struck next counted in the verdict | 1112 of 1120 | 0 |
| Climbers by their clips, fences (30 scenarios) | 1191 of 1200 | 34 |
| What a plan leaves to no answer | 1192 of 1200 | 26 |
| Climbers coming on only from the top, a survivor where it has got to as it stops, a crawler's attack at either end of when it is decided, bumps as the engine has them, bites begun in reach, turning back | 1190 of 1200 | 57 |
| Bumps looked for between steps, as near as a biter may come | 1193 of 1200 | 0 |

Before the last calibration, the final code survived all 300 recorded rounds and all 10 hunted ones without a bite (460 of 920 zombies killed), and 1193 of 1200 unseen ones (rounds 10-49) without a bite: the other seven lack a kill they needed (`crawler-pair` and `normal-fast-pair` 37 of 40, `standoff-and-fast` 39). Two fast shamblers that keep side by side are run from for as long as they do (the verdict asks that the second arrive once the first is dealt with), and two crawlers side by side cannot be won from every arrangement under doom: their attacks reach farther than a crowbar and take hold sooner than its blow lands. Calibrated on the traces of runs m32 to m34 as well, in which a kill's blows did as little as 0.602 of what the formula expects (it had been 0.879) and a climber lay down up to 0.49 s late, the recorded rounds are survived 298 of 300, all 300 without a bite, with 423 kills: two normal-luck rounds (`normal-fast-pair`, `normal-stragglers`) lack a kill they need. `zw-lab arena --weapons` survives 1330 of 1330: every class of the game's melee weapons, in each of the five weapon checks. The record is set to these numbers (`tests/arena/baseline.lua`).

The weight of being overrun (`overload`, zombies coming faster than they can be answered) was swept on twenty unseen rounds once the world had climbers: 0 survives 595 of 600 with 124 bites, 60 (kept) 598 with 34, 150 597 with 34.

Tried and not kept: the reflex's reach at 0.7 and 1.1 tiles (897 and 892 of 920 against 900), an overload weight of 20 and 60 (905 and 898 against 910), a three second look ahead (875), a fight verdict on looser terms once fighting (half and a fifth of the gaps: 498 and 501 of 540 against 505, with 368 and 499 bites against 289; and with a third and six tenths of them at the end, 1014 and 1017 of 1080 against 1025, with 329 and 408 bites against 39), the same verdict on looser terms throughout (850 of 920 against 875 under doom), the open swing at other weights (10: 438, 18: 446, 30: 453, 45: 435, 70: 414 of 460), and on twenty unseen rounds (50-69) a fight verdict that lets two zombies arrive together where the plans can take them as a pair (593 of 600 against 600, 922 kills against 925; with the overload weight at 20, 594 with 37 bites; at 0, 592 with 45), or the overload weight at 20 alone (600 of 600 and no bite, but 912 kills).

### In the game (runs m22 to m34)

Each run played the code of its moment against zombies with the engine's own health; m31 to m34 the final code of each step, the last of them on the final code itself.

| Run | Played | Result |
|---|---|---|
| m22 | five of the fights | 5 of 5 |
| m23 | a close sprinter and 15 fights | 13 of 16: a hit from the sprinter, the trio with two of three killed, all four kinds with two of four |
| m24 | the same 16 | 16 of 16 |
| m25 | nine of them | 8: all four kinds run from with one of four killed (the verdict flapped) |
| m26, m27 | all four kinds | one of four killed (48 s undecided); with that corrected, all four |
| m28 | the same 16 | all untouched, 14 with every kill (all four kinds: none, then three of four) |
| m29, m30 | climbs over fences; the two fence fights twice | 4 of 4 |
| b1 | the bump experiment (above) | |
| m31 | nine scenarios on a starved machine (13 frames a second, left out of the calibration) | 8 of 9: `fight-fence-fast` run from |
| m32, m33 | the whole catalog, before the ways (a lab fault threw eleven of m32's rounds away; m33 played them and was stopped after three of the waves) | 33 of 38 scenarios passed, every one but two untouched; `indoor-breach` died of the lab's second staging, which left fast shamblers about the survivor in a fenced yard; `waves-house` took two bites, one of them the thrashing in a yard above, one a strike the escape had turned away; `waves-field`'s hit was a bush (the lab's old count); `fight-fence-fast` and `waves-forest` lacked their kills |
| r0, r1 | `yard-fast` and `indoor-breach` without ways and with them (above) | 1 of 3 and 6 of 6 |
| m34 | the whole catalog on the final code | 50 of 58, `yard-fast` and `waves-house` (three kills) among them, every pass untouched. Lost: `road-open` with four bites and `road-forest` with two, overrun by road hordes of some sixty and fifty zombies (`road-open` died in earlier rounds; this time the survivor sheltered in a house the horde then surrounded); `rope-down-escape` with five, never taking its rope down (as in runs f10, g1 and g2); `waves-forest` with one (below); `fight-fence-fast` and `waves-town` a kill short, untouched; and the two biggest hordes, which could not be staged (below) |

Decisions take a median of 43 ms on the lab's two cores (95th percentile 113), an escape plan 41 ms with fewer than five pursuers and 73 with fifteen or more, of which flooding the ground is some 10 ms; the client kept a median of 33 frames a second, as it did before the ways (32 and 37 in runs m33 and m32).

Run m34 left three gaps. Two fast shamblers coming over a low fence together are still run from (`fight-fence-fast`, as in m31 and m33; m30 killed both twice): the fight verdict times their kills as standing ones, though both will lie on the floor on this side for some two seconds. Counting them as struck there changed nothing in the arena's fence fights, and the lab's replay of the fence fight could not be staged (its client timed out joining), so it was left out. In `waves-forest` a zombie caught the survivor as it stepped between three of them among trees, where the game's own clips carry it at a third of its pace on open ground (jogging, a quarter: `GameFacts.trees`) and the plans had it at full pace. With that pace (run t1, one round each) `forest-few`, `forest-horde`, `waves-forest` and `mix-all-forest` came through untouched, `waves-forest` two kills short. And the lab's server, whose natural population is zero, keeps no more than some sixty zombies of a horde about the client, so `horde-all-four` (150) and `horde-all-four-xl` (250) could not be staged as written; earlier rounds played what of them was there.

## Limits of this evidence

One client at 25 to 38 fps in software rendering on Linux, kept to two of the machine's cores. Fights were tested with the game's "auto prone attack" option on (the default); with it off, ZedWatch does not fight bare-handed and leaves downed zombies alone, and that path was not run. Windows, macOS, other frame rates, other mods, other maps and server settings were not tested. Aiming is not injected, so the fight check uses the swing event. The "forest" location has a tree on about 10 % of squares (only a tree's root square counts as a tree; that is several times the field's 2 %), and no deeper woodland was surveyed. Vehicles are out of scope. With contact a fraction of a second away in a confined room, the survivor can take a hit while escaping, even though ZedWatch shoves a zombie at bite range. A finite suite cannot show that every situation is survivable; the [README](../README.md) lists what ZedWatch cannot do.

## The one planner (twelfth round)

The decider itself was replaced ([direction](direction.md)): the fight verdict and its shares, the positioning rules, the verdict's hysteresis, the hunt's radii, the shelter limit, the climb's margins, the escape planner's weights and the gait's horizons are gone, and one planner plays every option forward in a coarse world (`Rollout`) under the worst and the usual case and takes the best safe one. Nothing was tuned: the numbers in it are the engine's, the measurements and the survivor's own.

### In the arena (the game's interpreter)

| | Rounds survived | Rounds with a bite | Zombies killed |
|---|---|---|---|
| The record before (thresholds) | 298 of 300 | 0 | 423 of 920 |
| The one planner | 292 of 300 | 1 | 422 of 920 |

As many zombies are killed with no threshold left. What it does better: a minute of zombies from every side (`endless-minute`) ends with 16 killed where it was 7, both fast shamblers are killed in all ten `normal-fast-pair` rounds (nine before), the hunted rounds are all survived. What it does worse, recorded in `tests/arena/baseline.lua` as open targets: seven rounds lack a kill they need (`normal-trio` three, `standoff-and-fast` two, `normal-mixed` and `normal-stragglers` one each), where the plan wavers between fighting and leaving until the round is over; and in one arrangement of a crawler at the feet (`crawler-stunlock`, round 5) close combat strikes at the very edge of its reach and is bitten again and again. That one is close combat's own (the same code as before, in a moment the old opening never reached), and is to be mended there.

The unit tests carry the planner's ways round walls and over fences on a grid (`test_planner`: out of a walled yard by its gate, over a fence that can be climbed, never into a corner with pursuers coming) and the coarse world's rules against values worked out by hand (`test_rollout`).

A think step with a whole plan in it takes 1 to 26 ms on average in the game's interpreter on the lab's two cores, and up to 115 ms at the worst. In the game a plan is therefore made in slices, a few plays a frame (`Planner.SLICE`), and takes over when it is done.

### In the game (run p1)

The lab's client could not get a graphics context on the machine's card while this round was run (the card was in use), so p1 was played on the software renderer, at about four frames a second on the lab's two cores: enough to show the new code running in the real game, not enough to judge a fight by (the lab's own rule: under fifteen frames a second the timings are the machine's).

| Scenario | Result |
|---|---|
| `field-shamblers` | untouched |
| `indoor-start` | untouched, behind shut doors (the planner's option) |
| `yard-fast` | untouched, out over the fence |
| `rope-up-escape` | untouched, up the rope (the planner's option) |
| `clear-lone-idle` | untouched, the zombie killed |
| `fight-lone-shambler` | two hits at four frames a second: no verdict |

No think step raised an error, and plans ran in slices as designed (coroutines work in the game's Lua). The whole catalog on the graphics card is still to be played on this code.

### Ground, crowds and the rest of the measures

The arena got ground (walls, tall and low fences, gates, trees) and crowds, and three of the game catalog's hard cases as scenarios; the lab got `conform`, `arena --fast`, `tune --fast --write` and `refresh`; the mod tallies each encounter for the player's own play and ZedWatch's (`Score`).

The arena in the game's interpreter, on the final code:

| | Rounds survived | Rounds with a bite | Zombies killed |
|---|---|---|---|
| The thirty scenarios of the record | 293 of 300 | 1 (one bite, `sprinter-pair` round 9) | 424 of 920 |
| `yard-fast` (new) | 10 of 10 | 0 | none (bare hands: out over the fence) |
| `town-wave` (new) | 9 of 10 | 0 | 56 of 190 |
| `road-horde` (new) | 6 of 10 | 4 (41 bites) | 4 of 480 |

The crawler at the feet that bit in round 5 of `crawler-stunlock` is mended where it was wrong: the frame reflex pressed a floor blow with the look 60 degrees off a cone of 61, the engine answered a moment later with the look carried farther, and the blow was a standing one. It now needs the look on the crawler with the engine's answering time to spare.

Three ways of steadying a fight against the wavering of what a play foretells were measured and two of them dropped: fighting on until the next decision as the safety test (`road-horde` bitten in seven rounds of ten against none), keeping a fight under way while it is safe (five of ten), keeping it while it is safe and usually unbitten (two of ten, and ten of twenty on rounds the record never played). What stands is the least of them: only the way of fighting is kept from plan to plan. On twenty unseen rounds a scenario (LuaJIT), 617 of 660 are survived and 15 take a bite, eight of those in the road horde and five in the sprinter pair: the horde is the open problem, as it was in the game's catalog.

`zw-lab conform` on three held-out game runs (m34, m33, r1): 47 of 79 kinds of measured quantity stayed inside what the model had from the other 54 runs. Each new run still widens some range (a turn 3.7 radians a second faster than any before, a recoil a third of a second shorter): the worst the game does is not yet fully seen, which is the case for planning with margins from measurement and not from typed constants.

### In the game on the graphics card (run p2) and the first search

Four scenarios on the final code, on the graphics card this time:

| Scenario | Result |
|---|---|
| `fight-lone-shambler` | untouched, the zombie killed |
| `fight-shambler-trio` | untouched, all three killed |
| `yard-fast` | untouched, out over the fence |
| `road-open` | died: two hits, two kills |

The road horde is lost in the game as it is in the arena's `road-horde` (and as it was before the planner: four bites in m34). It is the open problem, and the arena now shows it in a minute instead of a quarter of an hour. No think step raised an error; the session's tally (`Score`) wrote its line as each encounter ended. A plan was made in fourteen slices on average, the largest of them 38 ms on average and 153 ms at the worst on the lab's two cores: the first slice, which floods the ground and finds every way before the first play, is still too big, and is the next thing to cut.

The whole catalog of 58 is still to be played on this code.

`zw-lab tune --fast --write` ran end to end (run tune-2: one pass over three training rounds a scenario): it found one value that survived three more training rounds (`Brain.WEIGHTS.fight.move` 1 to 0.77), checked it on rounds it had not played (317 of 330 against 316 on the recorded ones, 183 of 198 against 183 on a further block, with more bites) and, as it did not hold there, wrote nothing. `Tuned.lua` stays empty: close combat's weights stand as they were.

## Sprinters, fences that fail, and the game again (thirteenth round)

The road horde lost in run p2 and in the arena turned out to be one thing: in every lost round the survivor had left the whole horde thirty to seventy tiles behind and was bitten by the same two zombies, the horde's two sprinters, arriving together as it stood to fight them. The plan had called that fight safe because a way out was open; a survivor in the middle of a swing cannot take it.

What changed, each in the model and nowhere else:

- **A fight's safety.** A fight is safe when the worst leaves the survivor unbitten in it, or when, fought on until the next decision has fallen and a strike begun by then is over, a way out is still unbitten. With anything in play that a jog does not leave behind (a sprinter) the survivor is taken to do nothing at all until it leaves: what the coarse play makes of blows struck meanwhile is not to be trusted with a way out that hangs on a sprint begun in time.
- **Fences that fail.** The game's own rule for a tall fence was read from its code (`ClimbOverWallState.setParams`, fingerprinted so that a game update names it): with the fail chance n the engine gives the climber, the climb fails one time in n and is a struggle one time in half of n. An average survivor fails one in five and struggles on every other; a weak, tired and loaded one fails every time (`Climb.wall`). A way over a tall fence is counted at its worst (a failed try, then a struggled climb), a vault at a jog or a sprint that can trip does, and the chance of either counts against a way where nothing is safe. The arena's world rolls the same dice.
- **Standing still.** A fight that is foretold to remove nothing never outranks leaving, and with a pursuer coming a fight is a fight and not "holding": bare-handed, the survivor stood and was bitten by sprinters it had been outrunning (run p3: three sprinter scenarios lost that the old rules passed).
- **A plan's time.** A plan in the making takes a share of each frame's own time instead of four plays a frame: five frames to a plan on average in the lab's game where it was fourteen.

The arena in the game's interpreter, 35 scenarios:

| | Rounds survived | Rounds with a bite | Zombies killed |
|---|---|---|---|
| The thirty scenarios of the old record | 293 of 300 | 0 | 420 of 920 |
| `yard-fast`, `town-wave`, `unarmed-sprinters`, `unarmed-crowd` | 39 of 40 | 0 | 57 of 370 (three of them bare-handed) |
| `road-horde` | 9 of 10 | 1 (late, the two sprinters at once) | 2 of 480 |

On twenty rounds a scenario that the record never played (LuaJIT), 673 of 700 are survived and 4 take a bite, where it was 617 of 660 and 15.

In the game, on the graphics card:

| Run | Scenarios | Result |
|---|---|---|
| p3 | nine, on the code before the last two fixes | four untouched (`yard-fast`, `fight-lone-shambler`, `fight-shambler-trio`, and `fight-fence-fast` with both killed, which the old rules ran from); `fight-all-four` a kill short; three sprinter scenarios and `road-open` bitten: the standing-still fault above |
| p4 | twelve | ten untouched, among them `road-open` (five killed), `fight-all-four` (all four), `fight-fast-pair`, `sprinter-close`, `field-sprinter-pack`, `low-endurance-sprinters`, `mix-all-field`; `field-sprinter` one hit and `horde-with-sprinters` two: "holding" with a pursuer coming |
| p5 | nine, on the final code | eight untouched: `field-sprinter` (the sprinter killed bare-handed), `field-sprinter-pack`, `horde-with-sprinters`, `sprinter-close`, `field-shamblers`, `yard-fast`, `fight-shambler-trio` (all three), `road-open` (two killed); `fight-unarmed-shambler` untouched but not killed |

No think step raised an error in any of them. The road horde, lost in the game since the fourth round of this work, is survived untouched in both runs that played it on the mended code. Still open: bare-handed kills are foretold unevenly (the lone shambler was killed in p4 and walked away from in p5), and the whole catalog of 58 is still to be played on this code.

### The whole catalog (run p6) and its losses again (run p7)

The catalog of 58 on the code of the thirteenth round, one round each: **45 passed**, every pass untouched, against 50 on the rules before the planner. No think step raised an error; a plan was made in six frames on average.

What the planner does that the old rules did not: `road-open` is survived untouched (lost since the fourth round), both fast shamblers coming over a fence are killed where they were run from, all four kinds are killed, the wave in town gets its kills.

What it lost, and what a second look showed. The twelve losses were played again, twice each, after two faults they had shown were mended (p7):

| Scenario | p6 | p7, two rounds | Put down to |
|---|---|---|---|
| `field-shamblers`, `mix-all-field`, `horde-with-sprinters` | one hit each | untouched, both rounds each | a single round's luck, or the faults below |
| `fight-shambler-trio` | no kill | all three killed, both rounds | the plan's wavering between fighting and leaving (open) |
| `road-cornfield` | one hit | untouched, both rounds | the same |
| `rope-up-escape` | one hit | untouched, both rounds | a rope's chance of a fall made it "unsafe" outright; it is now a cost among safe ways |
| `ladder-escape` | untouched, the ladder not used | untouched; used in one round of two | it climbed up and then down again: the rule that keeps it in a refuge had been loosened, and is restored |
| `road-forest` | died | one hit in one round, untouched in the other | open: the horde in the woods |
| `waves-house` | died | died in one round, untouched with five kills in the other | open |
| `rope-down-escape` | three hits, the rope not used | two hits in one round, untouched in the other, the rope never used | open: the model does not make the rope down worth taking |
| `tie-rope-escape` | untouched, no rope tied | the same, both rounds | the scenario asks for the climb; the survivor stays where nothing reaches it |
| `fight-unarmed-shambler` | untouched, no kill | the same, both rounds | open: bare-handed, a fight is foretold to kill nothing and is not begun |
| `horde-all-four-xl` | could not be staged (130 of 250 zombies reached the client) | not played | the lab |

So on what the game itself shows, the planner is not yet ahead of the rules it replaced: it wins some they lost and loses others, and the ones that repeat (the house under waves, the horde in the woods, the rope down, a bare-handed kill) are open.

## A round of repeats (fourteenth round)

The four losses that had repeated (a house under waves, the horde in the woods, the rope down, a bare-handed kill) were each traced in the game and mended in the model:

- **A fight's horizon runs from its first blow.** A play ran thirty seconds from now; a lone shambler fifteen tiles off arrives in twenty-five, so every fight with it ended before its kill and "removed nothing", and the survivor walked away from fights it wins (runs p7, p8). The horizon now waits for the first blow, a minute at most.
- **A climb is offered even where the planner's flood finds no way to it.** The rope out of an upstairs window was never offered at all: the flood of the floor's squares did not reach it, though the game's path finder does (run p9, with a new debug line for every offer and what became of it).
- **Bare hands.** A stomp was counted on the body; close combat aims it at the head where it can, which takes three times as much, so in the usual case a stomp now counts as one at the head (at the worst, the body). And a stomp is begun on a zombie on the floor only where it ends in time to shove it as it rises: a stomp begun as it gets up left the survivor stamping as it bit. A lone shambler is now foretold killed with bare hands and no bite, in the usual case, where it was foretold to bite.
- **A check that would have caught a broken build.** One plan in p8 called a function defined below it, which the arena never loads; every think step in the game raised an error, and every scenario was lost. `zw-lab unit` now fails on any global the mod's Lua reads that neither Lua, the game nor the mod defines (`tests/unit/globals.txt`), read from LuaJIT's bytecode listing; the runner also stops a game run whose first five minutes show mod errors.

The whole catalog on this code before the bare-handed change (run p10): **49 of 58**, every pass untouched (the rules before the planner: 50). Of the four repeats, the house under waves, the horde in the woods and the rope down all passed; the bare-handed kill did not. The losses were mostly other scenarios than in p6: `town-mixed` and `indoor-breach` (a hit each, moving through a crowd that closed), `fight-mixed-types` (backing off, bumped and bitten), `waves-town` (one hit), `fight-fence-fast` (no kill, backing off fifty times), `horde-all-four` (died), and as before `tie-rope-escape` (it stays where nothing reaches it, and the scenario wants the climb) and `horde-all-four-xl` (could not be staged). Over the two full runs on the planner, a scenario lost in one passed in the other more often than not: one round of a scenario says little, and the lab's catalog is played once.

After the bare-handed change, the arena in the game's interpreter: **358 of 360 rounds, none with a bite**; the thirty scenarios of the old record 299 of 300 with 429 of 920 killed, against the rules before the planner's 298 and 423, so the planner is now ahead of them in the arena on every count. On twenty rounds a scenario the record never played (LuaJIT): 704 of 720, one bitten. The new `normal-unarmed-shambler` (bare hands, one shambler, kill it) passes ten of ten.

In the game (run p11), the scenarios that run p10 had lost, three rounds each: **14 of 15 passed, every one untouched**: `fight-unarmed-shambler` killed it bare-handed three times of three, `fight-mixed-types` killed all three three times, `town-mixed` and `indoor-breach` untouched three times each, `fight-fence-fast` killed both twice and none once (backing off until the round was over).

The whole catalog once more on the committed code (run p12): **48 of 58**, every pass untouched. Over the three full runs on the planner (45, 49, 48) against the one on the rules before it (50), the planner is level with them in the game and not ahead, while ahead in the arena. What each full run loses differs more than it repeats: of the 22 scenarios lost at least once in the three, 13 were lost once only. Lost in all three: `tie-rope-escape` (the scenario wants the climb; the survivor stays where nothing reaches it), `horde-all-four-xl` (the lab cannot stage it), and `fight-unarmed-shambler`.

The bare-handed fight passes when played on its own (runs p11 and p13: six rounds of six, the shambler killed every time) and was lost in each full run. Traced in p12: the zombie was a tough one (2.83 health against 0.8 to 1.3 in the rounds won), the survivor stepped back after each shove, so the zombie lay two tiles off each of the nine times it was knocked down, and close combat, which plays every move under the worst case, did not walk up to stomp it before it rose. One hypothesis, that a knock-down carries a zombie farther than the model's shove push, was measured from the traces and is wrong: the fall carries it 0.30 to 0.61 tiles (median 0.40, 23 readings), less than the shove's own push. That change was taken out again. What remains open is close combat's own judgement of a downed zombie at two tiles, under the worst case.


## The game's moments in the arena, and runners (fifteenth round)

Three runs had shown that one round of a scenario in the game says little. To see where the model and the game part, the lab's client now writes a snapshot of the moment while ZedWatch has control (`ZWLAB SNAP`: when it takes control and every ten seconds after), and `zw-lab replay` plays each one in the arena on the ground the snapshot read, against what the game did over the same twenty seconds (docs/testing.md, Replays).

Over the losses of the fourteenth round, three rounds each (run p15: 33 of 45 passed) and the runners below (run p17), the arena and the game agree on whether a hit comes within twenty seconds in 524 of 534 snapshots and in 320 of 324; most of those are quiet moments where neither has one, so it is the ten and the four where they part that matter. Where they part, the arena is kinder than the game nine times of ten in p15 and once of four in p17. And the arena kills more than the game does from the same moment: 225 against 63 in p15's windows, 104 against 61 in p17's on the mended code. That optimism is open, and it is where fidelity work goes next.

What the replays and the debug log pointed at, each mended in the model:

- **A pursuer knocked down is still a pursuer.** Threat took a zombie on the floor for one that had lost the survivor, and the plan for a downed pursuer counted on it staying where it fell, as an unaware one may: it is now `hunting`, comes again once up, and a fight with one is not "holding still".
- **Only the gaits it will be let take.** With a zombie on its feet at hand a sprint is a jog (`Gait.clear`); a plan had counted on a sprint it could not have, was safe on paper and was caught on the way. The planner is now given the gaits that are open, in the game and in the arena.

- **A bite is judged where it lands.** The judge arena showed one more fault, in the coarse world itself: a bite that lands within one of its quarter-second steps was judged from where the step leaves the survivor, so a survivor just getting under way had "walked out" of a bite that in fact landed on it, and a walk away from a shambler about a tile off, its bite already begun, was called safe (`normal-trio`, round 4 in the game's interpreter: the plan left a fight there and was bitten 0.4 s later). The survivor's place as the bite lands is now taken between the step's ends, and a unit case worked out by hand holds it.

What was tried and taken out again, each measured against the arena's survival over rounds:

- Putting a usual bite before every kill in the ranking (leaving beats any fight foretold to take one): the coarse world foretells a bite in fights with two or three that the finer world wins unbitten, and the arena's kills fell by a fifth with no bite saved.
- Zombies going round what they cannot go through: the coarse world brings every zombie straight at the survivor, and with the ground flooded as zombies walk it (the survivor's flood, less the tall fences they do not climb) one behind a house's wall came that much later. It is the more faithful world, and it cost the town under waves two rounds of ten in the judge arena (rounds short of their kills, none bitten), with no gain measured in either world: of the zombies a plan saw there, half lay beyond the flood's reach and one in twelve had a way round anything.
- Counting a way out on past its end, where the survivor would go on: the sprinter scenarios got worse (the tired horde from five rounds of ten to none).

The arena in the game's interpreter on the code of this round: the 36 scenarios played before it **358 of 360 rounds, none with a bite**, as in the fourteenth round, with 502 of 1780 zombies killed; every one of the 31 bites in the whole arena falls in the three new sprinter hordes. The fix of a bite's landing turned `normal-trio`'s round 4 back from 34 bites to all three killed untouched, and took the bites in the sprinter hordes from 38 to 31.

**Runners.** Three arena scenarios of sprinter hordes were added, harder than any before: eight sprinters in a ring fifteen to twenty tiles off with an axe (`sprinter-horde`), two packs of six ten seconds apart under the usual case (`sprinter-pack-waves`), and six at twenty tiles against a survivor at half endurance with a bat (`sprinter-horde-tired`); and in the game, eight sprinters in a ring at seventeen tiles (`field-sprinter-ring`) and sixteen from two sides (`field-sprinter-horde`), on open ground. The pack in waves is survived ten of ten; the tired horde five of ten; the ring one round of ten in the arena and neither of two in the game: on open ground nothing outruns a sprinter for long, and nothing fights eight at once. The sixteen from two sides were survived in the game once of two (in the other it went into a house by a window and died there). A ring of runners on open ground is, as far as this model can find, nearly always a loss whatever is done; the record keeps it where it stands so that a change that finds a way is seen.

**The bare-handed fight.** Lost in run p17 against two tough shamblers (2.88 and 3.55 health), it was played four rounds on its own on the mended code with every option the planner weighed in the log (run p18): four of four, untouched, each shambler killed, two of them as tough (3.32, 3.34). The plan was "fight meet" every time, safe because a way out stays open, one kill foretold against none for walking away.

**The lab itself.** A run froze for hours mid-scenario (p14). It was neither the garbage collector (now logged, `client-gc.log`) nor the snapshots: the multiplayer client stalls on the world's object data packets now and then. The runner stops a run whose client log stops growing, and the client no longer reads a terminal it does not have. A round also ends once its outcome is settled: a survival round on its first hit, and one with nothing alive near, no waves to come and its kills made after six calm samples (rounds judged by how they end, such as handovers and climbs, play on).

## Standing on a zombie on the floor (sixteenth round)

The game keeps a zombie on the floor for as long as anyone stands on it, a thing players know and ZedWatch did not. Read from the engine's code (`ZombieOnGroundState.execute`, `IsoGameCharacter.isBeingSteppedOn`, `ZombieOnGroundState.isCharacterStandingOnOther`), fingerprinted so that a game update names it:

- A downed zombie lies until its reanimate timer runs out. The timer starts at 30 + `Rand.Next(60)` ticks of the thirty-FPS clock, thirty a second: 1.0 to 2.97 s. The lab's 85 measured lying times, 0.95 to 3.34 s, fit it.
- Whenever the timer is all but out (two ticks) while the zombie is stood on, it is started again. Stood on, it never gets up; stepped off, it gets up when the timer it has then runs out: at once, at the soonest, and 2.97 s at the latest.
- Stood on means: someone on their feet in the nine squares about it, not in a vehicle, whose step (ten points from where they stand to 0.3 tiles ahead along their facing) comes within 0.32 tiles of its spine, 0.18 of a calf or 0.28 of its head. A zombie walking over it counts as much as the survivor.

In the lab's multiplayer game (run stand1, a probe that knocks one shambler down ten times with `IsoZombie.knockDown`): left alone, each of five lay for its timer's own length (timers of 54 to 81 ticks, lying 1.82 to 2.72 s). Stood on in the one trial where the survivor was put on it (the probe's teleport took in one of five), its timer ran down to 5.6 ticks and started again at 71.6, it lay 6.7 s, and it got up 0.68 s after the survivor stepped off with 0.67 s on its timer. The client ran the zombie itself (`isLocal`) in every trial, so its timer can be read live.

What changed:

- **The engine's numbers, generated.** `zw-lab facts` reads the bones' reaches and the step's length from the engine (`Rules.pinReach`, `pinAhead`, `pinSamples`); the timer's range was already read (`lieLeast`, `lieMost`).
- **Sense reads it live.** Whether a zombie on the floor is stood on (`pinned`), and, where the client runs it, what its timer has left (`lieLeft`), which `Rules.downLeft` takes over the measured lying times wherever it is known.
- **Sim plays it.** A zombie on the floor that the survivor stands on does not get up; stepped off, it gets up after what its timer has left, which ZedWatch cannot know once it has been stood on: at the worst at once, in the usual case the median of a moment taken at random in a run of timers, (1.0 + 2.97) / 4 = 0.99 s, at the best 2.97 s (`offRise`).
- **Close combat may step onto it.** Bare-handed, a step onto one knocked down, then a stomp, is a move close combat weighs among the others. With a weapon it is not offered: it cost the arena kills (`normal-stragglers` two rounds of ten short of its kills, `town-wave` a tenth of its kills, under LuaJIT).

In the game (run p19), the weapon fights (`fight-lone-shambler`, `fight-shambler-trio`, `fight-mixed-types`) were won untouched, and the bare-handed one once in three: in the two others the survivor shoved the shambler down, stepped onto it, stomped it once (3.26 health to 1.81), and then stood on it for the remaining minute, its timer started again and again (read live, `lieLeft`), the zombie never up and never killed. Played again offline from the logged moment, every plan close combat weighed was worth about the same, and it chose to wait and strike after: the plan counts a strike queued behind a wait as pressed while the survivor waits, so the strike lands sooner than one that turns to the zombie first. The game never presses it, as close combat decides anew before the wait is over, and so it waited on. Against one on the floor, which waiting changes nothing about but its timer, a wait is no longer followed by a strike in the plans weighed; facing it and striking once the look has come round (`ambush`) is the plan for that, and from the logged moment it is the one chosen.

On the mended code, in the game (run p20): the bare-handed fight four times of four, untouched, each shambler killed, two of them as tough as those that beat it in runs p12 and p17 (3.10 and 3.09 health), stomped to death seven and four times about a second apart without once getting up between, over six seconds, twice the longest a timer runs; `fight-lone-shambler` and `fight-mixed-types` untouched with all killed. No think step raised an error. The arena in the game's interpreter: as before the change, 358 of the 360 rounds of the 36 scenarios played before the sprinter hordes, none with a bite, with 497 of 2040 zombies killed in the whole arena against 502.

### The whole catalog again, cut short (runs p21 to p25)

Five tries at the catalog on the code of this round were cut short by the machine, not by ZedWatch: other sessions' own game servers left too little memory beside the owner's game (p21 after seven scenarios, p25 after eleven, both stopped by the lab's memory guard), a client hung making its display (p22), and a server took more than three minutes to start under a load of 22 to 25 on 24 cores (p24: the watchdog, which then took a client not yet started for a frozen one, now waits for the client's log). Of the eleven scenarios p25 played, eight passed untouched; the two runner hordes on open ground were lost, as in the arena, and `indoor-start` took one hit, a scenario every earlier full run passed: one round on a starved machine, not yet a finding. The whole catalog is still to be played on a quiet machine.

## Doors that give and fences anyone climbs (seventeenth round)

Two of the model's known gaps, each read from the engine's code and fingerprinted, mended where the model is, and tested by hand-worked unit cases (the arena has neither buildings nor sandbox options, and plays exactly as before):

- **Easy climbing.** Under the sandbox's easy climbing the engine makes every climb over a tall fence a clean one, before it looks at the fail chance (`ClimbOverWallState.setParams`). Sense reads it (`SandboxVars.EasyClimbing`), and a tall fence then neither fails nor is a struggle (`Climb.wall`).
- **How long a door holds.** A zombie at a door thumps with one of three thumps picked at an even chance (`ThumpState`), each landing its blows at its clip's ThumpFrame events (generated: `GameFacts.thumps`, 0.375 to 0.8 blows a second). A blow takes the zombie's strength off the door's health (`IsoDoor.Thump`), but only with two or more zombies within 1.5 tiles of the thumper (`getSurroundingThumpers`), and under superhuman strength twice their number more. Strength is the lore's (`IsoZombie.DoZombieStats`: superhuman 5, normal 3, weak 1, random 1 to 4), and smart zombies open a door that is not locked. `Rules.doorHolds` works out the seconds from the door's and its barricades' live health (`Sense.entryHealth`): 1000 health against three normal zombies holds 138.9 s at the worst, against three superhuman ones 37.9 s, against one for good. A shelter behind shut doors is now out of reach only for as long as the weakest door holds against all the pursuers at once, and out of reach for the whole play only when that is beyond its horizon; before, it was out of reach until one was inside.

What the replays said of kills was not what it seemed. Played again on today's code, the snapshots of run p15 have the arena kill 250 zombies over their windows where the game killed 63, about four to one, and those of run p17 had it at 1.7 to one. But a replay plays today's decisions from the game's moments, and the game played its own, those of the code of its day: in p15's `fight-shambler-trio` the survivor of that code wavered between fighting and leaving for fifty seconds and killed nothing, where today's code, from the same moments, kills two or three in twenty. So the ratio mixes what was mended since with what the model gets wrong, and is not a measure of the model. A run now records the mod's code it was played on (`session.json`: `code`, a fingerprint of the mod's files), and `zw-lab replay` says at the head of `replays.md` whether the run was played on the code it replays. Only a replay of a run on the same code measures the model; how much a blow does is measured apart from what is decided, by `calibrate` (what kills take of the damage the formula expects).

The weight search on this code (`zw-lab tune --fast --write`, `.lab/tune-3`, three passes over 780 training rounds) found three one-step moves that each won a few training rounds (724 to 732 survived: the fight's weight on effort to 0.65, on stun to 1.54 and then 1.18). None held on rounds it never played: the recorded ten 367 of 390 against the starting 372, the further block 1083 of 1170 against 1085. It wrote nothing, and close combat's weights stay as they are: on this code no step from them is measurably better.

## Windows, ways round, and a house under siege (eighteenth round)

`indoor-start` (a house, twelve fast shamblers gathering outside) took a hit in runs p25 and p26 after passing every full run before. Traced in p25's log: the survivor stayed behind shut doors ("safe, slack 30 s"), the zombies closed from eight tiles to two while it hid, and by the time it chose to leave nothing was safe. The model counted a building as holding by its doors alone, and its doors (before the seventeenth round) for good; the zombies come in through the windows. Read from the engine (`IsoWindow.Thump`, fingerprinted): each blow on a window takes the zombie's strength off its health, a lone zombie's as much as a crowd's (unlike a door's), it breaks when that is gone, and a smart zombie opens one that is not locked; an open or broken one is climbed through, which takes 5.0 s at the soonest (`Rules.climbing`). A building now holds for the least of its doors' and its windows' times (`Rules.windowHolds`, from their and their barricades' live health), and a shelter is out of reach only for that long. The arena has no buildings; the rule is held by hand-worked unit cases (200 health against one normal zombie: 83.3 s, then the climb), and the game has not yet played it.

The way round a tall fence: where the survivor climbs one, those behind it were out of the play for good; in the game, and in the arena's world, they walk round. At each crossing the ground is flooded from the far side as zombies walk it (`Route.zombieWorld`: the tall fences cut), and each zombie behind it is then later by the extra tiles at its own pace, cut off for good only where the flood finds no way round. In `yard-fast` 57 crossings in two rounds found one (18 tiles round on average) and 266 did not; the arena plays exactly as before under LuaJIT.

The catalog was tried once more (run p26) on a quiet machine, and other sessions' games started beside it again; the memory guard stopped it after 22 scenarios, 19 of them passed untouched, among them both runner hordes on open ground, which every run before had lost. Lost: `horde-with-sprinters`, `indoor-start` (above, on the doors' code without windows) and `horde-massive`, one hit each.

### The whole catalog, played in attempts (run p27)

The catalog played in attempts that wait for room and pick up where the last one stopped (other sessions' games and the owner's own kept stopping whole runs: p21 to p26). All 60 scenarios on the code of the eighteenth round, one round each: **49 passed**, every pass untouched. Of the 58 the earlier full runs played, 48 passed (p6 45, p10 49, p12 48; the rules before the planner 50), and of the two runner hordes added since, the sixteen from two sides was survived and the ring of eight was not.

Lost: `field-sprinter-ring` (3 hits), `horde-surround`, `horde-center`, `indoor-start`, `indoor-breach`, `waves-house`, `mix-all-house` (one hit each), `horde-all-four` (9), `road-open` (2), `rope-down-escape` (died), `tie-rope-escape` (the scenario wants a climb the survivor does not need). Four of them passed in all three earlier full runs (`horde-surround`, `horde-center`, `indoor-start`, `mix-all-house`), and four of the losses are houses, where the rounds of this code changed how long a shelter holds. The game had started its console anew before the early scenarios could be read, so the losses are played again with the whole console kept (run p28: the lab now keeps it, `client-full.log`).

Played again with the whole console kept (run p28), five of those six passed untouched: `horde-surround`, `horde-center`, `indoor-start`, `waves-house` and `mix-all-house`. Their losses in p27 came in its first attempt, played beside the owner's own game with memory short, and did not repeat; one round of a scenario says little, as before. The one that lost again is `indoor-breach` (two fast shamblers already in the house with a bare-handed survivor, six more coming), lost in p10, p12, p27 and p28: for some thirty seconds the planner takes short ways within the house, safe at the worst by one to four seconds, the shamblers starting bites within 0.6 tiles over and over; at the end the plan is to run out ("safe at the worst, slack 7.5 s") while close combat, escaping, shoves the one in front at half a tile, again and again, and the other bites from behind. The coarse play foretells a run out through zombies at arm's length that close combat does not make: the next mend is there, in what the plan counts on and what close combat can do with zombies at hand.

## Hurt, armed, and a house it leaves in time (nineteenth round)

**The house it was bitten in.** `indoor-breach` (two fast shamblers already in the house, a bare-handed survivor) was lost in four full runs. Played again from the game's own snapshots on the same code (run p28's replays: the run recorded its code), the arena foresaw no bite where the game took one: close combat's fine play, in the game's last seconds, found every move it had bitten (shove, step, the way out: −1376, −1380, −1392), while the planner's coarse play called the way out safe by 7.5 s. A way out at arm's length is now close combat's to judge: the planner asks it of its leading ways in turn (`Brain.leaves`), and one it cannot set off along unbitten is no way out; where none of the leading eight is, none is (`Planner.decide`). The arena plays exactly as before, in both interpreters. In the game (run p30) `indoor-breach` was survived untouched, the first time in five runs.

**Injuries, as the game measures them.** The game moves the survivor by blends of its animations over two variables it keeps (the player's walk, jog and sprint nodes: `WalkInjury`, how the legs are hurt, from every scratch, cut, burn, deep wound, piece of glass and fracture of the groin and legs, by `calculateInjurySpeed`; and `WalkSpeed`), and in multiplayer the client has both from the server. `zw-lab facts` now reads the three nodes' blend grids and their triangles (`GameFacts.limps`: each clip's pace), and the model blends within them as the engine does (`Model.limpShare`): a light limp walks at 0.83 of the walk, a heavy one at 0.42, a heavy limp's jog at 0.49; Sense reads both variables every tick, and what is seen of a gait is learned of the survivor unhurt, the limp's share divided out. Arm injuries slow the engine's combat speed (`getArmsInjurySpeedModifier`, the right hand's, forearm's and upper arm's), which it keeps private: the weapon in the hands has it in the engine's own speed, and a weapon not in them now has it as the held one's share of what the formula leaves out (`Sense.privateShare`). The game's other rule for a hurt leg (`getMoveSpeed`, for walking a path: a fracture past 20 of its time 0.4, measured in game exactly so, 0.060 against 0.024) is logged beside the pace; which of the two governs a survivor that walks a path was not settled by the lab's sampling (status lines 1.7 s apart, stops and turns among them) and is open.

The arena has fifteen hurt scenarios: the fast pair, the trio and the road horde, each with a light limp, a heavy one on the left, a broken forearm in pain, all of them at once, and injuries drawn each round from the stages the engine's rules give. The trio and the pair are survived in every round but one (a light-limped pair, pinned in one round); the road horde with a limp is not (two rounds of ten light, none heavy): its sprinters are not outrun once a limp takes the sprint to 0.88 of itself. The lab's catalog has six hurt scenarios, the survivor hurt through the game's own body-part setters on the server (`injure`: a fresh shin fracture, a splinted one, a broken forearm, glass and a deep wound, random draws); in the game (run p30) all six were survived untouched.

**Weapons.** Arming compares the expected clears it can earn within Rollout's encounter horizon. The horizon limits both the arrivals it considers and the active fight it estimates, so an unbroken string of early shamblers cannot price either weapon by exhaustion after the planner would decide again. A target straddling the service boundary contributes proportionately and idle gaps still count in elapsed time. The eight healthy shamblers at one-tile intervals had no idle gaps in the estimate. Injecting the engine's standing recovery, at fitness five, changed no score. Charging only the active service within the horizon made the Axe the strongest choice in that fixture. Critical hit distributions weight wear at each possible finishing contact. Near a sweep edge, a prospective weapon must beat the held weapon even with its possible sweep included. Each profile is still read from the item, including the invented weapon exercised by the live arming fixture.

The search shares the controller's frame budget with the tactical planner. Snapshot changes can trigger a fresh score even when a draw was previously deferred, and the handoff checks the current scene, proofed position and vanilla action price. The proof includes the stationary contact deadline from Rollout, so a certificate can survive longer than one think when the same hold remains safe. The live guard checks reachable idle zombies during a draw too. An action whose fresh price changes before proof is reranked, and a refusal stays valid while the scene and plan still match. Vanilla supplies the hotbar and bag action prices. The multiplayer bag estimate uses the game's shared transfer formula and the connection ping from `getMPStatus`. A floor pickup still needs the server transaction duration before arming can price it.

**Earlier arming runs.** Runs p31 through p35 exercised the older selection. Run p34 took the axe from a pack, over a plank, and from the floor in three untouched runs. Run p35 drew an axe while a shambler 16 tiles away had yet to notice the survivor. The Kahlua fixture now also stages the quiet case from p35 at its original offset with a bare-handed survivor and a carried axe. It observes a draw while the shambler remains idle. The original runs were game sessions and this rerun is a fixture.

#### Weapon arming verification

The packaged build passed. The installed game's Kahlua interpreter passed 363 unit cases across 19 files, including 53 weapon cases. The full fast arena passed with 488 of 560 survived, 318 bites across 63 rounds, and 607 of 4,704 zombies killed. The hunted set had 9 of 10 surviving. Arena rounds exercise the planner and shared combat rules. The weapon fixture exercises stock item profiles and the live arming handoff, including movement between nested containers during a stop proof and hotbar pricing without an inventory window refresh.

| Scenario | Profile | Survived | Bites | Kills |
| --- | --- | ---: | ---: | ---: |
| `sprinter-behind` | doom | 9/10 | 7 | 6/10 |
| `fast-pincer` | doom | 10/10 | 0 | 0/20 |
| `shambler-file` | doom | 9/10 | 7 | 5/30 |
| `crawler-underfoot` | doom | 10/10 | 0 | 20/20 |
| `crawler-stunlock` | doom | 10/10 | 0 | 18/20 |
| `crawler-pair` | doom | 10/10 | 0 | 20/20 |
| `fast-ring` | doom | 10/10 | 0 | 0/60 |
| `unarmed-fast` | doom | 10/10 | 0 | 0/10 |
| `exhausted-trio` | doom | 10/10 | 0 | 0/30 |
| `sprinter-pair` | doom | 10/10 | 0 | 0/20 |
| `window-breach` | doom | 10/10 | 0 | 12/50 |
| `fence-file` | doom | 10/10 | 0 | 8/40 |
| `fence-pair` | doom | 10/10 | 0 | 16/20 |
| `endless-minute` | doom | 10/10 | 0 | 17/240 |
| `fighting-off-fast` | doom | 10/10 | 0 | 0/10 |
| `hesitant-shambler` | doom | 10/10 | 0 | 10/10 |
| `hesitant-pair` | doom | 10/10 | 0 | 3/20 |
| `unaware-shambler` | doom | 10/10 | 0 | 10/10 |
| `standoff-shambler` | doom | 10/10 | 0 | 10/10 |
| `standoff-still` | doom | 10/10 | 0 | 10/10 |
| `standoff-crawler` | doom | 10/10 | 0 | 10/10 |
| `standoff-and-fast` | doom | 10/10 | 0 | 20/20 |
| `unarmed-sprinters` | doom | 9/10 | 3 | 0/30 |
| `unarmed-crowd` | doom | 10/10 | 0 | 0/70 |
| `sprinter-horde` | doom | 0/10 | 20 | 0/80 |
| `sprinter-pack-waves` | normal | 10/10 | 0 | 0/120 |
| `sprinter-horde-tired` | doom | 0/10 | 24 | 0/60 |
| `yard-fast` | doom | 7/10 | 7 | 0/80 |
| `road-horde` | doom | 9/10 | 3 | 2/480 |
| `town-wave` | normal | 9/10 | 0 | 54/190 |
| `normal-lone-shambler` | normal | 10/10 | 0 | 10/10 |
| `normal-crawler-stunlock` | normal | 10/10 | 0 | 20/20 |
| `normal-trio` | normal | 8/10 | 0 | 24/30 |
| `normal-fast-pair` | normal | 8/10 | 0 | 16/20 |
| `normal-mixed` | normal | 9/10 | 0 | 28/30 |
| `normal-all-four` | normal | 10/10 | 0 | 40/40 |
| `normal-stragglers` | normal | 9/10 | 0 | 57/60 |
| `normal-unarmed-shambler` | normal | 10/10 | 0 | 10/10 |
| `happy-veteran-pair` | happy | 10/10 | 0 | 20/20 |
| `road-horde-limp` | doom | 1/10 | 91 | 1/456 |
| `road-horde-limp-heavy` | doom | 0/10 | 36 | 0/456 |
| `road-horde-arm` | doom | 10/10 | 0 | 0/480 |
| `road-horde-hurt` | doom | 0/10 | 49 | 0/472 |
| `road-horde-random` | doom | 3/10 | 71 | 0/480 |
| `normal-trio-limp` | normal | 10/10 | 0 | 30/30 |
| `normal-trio-limp-heavy` | normal | 10/10 | 0 | 25/30 |
| `normal-trio-arm` | normal | 10/10 | 0 | 8/30 |
| `normal-trio-hurt` | normal | 10/10 | 0 | 5/30 |
| `normal-trio-random` | normal | 10/10 | 0 | 13/30 |
| `normal-fast-pair-limp` | normal | 10/10 | 0 | 20/20 |
| `normal-fast-pair-limp-heavy` | normal | 10/10 | 0 | 14/20 |
| `normal-fast-pair-arm` | normal | 10/10 | 0 | 4/20 |
| `normal-fast-pair-hurt` | normal | 10/10 | 0 | 2/20 |
| `normal-fast-pair-random` | normal | 10/10 | 0 | 9/20 |
| `shake-shamblers` | doom | 10/10 | 0 | 0/40 |
| `shake-fast` | doom | 8/10 | 0 | 0/30 |

The timing fixture uses the installed Kahlua interpreter, vanilla action constructors and the production proof view. It advances 100 hunting shamblers on each tactics turn and varies condition and sharpness across the inventory. Pass `measure` as the script argument to `test_weapon.lua` for the time from the first snapshot to the queue. The arming samples include search, proof and handoff calls. The separate fixture measurements also include the synthetic snapshot construction. CPU time measures the interpreter thread and wall time includes JVM and host scheduling. The 100-profile case also took 7.60 s at 30 Hz and 3.80 s at 60 Hz in an earlier wall-clock run.

| Simulated FPS | Known zombies | Distinct weapons | Frames to queue | Simulated seconds | Arming CPU p95 (ms) | Largest arming CPU frame (ms) | Arming wall p95 (ms) | Largest arming wall frame (ms) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 30 | 100 | 20 | 24 | 0.80 | 12.838 | 16.171 | 19.153 | 23.585 |
| 30 | 100 | 100 | 90 | 3.00 | 14.227 | 16.309 | 23.811 | 27.464 |
| 60 | 100 | 20 | 48 | 0.80 | 5.807 | 8.310 | 11.010 | 11.588 |
| 60 | 100 | 100 | 132 | 2.20 | 8.190 | 8.276 | 12.927 | 33.291 |

**A lab bug that stopped a run.** The server fixture's new `drop` command was written above the table it joins, so the fixture failed as it loaded and no scenario of run p29 started. `zw-lab unit` now checks the fixtures' globals too (`tests/unit/fixture-globals.txt`).

## Shut in, upstairs and below (twentieth round)

**The scenarios.** Four new lab scenarios shut the survivor in a room with zombies at its door and more coming. Two places were found with the fixture's survey and the world's own building index (`IsoMetaGrid.getBuildings`, the basements of Muldraugh among them): upstairs, a bedroom of the flat over a bar's garage, whose one door opens on the flat's hall and whose two windows look over open ground a floor below (`place::BAR_BEDROOM`); below, the archive of the police station's basement, one door onto the basement's corridor and no window (`place::POLICE_ARCHIVE`). Each round the door is put back whole and locked (zombies that break a door take it off its square, so the fixture keeps what it first saw and places a new one as the game does, `ISMoveableSpriteProps`' way), the windows are put back shut, and the building's own alarm rings (`AmbientSoundManager.doAlarm`: in the game the client logged `ReceiveAlarm`); nine zombies stand in the flat's hall and on its landing (seven in the basement's corridor), and three more come every 15 s for two minutes from where the alarm draws them, up the stair to the door. Upstairs the survivor has an axe (`trapped-upstairs-axe`), sheet ropes, a hammer and nails (`trapped-upstairs-rope`), or nothing (`trapped-upstairs-bare`); below, an axe (`trapped-basement-axe`). The lab's server now has a fixed world seed (`Seed=zwlab`): where world generation puts basements is drawn from it (`Basements`, seeded from `WorldGenParams`), so a place the lab names is there in every session. New fixture commands: `door`, `window`, `alarm` and `spawnz` (zombies a floor up or down); a setup command the server fails is now a lab error, not a result.

**What they showed.** In run p36 the survivor opened its own locked door and walked out among the zombies in the hall: the model had them come at it through walls and doors, a zombie two tiles off behind a locked door 1.2 s away, so nothing was safe and the least bad plan was a window on the far side of the flat. The one round that passed did so by the lab's fault: ZedWatch took over by itself while the zombies were still being placed and not yet hunting, and walked past them. The trapped rounds now start by the key (`autoLevel` 0 while the stage is set).

**Zombies do not open doors.** A shut room is now what it is in the model. `Sense.shutIn` finds the room the survivor is shut in: the squares of its floor a zombie could walk to it from without breaking anything, with the shut doors and windows round it that a zombie can stand at the far side of; none outside a building, where a stair is in it or comes up through it, or where it opens on the outside. Each zombie outside it (on its floor beyond the doors, or on another floor) is `shutOut`. `Rules.shutHolds` says how long the room holds against all of them at its weakest entry (`Rules.doorHolds`, `windowHolds`, as each has it) and which entry that is. Threat counts that hold in their time to reach the survivor and never takes one behind the door for one at hand; the coarse play puts them at the gate, in when it gives, one body after another, none before its own walk to it, and opens the door on them where they stand the moment the survivor's own way goes out of the room; Tactics offers staying behind the room's doors for as long as it holds, and windows, climbs and hiding places only within it. The arena, which has no doors, played every one of its 54 scenarios exactly as before (its scoreboard and every scenario's fingerprint the same: 489 of 540 rounds survived, 627 of 4642 zombies removed). Unit tests: three of the coarse play (the weakest entry is the gate; nothing comes in before the door gives, then one after another; going out lets them in at once) and one of Threat (no danger through the door before it gives).

**In the game** (runs p37 to p40), staying behind the door was taken and held as foretold (some 23 s against nine zombies at the worst, less as more came). `trapped-upstairs-bare` was survived untouched in p39 and p40, out of a room it was bitten in before; `trapped-basement-axe` untouched in p39 and hit in p37, p38 and p40; `trapped-upstairs-axe` and `trapped-upstairs-rope` were lost in every run. Three lab faults were found and mended on the way: zombies meant for the hall were made in the bedroom (`openSquare` took the nearest free square across a wall; it now keeps to its target's room); a room upstairs with its stair in it was taken for shut in (the squares over a stair count as floor: the room finder now looks under every square it meets); and a door's record was looked up by a key spelled two ways. In `tie-rope-escape` the survivor now arms itself from a container in the room (the nineteenth round's arming) and kills its three shamblers untouched, so it never climbs, as the scenario requires; `rope-down-escape` is lost as in earlier runs (f10, g1, g2, c13).

**Left, and where each is to be mended.** The search: tying a rope is a rule beside the planner (`Tactics.tieRope`), tried only when nothing is safe and refused with any zombie within three tiles in a straight line, so from a shut room it is never tried; it is to be an option played like the others, with the game's own times for opening the window, tying (`ISAddSheetRope`) and the climb down, and staying behind a door is to count as safe only while a way out stays open past the next decision, as a fight does (as the ranking stands, a stay that cannot end in a fall beats a rope that can until there is no time left to tie one). The model: an upper floor's window is played as a way out on the same floor, though its far side is the ground below and the drop lands as the engine's `FallDamage` has it (`FallingConstants`' thresholds, Nimble, weight, traits and the ground: run p36's drop out of the bedroom cost 28 health); the gate lets zombies through one body's width apart at their pace (0.16 s for fast shamblers), which no measurement backs and against which no weapon's play wins. The weapons: where every play is hopeless (bitten, nothing removed), what decides is what is spent, and the survivor went from its axe to a pen and back (runs p39 and p40: `equipping Pen from 6 over Firefighter Axe`, then the axe again).

## What winning is, things to throw, cars, and seeing what the game sees (twenty-first round)

**What winning is.** An encounter is won when it is over and the survivor was never bitten ([direction](direction.md)). It is over when every zombie that came is dead (`cleared`), or when none of those left targets the survivor or could see it (on its floor, within the game's view distance, `CanSee`) for as long as the sandbox's zombies remember one out of sight (`got clear`: `IsoZombie.DoZombieStats` sets the memory at 1250, 800, 500 or 25 ticks of the 48-a-second clock, 26, 16.7, 10.4 or 0.5 s, and `updateInternal` drops the target past it). Holding out behind a door or up a rope while still hunted is not a win. The lab judges every survival round so (`won untouched: cleared` or `got clear`; `held out untouched, still hunted` fails), and its client reports what a win needs (`Lab.couldSee`, each zombie's `aware`, the sandbox's `forget` and the view distance). The planner has no zombie's sight in it: of the two ways to win it foretells only the first, and what it counts as removed is what it kills.

**The twentieth round's causes, mended.** Tying a rope is an option played like the others (`tieOffers`: the window opened if it is shut, the rope and nails moved into the main inventory, `ISAddSheetRope` and the climb out, each the game's own action timed by `Motor.seconds`, then down out of the floor's reach, the rope's fall counted). Staying behind a shut door is safe only while a way out begun after the next decision stays safe. An upper floor's window is a drop to the floor below as the engine lands one (`Rules.fall`, from `FallingConstants` and `handleLandingImpact`: it gives run p36's 28 health), no way at all where it could kill at the worst, and the landing is where zombies of the floor below can be by then. Through a door that gives, zombies come one body's width apart at their pace (`R.zombieGap`: two of the engine's zombie widths, 0.6 tiles, `IsoMovingObject.separate`). Of two weapon plays that kill nothing, endurance no longer decides (`Planner.betterWeapon` compares what is cleared and spent only of plays that kill): the pen and the axe no longer change places.

**Things to throw.** A pipe bomb and a molotov are described from the item (`Sense.throwable`: its explosion's power, extra damage and range, its fire's range and chance, its MaxRange and timer) and their blast as the engine has it (`IsoTrap`: squares whose middles lie within the range, at most 15, along a line no wall or closed door cuts; damage `Rand(power/20, power/10)` plus the extra, power counted up to 100, so 4.5, 6.75 and 9 for a pipe bomb under the three profiles; the thrower within it is hurt too). A throw is played as a fight that begins with it (`Planner.throws`): aimed where the nearest pursuers will be as it goes off (the `Throw` animation lets go 30 % in, 0.55 s; the flight lands at 1.08 times the aim after 77 ticks, scattered up to 0.54 tiles on each axis), never nearer than its blast reaches at the worst, safe as a fight is, and an option only where its own blast usually kills within the play (`blastKills`): a molotov's fire kills a zombie only some 214 s on (`fireKillRate`), so throwing it is a stand for as long as the throw takes, paid for with the bottle. The square aimed at is set as the throw leaves the hand (`OnWeaponSwingHitPoint`, right before the engine's `Throw` reads it). In run p42 `pipebomb-horde-field` was won untouched by getting clear, 19 of 20 killed, and in p43 cleared, all 20; in p43 a molotov was thrown, its play's fight after the throw having foretold fewer bites than meeting them, and once a throw had to remove something itself (p44) none was thrown and the round was played untouched, 5 killed.

**Seeing what the game sees.** Sense took the zombies within 40 tiles; it now takes every one the client knows of, seen or not, on every floor and however far: a sprinter sixty tiles off that targets the survivor is at it within the planner's horizon, and a horde far off is where a way out must not lead. One on its way to a noise a player made counts as coming though it has no target yet (`IsoZombie.isMovingToPlayerSound`: its path's goal is the sound). The game's other answers to "is anyone about" were read and found to know no more than the client does: claiming a safehouse is refused while any character stands within the building's bounds and two tiles about (`SafeHouse.canBeSafehouse`, over the cell's own object list), and sleeping while the survivor sees, is chased by, or has very near any zombie (`Stats.numVisibleZombies`, `numChasingZombies`, `numVeryCloseZombies`, counted over the player's own sight). A zombie playing dead (`isFakeDead`) was already taken as standing.

**Windows over furniture.** In p42 the shut bedroom showed no window at all: both of its windows stand over furniture (a bed under one, shelves under the other), and ZedWatch took a square with furniture for one nothing could stand on (`isFree`). The game stands a survivor on it to use the window (`AdjacentFreeTileFinder.FindWindowOrDoor`, whose test is `IsoGridSquare.canStand`: furniture is stood on beside a window or a low fence, and in the way anywhere else); a probe in the lab's game walked the survivor onto the bed. Windows, a rope's window and the squares of a shut room are now found that way. In p44 the three rounds that had been bitten in p43 (3, 3 and 1 hits) were played untouched, `trapped-upstairs-axe` out of the bedroom's window.

**Cars and what the survivor is at.** Seated in a car at rest (as a passenger, or with the engine off), ZedWatch now takes over as from a chair; while the car moves, or with the survivor at its controls and the engine running, it never does (a client mod cannot drive: the engine reads the pedals and the wheel from the keyboard and the joypad every frame, `CarController.updateControls`). In a car, staying is what it offers, held by the engine's rule for an occupant (`AttackVehicleState.isPassengerExposed`): only zombies at the survivor's seat get at it, at once where that seat's door is open or gone or its window open, broken or gone, and else once the window's health is gone under their blows (`VehicleWindow.damage`, each blow the zombie's strength, at the car thumps' pace: `GameFacts.carThumps`); a seat with no door, or a door with no window, holds for good (`Rules.carHolds`). Every other option is played from where getting out leaves the survivor, busy for the game's exit meanwhile (`GameFacts.carExit`, 0.625 s, after a change of seats where it gets out by another's door: `carSwitch`, 0.625 s), and each free seat's way out is a start of its own. Staying is safe only while a way out begun after the next decision stays safe: it gets out while that is safe, stays where getting out would be bitten at the worst, and gets out to fight what a fight removes (two fast shamblers and an axe), which staying never does. Getting out is the game's own (`ISVehicleMenu.onExit`, `ISSwitchVehicleSeat` and `onExitAux`); nothing is moved, run or struck from a seat. Sitting or seated, the survivor does nothing else before it is up (`GameFacts.getUp`: from the ground 1.95-2.11 s, from furniture 1 s, quick only where it panics, as `PlayerGetUpState` has it, the run key being the player's) or out.

**Hiding, and fences, as the player saw them.** In the player's own game ZedWatch "hid" by walking a few tiles in full view of zombies to a square they did not see, and hopped a low fence to meet zombies rather than let them come over it, where they lie on the floor as they land. `Planner.hide` now takes, of the nearest unseen squares, the one whose way leaves every watcher's sight soonest, and none where every way stays in sight; and a zombie the way to goes over a low fence (`Route.hops`, from the ground each plan floods) is never walked up to. Meeting had been held back only from zombies within the six tiles Sense looks for fences in (`Sense.FENCE_NEAR`).

**What a second reading found.** The round's changes were read again by a GPT model (6.2 Sol, read only, told to report concrete defects and nothing else), alongside the Claude and GPT reviews of the HUD. Of its twelve findings ten were mended, each with a test where one could be written: a stay in a car counted a way out set off at the next decision as under way at once, though it must first get out (`committed0` now has Fight.view's `rising` on top); a blast within a step undid a bite that landed earlier in it (a bite that lands first now stands: run p43's molotov is the kind of play that would have hidden it); a car was got out of at the seat's offset, where the engine puts the survivor at its area's place to stand (`BaseVehicle.setCharacterPosition`, `areaPositionWorld4PlayerInteract`); control given back left the game's actions for getting out queued; zombies on other floors were counted against a car's window; a noise another player made counted as the survivor's pursuer (now only while that zombie comes no farther off); a zombie beyond the flooded ground was met across a low fence (`Route.hops` follows the straight line to where it leaves the flood); hiding was judged only at the plan's points a tile and a half apart (now every half tile); a window's diagonal approach, which the game's finder can give, was taken for one across its edge (now only from either side of it); and the lab counted CPUs as written, not as `taskset` reads the list. Two were not changes: a survivor at the controls of a running car with the player away is taken over by design (it cannot drive off), and the game's Kahlua keeps its error list in a static field the two arena workers could both write, which only touches error messages when both fail at once.

**The arena, faster and under the machine's limits.** The game interpreter's arena takes some 40 minutes on one core; it now plays on both of the lab's cores, in one JVM with its heap kept to a gigabyte (KahluaRunner's workers, each with an interpreter of its own, each scenario played by whichever is free; `zw-lab` adds up their totals). With other projects' labs keeping 5 to 6 GB of the machine free tonight, it was played in 37 chunks that cover every scenario once, each under `stagehand hold --profile zedwatch-arena` (start above 6 GB, stop below 3), so that a stop costs only the chunk under way. Under LuaJIT, the committed code and this round's give the same round for round (town-wave 7 of 10 and normal-stragglers 9 of 10 on both: LuaJIT orders a sort's equals differently from the game's interpreter, which gives 9 and 10).

**The optimization pass.** A GPT model (6.2 Astra, high effort) went through the math and the algorithms of the pure modules and the lab's own, under the project's rules, in a clone of its own, and landed fourteen commits. Among them: Route took a diagonal step that ends exactly at the flood's limit for out of reach; an unknown lunge pace had the profile's scale applied twice; vault risk was not capped at certainty; blows-to-kill gave up at a thousand blows though the zombie still had health; calibration split a trace where the game's frame counter restarted, and dropped a delayed command acknowledgement into another trace; the tuner could cache a score from a run that stopped part way, and did not tell LuaJIT's scores from the game interpreter's; and the encounter score credited time to the wrong controller. The speed model now works out each class's fastest pace once and keeps the survivor's injury blends while nothing changes (each some two to three times quicker in paired runs), the floor strike's collision test projects each bone onto the strike line (5,100 comparisons identical), and the bite arrival time is worked out once per zombie and plan. Its own runs of the arena: 489 of 540 rounds survived, from 488, a bite fewer and two zombies more. Two candidates were held back for worsening the scoreboard.

**In the arena.** The round's changes and the pass together, in the game's interpreter (37 chunks covering every scenario once): 489 of 540 rounds survived, 298 bites in 49 rounds, 627 of 4,642 zombies killed, the 10 hunted rounds survived, and no scenario below its record; the same as the pass alone, so the round's own changes moved no arena round (its scenarios have no cars, no throwables and no fence beyond Sense's reach). Then the measurements were taken again with runs p36 to p44 among their traces (`zw-lab calibrate` reads every run under `.lab/`), accepted as they are rather than replaced by runs on a quiet machine, though p43 and p44 at least were played while three other projects' game labs ran beside them and the machine's swap thrashed, which AGENTS.md says makes their timings the machine's (the lab's own test for a starved run, under 15 frames a second, let them through). Among what moved most: bites that land through a shove's guard or from its side hurt far more often (12 of 60 and 24 of 40, from 1 of 22 and 2 of 7), and the slowest wait before an idle turn about doubled (0.12 to 0.26 s), the kind of measurement such stalls stretch. In that measured world, again in 37 chunks: 470 of 540 rounds survived, 271 bites in 64 rounds, 593 of 4,586 zombies killed, 9 of the 10 hunted rounds survived. Fourteen scenarios lost rounds (`yard-fast` 7 of 10 from 10, `sprinter-horde-tired` 0 from 5, `road-horde-arm` 8 from 10, `sprinter-horde` 0 from 1, `town-wave` 8, `normal-trio` 8 and `road-horde-random` 3, a round fewer each, and `normal-mixed`, `normal-stragglers`, `normal-trio-hurt`, `normal-trio-limp-heavy`, `road-horde`, `shambler-file` and `unarmed-sprinters` 9 from 10), two gained one (`normal-fast-pair-limp` 10, `road-horde-limp` 3), and `sprinter-pair`'s hunted round 19 was lost. Nothing the arena reads but the measurements changed between the two runs; the record was measured again in the new world (`tests/arena/baseline.lua`, `hunted.lua`).

**In the game.** Runs p41 to p44 (eight rounds each but p44, three): p41 passed 1 of 8, p42 2, p43 4 (`rope-down-escape`, `tie-rope-escape` won by getting clear, `trapped-upstairs-rope` untouched, `pipebomb-horde-field` won by clearing all 20), and p44 played the three rounds p43 had been bitten in (`trapped-upstairs-axe`, `trapped-upstairs-bare`, `molotov-horde-field`) untouched, each ending still hunted. The round's last changes (cars, the game's own actions, hiding by the way it shows, fences beyond Sense's reach, the second reading's mends) have not been played in the game yet: the run meant for them (24 rounds, the new car and action rounds among them) could not start, its server starved for ten minutes on a machine at a load of 40, where every project's lab keeps to the same two cores at the lowest priority. They wait for a quiet machine.

**Left, and where each is to be mended.** The objective: most rounds the survivor comes through untouched now end still hunted; getting clear (out of every pursuer's sight for as long as it remembers) is the other way to win and the coarse world has no zombie's sight in it, so it is never sought; a way that ends out of the pursuers' sight should count, among safe ones, as removing them. The model: zombies coming over a low fence are timed as standing ones in the coarse world, though every one lies on the floor on the survivor's side for a second or more (the close-combat Sim plays it); a blast's noise, which calls zombies from fifty tiles, is not played; nor is a burning zombie's damage before it dies. The lab: runs on a quiet machine to play this round's changes, whose traces would also show how much of p43 and p44's measurements was the machine's; the trapped basement, which has no way out but its door and was lost to a fast stream through it (p42, p43); and the tuner's validation, which starts two arena processes whatever `--workers` says (`lab/src/tune.rs`). The arena: the fourteen scenarios that lost rounds in the measured world and `sprinter-pair`'s hunted round 19 are open targets, to be put down to the model, the objective, the search or the lab and mended there (`sprinter-horde-tired`'s five lost rounds first); and the game's interpreter and LuaJIT break a sort's ties differently; decisions that do not depend on the runtime (a final tie-break in every sort, no `pairs` order) would let LuaJIT judge, with the interpreter confirming, and the reusable lab (`stagehand`) and its pure-Rust interpreter (`kahlua-rs`), started this round in their own repositories, would then host ZedWatch's.

## The same on every Lua, and the crawler reflex again (twenty-second round)

**The same on every Lua.** Under LuaJIT the arena played 13 of its 54 scenarios run for run as the game's interpreter does (equal fingerprints over ten rounds); the rest parted at a choice among equals. In `normal-lone-shambler` the first parting was two close-combat plans that score alike (14: closing in, and waiting for it to come), between which each runtime's `table.sort` chose its own way (Brain ranked its plans by score alone). Every sort in the decider and the arena whose comparison can call two different things equal now keeps equals in the order they came in (`Order.sort`): Threat's nearest considered, Brain's nearest and its ranking of plans, the nearest a blow or a shove finds in Sim, the hiding squares by distance, a throw's targets and squares, Rollout's zombies by when they reach the survivor (in place of a key nudged by its index), and the arena's waves; and a throw's squares are listed as found, not in `pairs` order. The two runtimes now play all 54 scenarios run for run alike, LuaJIT in 224 s and the game's interpreter in 2,179 s for its 37 chunks on the lab's two cores, so the arena under LuaJIT (`zw-lab arena --fast`) stands in for the judge in working turns and the interpreter confirms before a record changes (`AGENTS.md` keeps the rule, and `tests/unit/test_order.lua` the order).

**p43 and p44 were the game's.** The twenty-first round left open how much of p43 and p44's measurements, taken on a thrashing machine, was the machine's. Calibrated from every other run, the measurements come out the same but for `idleWait`'s greatest (0.259 s without them, 0.318 s with): bites through a shove's guard hurt 12 of 57 and from its side 22 of 38 without them, against 12 of 60 and 24 of 40 with them. The guard's new readings are p37 to p42's, p41's most of all. The decider does not read them, though: they are a check on the model, which voids every bite landing in front of a strike for as long as it lasts, as the engine's AttackState does for the player whose own machine runs it, where in these runs 12 of 60 bites from the front of a shove hurt (the lab's loopback server may be the cause: the engine marks the attack only where the player is local, `CombatManager.pressedAttack`). The rounds the twenty-first round lost come from the measurements the decider does read, and they too are the game's.

**The crawler reflex, again.** The twenty-first round's measurements also left two unit tests failing, unseen: its arena was played but its unit tests were not. The reflex strikes a crawler on the floor only with the look a margin inside the blow's cone, for the look turning on while the engine answers and for a turn carried on. The measured carry grew from 0.796 to 1.037 radians (45.6° to 59.4°), and with 0.16 rad (9.2°) for the turn meanwhile it filled the floor blow's 61.3° cone, so under doom the reflex struck no crawler at all, one dead ahead of a survivor standing still included. The carry is measured of strikes pressed while the look was still turning, and Sim counts it only then (`Sim.strikeLands`); the reflex now does likewise (a carry under way, or one the press starts). The planner's test that a fight the axe wins keeps a pipe bomb in the bag now has two shamblers where it had three: with p36 to p44's guard the coarse world foretells the fight with three taking a bite under normal, and the survivor leaves them.

**In the arena.** In the game's interpreter, 467 of 540 rounds survived (from 470), 276 bites in 63 rounds (from 271 in 64), 589 of 4,578 zombies killed (from 593 of 4,586), and the hunted rounds as before (9 of 10). Each change was played alone under LuaJIT, now exact. The order of equals moved seven scenarios by chance, three up (`normal-trio-hurt`, `normal-trio-limp-heavy` and `road-horde`, 10 from 9) and four down (`normal-fast-pair` 8 from 10, `sprinter-behind` 9 from 10, `town-wave` 7 from 8, `road-horde-limp` 2 from 3); the reflex's floor blow moved one, `normal-stragglers` (8 from 9, three kills fewer), and none with crawlers in it. Choosing the order of equals by what the arena makes of it would fit the decider to the arena, so equals keep the order they come in; nothing the arena reads but the decider changed, and the record was measured again (`tests/arena/baseline.lua`).

**Left, and where each is to be mended.** The arena: `normal-stragglers`' round lost to the floor blow and the four rounds the order of equals cost are open targets like any loss, to be put down to the model, the objective or the search. What the twenty-first round left stands, but for the two runtimes' order of equals, which this round mended: the fourteen scenarios that lost rounds to p36 to p44's measurements and `sprinter-pair`'s hunted round 19 (`sprinter-horde-tired` first), getting clear as a way to win, the fence's time on the floor, a blast's noise and a burning zombie's damage, the trapped basement, runs on a quiet machine to play the rounds' changes in the game, and the tuner's validation workers.

## Fences and windows as the engine plays them, and where the rounds went (twenty-third round)

**Climbers in the coarse world.** The planner's coarse world (Rollout) played a zombie that had a low fence or a window between it and the survivor as walking straight through it, and one already climbing as free once its climb was over, on its feet the whole time. Close combat (Sim) had long played the engine's climb (GameFacts.climbs: 4.04 s over a fence, 3.67 s through a window, the zombie on the floor from a tenth of it to two thirds, `OnFloor`, and not biting until it is over); Rollout now does too. One that comes up to its fence climbs it there (Rules.climbing, from the moment it is at it), is out of reach of any blow until it lies down, lies on the floor where blows land until it is up, and bites only once its climb is over. What becomes of the climb is known only where no climber may lunge: the sandbox lets none (`ZombieLore.ZombiesFenceLunge`, now read by Sense and honoured by Sim), or the survivor is farther than 3.9 tiles from it (`IsoZombie.shouldDoFenceLunge`); not known, the climb is over at the soonest of its endings (one meeting an obstacle as it lands) and no time on the floor is counted on. A low fence the survivor crosses on a way (Planner.path's bar) now holds those behind it by their own climb as each comes up to it, over 4 s, where it had held them by the survivor's own crossing time, about 1.5 s. Standing behind a low fence or a window and striking what comes over it as it lies there, the funnel players use, is the stand fight played there; it fails, as in the game, where they come in by another way too or one is up before the blow lands.

**Where the twenty-first round's rounds went.** With the decider as it is now, the measurements from before p36 to p44 survive 491 of 540 rounds, today's 467. Put back group by group, then field by field, two measurements account for almost all of it: `lunge` (how fast a lunging zombie goes over its animation's pace, at the worst its greatest: 1.08 before, 1.135 now; put back, 478 rounds) and `moveTurn` (how soon the survivor is under way when it must turn first, 0.418 s at the worst before and 0.405 now, 0.253 s as a rule before and 0.233 now; put back, 476). Recalibrated with each run of p36 to p44 alone added, the greatest lunge comes from p41 alone (every other run's is 1.091 at most); `moveTurn`'s readings shift a little with each run, a real shift. Nothing was found to set aside: the measurements stand, and the rounds they cost say how near the edge the plans run, not that the model is wrong. Whether p41's one lunge was a zombie pushed on by the crowd behind it (IsoMovingObject.separate) is for the lab to say.

**In the arena.** In the game's interpreter, 468 of 540 rounds survived (from 467): `town-wave` 8 from 7, 276 bites in 63 rounds as before, 596 of 4,578 zombies killed (from 589: `window-breach` 12 from 9), and the hunted rounds as before (9 of 10). LuaJIT played all 54 scenarios run for run alike, and every unit file passes in the game's interpreter (`tests/unit/test_rollout.lua`: a fence climber struck as it lies, never on its way over; one that may lunge not counted on to lie there; one already climbing; a way across a fence leaving those behind it their climb). The record was raised (`tests/arena/baseline.lua`).

**Left, and where each is to be mended.** The model: a blow on a climber that has come over the top but not lain down yet puts it on the floor (IsoZombie.checkClimbOverFenceHit), which close combat plays and the coarse world does not: there it is out of reach until it lies down, the cautious side. The lab: p41's greatest lunge, as above. What the twenty-second round left stands otherwise.

## Seeing and hearing as the engine does, and getting clear (twenty-fourth round)

**What a zombie sees, and for how long.** The engine was read for how zombies find the survivor (IsoZombie.spottedNew, updateVisionRadius, getVisionRadiusAdjusted, updateInternal). Spotting is a roll every update, by the light on the survivor's square, its distance against the zombie's vision radius, the zombie's facing, the survivor's pace, sneaking and cover; and once it has spotted the survivor a zombie finds it again every update for 720 ticks (15 s), with no line of sight asked, unless the survivor is beyond its vision radius, behind it, or sneaking behind cover; it forgets the survivor when its memory runs out (800 ticks, 16.7 s, by default; 1,250 at the longest). Walls do not end a chase: distance does. The vision radius (Rules.visionRadius) is now generated from the engine (`zw-lab facts`: 20 tiles less the larger of the darkness on the survivor's square and the weather's, 1.75 times for eagle eyes, 0.35 for poor, never under 10 nor over 20), and Sense reads the light, the rain and the fog, and the sandbox's Sight and Memory.

**Getting clear, among ways out.** Rollout now says how many pursuers a way leaves behind for good (`lost`): going on as it went, the gap to each opens at the survivor's pace along the line away from it less the zombie's own, and one the gap opens to is lost in time; one it closes to only from beyond its vision radius, and only if closing takes longer than it remembers; a way that leaves the survivor where it was loses none. The planner ranks that after kills and after a refuge that holds (a car seat, a door): of two ways left in the open, the one that leaves more behind for good. A way under way was kept while safe against any other way; it is not now against one that leaves more behind (in the arena a survivor stood where its way ended while shamblers it had left came back to it, round after round). Two unit tests pass only with this ranking (`test_planner`: a jog that loses a fast shambler beats a walk that only keeps ahead of it; `test_rollout`: what falls behind or is left beyond the radius is lost, a sprinter never, nor anything a way walks sideways from).

**Footsteps.** How far the survivor's footsteps carry is generated from the engine too (IsoPlayer.DoFootstepSound and IsoGameCharacter.DoFootstepSound: 0.25 sneaking, 0.5 walking, 0.75 running, 1 sprinting, times 1.4, Graceful, Clumsy, barefoot, Lightfoot and Nimble, ten tiles a unit, half in a room: 7 tiles walking, 11 running, 14 sprinting, as the wiki's noise table has it). In the usual play a zombie that has not noticed the survivor comes once its steps reach it, so quiet ways rank above loud ones near zombies that have not noticed it; the worst already takes every such zombie to come.

**Getting clear in the arena.** Two scenarios are about getting clear (`clear`): won only unbitten with every zombie left having lost the survivor. Only there do the arena's zombies lose it, kept beyond their vision radius (20 tiles in daylight) for as long as they remember it (26 s at the worst); everywhere else they hunt it for good, as the record was made. Four shamblers and bare hands (`shake-shamblers`): 10 of 10. Three fast shamblers and bare hands (`shake-fast`): 7 of 10, the rest unbitten but not clear by the end.

**In the arena.** In the game's interpreter, 487 of 560 rounds survived; of the 540 rounds of the old 54 scenarios, 470 (from 468): `road-horde-arm` 10 from 8, `normal-stragglers` 9 from 8, `town-wave` 9 from 8, and `road-horde` 9 from 10 and `road-horde-limp` 1 from 2, open targets; LuaJIT played every scenario run for run alike, every unit file passes in the game's interpreter, and the game facts match the installed game. The record was measured again (`tests/arena/baseline.lua`).

**Left, and where each is to be mended.** The model: spotting itself (light, facing, pace, sneaking and cover, IsoZombie.spottedNew) is read but not yet played, so hiding still takes a square out of sight for one out of reach; a blow's noise (CombatManager's hit sounds) and the world's own sounds (WorldSoundManager) are not yet heard; a zombie's own sight, hearing and memory are not readable from Lua (fields only), so the sandbox's stand in. The arena: `road-horde`'s and `road-horde-limp`'s rounds, and `shake-fast`'s three. What the twenty-third round left stands.

## A weapon that breaks, and hordes the lab stages whole (twenty-fifth round)

**What the game does with a breaking weapon.** A melee weapon wears one point at a time, by a roll on the server for each blow (`CombatManager.processMaintenanceCheck`: one in `ConditionLowerChance` times the attack's factor, plus the Maintenance bonus), and its last point gone it breaks (`InventoryItem.setCondition` sets it broken, `setBroken` runs its `OnBreak`). The B42 handlers drop its head or blade on the square of the zombie the blow struck, or the survivor's (`OnBreak.HeadHandler`; knives and saw blades may stick in the zombie instead), and put its handle in the hands at nought (`OnBreak.HandleHandler`, which removes the weapon). The game then takes that handle out of the hands as the swing ends (`SwipeStatePlayer`), so the survivor fights on bare-handed. On a multiplayer client none of this runs (`setBroken` calls `onBreak` only off the client): the server removes the weapon in the step its last point goes, so the client never sees it at nought; it sees it leave the hands at its last point and go nowhere, neither into the inventory nor onto the ground (run s1: "HandAxe left them (condition 1, last 1, gone)").

**What ZedWatch does with it.** It watches the weapon in the hands and the ground within its reach (and a tile), each item with when it came to lie there. A weapon seen broken, or gone at no more points than one swing takes (`HandWeapon.getMaxHitCount`), is a break, and what comes to lie there from the look before it to a moment after is its parts: all but the game's junk (splinters), clothes (a hat the blow knocked off), the handle and the weapon itself. Each is marked on the ground (`getWorldMarkers`) while it lies there. Those a break left while ZedWatch fought are gone back for once nothing is after the survivor and no zombie lies near, the nearest whose fetching is safe: the walk, by the way the ground gives, to its square or the free one beside it the game's own walk would pick (`AdjacentFreeTileFinder.Find`), and the game's own pickup (`ISGrabItemAction`, or the transfer a multiplayer client makes, timed as the game times it, `adjustMaxTime` included) are played forward under doom as every way is, as often as a plan is made. A part is near enough to take as the game has it (`AdjacentFreeTileFinder.isTileOrAdjacent` and `isBlockedTo`, as `ISGrabItemAction.isValid` asks). One with no way to it, or that the game's pickup ran for and did not take, or would not start for, is not tried again; one danger called off is. The handle a break leaves is dropped on the floor when the player asks for it (`Options.dropBroken`, off by default), wherever in the inventory the game has put it. Every option is in `Options.lua`: `salvage` and `markDrops` on, `dropBroken` off.

**In the lab.** A lab scenario cannot wait for a roll, so the lab's server wears the scenario's weapon to its last point and sets its `ConditionLowerChance` to one (`wear`): the next blow loses the point by the server's own roll, and the weapon breaks the game's own way. `salvage-head` (a hand axe at its last point, one shambler) must end with the hand axe's head in the bag, and `drop-handle` (the same, `dropBroken` on) without the handle (`expect_carries`, `expect_without`: the game's `containsTypeRecurse` on the client). In run s1 both passed in both rounds: the break seen at once, the head noted where it fell, gone back for 1.6 to 2.9 tiles once the shambler was down, taken; the handle dropped. Two reviews (Claude's, and GPT's beside it) went over each version.

**Hordes the lab stages whole.** The record has said since run m34 that the lab's server keeps no more than some sixty zombies of a horde about the client, so `horde-all-four` (150) and `horde-all-four-xl` (250) could not be staged. That was not so. The lab now counts what the server holds beside what reaches the client, second by second, and in a new session both hordes stage whole on the first attempt: in run h3 the 150 and the 250 each on its first attempt (the first got clear, the second held out untouched, still hunted), in run h4 150 of 150 within the first second (the machine's memory guard then stopped the run, as other work on it grew). In m34 the server had held them too: each failed staging was cleared with the whole horde still there (131, 149 and 150 of 150 removed), while the client, deep into the catalog, saw 32. What fails late in a long session is the game's delivery to the client, not the server's population (whose deletion of zombies past `ZombiesCountBeforeDelete`, 300 by default, counts only those the client is authorised for). So a round whose group the client never shows in full is now played again in a new session, beside the first in the evidence (`session-2` and on), instead of ending as a lab error. With a failure forced for the test, the lab opened the new session as it should; the round's replay there was stopped both times by the memory guard, so it has not yet been played through.

**Left, and where each is to be mended.** The lab: a round played again in a new session is to be played through once the machine is quiet enough to start a second one; the whole catalog is to be run in one go, to see whether the hordes still fail late in it and whether a new session mends it; single player, where the break runs on the survivor's own machine and the weapon is seen broken in the hands, is not run (the lab is multiplayer); why delivery fails late in a long session is not known, only that a new session does not fail. The model: none of this is in the arena, whose world has no items. Salvage is a chore beside the planner, as bandaging, packing and arming are, gated on nothing after the survivor and played under doom; it is not an option the planner weighs against others. On a multiplayer client a part shows the condition it was made with, not the worn head's, so a worn-out head is fetched too. A second break within a moment of the first, or another player's drop within reach in that moment, is not told apart.

## Hiding by the spotting roll, sheltering from pursuers, knowing every zombie, and what they hear (twenty-sixth round)

**Hiding from zombies that have not noticed the survivor** is judged by the engine's own spotting roll (`IsoZombie.spottedNew`, its 99 constants generated into `GameFacts`): light, distance, facing, the survivor's gait and sneak, the cover the sprites give, cars between, the sandbox's sight and the frame rate's share of each roll, played through the forecast while the survivor waits or moves to cover. **Sheltering while pursued** plays what the engine does with a pursuer: it finds the survivor again every update for 15 s after a sighting with no line of sight asked (720 ticks of `spottedNew`'s bonus), loses it only beyond its vision radius and memory, goes to where it last knew it to be and hears its steps; the building is judged by its weakest entry over its whole footprint (`BuildingDef`), not the 14 tiles about the survivor, and the refuge is safe as every other option is, unbitten over the horizon or with a way out still open. A locked room keeps the offer it had: in the lab, playing it as a hiding play moved the survivor about the room, broke off a rope half tied, and the room gave.

**Knowing every zombie.** Sense reads each zombie's own path goal (`PathFindBehavior2`: a character, a location, a sound), the engine's own sight of its target (`isTargetVisible`), its facing, and its online ID, so a zombie keeps its track when its client object changes; a remote one's replicated positions give its velocity over the interval between reports, and a course through the survivor's reach is evidence of pursuit. Every zombie on the floor is in the strategic forecast's choice, with the first arrival from each bearing kept beside the 24 soonest. A zombie on its way to a player's noise is a pursuer by the engine's own test (`isMovingToPlayerSound`): where it walks is no test, since `RespondToSound` scatters its goal by up to a 2.5th of how far off it heard the sound.

**What zombies hear.** Every blow that lands is a sound of 8 tiles, one time in 3 (a stomp always) with one of 10, else one time in 7 with one of 16 (`CombatManager.attackCollisionCheck`); a window broken is one of 20 (`IsoWindow.WeaponHit`); a zombie hears one within its radius times its hearing, a floor counting three tiles, farther by 1.2 between rooms and 1.4 more between in and out (`WorldSoundManager.getBiggestSoundZomb`). The forecast plays a fight as heard as far as the loudest of its blows so far as the profile's luck has the rolls, calls in what hears it, and walks a zombie on its way to a sound elsewhere on toward it.

**Measured.** Unit tests pass; the game facts match the installed game; the arena (LuaJIT) survives 488 of 560 rounds, shake-fast 8 of 10 (7 before), confirmed in the game's interpreter and recorded. In the lab, three rounds each on the old code (69039f9) and the new: stealth-unaware, indoor-start and indoor-breach ended untouched in all nine rounds on the new code, two of them won (cleared, got clear), against eight untouched of nine on the old, one won. Trapped-upstairs-rope: the old code died once and came through untouched twice; the new died in none, came through untouched once and was hurt twice, never offered the rope in one of those (the windows were offered throughout; why the rope was not is still open).

**Reviewed.** GPT-6.2-sol reviewed the round three times. Its findings mended: a building with a way in that has nothing to shut (an archway, a low fence; never air beside an upper floor) is no sealed refuge; a refuge that moves the survivor borrows no way out; each bearing's soonest and fastest zombie that outpaces the rest are played beside the 24 soonest; an unsafe hide hands the decision to the whole planner until the level changes; a broken window starts what hears it at once, at the worst too, from the window's own square, though not through a door that has not given; a forced sighting keeps a zombie's target but restarts no memory (`spottedNew` resets `timeSinceSeenFlesh` on an ordinary one alone); steps are heard through the engine's falloff while hiding; a zombie on its way to a sound walks on there in every play.

**Left, and where each is to be mended.** The lab: the rounds on the reviewed code, once the machine is quiet (a run on a busy one could not start its server); why trapped-upstairs-rope's rope was not offered in its first round, and more rounds of it on both codes. The model: a zombie heading to a sound is played coming to the survivor, not to the sound's scattered square; a door forced or a car started is not yet heard; a pursuer on the stairs is outside the refuge's play until it reaches the floor; a climb is gone to at a jog only; the door offer's lock time and its approach's way-out replay; the window's landing estimate stands for the play's slack. Sense: the spotting light is cached through the camera's player slot (`cacheLightInfo`), which in split screen may be another player's. The cost of the refuge in hordes inside large buildings is not yet measured in the game's interpreter.

## What each zombie is doing, a ring that shows it, and a log of what ZedWatch decides (twenty-seventh round)

**From the user's own game.** Playing it, the user saw ZedWatch get up from resting again and again to go after zombies that were not chasing, take zombies for pursuers because it could see them, draw a mason's chisel or a screwdriver over a wood axe, an axe and a hatchet, and tell only "one behind" of where they were; and there was no way to see why it did what it did.

**What each zombie is doing.** Each zombie's activity is read from the engine (`Threat.activity`): attacking; chasing (its target is the survivor and it sees it, knows where it is, `IsoZombie.isTargetLocationKnown`, or follows a path to it); searching (it lost the survivor: walking to where it last knew it, `isMoving`, or standing there); coming to a noise the survivor made; closing in (simulated by another client: closing from near enough, or on a course through the survivor's reach, on the same floor, as its target may not be replicated); elsewhere (another target, or a sound nobody made); idle. One standing where it lost the survivor is no pursuer; one this client runs that no longer has the survivor for its target is forgotten at once rather than gone after for the rest of the memory span. Resting gets up only for a zombie coming at the survivor within the planner's horizon, or one not after it that could see it, its line clear; the reviews turned down both a margin of a couple of seconds (it stood too late) and no horizon at all (it stood for a shambler a minute off). Fight back (never, only when cornered, winnable fights, clear the area) was already the user's choice of how ready ZedWatch is to fight.

**The ring and the log.** Arrows around the survivor point at the zombies near it, on screen or not, each a colour and a shape for what the most pressing of them is doing (solid coming at it, outline searching, dotted coming to a noise, a small mark not after it but near enough to see it), larger the sooner it could arrive, numbered with how many are after the survivor that way; the status line says what they are doing. Every line ZedWatch logs goes to `Zomboid/Lua/ZedWatch/decisions.log` too (on by default, capped for a session): each zombie's activity as it changes, every plan with what it weighed, the weapon it equipped and why, each change of tactic and why, resting and getting up.

**Reviewed and measured.** Sonnet 5.5 and GPT-6.2-sol reviewed it twice; their findings are mended (a paused pursuer with its path live is still after the survivor; a remote zombie on another floor is not closing in; one lunging at another player is not coming; the ring draws in each split-screen pane's own coordinates and stays inside it; the log counts only what it wrote). Unit tests pass in the game's interpreter; the arena survives 488 of 560 rounds, its record, with the same bites and kills.

**Left.** A lab with two clients to show whether the server replicates a remote zombie's target (until then, closing in from near enough counts, as before); how often an engaged zombie that has lost the survivor stands and moves again in real play; the log file across sessions (it appends).
