# ZedWatch merge handoff: notes kept from local work

Companion to [merge-handoff.md](merge-handoff.md). Until now these notes existed only in local scratch files of the agent sessions that worked on ZedWatch; they are copied here so the open ideas and the state of the unmerged branches survive the merge. They are copied as they were written, except that each line is made a list item, absolute paths on the developer's machine are shortened to `<repos>/` and paths to scratch files that no longer exist are marked as such. They are agents' working notes, dated 2026-11-30 to 2026-12-03, written against the code of their day: some of what they propose has landed since (the hearing model, endurance from the engine, two-leg ways, doors in the planner), some is on the `arenaworld` and `decider` branches, and some is still open. Line numbers refer to the code of their day.

## The user's ideas for the survivor

The user's words that started the research round, copied verbatim:

Standing goal: "absolute best client-sided mod possible with the most advanced AI in a bot ever made for zomboid combat".

Earlier: "Think about what good combat looks like, good fleeing and hiding, whether where we are hiding is truly safe or not or if they are just like behind a tree not knowing zeds are pursuing nearby (I do hope you also greatly increased zed detection, counting, tracking, etc too using as many techniques as possible; including invisible to the player)" and "also see if we can take into account audio somehow too".


Today:

"well definitely still look for ways to improve things in the meantime! More research on combat strategies, look at youtube videos, guides, docs, etc. Have multiple agents look for design flaws (grounded in research) in just survival apart from combat like running, hiding, management of other things going on, etc. Think of ways to improve! Like what if the only way out is backing up and shoving a ton and then making a break for it, etc. Optimized shoves, knowing when to shove vs when to swing, knowing if it's a multi-hit server where a melee can hit multiple zombies at once vs a single one (not sure if shoves are the same), etc. Killing through metal bars and fences that allow it, utilizing the environment to play smart, climbing a ladder to get away, knowing how and when to use doors to stall zombies, knowing how to train them in circles if need be (walking when appropriate or knowing when to run or sprint and only periodically), knowing how to train and then possibly lead and trap them or just lose them after leading them somewhere else and then hiding back in original spot or doing something else, etc. I want a SMART AI, not something with only a million enumerations. I want this done properly so it's resistant to all future changes because the core logic is just so good. LIke what if it learns to use noise makers too (though these are changing in upcoming release candidate released today) as lures after breaking LoS, is aware of it's own noises and those around it, And what if, for example, even learns how to lure zombies into a single place, close the door, and then maybe leave through a different exit, and then like sneak away or something? Like we can make this thing extremely intelligent, not because it has mastered a bunch of scenarios, but because the core logic is so good that it can create novel combinations of different patterns just by having good core logic. That's why I considered making this into a machine learning model or a deep learning model as well. And I'm still not fully against it, though then we would have to consider how we can possibly do that realistically. Though we can keep it to how it is now, since it does seem to be working a bit. Like I would imagine, what if there's 100 zombies all around it, and it chooses the path of least resistance and then runs and tries to shove zombies out of its way to make a path and then make a beeline? Like, why is it dying in the ring of 8 sprinters when it can run towards one of them, possibly shove it, and then try to, escape somehow, or it can move in a specific spiral or something similar to try to make them all trained up and then try to shove multiple and then make a break for it. Again, I don't want to just hard code a million scenarios. I want to have really good core logic such that it can create novel solutions to unseen scenarios automatically. These are just ones that I have listed. I want you to use agents to come up with as many different scenarios as we can too, and just ways to improve the logic and everything. Focus on Zed Watch."

## Research round (2026-11-30 to 2026-12-01)

Summaries of the read-only research agents' reports, as the orchestrating session kept them.

### Survival audit

