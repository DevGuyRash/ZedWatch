local T = require "helper"
local Score = require "ZedWatch/Score"

-- The tally of the player's own play and ZedWatch's. Expected counts follow from the rule as it is stated: an
-- encounter is the stretch with zombies after the survivor, it goes to whoever held the controls longer, and a hit is
-- a new wound or a sudden drop in health within a second of a bite at hand.

local function obs(engaged, auto, extra)
    local o = { engaged = engaged, auto = auto, health = 100, wounds = 0, kills = 0 }
    for k, v in pairs(extra or {}) do o[k] = v end
    return o
end

T.case("an encounter goes to whoever held the controls for most of it", function()
    local sc = Score.new()
    T.eq(Score.note(sc, 0, obs(0, false)), nil, "nothing yet")
    Score.note(sc, 1, obs(2, false))
    Score.note(sc, 4, obs(2, true))     -- three seconds by hand
    Score.note(sc, 11, obs(1, true))    -- seven by ZedWatch
    local e = Score.note(sc, 12, obs(0, true))
    T.eq(e.who, "zedwatch", "who")
    T.near(e.seconds, 11, 1e-9, "seconds")
    T.eq(sc.zedwatch.encounters, 1, "ZedWatch's")
    T.eq(sc.you.encounters, 0, "the player's")
end)

T.case("a wound with a bite at hand is a hit; bleeding and a bush's scratch are not", function()
    local sc = Score.new()
    Score.note(sc, 0, obs(1, false))
    Score.note(sc, 1, obs(1, false, { biting = true }))
    Score.note(sc, 1.5, obs(1, false, { wounds = 1, health = 92 }))         -- within a second of the bite
    Score.note(sc, 5, obs(1, false, { wounds = 2, health = 90 }))           -- a scratch from a bush: nobody bites
    Score.note(sc, 6, obs(1, false, { wounds = 2, health = 89 }))           -- bleeding
    local e = Score.note(sc, 7, obs(0, false, { wounds = 2, health = 89 }))
    T.eq(e.hits, 1, "hits")
    T.eq(sc.you.hit, 1, "encounters with a hit")
end)

T.case("kills count where they fall, and both sides read in one line", function()
    local sc = Score.new()
    Score.note(sc, 0, obs(3, true))
    Score.note(sc, 5, obs(2, true, { kills = 1 }))
    Score.note(sc, 9, obs(1, true, { kills = 2 }))
    Score.note(sc, 12, obs(0, true, { kills = 3 }))
    T.eq(sc.zedwatch.kills, 3, "kills")
    T.eq(Score.line(sc), "you: no encounters yet | ZedWatch: 1 encounters, 0 with a hit (0 hits), 3 kills, 0.2 min", "line")
end)

T.case("only time inside the encounter counts for the controller who held it", function()
    local sc = Score.new()
    Score.note(sc, 0, obs(0, false))
    Score.note(sc, 10, obs(1, false))
    Score.note(sc, 14, obs(1, true))
    local e = Score.note(sc, 20, obs(0, true))
    T.eq(e.manual, 4, "manual from 10 to 14")
    T.eq(e.auto, 6, "automatic from 14 to 20")
    T.eq(e.who, "zedwatch", "six of ten seconds")
end)
