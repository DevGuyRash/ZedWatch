local T = require "helper"
local Hud = require "ZedWatch/Hud"

local function len(text) return #text end   -- one unit per character

T.case("fit keeps everything when there is room", function()
    T.eq(Hud.fit({ "head", "a", "hint" }, true, 100, len), "head | a | hint", "text")
end)

T.case("fit drops details but keeps the headline and the release hint", function()
    -- "head | detail one | detail two | hint" is 37 wide; at 20 only "head | hint" fits.
    T.eq(Hud.fit({ "head", "detail one", "detail two", "hint" }, true, 20, len), "head | hint", "text")
end)

T.case("fit cuts characters as a last resort", function()
    local text = Hud.fit({ "a very long headline", "hint" }, true, 10, len)
    T.truthy(#text <= 10, "fits in 10, got '" .. text .. "'")
    T.eq(string.sub(text, -3), "...", "ellipsis")
end)

T.case("release hint follows the options in effect", function()
    T.eq(Hud.releaseHint({ holdRelease = 1.5, aimRelease = true }, 0), "hold a move key, press INSERT, aim to take over", "all")
    T.eq(Hud.releaseHint({ holdRelease = 0, aimRelease = false }, 0), "press INSERT to take over", "key only")
end)

T.case("other split-screen players are not told to use the keyboard key", function()
    T.eq(Hud.releaseHint({ holdRelease = 1.5, aimRelease = false }, 1), "hold a move key to take over", "player 2")
    T.eq(Hud.releaseHint({ holdRelease = 0, aimRelease = false }, 1), nil, "nothing to offer")
end)

local player = { getPlayerNum = function() return 0 end }
local function fighting(kills, killsAtEngage)
    return {
        mode = "engaged", tactic = "fight", moving = false, opts = { holdRelease = 1.5, aimRelease = false },
        summary = { engaged = { {}, {} }, nearestEngaged = 2.5 },
        fight = { kills = kills, killsAtEngage = killsAtEngage },
    }
end

T.case("fighting shows kills of this takeover, headline first and hint last", function()
    local parts, _, keepLast = Hud.parts(fighting(5, 2), player)
    T.eq(keepLast, true, "the hint is marked to keep")
    T.eq(parts[1], "ZedWatch: fighting", "headline")
    T.eq(parts[#parts - 1], "3 killed", "kills since taking control")
    T.eq(parts[#parts], "hold a move key, press INSERT to take over", "hint last")
end)

T.case("no kill part before the first kill of a takeover", function()
    for _, part in ipairs(Hud.parts(fighting(4, 4), player)) do
        T.truthy(not part:find("killed"), "no kills part, got '" .. part .. "'")
    end
    for _, part in ipairs(Hud.parts(fighting(nil, nil), player)) do
        T.truthy(not part:find("killed"), "no kills part")
    end
end)

T.case("a narrow strip drops the kill count before the pursuit details", function()
    -- Full text is 106 wide; without "3 killed" (8 + separator 3) it is 95, so 100 drops
    -- exactly the kill count.
    local text = Hud.fit(Hud.parts(fighting(3, 0), player), true, 100, len)
    T.truthy(not text:find("killed"), "kills dropped: " .. text)
    T.truthy(text:find("chasing"), "pursuit kept: " .. text)
    T.truthy(text:find("to take over$"), "hint kept: " .. text)
end)

T.case("when even headline and hint overflow, the headline is cut, not the hint", function()
    local hint = "hold a move key, press INSERT, aim to take over"
    local text = Hud.fit({ "ZedWatch: escaping through a window", "detail", hint }, true, 60, len)
    T.truthy(#text <= 60, "fits: " .. text)
    T.eq(string.sub(text, -#hint), hint, "hint kept whole")
    -- 47-wide hint + "... | " leaves 7 characters of the headline at width 60.
    T.eq(string.sub(text, 1, 10), "ZedWatc...", "headline start kept")
end)

T.case("every tactic has a word; the climb label follows its phase", function()
    local function headline(tactic, extra)
        local ctl = fighting(0, 0)
        ctl.tactic = tactic
        for k, v in pairs(extra or {}) do ctl[k] = v end
        return Hud.parts(ctl, player)[1]
    end
    for _, tactic in ipairs({ "evade", "hide", "lurk", "standby", "window", "organize", "shelter", "fight",
        "rest", "recover", "arm", "treat", "climb", "throw", "car" }) do
        T.truthy(headline(tactic) ~= "ZedWatch: " .. tactic, "raw tactic name for " .. tactic)
    end
    T.eq(headline("climb"), "ZedWatch: climbing", "on the rope")
    T.eq(headline("car"), "ZedWatch: in the car", "seated in a car")
    T.eq(headline("throw"), "ZedWatch: throwing", "throwing")
    T.eq(headline("climb", { tie = {} }), "ZedWatch: tying an escape rope", "tying")
    T.eq(headline("climb", { climb = { stage = "approach", opt = { kind = "ladder" } } }), "ZedWatch: heading for a ladder", "approach")
end)

T.case("the threat ring: one arrow a way, coloured by the most pressing, counting them, idle ones only within sight", function()
    -- Screen: x to the right, y down; the survivor at the origin. Two east (one chasing, one searching), one west idle
    -- at 5 tiles within a sight of 10, one north idle at 15 beyond it, one south attacking.
    local me = { x = 0, y = 0, z = 0 }
    local zeds = {
        { x = 5, y = 0, dist = 5, activity = "chase", ttc = 2 },
        { x = 6, y = 0, dist = 6, activity = "search" },
        { x = -5, y = 0, dist = 5, activity = "idle" },
        { x = 0, y = -15, dist = 15, activity = "idle" },
        { x = 0, y = 1, dist = 1, activity = "attack", ttc = 0 },
        { x = 3, y = 3, dist = 4.2, activity = "chase", down = true },
    }
    local arrows = Hud.arrows(me, zeds, 10)
    local by = {}
    for _, a in ipairs(arrows) do by[a.sector] = a end
    T.eq(#arrows, 3, "east, south and west")
    T.eq(by[0].activity, "chase", "east: the chasing one sets the colour")
    T.eq(by[0].count, 2, "east counts both")
    T.eq(by[0].ttc, 2, "east: the soonest")
    T.eq(by[3].activity, "attack", "south (+y: twelve ways of 30 degrees, the fourth)")
    T.eq(by[6].activity, "idle", "west, idle within sight")
    T.eq(by[9], nil, "north idle beyond sight is not drawn")
end)

T.case("the threat ring points at a zombie on another floor where the game draws it", function()
    -- An isometric projection like the game's: a tile east is (32, 16) on screen, a tile south (-32, 16), a floor up 96
    -- higher. One floor up at (2, 1) it shows at (32, -48): solved on the ground's axes that is (-1, -2), bearing 243.4
    -- degrees, the ninth of twelve ways (sector 8). Taken on the ground alone it would be (2, 1), 26.6 degrees, sector 1.
    local function iso(x, y, z) return (x - y) * 32, (x + y) * 16 - (z or 0) * 96 end
    local me = { x = 0, y = 0, z = 0 }
    local arrows = Hud.arrows(me, { { x = 2, y = 1, z = 1, dist = 2.2, activity = "chase", ttc = 4 } }, 10, iso)
    T.eq(#arrows, 1, "one way")
    T.eq(arrows[1].sector, 8, "toward where it is drawn, up the screen")
    T.near(arrows[1].near, math.atan2(-2, -1), 1e-9, "its bearing on the ground the screen shows")
end)
