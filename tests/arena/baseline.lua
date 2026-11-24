-- Rounds survived out of `rounds` per scenario, as last recorded (docs/verification.md). Some
-- doomsday rounds may not be survived; `zw-lab arena` fails when a scenario survives fewer
-- rounds than recorded here, and reports one that survives more, so the record can be raised.
-- The record guards decisions under one model of the engine: when Rules or Sim is corrected,
-- the world itself changes, and the record is measured again (as when shoves came to be
-- judged where they land, strikes timed from the game's own animations, the guard taken
-- from where the survivor looks, a shove's guard and a bite's late landing, the look's own
-- pace standing idle and in floor strikes, blows judged where a zombie stops to bite and
-- reeling timed from the blow, every blow's cone taken from where the survivor looks, a body
-- turning about carrying on its turn first, a blow's damage as the engine makes it, and
-- crawlers attacking on their own clock, and a floor blow on a crawler doing what the
-- formula says).
return {
    rounds = 10,
    survived = {
        ["sprinter-behind"] = 9, ["fast-pincer"] = 10, ["shambler-file"] = 10, ["crawler-underfoot"] = 10,
        ["crawler-stunlock"] = 10, ["crawler-pair"] = 10, ["fast-ring"] = 10, ["unarmed-fast"] = 10, ["exhausted-trio"] = 10,
        ["sprinter-pair"] = 10, ["window-breach"] = 10, ["endless-minute"] = 10, ["fighting-off-fast"] = 10,
        ["hesitant-shambler"] = 10, ["hesitant-pair"] = 9, ["unaware-shambler"] = 10,
        ["normal-lone-shambler"] = 10, ["normal-crawler-stunlock"] = 10, ["happy-veteran-pair"] = 10,
    },
}
