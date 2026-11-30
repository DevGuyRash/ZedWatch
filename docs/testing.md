# Testing ZedWatch

ZedWatch is tested the way it is used: inside a real Project Zomboid multiplayer game. The Rust lab (`lab/`, binary `zw-lab`) starts a loopback dedicated server and a headless game client, then stages scenarios and scores them. Between the game and the unit tests, the arena plays whole fights in a hermetic model of the engine's combat under worst-case rules, many rounds in a minute. Pure-module unit tests run in the game's own Kahlua interpreter and cover decision boundaries that live runs cannot enumerate.

## Requirements

- Linux with a local Project Zomboid Build 42 install (found automatically in the default Steam library, or set `PZ_GAME_DIR` / `--game`).
- `Xvfb` and `xdotool` for the private display, and a JDK (`javac`) for the Kahlua runner.
- Two CPU cores and one JVM at a time are all the lab takes: its tools (the arena, the tuner, the unit tests, the facts probe) and a game session's pair of server and client are pinned to two cores (`game::TOOL_CORES`, or those `ZEDWATCH_CORES` names, where something else is busy there), with a single-threaded collector; the client's window is small and drawn by one thread, so the pair still runs at some 34 frames a second. Run one of them at a time: a starved run's timings are the machine's. The arena in the game's interpreter plays on as many workers as those cores, in one JVM whose heap is kept to a gigabyte: each worker an interpreter of its own on a thread of its own, each scenario played by whichever worker is free (`KahluaRunner`'s `claim`), and the lab adds up their totals into the one scoreboard; every round is seeded, so which worker plays it changes nothing. Its per-scenario lines then come in the order the scenarios finish.
- You must have accepted the game's terms in your own game once. The lab copies that recorded acceptance into its disposable cache and never accepts terms itself.

Nothing touches your personal game, saves or mod selection. Every session gets fresh server and client caches under the evidence directory (keep it under `.lab/`, which Git ignores), a private X display, free loopback ports and a random admin password.

## Commands

```sh
# Package exactly what ships (Workshop layout under dist/ZedWatch/Contents/mods/ZedWatch)
cargo run -p zedwatch-lab --bin zw-lab -- build

# Unit tests in the game's Kahlua interpreter
cargo run -p zedwatch-lab --bin zw-lab -- unit

# The facts taken from the game's own files and code (weapon-type animations, zombie bites,
# paces, leans and poses, the combat configuration, the formulas' constants, every melee weapon)
cargo run -p zedwatch-lab --bin zw-lab -- facts --check
cargo run -p zedwatch-lab --bin zw-lab -- facts

# The facts measured in game, from the combat traces of the scenario runs under .lab/
cargo run -p zedwatch-lab --bin zw-lab -- calibrate --check
cargo run -p zedwatch-lab --bin zw-lab -- calibrate

# After re-reading engine code a game update changed (facts names it), accept its fingerprint
cargo run -p zedwatch-lab --bin zw-lab -- facts --accept-engine

# Search ZedWatch's own decision constants for values that survive more arena rounds
cargo run -p zedwatch-lab --bin zw-lab -- tune --evidence .lab/tune-1

# After a game update or with new traces: facts read anew, measured anew, then the unit tests and the arena
cargo run -p zedwatch-lab --bin zw-lab -- refresh

# Is the model right about a run it was not made from? (the newest under .lab/, or --all, or --evidence DIR)
cargo run -p zedwatch-lab --bin zw-lab -- conform

# The game's own moments again in the arena: every snapshot of a run (ZedWatch's start of control, then every ten s)
# played for twenty seconds, and what came of it in the game set beside what came of it in the arena
cargo run -p zedwatch-lab --bin zw-lab -- replay --evidence .lab/p14

# The arena under LuaJIT: a minute instead of ten, for working turns (the game's interpreter stays the judge)
cargo run -p zedwatch-lab --bin zw-lab -- arena --fast

# Search close combat's weights and write what holds on unseen rounds into Tuned.lua (generated)
cargo run -p zedwatch-lab --bin zw-lab -- tune --evidence .lab/tune-2 --fast --write

# The doomsday arena: whole fights in the hermetic Sim world, no game needed beyond its interpreter
cargo run -p zedwatch-lab --bin zw-lab -- arena
cargo run -p zedwatch-lab --bin zw-lab -- arena fast-ring --round 3 --rounds 1 --explain
cargo run -p zedwatch-lab --bin zw-lab -- arena --weapon Katana
cargo run -p zedwatch-lab --bin zw-lab -- arena --weapons knife
cargo run -p zedwatch-lab --bin zw-lab -- arena --hunt 20

# The scenario suite (one round), or a subset, or several randomised rounds
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/run-1
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/run-2 --only horde --only sprinter
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/run-3 --rounds 3
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/run-4 --start-round 2 --only horde   # one rotated pass
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/x --list

# An interactive session for exploration, plus one-off fixture commands
cargo run -p zedwatch-lab --bin zw-lab -- session --evidence .lab/explore
cargo run -p zedwatch-lab --bin zw-lab -- send --evidence .lab/explore client "zw dump"
cargo run -p zedwatch-lab --bin zw-lab -- send --evidence .lab/explore server "spawn 12 0 5 fast 2"
cargo run -p zedwatch-lab --bin zw-lab -- stop --evidence .lab/explore
```

