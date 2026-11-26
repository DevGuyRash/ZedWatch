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
-- before (424 of 920 in the thirty scenarios of that record, against 423) with no threshold left. Open targets, to
-- be put down to the model or the search and mended there: six rounds lack a kill they need (the plan is judged anew
-- every time, and what it foretells of a fight's kills wavers); one round of the sprinter pair takes a bite; and the
-- road horde, new with the arena's crowds, is bitten in four rounds of ten (the game's own road hordes were lost
-- before it too).
return {
    rounds = 10,
    survived = {
        ["sprinter-behind"] = 10, ["fast-pincer"] = 10, ["shambler-file"] = 10, ["crawler-underfoot"] = 10,
        ["crawler-stunlock"] = 10, ["crawler-pair"] = 10, ["fast-ring"] = 10, ["unarmed-fast"] = 10, ["exhausted-trio"] = 10,
        ["sprinter-pair"] = 9, ["window-breach"] = 10, ["fence-file"] = 10, ["fence-pair"] = 10, ["endless-minute"] = 10, ["fighting-off-fast"] = 10,
        ["hesitant-shambler"] = 10, ["hesitant-pair"] = 10, ["unaware-shambler"] = 10,
        ["standoff-shambler"] = 10, ["standoff-still"] = 10, ["standoff-crawler"] = 10, ["standoff-and-fast"] = 10,
        ["normal-lone-shambler"] = 10, ["normal-crawler-stunlock"] = 10, ["normal-trio"] = 7, ["normal-fast-pair"] = 10,
        ["normal-mixed"] = 8, ["normal-all-four"] = 10, ["normal-stragglers"] = 9, ["happy-veteran-pair"] = 10,
        ["yard-fast"] = 10, ["road-horde"] = 6, ["town-wave"] = 9,
    },
}
