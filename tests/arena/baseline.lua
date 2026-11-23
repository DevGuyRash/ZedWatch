-- Rounds survived out of `rounds` per scenario, as last recorded (docs/verification.md). Some
-- doomsday rounds are not survived yet; `zw-lab arena` fails when a scenario survives fewer
-- rounds than recorded here, and reports one that survives more, so the record can be raised.
return {
    rounds = 10,
    survived = {
        ["sprinter-behind"] = 10, ["fast-pincer"] = 10, ["shambler-file"] = 9, ["crawler-underfoot"] = 10,
        ["fast-ring"] = 10, ["unarmed-fast"] = 10, ["exhausted-trio"] = 10, ["sprinter-pair"] = 10,
        ["window-breach"] = 10, ["endless-minute"] = 9, ["fighting-off-fast"] = 10,
        ["normal-lone-shambler"] = 10, ["happy-veteran-pair"] = 10,
    },
}
