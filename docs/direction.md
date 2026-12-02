# ZedWatch direction

This document says where ZedWatch is going and why, from the concepts down. It governs what work is taken up: [design](design.md) describes what exists, [verification](verification.md) what has been shown, and this what is built next and what is no longer built.

## Why it was written

Eleven rounds of work went the same way: play, find a loss, read its trace, mend what caused it, play again. That built a sound base and then stopped paying. Every loss left in the last full game run (road hordes, the rope down, two fast shamblers over a fence, the wave in town) is a decision about whether to fight, where to run, whether to hide or climb, and each of those is made by a typed threshold. Mending them one at a time means moving thresholds, with a ten-minute game round as the only judge. The last three changes of the eleventh round were exactly that, were never played, and have been taken back out.

## The tree of choices

Each level is a question every design of this kind answers, knowingly or not, with the options there are and the one taken.

**1. What is it for?** Keeping the survivor untouched, winning fights, or only advising. Until now only the first was ever stated, and plans were ranked by how they come out under the worst luck measured, so the survivor leaves whenever the worst case could lose: it kills 423 of 920 zombies in the arena's recorded rounds. *Taken:* one stated objective. Never be bitten (in real play a bite is the character's end), and within that, remove what threatens the survivor soonest at the least cost in endurance and time. The first is a condition every plan must meet, the second is what plans are ranked by.

**2. Where do decisions come from?**

| Option | Verdict |
|---|---|
| Typed rules and thresholds | Rigid; what the strategic layer is today, and where every remaining loss is |
| Look-ahead in a model of the game | Works: close combat is decided so, and loses no recorded arena round to a bite. Costs time in the game's slow interpreter |
| A policy learned offline and shipped as numbers | Needs a fast world to learn in, which is the same model; opaque, and a weapon or game update it never saw is outside it. Useful only as a part (below) |
| Copying the best players | No recordings exist, and copying cannot exceed them |
| The game itself as the look-ahead | A client cannot fork the game's state, and a session runs in real time |
| Help from outside the game at run time | A Workshop mod has no way out, and no time for it |

*Taken:* look-ahead in the model, for every decision and not only the last two seconds.

**3. Where does the model come from?** Typed by hand, learned whole from play, or its structure read from the game's code and files with its numbers measured from traces. *Taken:* the last, as now (`zw-lab facts`, `zw-lab calibrate`). It is the one way that follows a game update on command and takes any modded weapon.

**4. How is luck treated?** Every uncertain value at its worst at once (today), the average, or draws from what was measured. Worst-at-once is right as a test of safety and wrong as a ranking: it has no way to prefer the plan that usually kills over the one that usually runs. *Taken:* safe under the worst, chosen by the likely. An option is safe when the doom profile leaves the survivor unbitten in it; a fight is also safe while it leaves a way out that the worst cannot cut before the next decision, since close combat plays every single move under the worst itself. Among safe options the one that does best under the normal profile is taken. This changes how plans are ranked, not what counts as safe.

**5. How many deciders?** Two today: thresholds decide whether and where (`Combat.viable`, `Tactics.shelterViable`, `Climb.judge`, the planner's typed weights), look-ahead decides how. The seam between them is where the survivor is boxed in, refuses a rope and runs from a fight it would win. *Taken:* one planner at several grains. Fighting on, breaking out along a way, sheltering in a building and climbing are options played out in the same model over the next ten to thirty seconds at a coarse grain, the first two seconds at today's fine one, and ranked by the one objective.

**6. Where do ZedWatch's own numbers come from?** Typed and moved by hand, or found by search. *Taken:* found. What weights remain once the thresholds are gone are produced offline over thousands of rounds and checked in as a generated file, as the game's facts and the measurements are (`zw-lab tune`, grown up).

**7. How is it known to be right?** Today close combat is judged in the arena (open ground, a handful of zombies) and everything else only in the game, one round in ten minutes, where a single round says little. *Taken:* three measures, none of which is reading traces by hand.
- A fast world with ground in it: the arena gets walls, fences, doors, buildings and crowds through the interface `Route` already reads, and the lab's losses become arena scenarios.
- Conformance: the lab's traces are replayed through the model, which reports what share of what happened it foretold, by kind. Fidelity work goes where that share is low and a decision hung on it, and nowhere else.
- A scoreboard: the objective as numbers for every scenario (bites, threats removed, seconds, endurance), with a player's own play of the same scenarios beside it. "Better than any player" is otherwise not a claim that can be checked.

**8. How is the work done?** One loss at a time, or measures first and then the decider. *Taken:* measures first.

## What winning is

An encounter is won when it is over and the survivor was never bitten. It is over when nothing is after the survivor any more: every zombie that came is dead, or none of those left is after it or could see it, and none has been for as long as the game's zombies remember it out of sight (the sandbox's Memory: 26 s long, 16.7 s normal, 10.4 s short, half a second with none; past it `IsoZombie.updateInternal` drops the target). That span is the game's, not a number chosen here: a zombie that has gone it without sight of the survivor has dropped it and is no pursuer, and one that finds it again after that begins a new encounter. Holding out untouched while still hunted is not winning, and neither is a safe place they still know of: shut in a room with zombies at the door, or up on a roof they can see, they are still after the survivor. Within winning, the objective above ranks: the threat removed soonest, killed or left behind for good, at the least cost.

