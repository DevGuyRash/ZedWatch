# ZedWatch

ZedWatch is a survival autopilot for Project Zomboid Build 42. It watches every zombie around you and steps in when you are stuck in a stationary task, sitting, asleep or away from the keyboard. It fights the fights it can win, one zombie at a time, and gets you clear of the ones it cannot, using only as much speed as the situation needs. It is client Lua only: no server code, no server commands, no other mods required.

## What it does

- **Reads each zombie.** Speed class comes from the game's own walk type (sprinter, fast shambler, shambler, crawler). Each zombie counts as a pursuer when it targets you or can see you; for zombies simulated by another player's game, closing in also counts. A zombie stays a pursuer for a while after losing sight of you, because zombies walk to the last place they saw you. Pursuers one floor up or down count too, with a detour for the stairs.
- **Moves only as fast as it must.** For every gait it estimates how long the most dangerous pursuer needs to close the gap, then picks the slowest gait that still keeps a safe margin. Shamblers get a walk. Fast shamblers get a walk while the gap holds. Sprinters get a jog while far away and a sprint only when the gap is closing. Endurance is budgeted: below your chosen reserve it sprints only when a jog would let a zombie reach you within two seconds. Running speeds and zombie speeds are re-measured while you play, so traits, injuries, encumbrance and sandbox settings are reflected automatically.
- **Plans where to go, not just away.** Each escape destination is scored on whether any zombie, including ones that have not noticed you, could cut the route off before you pass. It also weighs how crowded the destination is, whether it is a dead end, whether it is still inside a closing ring, how much forest drag lies on the way, and whether pursuers, and the spot where they last saw you, can see it. It does not walk into idle clusters. When a ring forms it heads through the gap at a jog before the ring closes. It avoids going deeper into woods unless the cover is worth more than the drag.
- **Uses the world.** On open ground it steers directly, reacting the same frame. Around obstacles it uses the game's own path finder, which opens doors, vaults fences and climbs open windows. ZedWatch closes doors behind you when a pursuer is following but not yet in the doorway. When a window is the best way out, it opens it, or breaks it if it is locked, clears the glass when there is time, and climbs through. If a zombie is about to reach you, it climbs through broken glass without clearing it (optional). If it gets boxed into a fenced yard, it vaults the fence or climbs the wall on the side away from the zombies.
- **Climbs out of reach.** Zombies never climb sheet ropes or ladders. When a crowd is after you, ZedWatch takes a rope or ladder within ten tiles if it can be off the ground before any zombie arrives: up a rope to an upstairs window, up a ladder onto a roof, or down a rope by climbing out of its window. Each climb is timed and its fall risk computed with the game's own formulas (strength, fitness, nimbleness, tiredness, load, pain, weight and traits). In Build 42 a one-floor rope climb is too short to roll a fall; long, slow climbs can, and ladders never do. Upstairs with sheet ropes or rope in your pack (and a hammer and nails when the window has nothing to tie to), it opens a window, ties its own escape rope and climbs down. Once up, it treats the floor as a refuge, because zombies below cannot follow by climbing.
- **Shelters.** Inside a building that pursuers have not entered, it closes and locks the doors from inside and waits where no pursuer can see. If they break in, it leaves on the far side. In multiplayer it prefers a safehouse you are allowed in.
- **Stays hidden.** With zombies nearby that have not noticed you, it slips out of their sight while sneaking, or keeps still and low when they cannot see you.
- **Lightens the load.** When you are over-encumbered and there is time (nobody pursuing, or contact more than ten seconds away with no ring forming), it moves the heaviest loose items you are not holding or wearing into worn bags. It uses vanilla transfers and the game's own capacity rules, packs only as many items as fit the time, and stops if a zombie gets within six seconds. With no room in bags, it holds the heaviest loose item in a free hand, where the game counts 30 % of its weight.
- **Keeps control until you take it back.** Once in control, it stands guard when things are calm and reacts again when they are not. Brief or accidental key presses do not cancel it. To take control back, press the ZedWatch key again, hold a movement key for a moment (1.5 s by default), or aim. Only a fresh press after it took over counts, so a key you were already holding when it stepped in does not hand control straight back. Gamepad players use automatic takeover and take control back with the stick or by aiming; the key binding is a keyboard key.
- **Fights back when the fight can be won.** It swings, shoves and stomps through the game's own attack, one zombie at a time. It commits to a move only when no second zombie can reach you before the move is done. A swing takes about a second. A shove is quicker and cancels a frontal bite while it plays, so a lone zombie that gets inside bite range is shoved off, even with fighting switched off. With two or more at arm's length, or a shove that did not push its zombie off, it breaks away instead of standing still to shove while the others bite. Below 75 % endurance it shoves a lone zombie over and finishes it on the floor rather than trading weakened swings. Downed zombies are finished with a blow on the floor, which does at least five times the damage, or a stomp with bare hands. When two zombies would arrive together, it steps back to split them. When a lone zombie is far off and nobody else could join in time, it walks out to meet it. Whether a crowd is beatable is a queue test: zombies arrive in order, and each must arrive after the previous ones are dealt with. Several sprinters at once, a closing ring or too little endurance mean leaving instead. Swing time and blows per kill are learned from your own fights, so skills, traits and weapon condition count. Tired blows are weaker (the game halves melee damage below 75 % endurance), and the plan accounts for that.
- **Rests, arms itself and bandages wounds.** With nothing close and endurance below 75 %, it sits on the ground, which recovers endurance five times faster than standing, and stands up as soon as anything approaches. When there is time, it equips the best melee weapon you carry and replaces a broken one. It also bandages the worst open wound with the best bandage you carry, bleeding first.
- **Moves without tripping.** It steers around zombies instead of brushing past them. It never sprints into a tree square, because the game always knocks a sprinting survivor over there. It vaults fences at a walk when a running vault could trip you, which happens when you are tired or loaded. It keeps out of reach of a zombie climbing in through a window, whose lunge can knock you down. If you do end up on the ground, it waits until you are up before acting.
- **Assists in fights instead of taking over.** While you fight, it only shows how many zombies are pursuing you, how many are behind you, whether you are nearly surrounded, and the safest direction. Optionally it pulls you out when you are nearly surrounded and either exhausted or swarmed.