- 1 CRITICAL: while chased, no model of breaking LoS/hiding/creeping/circling. Two deciders switched by Threat level (Tactics.lua:1647 hide only when AWARE). Main planner: pursuers walk straight at true position (tracked last-known only in hide plays, Rollout.lua:905); gaits walk/run/sprint never sneak (Planner.lua:216); lost guessed from separation (Rollout.lua:1022). Engine: isTargetLocationKnown = bonusSpotTime>0 || timeSinceSeenFlesh<1, else walks to lastTargetSeen. Mend: pursuit state + updatePursuit in ALL plays; hold/creep/move-to-cover options in Planner.decide; delete the level gate -> one decider.
- 2 CRITICAL: endurance is a typed prior (Model.enduranceCost walk -0.0005 run 0.0016 sprint 0.011, Model.lua:58) - wrong size and sign; pace never falls with endurance; endurance spent unranked for ways (Planner.lua:187); minSprintEndurance slider. Engine IsoPlayer.updateEndurance: Reduce x trait (1.4; overweight 2.9; athletic 0.8) x 2.3 x getPacingMod (Fit1 .8 .. Fit5 .6) x hyperthermia x 0.5 x asthma x heavy-load (1.5/1.9/2.3/2.8) x 1.5 sneaking; base run 0.0000520 sprint 0.0004550 per tick (48/s) -> healthy Fit5 sprint ~0.0148/s; walking below 0.5 drains (RunningEnduranceReduce/7, offsets 694-771); load>=2 blocks recovery; getPathSpeed x .95/.9/.8/.6 by moodle, load .65+.35(...); setFitnessSpeed level/20. Example overweight Fit2 heavy2 sprints off 0.073/s -> ~10 s, model says 68 s. Mend: facts-generated Rules.endurance(gait, me); step e in Rollout and scale pace by moodle; value end endurance by later cost; gait schedules as options.
- 3 HIGH: doors silent walls: doorHolds huge for <2 thumpers (Rules.lua:633); door crossed holds only opening time (Planner.lua:145); shutting behind is a Controller reflex; thumps silent. Engine IsoDoor.Thump world sound r20 v20 each thump (235-246); shouldStopThumpingToRespondToSound (sound r>=10 behind, target unknown/behind). Mend: stateful doors in Rollout; shut-behind as action; thump noise via Rules.hears recruits; hold recomputed; thumpers pulled by sounds.
- 4 HIGH: zombies walk through walls/trees in plays (Rollout.lua:905); ways single straight goals. Mend: distance field over Route.zombieWorld; 2-3 waypoint ways incl. loops.
- 5 MED-HIGH: noise lures excluded on a premise true only while seen. Mend after 1: sound goals gated as RespondToSound; actions making sound elsewhere (throw item, smash far window, alarm, honk).
- 6 MED: stairs not a way out (one floor; rope only from upstairs). Mend: flood across stairs; climb-up-then-rope composite.
- 7 MED: rest/treat/pack/arm/drop-bag by typed thresholds outside planner (Fight.lua:751,772; Tactics.lua:1627). Mend: planner options with Motor.seconds busy time.
- 8 LOWER: main-play footsteps bare radius (Rollout.lua:965) vs Rules.hears; Threat.NOTICE=1.2 a ZedWatch estimate; no home/goal value in objective (lead away & return can't be scored).

### Combat

- Engine gaps:
- 1\. Planner blows single-target; engine armed shove hits up to 3 (CombatManager.calculateHitInfoList 59-80; calcHitListShove dist2<=9 cone clear line); multi-hit swings split damage (getHitDamage). Sim.lua:1386/Brain.lua:261 model it; Rollout.lua:748-761 does not.
- 2\. Fences/bars attack surfaces: HandWeapon.canAttackPierceTransparentWall (firearms, spears w/o NO_FENCE_STAB, knives); calculateHitListWeapon skips target behind transparent wall unless pierce; shove never crosses. Not modelled; zombies at bars can't bite -> free kills with piercing weapon.
- 3\. Stagger/push depend on survivor: StaggerBackState.getMaxStaggerTime 35*hitForce*mod clamp 20-30; hitForce from Strength table getShovingMod, Strong 1.4/Weak 0.6, endurance <0.5 floor 0.4, weapon pushBackMod*getKnockbackMod (axe skill>=6 x2), small blade 0 -> 20 min. ZedWatch uses measured constant ranges; Sense reads pushBack/knockdown unused.
- 5\. Closed windows: swing smashes window between (20-tile sound); shove blocked. Not gated in Sim/Brain/Rollout.
- Primitives missing:
- 1\. Strike while following a path ("follow path; if next point blocked within reach, strike that zombie") + searched switch time fight->leave (Planner.lua:826-834 fixed committed). Covers shove-clear-run, blocker removal, fight-back-break.
- 2\. Multi-target blow in Rollout.
- 3\. Many fight-back directions (KITE_WAYS=1).
- 4\. Value zombies held/downed out of play, not only kills.
- 5\. Transparent-wall edge class in Route; Sense reads getTransparentWallTo + canAttackPierceTransparentWall.
- 6\. Survivor-conditioned stagger/push.
- Arithmetic: shove clip 0.83 s, act again ~0.66 s; shoved out 0.63-1.03 s, 0.55-1.05 tiles; doom knockdown 0 -> a shove ~0.6 s hold; normal knockdown 35-45% at Str 5, holds ~6 s. Ring of 8: one shove costs 0.66 s while 7 close; never doom-safe.
- Noticed: objective ranks removes most -> may undervalue pure escapes.

### Architecture

- Today: three nested one-step receding-horizon controllers over hand-built menus (Planner 0.6 s, one macro-action, 30 s horizon, end heuristics slack/caught/lost; Brain 1 move + 2nd move for top 3, 2 s horizon; reflex). Composition only greedily across replans -> first leg of a clever manoeuvre looks worse alone -> never started. Cure: value first leg by best continuation (depth >= 2) or learned leaf value.
- Can never compose: shove-then-break (Planner.lua:814-829 outrun block: fight's way out tested as doing nothing until leaving); lure-room-door (Rollout zombies walk through walls; doors only refuges; arena no doors); lead-away-double-back (lost projected along final heading); spiral-bunch (zombies never keep apart in Rollout/Sim; one blow hits one zombie); walk-run-walk (one gait per way); noise lures (not described).
- Research: Portfolio Greedy Search (Churchill & Buro 2013), Puppet Search (Barriga et al. 2015), macro-action MCTS (Perez 2014; PUMA), Ms Pac-Man MCTS, RHEA shift buffer, Contingency MPC (= ZedWatch's way-out rule generalised), RRT evasion, HTN/GOAP only as vocabulary, Expert Iteration for learning.
- Fit: plays are deterministic -> deterministic anytime beam over short sequences of parameterised options, saved states at segment ends, incumbent reuse.
- Design: primitives move(waypoint,gait), hold, fight(style,t), shove(target), charge(target), door(id,shut), climb/window/rope/car, throw, noise later. Plans up to 3 segments, execute first. Generators: rings at boundary, gap bearings (Rollout intercept closed form), POIs, out-of-sight points, start point (double back), incumbent tail. Beam: level 1 = today's set (strict superset -> regression test), expand best B with k children each resuming a COPY of Rollout state. Safety = contingency MPC: doom unbitten through commit point + a doom-safe fallback from copied state; rank normal over sequence. Two grains: close quarters first ~2 s in Brain/Sim (Brain.opens), then Rollout. Budget counted in segments (deterministic). Prereq: resumable Rollout (begin/advance/clone/finish) proven by identical arena fingerprints.
- ML: learned proposal order (ExIt/DAgger in LuaJIT arena, tiny ReLU MLP -> generated Learned.lua), later leaf value; never end-to-end; ReLU only (no exp/tanh determinism issues).
- Stages: 0 offline big-budget sequence search on sprinter-horde, fast-ring, road-horde, shake-fast, yard-fast: does any sequence survive in the model? 1 two-leg ways for top 4 (no refactor, ~32-40 plays). 2 resumable Rollout + beam + shove/charge segments + contingency + Brain.opens, lift outrun block measured. 3 fidelity: zombie spacing, walls in Rollout, doors in arena/Rollout, pursuit tracking in ways, multi-hit, noise sources. 4 ML.
- Risks: optimiser's curse (need whole-play conformance), wall-clock budgets break determinism, GC churn, thrash, arena can't measure doors/floors/bunching, sprinter ring may be a true loss (sprinter 4.08 vs sprint >= 4.4; bump reel 2-3 s; sprinting into one always falls).
- Noticed: Sim has no zombie spacing; arena no doors/floors; Planner table.sort calls rely on unique order fallback.

### Noise

- Installed 42.22.2; RC 42.23.0-RC1 (Pre-Release Nov 30): Noisemaker range 17 -> 75 (search-reported, primary text 403).
- Engine: attract = volume*(1-share); share = d2/(r*hearing)^2 (floors x3, rooms 1.2, in/out 1.4); zombie takes max attract; new sound replaces current only if timeout 0 or 2*soundAttract < new (RespondToSound 375-395).
- Ignore rules: RespondToSound only when timeSinceSeenFlesh > 240 (~5 s at 48/s) and timeSinceRespondToSound > 5; zombie sounds ignored; zombieIgnoreDist (4 thumps/glass, 0 survivor); repeating sound dropped within 5 tiles same floor with LoS; repeating goal reached within 4 tiles with LoS stops pathing (lure holds them).
- Movement: react delay 0-16 (30fps units, <=0.5 s); goal scattered +-(manhattan/2.5); if LoS blocked +-2..10 more (2; heavy rain 5; Pinpoint -2; Poor +2); allowRepathDelay 120; soundAttractTimeout 60. Hearing: Pinpoint 3.0, Poor 0.45, else 1.0 x worn/weather.
- Lure CAN pull a pursuer after >5 s without sight (memory 16-26 s) -> design.md:38/direction.md:95 overstate.
- Survivor sounds: footstep r=ceil(10*loud*1.4*...) v=r, played 1 in 2 (sneak 1 in min(12,4+Lightfoot)), halved indoors; blow 8/10/16/4; swing miss none (melee); shout 30 (sneak 6; megaphone 90/18); cough 35/40; weapon hit on door/window/object 20/20; window smash 10/20 ignore 4 + WeaponHit 20/20; hammering 20*mod; unbarricade 10/1; remove glass 6/1; door open/close/lock and window open/climb SILENT; car horn/alarm 150; siren 100/60; generator 40/60; jukebox 70.
- Noise makers: NoiseTrap NoiseRange 17, NoiseDuration 30, volume 1, repeating ~1/game minute; volume 1 vs footstep >=5 -> lure wins only if survivor quieter/farther. Place ISPlaceTrap 50 ticks; timer ISBombTimerDialog; remote OnTriggerRemoteController (ranges 7/11/15).
- Client: OnWorldSound(x,y,z,radius,volume,source) fires for every sound client creates/receives; global addSound(player,x,y,z,r,v) exists (synthetic far sound = breaks "game's own mechanisms" -> user's call).
- ZedWatch gaps: no volume/ranking; no hysteresis/hold/scatter; no repeating-hold; missing sources (shout, cough, hammering, object thumps, generator/car/horn/alarm).
- Lure as option: Sense.throwable adds noise={range,duration,volume,repeating,delay} from HandWeapon (never literal 17); Rollout sound list incl. survivor's own footsteps/blows; zombies >240 units unsighted pick argmax attract with 2x hysteresis, scattered goal, repeat-hold within 5 tiles LoS. Options: place/throw, timer/remote. Fingerprints: IsoTrap, getBiggestSoundZomb, getSoundAttract, RespondToSound, IsoZombie.update, DoAttack.

### Scenarios

- 42 scenarios / 10 families; 9 covered, 12 partial, 21 uncovered; 8 not expressible.
- Top uncovered by lethality x core-logic value:
- 1\. Rings and shoving through (ring of 8 sprinters arena sprinter-horde 0/10; 100 all round; back up and shove chain) - needs shove as a Rollout move / break-out with shoves as path cost.
- 2\. Upstairs/floors - arena has no floors; stair options untested.
- 3\. Doors as stalls and traps (lure into room, shut door, leave by other exit) - not expressible; needs pursuers-as-goal.
- 4\. Noise lures - not expressible (needs zombie-redirect action); B42 RC changing noise makers.
- 5\. Lead away and double back - multi-phase, beyond 10-30 s horizon.
- 6\. Kill through bars/fence - no strike-across-barrier action.
- 7\. Cheap parameter checks: multi-hit on, broken weapon, night/fog, car refuge.
- Not in design: other players' noise as actors, driving, bitten-not-dead objective.

### GPT design critique

- Main obstacle: planner cannot plan an escape whose route becomes viable because of a shove. Escape forecast plays movement without strikes; fight's escape check only tries routes already safe before the fight (Planner.lua:573, :807).
- Concrete defects:
- 1\. sprinter-horde: arrived goal (zero-length route) judged safe w/ continued sprint pace (Rollout terminal pace credit, no onward=false) -> planner stops; fixing delays bite 3.71->4.85 s (tired 16->34 s) but rounds still fail. Planner.lua:579, Rollout.lua:980.
- 2\. road-horde: short-range step displaced sprint; sprinter 0.98 tiles -> jog -> bumps -> fall. Limp sprint 4.05/3.50 vs sprinter 4.08: need action that changes pursuit before catch; fight-before-leaving treated as standing still. Planner.lua:813.
- 3\. shake-fast rounds 2,8: Planner.better ranks kills before pursuit losses; Rollout awards projected loss before memory clock (Rollout.lua:1015); ARENA bug: Arena.lua:542 lastRoute cache skips movement command after combat action -> clearing makes both pass.
- 4\. Sim.solid exempts all zombies in hit reaction; engine IsoZombie.isSolidForSeparate keeps sprinters solid (offsets 40-60).
- 5\. multi-hit: swings item cap; armed shoves hit 3, bare 1; melee multi-hit off caps at 1 (CombatManager.calculateHitInfoList 51-103, 315-342). Rollout's coarse fight single blowOn.
- 6\. Arena: road waves spawn relative to current position; endurance fixed at start (Arena.lua:325, 306, 464).
- Core proposal: bounded continuation search in Planner.decide: at contact/turn/end-of-commitment retain simulated state; try next actions (move, shove, swing, gait) from there; Sim through contact, Rollout for longer; arrived goal needs a next leg or stand-still forecast; pursuit removed when it truly ends (memory rules). Deterministic small set of continuations, coroutine budget.

## The `decider` branch: review findings and where it stopped

The independent review of the one-decider change (the brief the fixes were made to):

- An independent Opus review of your one-decider change found the following. Verify each against the code and the bytecode yourself before acting, and mend what holds. Safety under doom is not negotiable: the doom profile must stay the engine's worst case.
- CRITICAL 1. Doom no longer assumes the worst. Rollout.lua:218 applies the doom rule "an unnoticed zombie comes after Threat.NOTICE" only if not pursuit; Rollout.lua:442 starts any zombie with no goal and no known location as "stays"; Rollout.lua:936 ends the play early once nothing sees the survivor or has a goal; hideDoom (the only doom bound on idle zombies wandering up) was deleted, and so were the tests pinning it ("a blind corner within walking distance cannot protect a stationary survivor under doom", "the listener can walk ten tiles in thirty seconds even if it never hears us", "a turning eagle-eyed watcher...", "a watcher outside the endpoint shortlist..."). Tactics.snapshotPursuit always sets ctx.spot, so every game plan is in pursuit mode. A LuaJIT re-run of the blind-corner test (idle zombie 4 tiles, no LoS) returns hold, safe=true, doom play 0.5 s (the reviewer's script: <local scratch, not kept>). Engine: once isTargetLocationKnown is false a zombie walks to lastTargetSeen and then wanders; nothing keeps it still. slack/caught ignore "stays" zombies, so a way ending beside idle zombies counts safe. Restore a doom bound for idle zombies and pursuers at the last-known square (reachable set at their pace, or the notice delay), do not end a doom play early while one could reach the survivor within the horizon, and restore the deleted doom tests.
- CRITICAL 2. The arena never runs the new code: tests/arena/Arena.lua:500 calls Planner.decide without spot, so pursuit(ctx) is nil there and every pursuit branch is skipped, while the game always takes it; Planner.lua:182's game-only ordering puts the usual bite count before kills, an ordering the comment above it records as measured worse (kills down a fifth, no bite saved). The arena must play the code the game plays: give it pursuit context from its own world (sight, line of sight, tiles), so its scoreboard judges this change; AGENTS.md's premise that the arena and the game decide alike must hold.
- CRITICAL 3. Rules.lua:1241 reads Facts.formulas["IsoZombie.updateInternal"], absent from GameFacts until facts are regenerated (and the new fingerprints accepted with --accept-engine after updating lab/engine-fingerprints.txt notes); until then every plan errors.
- HIGH 4. Sense.lua:1164: the snapshot block that set me.steps (Lightfoot, Nimble, sneak mod, Graceful, Clumsy, barefoot) was deleted with seeRadius; Rollout.cast and Tactics.snapshotPursuit read me.steps and now get nil (Clumsy's 1.2 ignored under doom). Restore it.
- HIGH 5. Losing a freshly seen pursuer can never count within a play: plays last 30 s; losing one takes the 15 s bonus (720/48) + 16.7-26 s memory + the walk. The deleted hide code lengthened ranking plays by bonus + memory for this reason. Forced sightings during the bonus ignore LoS so the last-known square follows the survivor; the cover test shows lost=1 only because it starts at unseen=15; on the arena path lost is now always 0 (Rollout.lua:983), inverting the old test "a way that loses a pursuer beats one that only keeps ahead". Play ranking plays to horizon + bonus + memory (safety stays judged over the horizon), and decide deliberately what lost means on every path.
- HIGH 6. Rollout.lua:833 cancels a bite in flight on walled, another floor, or a failed p.clear(zombie->survivor); AttackState sets the outcome from bAttack at SetAttackOutcome and AttackCollisionCheck tests dot side and isBehind, no LoS found. Keep only cancellations the engine has (read where bAttack is set).
- MED-HIGH 7. Cost in hordes unmeasured and much higher: per-step sightRate + LoS (Java call) per zombie; p.clear per zombie per step in fights; hold/refuge/confirm play every zombie, not the 24 soonest; every option gets a normal play (Planner.lua:854); leading ways at all four gaits regardless of safety (Planner.lua:582); coverGoals up to 625 tiles x 24 watcher LoS; Sense.pursuitSight ~20 Java calls per zombie to ~100 tiles; the halve-the-slice safeguard for engine calls removed; the first plan now always sliced (Tactics.lua:91) so nothing moves on first contact until it finishes; Controller.lua:229 runs the whole plan synchronously every second while armed (frame hitch). Measure ms per decision and frames with hundreds of zombies; screen before playing every zombie; drop the extra normal plays and gaits.
- MED 8. A hold plan is dropped whenever the tile changes (Tactics.lua:1622) incl. close-combat steps during the hold -> stopMoving and no plan until the sliced replan; hold plans no longer pass a way out to close combat (Tactics.lua:1665).
- MED 9. coverGoals ranks risk by the first 24 watchers in Sense's order (Planner.lua:365), not the nearest.
- MED 10. Sense inputs lean optimistic under doom: unseen measured at snapshot granularity; for remote MP zombies getTargetSeenTime/isTargetLocationKnown are not updated on the client (spottedNew returns early for remote zombies), so doom trusts a stale "unknown"; the engine keeps the exact square in public lastTargetSeenX/Y/Z but Sense guesses it.
- MED 11. Fights rarely count as cleared with pursuit on (activity counts any zombie that might see), so ranking by cleared stops working in crowds.
- Tests whose expectations come from the implementation: test_planner "the slowest safe gait remains available..." now expects walk (reversal unexplained); sealed-shelter T.eq(c.extra, offer) loosened; test_hide_tactics asserts ctl.gait == plan.gait (was "sneak") with level switched to THREAT; test_rollout "opening a gap... does not clear its target" asserts lost == 0, hard-coded on that path.
- Then: build, facts (with --accept-engine), unit and arena only through stagehand hold --wait-max 28800 -- taskset -c 0,1, one at a time (the slot may be busy for a while; wait for it), and report results including ms per decision in a horde scenario.

The implementer's last report on the branch:

The final review found a coverage gap at the `Sense` boundary. I added a regression test that verifies a pursuer’s computed stair route still reaches the survivor’s floor after the survivor leaves the destination tile. It also checks that a pending path’s straight-line distance cannot stand in for a computed route. I verified the Java methods against the installed JAR. All **325 Kahlua unit cases** passed. [Stair-route test](<repos>/ZedWatch-decider/tests/unit/test_hide_sense.lua:64)

The fast arena result remains **503/560 survived**, with **201 bites in 51 rounds** and **555/4,736 zombies killed**. The gate remains open on `town-wave` (**5/10**, floor **9/10**), `road-horde-limp` (**0/10**, floor **1/10**), and `normal-fast-pair-limp-heavy` (**9/10**, floor **10/10**). [Full scoreboard](<local scratch, not kept>)

`road-horde` averaged **21.1 ms per planner decision** under LuaJIT. The synthetic 200-zombie Kahlua fixture measured a warm median of **212.7 ms CPU** and **357.6 ms wall time** per decision. Peak slice time was **4.14 ms CPU** and **24 ms wall**, so live frame-budget compliance remains unverified. The worktree is uncommitted. [Horde timings](<local scratch, not kept>)

The last read-only review of it:

The read-only review is complete. The key findings stand: doom misses a legal idle-wander intercept and a reachable detour beyond its route search, and the controller can adopt a stale hold when the sliced search published no preview. The recorded arena gate remains failed.

## The `arenaworld` branch: where it stopped

The implementer's last report on the branch:

The review found and fixed two collision bypasses in the arena patch. Coasting and turning now check barriers, and shoves, hit recoil, and climb movement check the ground before moving a zombie. I also aligned the planner and reflex strike checks with the arena’s barrier checks. Arena traces now expose each thump’s remaining door health and each zombie’s floor transition, so those mechanics can be checked directly. [Sim.lua](<repos>/ZedWatch-arenaworld/mod/ZedWatch/common/media/lua/client/ZedWatch/Sim.lua) · [Arena.lua](<repos>/ZedWatch-arenaworld/tests/arena/Arena.lua)

The two new scenarios stage a door breach and stair pursuit. Survival alone can pass without proving either event occurred. Focused assertions for both events remain pending under the project’s build-first rule.

Lua syntax checks, Rust parsing, and `git diff --check` passed again. The shared Stagehand lock still blocks the first build, so facts generation, executable tests, and the per-scenario before/after scoreboard remain pending. The patch is uncommitted on `arenaworld`, and no verification process is queued.



## The lab's rope scenario

From the last lab run of the reviewed code (fb5bd6c), copied verbatim; no later commit changes the scenario staging (`lab/src/scenario.rs`):

trapped-upstairs-rope: round 1 took 3 hits with used=- (no tactic recorded, as in the earlier rerun round 1); rounds 2-3 lab staging error "door 10751 10548 1 open: no square" (upper floor not loaded when staged) -> the lab's staging of this scenario needs mending (wait for the floor to load) before the rope rounds can be judged.