A scenario run writes `report.md` and `report.json` into the evidence directory after every scenario, so partial runs still leave results. After a game update, three steps bring every value ZedWatch takes from the game up to date without editing any: `zw-lab facts` re-reads the animation sets, the item scripts and, by running the game's own code in its JVM (`tools/FactsProbe.java`), the combat configuration; a scenario run in the updated game records fresh combat traces; and `zw-lab calibrate` turns the traces into `Measured.lua` (the reactions', knock-downs' and recoils' durations, how far blows and shoves move a zombie, how fast lunges go of their animation's pace, how soon the survivor gets under way and turns back, how soon it bumps a zombie at hand, for how long, how fast it goes on and how long the zombie is out, how near a zombie starts its bite, how late after its clips a climbing one lies down and stands up (one within six tiles, seen from the start of its climb: farther off its clips ran up to twice as late), how late a blow lands and how long a swing holds the survivor, how fast the survivor's look closes on a new facing during a strike and standing idle, how long after it starts a bite is seen to hurt, what kills take of the damage the formula expects, and a tally of how the guard held for every bite that got through), leaving out any run whose game ran under 15 frames a second (the machine busy elsewhere), and any ten seconds of a run that did, since their timings are the machine's. The lab's client draws as little as the game lets it (`LOW_GRAPHICS` in `lab/src/session.rs`: no blood, puddles, skybox, reflections or corpse shadows, low water, the smallest textures, the UI drawn ten times a second), each option at the cheap end of the range the game's own code gives it; what bears on what the game does (the frame rate, the lighting's updates, physics, ragdolls, zombie updates) stays the game's. With `ZEDWATCH_GL=software` the client is drawn by Mesa's software renderer (llvmpipe) on the lab's own two cores instead of the graphics card, which leaves the card to the owner's own game; it costs those two cores, and its frame rate is still to be measured against the card's. Run scenarios on an otherwise quiet machine: ten arena processes beside one stopped the game for 7 to 19 s at a time (the first run m24, thrown away). The rest is read live in game: the weapon from the item, the character, the engine's damage multipliers and its own combat speed, a zombie's health, walk type, clothes, the blows it has taken and how it lies, the sandbox's rules and the player's options that bear on a fight, where the survivor looks and whether a strike's guard is up, whether a blow can pass, the melee delay, and what the survivor's own blows do of what is expected of them as they happen. Engine code that values were read from by hand (the bite reach, the lunge, the guard, the damage functions) is fingerprinted in `lab/engine-fingerprints.txt`: when an update changes one, `zw-lab facts` stops and names it with what depends on it, and `--accept-engine` takes the new fingerprint once that code has been re-read. In game, Fight checks the engine's own combat speed against Rules' formula every ten seconds of fighting at most and logs any drift. ZedWatch's own decision log, enabled by the lab with `zw opt debug true`, goes to `client-cache/console.txt` as `[ZedWatch] debug ...` lines.

## Replays

