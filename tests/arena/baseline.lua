-- Rounds survived out of `rounds` per scenario, as last recorded (docs/verification.md). Some
-- doomsday rounds may not be survived; `zw-lab arena` fails when a scenario survives fewer
-- rounds than recorded here, and reports one that survives more, so the record can be raised.
-- The record guards decisions under one model of the engine: when Rules or Sim is corrected,
-- the world itself changes, and the record is measured again (as when shoves came to be
-- judged where they land, strikes timed from the game's own animations, the guard taken
-- from where the survivor looks, a shove's guard and a bite's late landing, the look's own
-- pace standing idle and in floor strikes, blows judged where a zombie stops to bite and
-- reeling timed from the blow, every blow's cone taken from where the survivor looks, a body
-- turning about carrying on its turn first, a blow's damage as the engine makes it,
-- crawlers attacking on their own clock, and a floor blow on a crawler doing what the
-- formula says; and in the eleventh round the zombies' own health, paces, leans and clothes,
-- the melee delay, what counts as on the floor and what a press takes, shoves that take the
-- place of a reel, bites that cut a strike short, the survivor's motion, zombies that climb by
-- their clips, running into zombies, bites begun where a zombie comes within their reach, a
-- survivor that turns back the way it came, and under normal luck a walk of its own for each
-- zombie and the engine's critical blows; and the traces of runs m32 to m34, in which a kill's
-- blows did as little as 0.602 of what the formula expects: two normal-luck rounds then lack a
-- kill they need, untouched).
-- And when the decider itself changes: with the one planner (docs/direction.md) in place of the fight verdict, the
-- positioning rules and the escape planner's weights, the record was measured again, and in the fourteenth round once
-- more: in the thirty scenarios of the old record 299 of 300 rounds are survived and 429 of 920 zombies killed (the old
-- rules: 298 and 423), and no round of the record takes a bite. Open targets, to be put down to the model or the
-- search and mended there: one round of normal-trio and one of town-wave end a kill short.
-- And in the twenty-first round, the traces of runs p36 to p44 were taken into the measurements (docs/verification.md):
-- among what moved most, bites that land through a shove's guard or from its side hurt far more often (12 of 60 and 24
-- of 40, from 1 of 22 and 2 of 7), and the slowest wait before an idle turn about doubled (0.12 to 0.26 s). Fourteen
-- scenarios lost rounds and two gained one; the record was measured again, 470 of 540 rounds survived (from 489), and
-- sprinter-pair's hunted round 19 is an open target again. The losses are open targets, to be put down to the model,
-- the objective, the search or the lab and mended there.
-- And in the twenty-second round the decider came out the same on every Lua: equals kept in the order they came in
-- (Order.sort) where the game's interpreter and LuaJIT had each ordered them their own way, the first of two plans
-- that score alike now the one chosen, and the reflex's floor blow counting a turn carried on only where one is under
-- way. The record was measured again, 467 of 540 rounds survived (from 470): the order of equals moved seven
-- scenarios by chance, three up and four down, and the floor blow cost normal-stragglers one round, an open target.
-- And in the twenty-third round zombies climbing a low fence or through a window came to be played in the coarse world
-- as the engine plays them (out of reach on the way over, on the floor as they land, biting only once the climb is
-- over), and a low fence crossed on a way holds those behind it by their own climb: town-wave gained a round, 468 of 540.
-- And in the twenty-fourth round the planner came to see and hear as the engine does (a pursuer's vision radius and
-- memory, the survivor's footsteps) and to prefer, among ways out, one that leaves pursuers behind for good; the
-- record was measured again, 470 of the 540 (road-horde and road-horde-limp lost a round each, open targets), and two
-- scenarios about getting clear came in, where zombies lose the survivor as the engine's do: 487 of 560.
return {
    rounds = 10,
    survived = {
        ["sprinter-behind"] = 9, ["fast-pincer"] = 10, ["shambler-file"] = 9, ["crawler-underfoot"] = 10,
        ["crawler-stunlock"] = 10, ["crawler-pair"] = 10, ["fast-ring"] = 10, ["unarmed-fast"] = 10, ["exhausted-trio"] = 10,
        ["sprinter-pair"] = 10, ["window-breach"] = 10, ["fence-file"] = 10, ["fence-pair"] = 10, ["endless-minute"] = 10, ["fighting-off-fast"] = 10,
        ["hesitant-shambler"] = 10, ["hesitant-pair"] = 10, ["unaware-shambler"] = 10,
        ["standoff-shambler"] = 10, ["standoff-still"] = 10, ["standoff-crawler"] = 10, ["standoff-and-fast"] = 10,
        ["normal-lone-shambler"] = 10, ["normal-crawler-stunlock"] = 10, ["normal-trio"] = 8, ["normal-fast-pair"] = 8,
        ["normal-mixed"] = 9, ["normal-all-four"] = 10, ["normal-stragglers"] = 9, ["happy-veteran-pair"] = 10,
        ["unarmed-sprinters"] = 9, ["unarmed-crowd"] = 10, ["sprinter-horde"] = 0, ["sprinter-pack-waves"] = 10, ["sprinter-horde-tired"] = 0, ["yard-fast"] = 7, ["normal-unarmed-shambler"] = 10, ["road-horde"] = 9, ["town-wave"] = 9,
        ["road-horde-limp"] = 1, ["road-horde-limp-heavy"] = 0, ["road-horde-arm"] = 10, ["road-horde-hurt"] = 0, ["road-horde-random"] = 3, ["normal-trio-limp"] = 10, ["normal-trio-limp-heavy"] = 10, ["normal-trio-arm"] = 10, ["normal-trio-hurt"] = 10, ["normal-trio-random"] = 10, ["normal-fast-pair-limp"] = 10, ["normal-fast-pair-limp-heavy"] = 10, ["normal-fast-pair-arm"] = 10, ["normal-fast-pair-hurt"] = 10, ["normal-fast-pair-random"] = 10, ["shake-shamblers"] = 10, ["shake-fast"] = 8
    },
}
