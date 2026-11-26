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
-- positioning rules and the escape planner's weights, the record was measured again. As many zombies are killed as
-- before (422 of 920 against 423) with no threshold left; five rounds lack a kill they need, and in one arrangement of
-- a crawler at the feet (crawler-stunlock, round 5) close combat strikes at the very edge of its reach and is bitten:
-- open targets, to be put down to the model or the search and mended there.
return {
    rounds = 10,
    survived = {
        ["sprinter-behind"] = 10, ["fast-pincer"] = 10, ["shambler-file"] = 10, ["crawler-underfoot"] = 10,
        ["crawler-stunlock"] = 9, ["crawler-pair"] = 10, ["fast-ring"] = 10, ["unarmed-fast"] = 10, ["exhausted-trio"] = 10,
        ["sprinter-pair"] = 10, ["window-breach"] = 10, ["fence-file"] = 10, ["fence-pair"] = 10, ["endless-minute"] = 10, ["fighting-off-fast"] = 10,
        ["hesitant-shambler"] = 10, ["hesitant-pair"] = 10, ["unaware-shambler"] = 10,
        ["standoff-shambler"] = 10, ["standoff-still"] = 10, ["standoff-crawler"] = 10, ["standoff-and-fast"] = 8,
        ["normal-lone-shambler"] = 10, ["normal-crawler-stunlock"] = 10, ["normal-trio"] = 7, ["normal-fast-pair"] = 10,
        ["normal-mixed"] = 9, ["normal-all-four"] = 10, ["normal-stragglers"] = 9, ["happy-veteran-pair"] = 10,
    },
}