While ZedWatch has control, the lab's client writes a snapshot of the moment (`ZWLAB SNAP`): when it takes control and every ten seconds after, the survivor's place, look, character, weapon and endurance, every zombie on its floor within twelve tiles (where, its walk, its health, whether it is after the survivor), and the ground about it as the planner reads it (each square open, a tree's or not to be walked on, and what lies between it and its neighbours east and south: a wall, a tall fence, or a step that takes time). `zw-lab replay` makes each snapshot an arena scenario on that ground (`tests/arena/Ground.lua` draws it), plays it six rounds under the usual case for twenty seconds, and writes `replays.md` beside the run: for each snapshot, the hits and kills the game had over those twenty seconds against the rounds bitten and the kills in the arena. Where the game took a hit the arena did not foresee, the model is kinder than the game, and that is where it is to be mended.

A run records the mod's code it was played on (`session.json`: `code`), and `replays.md` says at its head whether the replay plays that same code: on other code, what the arena does differently may be the decisions changed since, not the model. What a snapshot leaves out: zombies on other floors, doors open or shut beyond what the ground's steps show, zombies down or reeling at that moment (they are played as standing), and those that arrive later in waves.

## The arena

The arena (`tests/arena`, never shipped) runs whole fights in the Sim world with ZedWatch's own decision code in the loop, exactly as the controller drives it: Threat assesses what Sim shows every 0.2 s think step, the planner decides every 0.6 s what to do (a fight, or a way out at a gait: every option played forward), Brain fights the fights and strikes on the way out, and the frame reflex acts in between. Its last lines are the scoreboard, the objective as numbers: rounds with a bite, and zombies killed of those that came. For quick turns while working, the same arena runs under LuaJIT in about a minute instead of ten (the game's interpreter stays the judge: the two order a sort's equals differently, and a few rounds turn on that). Brain plans with the doom rules, and the world runs under them too, with seeded dice and every action answered up to 0.05 s late beyond the engine's own latency. What is tested is whether worst-case plans survive a world that is no kinder.

The doomsday scenarios come first: a sprinter behind the survivor's back, a fast pincer against a weak and tired survivor with a bat, a tight file of shamblers, a crawler underfoot, a ring of six fast shamblers, bare hands against a fast shambler, an exhausted survivor against three, a sprinter pair from opposite sides, shamblers coming in through a window every few seconds, zombies coming over a low fence one after the other and side by side, a minute of zombies from every side, fighting switched off, and a shambler that stops two tiles off to find its way round and comes on from a new side, alone and with a fast one behind (a zombie spec's `pause`, as in run m6), a shambler two tiles behind that never notices the survivor, which must kill it (run m18), a crawler at hand attacking over and over while a shambler comes (the stun-lock of run m4, with the attack clock measured in game), two crawlers closing from two sides, as in the lab's `fight-crawlers`, one of which must be killed, and four stand-offs (a shambler, one that never moves, a crawler, and a shambler with a fast one about) that must be killed where they stand. Zombies have the health the engine gives them under the random toughness of the Apocalypse and Outbreak presets and the lab's server (0.5-3.8), each its own lunge, and blows hit one zombie, as with the sandbox's `MultiHitZombies` off (its default). Fairer cases close the list, to check that what survives the worst case also does well when luck is fair or kind: the same crawler scene in normal luck, where the survivor must kill one of the two, a lone shambler, the lab's own fights (three shamblers from one side, two fast ones, a crawler, a shambler and a fast one from three sides, one of each kind from four) and six of three kinds strung out from several sides, every one or most of which must be killed, all in normal luck, and a veteran against two shamblers (good luck). Under normal luck every zombie has a walk type of its own class, and so its own pace, lunge and lean, as in the game (under doom its class's fastest), and the engine's critical blows are rolled (`Rules.critChance`), which knock a zombie down; plans count on neither. The lab's fights are there because doom hides a survivor that keeps out of what it wins in the game: before they were added, the survivor backed away from three shamblers of one pace for as long as they came, and nothing said so.

Each scenario is played ten times by default (`--rounds N` for another count, `--round K` to start from round K). Round 0 is the scenario as written; later rounds reseed the dice, turn the whole scene by up to 20 degrees, and move each zombie up to a tenth nearer or farther and 0.3 tiles aside (a fence or a window, and the zombies behind it, stay where they are). A decision path is chaotic enough that one arrangement can be survived by luck of timing, so changes are judged by survival over many rounds, not one. Each scenario's line reports rounds survived, bites (and the first), kills, falls, bumps, decision time (mean, 95th percentile and worst, in milliseconds), the rounds lost, and a fingerprint of the survivor's paths. The fingerprint is the same whether a scenario runs alone or with the others; a difference means the arena is no longer hermetic. `--trace` prints every decision and bite, `--steps` also every step with a zombie within two tiles, and `--explain` every decision's leading candidates and what their scores are made of. Every fight must leave the shared modules as it found them: their constants, weights, profiles and the game facts are written out before the run and checked after every round, and a fight that changed any of it stops the run, naming the value. Fighters use any weapon in the game: the arena's `weapons.lua` holds every melee weapon's script values, generated by `zw-lab facts`. `--weapon <script name>` fights every armed scenario with that weapon, and `--weapons` sweeps one weapon of each class (the same type, reach, least reach, cone, hit count, speed and blows to kill) through the weapon checks (a shambler file, a crawler underfoot, a sprinter pair, a window breach and a lone shambler), two rounds each by default, and reports each class and type.

The hunt (`--hunt N`) is the adversary: it plays N rounds past the recorded ten for every doomsday scenario and keeps each arrangement it loses in `tests/arena/hunted.lua`. Every ratchet run plays the hunted rounds too. They are open targets until a change survives one; mark it survived then, and losing it again fails the arena.

Ten rounds from round 0 act as a ratchet: the command fails when a scenario survives fewer of them than `tests/arena/baseline.lua` records, and names any that survives more, so the record can be raised with the change that earned it. Any other selection, such as replaying one lost round, fails on any round not survived.

## Tuning

`zw-lab tune` searches ZedWatch's own decision constants, the ones `tests/arena/tunable.lua` lists (close combat's weights, when it starts, the reflex's distances; the planner has none: it plays its options out), never the game's facts, which `tunable.lua` refuses. Each pass tries every listed constant a step either way (a weight times or over 1.3), plays each candidate on rounds past the arena's recorded ten (`--train-first`, `--train-rounds`), one process at a time at the lowest CPU priority (`--workers` for more), and keeps the best move if it survives `--margin` more rounds than the incumbent. The values found are then played against the starting ones on rounds the search never saw: the recorded ten, a further block (`--valid-first`, `--valid-rounds`) and every hunted arrangement not yet survived. It saves every candidate's score to `scores.tsv` as it finishes and rewrites `report.md` after each pass, so an interrupted search continues with `--resume` and plays only what is not yet scored. It changes no source: a change is applied by hand, the arena's record measured again, and the game lab run before it is trusted.

## How a session works

1. The server runs `zombie.network.GameServer -nosteam` with ZedWatch and two development-only fixture mods. The sandbox has a zero natural population, so every zombie in a scenario is placed deliberately. Infection is off, so damage, not a slow death, measures failure. The day starts at 9 AM.
2. The client runs `MainScreenState -nosteam` on Xvfb. The client fixture joins the server, clicks through character creation through the screens' own handlers, and holds the "click to start" press for longer than one software-rendered frame.
3. Commands travel through sequence-numbered files in each cache's `Lua/` folder. Acknowledgements are read from the game's own `console.txt` (client) and `server-console.txt` (server); redirected stdout is block-buffered and arrives late. The game starts its console log anew once it has grown to some megabytes: the lab then reads the new one from its start, and an acknowledgement the old one ended with from the client's own output.
4. The server fixture spawns zombies with an exact speed class relative to the player, on open squares (one made in a tree's square stands in it), with the health the engine would give them under the server's toughness. It heals the player and sets endurance, because body damage and endurance are server-authoritative. It also creates the lab's weapons, bags and planks, because inventories are too; the client then equips or wears them with vanilla actions. The client fixture teleports, puts zombies on alert (through the engine's own `IsoZombie:spotted`, their target and a path to it; hunts repeat it every 8 s), starts stationary activities ZedWatch has never heard of, adds weight, raises the game's `OnWeaponSwing` event to look like a fighter, and respawns after a death.
5. A **hit** is a new wound or a sudden health drop while a zombie within 2.5 tiles is biting, or within a second after (all 68 traced ones came in the frame of a bite). Other wounds are logged as `SCRATCH`: Build 42 injures survivors who move through trees and bushes, and the lab does not count that as zombie damage, whoever is near. Bleeding from earlier wounds counts as neither.
6. Key scenarios press real keys on the private display with `xdotool` (`w` for movement, `Insert` for the ZedWatch key), so the controller's reclaim logic sees genuine input.

## Scenario suite

`zw-lab scenario --list` prints the catalog. It covers open ground, town streets, starting indoors, the end of a fenced yard whose way out leads past the zombies (`yard-fast`: over its tall fence, or not at all) and woods, with shamblers, fast shamblers, sprinters and crawlers alone or in crowds of up to 40. It also covers zombies already three tiles away, unaware zombies that should never notice the survivor, over-encumbrance with a backpack, an exhausted survivor against sprinters, and automatic takeover while busy, sitting or away from the keyboard. Later rounds rotate every spawn pattern by a deterministic per-round angle, so each round meets a different layout.

Fight scenarios give the survivor a weapon (or none) and require kills as well as survival:
- a lone shambler with an axe, and with bare hands (shove it down, stomp it);
- three shamblers against a baseball bat;
- two fast shamblers against an axe;
- crawlers against a crowbar;
- a crawler, a shambler and a fast shambler from three sides, against an axe;
- at a low fence that zombies come over: three shamblers against an axe, two fast ones against a baseball bat.

Wave scenarios last five minutes, in a field, at a house, in the woods and in town. Ten reinforcement waves of three zombies arrive from a new side every 25 seconds, alternating shamblers and fast shamblers. Climb scenarios use a two-storey house in town and a railroad car with a ladder. The lab hangs a sheet rope from the house's upstairs window on the server, which first opens the window, since a rope goes only on an open window. The four scenarios are a rope up from the ground, the ladder onto the car's roof, a rope down from upstairs, and tying a rope. The last starts with sheet ropes, a hammer and nails, because that window has nothing to tie to. Crawlers are mixed into the horde, town, forest, indoor and wave scenarios, and into a three-type fight.

**All four kinds at once.** These scenarios mix shamblers, fast shamblers, sprinters and crawlers:
- `fight-all-four`: one of each kind with an axe, all four kills required;
- `mix-all-field`, `mix-all-town`, `mix-all-forest` and `mix-all-house`: escapes with bare hands, a crowbar, a bat and an axe;
- `horde-all-four` (150 zombies) and `horde-all-four-xl` (250);
- the wave runs, where every third wave adds a crawler and every fourth a sprinter.

**Road hordes** (`road-fenced`, `road-open`, `road-forest`, `road-cornfield`) put the survivor on a real straight road found by a terrain survey of the map: fenced on both sides, open fields on both sides, woods on both sides, or a corn field on one side. Groups start up-road, down-road and in the fields. Then eleven ever larger waves arrive from up-road, down-road and both sides over four minutes, about 117 zombies of all four kinds, with an axe and three bandages.

`rest-recovers` starts exhausted with nothing near and requires the survivor to sit down and recover. `encumbered-no-bag` requires holding the heaviest loose item in a free hand.

A fight requires kills of every zombie it set up. Several zombies created in the same server tick do not always replicate, so the lab spawns one zombie per command, waits until the client has seen them all, spawns again (up to four times) when it has not, and plays a round whose staging failed again (up to three times).

A run passes only if the survivor takes no zombie damage, does not die, and ZedWatch actually took control. A survival run in which no zombie ever came within 30 tiles counts as a lab error, not a pass. Three runs check control handover instead: a brief movement tap must leave ZedWatch in control, a held movement key must hand control back, and the ZedWatch key must take control. One run checks the opposite of survival: while the player is fighting, ZedWatch must not take control at all.

## What the lab cannot show

The lab drives one client on Linux at about 25 fps in software rendering. It does not establish behavior on Windows or macOS, at other frame rates, with other mods, or for every map location and server configuration. Aiming is not injected: the engine reads it from the input device, so the fight check uses swing events. Vehicles are out of scope.
