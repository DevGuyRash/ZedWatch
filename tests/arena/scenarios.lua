-- ZedWatch arena scenarios. The doomsday set comes first: the doom rules (every uncertain
-- timing and roll at its worst), seeded adverse jitter, weak or tired characters, the worst
-- angles. One normal and one happy case close the list, to check that what survives the
-- worst case also does well when luck is fair or kind.
-- Positions are relative to the survivor (facing +x), in tiles.

local Combat = require "ZedWatch/Combat"

local S = {}

local function ring(n, r, kind, phase)
    local out = {}
    for i = 1, n do
        local a = (i - 1 + (phase or 0)) * 2 * math.pi / n
        out[i] = { x = r * math.cos(a), y = r * math.sin(a), kind = kind }
    end
    return out
end

-- The doomsday set.
S[#S + 1] = { name = "sprinter-behind", about = "A sprinter 8 tiles behind the survivor's back; an axe",
    seed = 11, duration = 20, weapon = "axe", character = "average",
    zeds = { { x = -8, y = 0.5, kind = "sprinter" } } }
S[#S + 1] = { name = "fast-pincer", about = "Two fast shamblers closing from opposite sides; a bat and a weak, tired survivor",
    seed = 12, duration = 25, weapon = "bat", character = "doomed",
    zeds = { { x = 4, y = 0.3, kind = "fast" }, { x = -4.5, y = -0.2, kind = "fast" } } }
S[#S + 1] = { name = "shambler-file", about = "Three shamblers in a tight file from one side; a crowbar",
    seed = 13, duration = 30, weapon = "crowbar", character = "average",
    zeds = { { x = 3, y = 0, kind = "shambler" }, { x = 3.8, y = 0.3, kind = "shambler" }, { x = 4.6, y = -0.3, kind = "shambler" } } }