Each measure judges it as far as it can see it:

- The lab: a round is won "cleared" when, with no waves to come, no zombie is left within 60 tiles, or "got clear" when none within 60 has the survivor for its target or could see it (on its floor, within the game's view distance, its line clear: the worst case of its sight's roll) for the sandbox's memory span. A survival round passes only won; one untouched but still hunted at its end is "held out". After the start the lab sets on the survivor only zombies that could see it, as the worst of their sight's roll; one that has lost it is left to the game.
- The planner: what it removes is what it kills. Its hide and shelter plays also track a pursuer's sightings, footsteps and last-known destination. A pursuer can keep tracking through a break in line of sight until its bonus sightings and memory run out. Outside those plays, pursuit loss is estimated from separation at the survivor's continuing pace; up a rope or behind a fence they cannot cross, zombies that still see the survivor are still after it, and it counts them so (the lab's tie-rope round, p41: up its rope with three shamblers below hunting it to the end).
- The arena: its worst world never loses the survivor, so a round there is won only by clearing it or holding out to its end.
- Score: an encounter ends when Threat has nobody engaged, which is when the game's own memory has run out on every one of them or they are dead.

## The path

One model, one objective, one planner; its numbers generated; its model held to the game by measurement.

Kept as it is: the facts and calibration pipeline, `Rules`, `Sim`, `Brain`'s search, `Route`, `Sense`, `Motor`, the lab.

Replaced by the planner's options and deleted: the fight verdict's queue test and its shares, `Combat.position`, the shelter limit, the climb's margins, the escape planner's typed weights, the gait's typed horizons.

## Order of work

1. **Measure.** The scoreboard in arena and lab. The arena run outside the game's interpreter for speed, with the interpreter kept as the gate. Ground and crowds in the arena's world, and scenarios for the yard, the road horde, the rope upstairs, the pair over a fence and the wave in town. Conformance replay.
2. **Decide.** The options as rollouts, safe under doom and ranked under normal, within a time budget per frame. The threshold layer deleted when the planner matches or beats it.
3. **Generate.** The remaining weights from offline search; an evaluator for where a rollout stops, if the time budget asks for one.
4. **Prove.** The whole lab suite, and the player's baseline.

## Rules of work

- A loss is put down to one of four things before anything is changed: the model is wrong, the objective is wrong, the search did not look at the right option or far enough, or the lab staged it wrongly. It is mended there.
- No threshold is moved to mend a loss.
- A change to how the survivor decides is judged on the scoreboard over many rounds in the fast world, and then in the game.

## Where it stands

Built, in the order of the plan:

- **Decide.** The coarse world every option is played in (`Rollout`), the one planner over it (`Planner.decide`), and both the game (`Tactics`) and the arena driven by it. Fighting, walking out to meet, backing off, leaving along a way at a gait, ropes, ladders, windows and shut doors are options of the one planner. Deleted with it: the fight verdict and its shares, `Combat.position`, the verdict's hysteresis, the shelter limit, the climb's margins, the hunt's radii, the escape planner's typed weights, the gait's horizons.
- **Measure.** The arena has ground (`tests/arena/Ground.lua`: walls, tall and low fences, gates, trees, drawn as text; zombies walk round what they cannot cross, the survivor climbs as the game does) and crowds, with the game catalog's hard cases as scenarios (the fenced yard, the road horde, the crossroads in town). It prints the objective as numbers, and runs under LuaJIT in a minute for working turns (`arena --fast`). `zw-lab conform` holds a run out, makes the model's ranges from all the others and says, kind by kind, whether the run stayed inside them. The mod tallies every encounter of a session, the player's own and ZedWatch's, by the same objective (`Score`: hits, kills, minutes), one line in the log as each ends: the column "better than any player" is checked against.
- **Generate.** `zw-lab tune --fast --write` searches close combat's weights over arena rounds and writes what holds on rounds it never played into `Tuned.lua`, a generated file like the facts and the measurements.
- `zw-lab refresh` brings everything the mod knows of the game up to date and proves it again in one command.

Not built: floors in the arena (the rope upstairs is played only in the game); conformance of whole plays (what `conform` checks is the measured kinds, one by one, not yet a fight replayed move by move through the model).

Known gaps in the model, to be mended there and nowhere else:

- In the game's whole catalog the planner has passed 45 and 49 of 58 where the rules before it passed 50 ([verification](verification.md)); one round of a scenario says little, and what repeated has been mended. Fights backed off from too long, until a round is over, still end a kill short now and then (`fight-fence-fast`, `normal-trio`).
- Two sprinters at once are not fought: with one in play the survivor leaves while it can, and where it cannot it is bitten (one arena round of the road horde in ten). What the coarse play makes of blows struck against them is not trusted, and making it trustworthy is the way to fights it now declines.
- A tall fence the pursuers cannot climb holds them back for their way round it (`Route.zombieWorld`), and cuts them off for good only where the flood (12 tiles) finds no way round.
- What a play foretells of a fight's kills wavers from plan to plan, and fights that are won end a kill short of what the round asks.
- How long a building holds is its weakest door's or window's time against all the pursuers at once (`Rules.doorHolds`, `windowHolds`); when they come, one after another, is not counted, nor the ground floor's entries while the survivor is upstairs.
- Outside the AWARE hide decision, an idle zombie still comes after the notice delay at the worst. While hiding, doom allows a same-floor watcher to approach from the start, including one that could wander into sight. Normal starts pursuit on sight, footsteps or contact. Both plays continue through arrival. Cross-floor sight contributes exposure. The hide forecast has no route through stairs.
- Zombies do not open doors, and a room the survivor is shut in holds them as its weakest door does (`Sense.shutIn`, `Rules.shutHolds`). Tying a rope there is the planner's (an offer played like a climb), staying is safe only while a way out stays open past the next decision, and an upper window is a drop whose landing the engine's formula prices. How fast zombies come through a broken door is the engine's body widths at their pace, not a traced passage; what a following zombie does at an upper window (it climbs out and falls) is counted only as its time to the window and through it.
- Something to throw is played where it removes more than anything else safe: explosives by their blast. What its noise calls in (a pipe bomb is heard 50 tiles round) is beyond the play, though a fight's blows and a window broken are heard as the engine has them (Rollout); a zombie heading to a sound is played coming to the survivor itself, not to the sound's scattered square, and a door forced or a car started is not yet played. Fire kills a zombie only after minutes, so a molotov is never worth a throw; smoke and noise makers are not played at all, since neither stops a zombie that is after the survivor. Placed traps (sensor, timer, remote) are not used.
- A pursuit forecast begins with the client’s target-location-known flag and available path goal. The private remaining bonus and memory timers are estimated. It plays the approach to the last-known square, ordinary and forced sightings and audible footsteps through the wait. The lab judges actual loss of pursuit across the sandbox memory span. Interior routes are confined to the shelter, and zombie approaches use the coarse world’s straight-line movement and entry delays.
- The coarse world takes a one-on-one exchange as won (close combat plays it move by move under the worst, and the arena's worst world has not shown it lost but in one arrangement of a crawler at the feet, recorded as an open target).

## What is known and what is not

Measured for this document: the decision code and the arena run unchanged under LuaJIT, all 300 recorded rounds in about a minute on one core against some eight in the game's interpreter. That is the working loop; the game's interpreter stays the judge (`zw-lab arena`), since the two differ in how they order equals (a sort's ties), which a few rounds turn on.

Not known: what a plan costs in a player's game with a horde in sight (in the arena's fights a think step, plan included, takes a few milliseconds in the game's interpreter), and how coarse a crowd can be played and still foretell where a horde closes.