## Use it

1. Subscribe on the Steam Workshop and enable **ZedWatch** for your save or server. Multiplayer servers must list ZedWatch in their mods like any client mod. It adds no server code.
2. Press **Insert** (rebindable) to let ZedWatch take over now. Press it again to take control back.
3. Under **Options > Mods > ZedWatch**, choose when it may take over by itself:
   - **Never (manual only)**
   - **Asleep or away**
   - **Busy, sitting or idle** (default)
   - **Any imminent danger**

   It never takes over while you drive.

**Fight back** chooses when it may fight: never (it still shoves off a zombie about to bite), only when cornered, when the fight is winnable (default), or to clear the area. Other settings cover resting, weapon swapping, the hold time for taking control back, whether aiming hands control back, sprinting and the endurance reserve, sneaking, doors, windows, emergency glass climbing, inventory packing, the status line and fight warnings.

## Limits

ZedWatch protects you from zombies only. Hunger, thirst, illness, fire, falls, other players and animals are outside its scope. It does not drive vehicles or use firearms. It cannot open locked doors without keys or move through barricades. Stomping, and blows on a downed zombie, need the game's "auto prone attack" option (on by default), because a mod cannot press the manual floor-attack key; without it, ZedWatch leaves downed zombies alone and does not fight bare-handed. Native path finding, sandbox rules and server settings still apply. A survivor can be cornered with no route out, for example when trapped in a closed room by a horde. ZedWatch then takes the least bad option, but it cannot make an impossible situation safe.

## For other mods

`ZedWatch.status(player)` returns `{ mode, tactic, gait, level, engaged, reason, activity }`. `ZedWatch.labCommand(player, { "on" })`, `{ "off" }` and `{ "dump" }` take control, give it back and describe the current decision. `{ "opt", key, value }` overrides one setting for the session; the test lab uses this.

## Verification

ZedWatch was developed against a real headless multiplayer game: a loopback dedicated server and a headless client running scripted scenarios. In the latest full run of 44 scenarios, all 26 escape and handover scenarios passed with no zombie damage, crawlers included, and in four of them ZedWatch found and climbed a real ladder in the map on its own. All five fight scenarios have passed untouched with every kill, and the latest run had two single hits and one missed kill among them. Rope-up, ladder, rope-down and tie-rope escapes all work; in the latest run the ladder escape took one hit and the rope-down escape used the stairs instead. Bandaging, resting and clearing pass. Five-minute waves from every side are not yet reliably survived, in the field and town especially. See [verification](docs/verification.md).

## Develop

The mod lives in `mod/ZedWatch` and the Rust lab in `lab/`. See [design](docs/design.md) for the architecture and [testing](docs/testing.md) for the headless multiplayer lab and scenario suite.

```sh
cargo run -p zedwatch-lab --bin zw-lab -- build
cargo run -p zedwatch-lab --bin zw-lab -- unit
cargo run -p zedwatch-lab --bin zw-lab -- scenario --evidence .lab/run-1
```