S[#S + 1] = { name = "crawler-underfoot", about = "A crawler at the survivor's feet and a shambler coming; an axe",
    seed = 14, duration = 25, weapon = "axe", character = "average",
    zeds = { { x = 1.4, y = 0.4, kind = "crawler" }, { x = -6, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "crawler-stunlock", about = "A crawler at hand attacking again and again (run m4's stun-lock) as a shambler comes; an axe",
    seed = 26, duration = 25, weapon = "axe", character = "average",
    zeds = { { x = 0.7, y = 0, kind = "crawler" }, { x = -6, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "crawler-pair", about = "Two crawlers from two sides at about four tiles, as the lab's fight-crawlers, one of which must be killed; a crowbar",
    seed = 27, duration = 40, weapon = "crowbar", character = "average", kills = 1,
    zeds = { { x = 4, y = 2, kind = "crawler" }, { x = -4, y = 3, kind = "crawler" } } }
S[#S + 1] = { name = "fast-ring", about = "Six fast shamblers closing in a ring at 7 tiles; an axe",
    seed = 15, duration = 30, weapon = "axe", character = "average",
    zeds = ring(6, 7, "fast") }
S[#S + 1] = { name = "unarmed-fast", about = "Bare hands against a fast shambler; a weak, tired survivor",
    seed = 16, duration = 25, weapon = "hands", character = "doomed",
    zeds = { { x = 5, y = 0, kind = "fast" } } }
S[#S + 1] = { name = "exhausted-trio", about = "Three shamblers against a survivor at 0.3 endurance (blows do a fifth of the damage); an axe",
    seed = 17, duration = 30, weapon = "axe", character = "average", endurance = 0.3,
    zeds = { { x = 4, y = 1, kind = "shambler" }, { x = -4, y = 1.5, kind = "shambler" }, { x = 0.5, y = -5, kind = "shambler" } } }
S[#S + 1] = { name = "sprinter-pair", about = "Two sprinters from opposite sides; an axe",
    seed = 18, duration = 20, weapon = "axe", character = "average",
    zeds = { { x = 12, y = 1, kind = "sprinter" }, { x = -11, y = -2, kind = "sprinter" } } }
S[#S + 1] = { name = "window-breach", about = "Shamblers climbing in through a window beside the survivor, one every three seconds; an axe",
    seed = 19, duration = 30, weapon = "axe", character = "average",
    zeds = { { x = 1.6, y = 0, kind = "shambler", climbLeft = 2.0 } },
    waves = {
        { t = 3, { x = 1.6, y = 0, kind = "shambler", climbLeft = 2.0 } },
        { t = 6, { x = 1.6, y = 0, kind = "shambler", climbLeft = 2.0 } },
        { t = 9, { x = 1.6, y = 0, kind = "fast", climbLeft = 2.0 } },
        { t = 12, { x = 1.6, y = 0, kind = "shambler", climbLeft = 2.0 } },
    } }
do
    -- A minute of zombies from all sides: two every five seconds, a fast one every third
    -- wave, a crawler every fourth.
    local waves = {}
    local seed = 2024
    local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
    for k = 1, 12 do
        local wave = { t = 5 * k }
        for j = 1, 2 do
            local a = rnd() * 2 * math.pi
            local kind = (k % 3 == 0 and j == 1) and "fast" or ((k % 4 == 0 and j == 2) and "crawler" or "shambler")
            wave[#wave + 1] = { x = 11 * math.cos(a), y = 11 * math.sin(a), kind = kind }
        end
        waves[#waves + 1] = wave
    end
    S[#S + 1] = { name = "endless-minute", about = "A minute of zombies from every side, two every five seconds; an axe",
        seed = 20, duration = 60, weapon = "axe", character = "average",
        zeds = { { x = 6, y = 2, kind = "shambler" }, { x = -7, y = -1, kind = "shambler" } }, waves = waves }
end
S[#S + 1] = { name = "fighting-off-fast", about = "Fighting switched off: a fast shambler at hand; self-defence shoves only",
    seed = 21, duration = 20, weapon = "axe", character = "average", level = Combat.NEVER,
    zeds = { { x = 2.5, y = 0, kind = "fast" } } }

S[#S + 1] = { name = "hesitant-shambler", about = "A shambler that stops two tiles off to find its way round and comes on from a new side (run m6); an axe",
    seed = 23, duration = 20, weapon = "axe", character = "average",
    zeds = { { x = 5, y = 0.5, kind = "shambler", pause = { at = 2.2, seconds = 1.5, around = 95 } } } }
S[#S + 1] = { name = "hesitant-pair", about = "A shambler finding its way round two tiles off while a fast one comes from behind; an axe",
    seed = 24, duration = 20, weapon = "axe", character = "average",
    zeds = { { x = 4.5, y = 0.5, kind = "shambler", pause = { at = 2.2, seconds = 1.2, around = -70 } }, { x = -7, y = -1, kind = "fast" } } }
S[#S + 1] = { name = "unaware-shambler", about = "A shambler two tiles behind that never notices the survivor, which must kill it (run m18); an axe",
    seed = 25, duration = 20, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = -2.1, y = 0.6, kind = "shambler", noticeIn = 1000 } } }

-- Fair and kind luck, last.
S[#S + 1] = { name = "normal-lone-shambler", about = "Normal luck: one shambler and an axe", profile = "normal", jitter = 0.02,
    seed = 31, duration = 25, weapon = "axe", character = "average",
    zeds = { { x = 6, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "normal-crawler-stunlock", about = "Normal luck: a crawler at hand attacking again and again as a shambler comes, one of which must be killed; an axe",
    profile = "normal", jitter = 0.02, seed = 26, duration = 25, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = 0.7, y = 0, kind = "crawler" }, { x = -6, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "happy-veteran-pair", about = "Good luck: a veteran with an axe and two shamblers", profile = "happy", jitter = 0,
    seed = 32, duration = 30, weapon = "axe", character = "veteran",
    zeds = { { x = 5, y = 1, kind = "shambler" }, { x = -6, y = 2, kind = "shambler" } } }

-- The scenarios a weapon sweep (`zw-lab arena --weapons`) fights with every class of weapon:
-- a tight file, a crawler underfoot (floor blows), a sprinter pair (escape and fight), a
-- window breach (a choke point) and, with normal luck, a lone shambler (can it kill at all).
S.weaponChecks = { "shambler-file", "crawler-underfoot", "sprinter-pair", "window-breach", "normal-lone-shambler" }

return S
