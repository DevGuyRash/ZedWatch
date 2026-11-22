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
