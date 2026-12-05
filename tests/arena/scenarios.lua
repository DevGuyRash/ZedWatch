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
-- A fence 3 tiles to the east, and a window 1.6 (zombies come at the survivor over the one, through the other).
local FENCE = { kind = "fence", at = 3, nx = 1, ny = 0 }
local WINDOW = { kind = "window", at = 1.6, nx = 1, ny = 0 }
S[#S + 1] = { name = "window-breach", about = "Shamblers coming in through a window beside the survivor, one every three seconds; an axe",
    seed = 19, duration = 30, weapon = "axe", character = "average",
    zeds = { { x = 2.5, y = 0, kind = "shambler", over = WINDOW }, { x = 5, y = 0, kind = "shambler", over = WINDOW } },
    waves = {
        { t = 3, { x = 5, y = 0.5, kind = "shambler", over = WINDOW } },
        { t = 8, { x = 7, y = -0.5, kind = "fast", over = WINDOW } },
        { t = 9, { x = 5, y = 0, kind = "shambler", over = WINDOW } },
    } }
S[#S + 1] = { name = "fence-file", about = "Zombies coming over a low fence one after the other; a crowbar",
    seed = 37, duration = 45, weapon = "crowbar", character = "average",
    zeds = { { x = 4.5, y = 0, kind = "shambler", over = FENCE } },
    waves = {
        { t = 3, { x = 6, y = 2, kind = "shambler", over = FENCE } },
        { t = 8, { x = 8, y = -2, kind = "fast", over = FENCE } },
        { t = 13, { x = 6, y = 0, kind = "shambler", over = FENCE } },
    } }
S[#S + 1] = { name = "fence-pair", about = "Two shamblers coming over a low fence side by side; an axe",
    seed = 38, duration = 35, weapon = "axe", character = "average",
    zeds = { { x = 4, y = -0.8, kind = "shambler", over = FENCE }, { x = 4.2, y = 0.8, kind = "shambler", over = FENCE } } }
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
S[#S + 1] = { name = "standoff-shambler", about = "A shambler that sees the survivor but stops coming 3.9 tiles off (run m18), which must be killed; an axe",
    seed = 33, duration = 40, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = 8, y = 0.5, kind = "shambler", pause = { at = 3.9, seconds = 1000, wake = 1.4 } } } }
S[#S + 1] = { name = "standoff-still", about = "A shambler that sees the survivor, stops coming 3 tiles off and never comes on, which must be killed; an axe",
    seed = 36, duration = 40, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = 6, y = 0.5, kind = "shambler", pause = { at = 3, seconds = 1000 } } } }
S[#S + 1] = { name = "standoff-crawler", about = "A crawler that sees the survivor but never comes from 5 tiles off (runs m20 and m21), which must be killed; an axe",
    seed = 34, duration = 40, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = 5.1, y = 0.5, kind = "crawler", pause = { at = 9, seconds = 1000 } } } }
S[#S + 1] = { name = "standoff-and-fast", about = "A shambler standing off at 3 tiles while a fast one comes from behind, both of which must be killed; an axe",
    seed = 35, duration = 40, weapon = "axe", character = "average", kills = 2,
    zeds = { { x = 3, y = 0.5, kind = "shambler", pause = { at = 9, seconds = 1000, wake = 1.4 } }, { x = -9, y = -1, kind = "fast" } } }

S[#S + 1] = { name = "unarmed-sprinters", about = "Bare hands and three sprinters from one side at fifteen tiles and more (the lab's field-sprinter-pack): nothing to gain by standing; away",
    seed = 54, duration = 25, weapon = "hands", character = "average",
    zeds = { { x = 15, y = 0, kind = "sprinter" }, { x = 17, y = 2, kind = "sprinter" }, { x = 19, y = -2, kind = "sprinter" } } }
S[#S + 1] = { name = "unarmed-crowd", about = "Bare hands and six fast shamblers with a sprinter among them closing from one side (the lab's horde-with-sprinters): away",
    seed = 55, duration = 30, weapon = "hands", character = "average",
    zeds = { { x = 9, y = 0, kind = "fast" }, { x = 10, y = 2, kind = "fast" }, { x = 11, y = -2, kind = "fast" }, { x = 12, y = 1, kind = "fast" },
        { x = 13, y = -1, kind = "fast" }, { x = 14, y = 3, kind = "fast" }, { x = 16, y = 0, kind = "sprinter" } } }

-- Runners: hordes of sprinters, which no jog leaves behind and a sprint only for as long as the survivor's endurance lasts.
do
    S[#S + 1] = { name = "sprinter-horde", about = "Eight sprinters in a ring fifteen to twenty tiles off; an axe",
        seed = 61, duration = 40, weapon = "axe", character = "average",
        zeds = (function()
            local out = {}
            for k = 1, 8 do
                local a, r = (k - 1) * math.pi / 4 + 0.2, 15 + (k % 3) * 2.5
                out[k] = { x = r * math.cos(a), y = r * math.sin(a), kind = "sprinter" }
            end
            return out
        end)() }
    S[#S + 1] = { name = "sprinter-pack-waves", about = "Normal luck: six sprinters from one side at twenty-five tiles and six more ten seconds later from another; an axe",
        profile = "normal", jitter = 0.02, seed = 62, duration = 45, weapon = "axe", character = "average",
        zeds = { { x = 25, y = 0, kind = "sprinter" }, { x = 26, y = 2, kind = "sprinter" }, { x = 27, y = -2, kind = "sprinter" },
            { x = 28, y = 1, kind = "sprinter" }, { x = 29, y = -1, kind = "sprinter" }, { x = 30, y = 3, kind = "sprinter" } },
        waves = { { t = 10, { x = -3, y = 25, kind = "sprinter" }, { x = 0, y = 26, kind = "sprinter" }, { x = 3, y = 27, kind = "sprinter" },
            { x = -2, y = 28, kind = "sprinter" }, { x = 2, y = 29, kind = "sprinter" }, { x = 0, y = 30, kind = "sprinter" } } } }
    S[#S + 1] = { name = "sprinter-horde-tired", about = "Six sprinters at twenty tiles against a survivor at half endurance; a bat",
        seed = 63, duration = 40, weapon = "bat", character = "average", endurance = 0.5,
        zeds = { { x = 20, y = 0, kind = "sprinter" }, { x = -20, y = 1, kind = "sprinter" }, { x = 1, y = 20, kind = "sprinter" },
            { x = -1, y = -20, kind = "sprinter" }, { x = 14, y = 14, kind = "sprinter" }, { x = -14, y = -14, kind = "sprinter" } } }
end

-- Ground and crowds: what the game's catalog lost or only just held, in the fast world.
do
    -- The end of a fenced yard seven squares wide, its tall fence on three sides and open to the north, eight fast
    -- shamblers coming down it (the lab's yard-fast): the one way out is over the fence.
    local rows = {}
    rows[#rows + 1] = "...ggggggg..."
    for _ = 1, 15 do rows[#rows + 1] = "...yyyyyyy..." end
    rows[#rows + 1] = "...yyy@yyy..."
    rows[#rows + 1] = "............."
    local zeds = {}
    for k = 1, 8 do zeds[k] = { x = (k % 4 - 1.5) * 1.2, y = -8 - math.floor((k - 1) / 4) * 3 - (k % 2), kind = "fast" } end
    S[#S + 1] = { name = "yard-fast", about = "The end of a fenced yard, eight fast shamblers coming down it: out over its tall fence; bare hands",
        seed = 51, duration = 40, weapon = "hands", character = "average", ground = { rows = rows, edges = { ["y."] = "wall" }, start = "y" }, zeds = zeds }
end
do
    -- A road horde (the lab's road-open): six from up the road and six from down it every five seconds, two from the
    -- sides, a fast one in every group and a sprinter in every third, for half a minute: fifty by the end.
    local waves = {}
    local seed = 4242
    local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
    for k = 0, 5 do
        local wave = { t = 5 * k, fixed = true }
        for j = 1, 3 do
            wave[#wave + 1] = { x = (rnd() * 2 - 1) * 3, y = -16 - rnd() * 4, kind = j == 1 and "fast" or "shambler" }
            wave[#wave + 1] = { x = (rnd() * 2 - 1) * 3, y = 16 + rnd() * 4, kind = (j == 1 and k % 3 == 2) and "sprinter" or "shambler" }
        end
        wave[#wave + 1] = { x = 15 + rnd() * 3, y = (rnd() * 2 - 1) * 6, kind = "shambler" }
        wave[#wave + 1] = { x = -15 - rnd() * 3, y = (rnd() * 2 - 1) * 6, kind = k % 2 == 0 and "fast" or "shambler" }
        waves[#waves + 1] = wave
    end
    S[#S + 1] = { name = "road-horde", about = "A horde building up from up the road, down it and both sides, fifty in half a minute; an axe",
        seed = 52, duration = 60, weapon = "axe", character = "average", zeds = {}, waves = waves }
end
do
    -- A crossroads between four houses (the lab's waves-town): two from every street every eight seconds, a fast one
    -- among them, for a minute and a half; three to be killed.
    local rows = {}
    local block = "#######"
    for j = 1, 21 do
        if j <= 7 or j >= 15 then rows[j] = "..." .. block .. "......." .. block .. "..." else rows[j] = "..........................." end
    end
    rows[11] = "............." .. "@" .. "............."
    local waves = {}
    local streets = { { 0, -14 }, { 14, 0 }, { 0, 14 }, { -14, 0 } }
    for k = 0, 8 do
        local st = streets[k % 4 + 1]
        waves[#waves + 1] = { t = 8 * k, fixed = true, { x = st[1] + (st[1] == 0 and 1 or 0), y = st[2] + (st[2] == 0 and 1 or 0), kind = k % 3 == 1 and "fast" or "shambler" },
            { x = st[1] - (st[1] == 0 and 1.5 or 0), y = st[2] - (st[2] == 0 and 1.5 or 0), kind = "shambler" } }
    end
    S[#S + 1] = { name = "town-wave", about = "Normal luck: zombies from every street of a crossroads between four houses for a minute and a half, and a crowbar: kill three",
        profile = "normal", jitter = 0.02, seed = 53, duration = 100, weapon = "crowbar", character = "average", kills = 3,
        ground = { rows = rows }, zeds = { { x = 9, y = 1, kind = "shambler" } }, waves = waves }
end

-- A shut entry and a joined upper floor, with no action specific to either map.
S[#S + 1] = { name = "door-breach", about = "A worn locked door with two pursuers arriving outside; an axe",
    seed = 81, duration = 30, weapon = "axe", character = "average",
    ground = { rows = {"########", "#..@ii.#", "########"}, start = "i",
        edges = { ["i."] = false }, doors = { { a = {0, 0, 0}, b = {-1, 0, 0}, locked = true, health = 12 } } },
    zeds = { { x = -1.3, y = 0, kind = "fast" }, { x = -2.3, y = 0, kind = "fast" } } }
S[#S + 1] = { name = "stair-pursuit", about = "A fast shambler in the hall below and another due behind it; an axe on the landing",
    seed = 82, duration = 30, weapon = "axe", character = "average", floor = 1, at = { -1.5, 0.5 },
    ground = { rows = {"########", "#..@ii.#", "########"}, start = "i",
        floors = { [1] = {"        ", " ii     "} }, stairs = { {1, 0, 0, "W"} } },
    zeds = { { x = 4.3, y = 0, kind = "fast" }, { x = 4.8, y = 0, kind = "fast", noticeIn = 4 } } }

-- Fair and kind luck, last.
S[#S + 1] = { name = "normal-lone-shambler", about = "Normal luck: one shambler and an axe", profile = "normal", jitter = 0.02,
    seed = 31, duration = 25, weapon = "axe", character = "average",
    zeds = { { x = 6, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "normal-crawler-stunlock", about = "Normal luck: a crawler at hand attacking again and again as a shambler comes, one of which must be killed; an axe",
    profile = "normal", jitter = 0.02, seed = 26, duration = 25, weapon = "axe", character = "average", kills = 1,
    zeds = { { x = 0.7, y = 0, kind = "crawler" }, { x = -6, y = 1, kind = "shambler" } } }
-- The lab's fights (fight-shambler-trio, fight-fast-pair, fight-mixed-types, fight-all-four) as the game has them:
-- normal luck, each zombie with a walk of its own, every one to be killed. They guard against a survivor that
-- keeps out of fights it wins in the game.
S[#S + 1] = { name = "normal-trio", about = "Normal luck: three shamblers from one side and a baseball bat: kill all three", profile = "normal", jitter = 0.02,
    seed = 41, duration = 75, weapon = "bat", character = "average", kills = 3,
    zeds = { { x = 9, y = 1.5, kind = "shambler" }, { x = 10, y = -2, kind = "shambler" }, { x = 11, y = 0.5, kind = "shambler" } } }
S[#S + 1] = { name = "normal-fast-pair", about = "Normal luck: two fast shamblers and an axe: kill both", profile = "normal", jitter = 0.02,
    seed = 42, duration = 60, weapon = "axe", character = "average", kills = 2,
    zeds = { { x = 11, y = 1, kind = "fast" }, { x = -9, y = 4, kind = "fast" } } }
S[#S + 1] = { name = "normal-mixed", about = "Normal luck: a crawler, a shambler and a fast shambler from three sides, and an axe: kill all three", profile = "normal", jitter = 0.02,
    seed = 43, duration = 75, weapon = "axe", character = "average", kills = 3,
    zeds = { { x = 6, y = 1, kind = "crawler" }, { x = -8, y = -2, kind = "shambler" }, { x = 0, y = 10, kind = "fast" } } }
S[#S + 1] = { name = "normal-all-four", about = "Normal luck: one of each kind from four sides, and an axe: kill all four", profile = "normal", jitter = 0.02,
    seed = 44, duration = 90, weapon = "axe", character = "average", kills = 4,
    zeds = { { x = 7, y = 1, kind = "crawler" }, { x = -9, y = -2, kind = "shambler" }, { x = 0, y = 12, kind = "fast" }, { x = 1, y = -16, kind = "sprinter" } } }
S[#S + 1] = { name = "normal-stragglers", about = "Normal luck: six of three kinds strung out from several sides (run m26), and an axe: kill four", profile = "normal", jitter = 0.02,
    seed = 45, duration = 110, weapon = "axe", character = "average", kills = 4,
    zeds = { { x = 7, y = 1, kind = "crawler" }, { x = -9, y = -3, kind = "shambler" }, { x = 3, y = 12, kind = "fast" }, { x = 9, y = -9, kind = "shambler" },
        { x = -13, y = 5, kind = "shambler" }, { x = -6, y = -13, kind = "shambler" } } }
S[#S + 1] = { name = "normal-unarmed-shambler", about = "Normal luck: one shambler and bare hands (the lab's fight-unarmed-shambler): shove it down and stomp it dead", profile = "normal", jitter = 0.02,
    seed = 46, duration = 60, weapon = "hands", character = "average", kills = 1,
    zeds = { { x = 12, y = 1, kind = "shambler" } } }
S[#S + 1] = { name = "happy-veteran-pair", about = "Good luck: a veteran with an axe and two shamblers", profile = "happy", jitter = 0,
    seed = 32, duration = 30, weapon = "axe", character = "veteran",
    zeds = { { x = 5, y = 1, kind = "shambler" }, { x = -6, y = 2, kind = "shambler" } } }

-- The scenarios a weapon sweep (`zw-lab arena --weapons`) fights with every class of weapon:
-- a tight file, a crawler underfoot (floor blows), a sprinter pair (escape and fight), a
-- window breach (a choke point) and, with normal luck, a lone shambler (can it kill at all).
S.weaponChecks = { "shambler-file", "crawler-underfoot", "sprinter-pair", "window-breach", "normal-lone-shambler" }

-- Hurt: the same fights with the survivor's legs and arms hurt at the stages the engine's own rules give (Arena.lua:
-- INJURY_STAGES), and a random draw of them each round. Judged by survival alone: hurt, leaving can be the better choice,
-- and what is removed is reported beside it.
do
    local hurts = {
        { "limp", "a light limp (a splinted leg fracture: WalkInjury 0.5)", { walkInjury = 0.5 } },
        { "limp-heavy", "a heavy limp on the left (a fresh leg fracture: WalkInjury -1)", { walkInjury = -1.0 } },
        { "arm", "a fresh fracture in the right forearm and the arms in pain", { arms = 0, armPain = 60 } },
        { "hurt", "a heavy limp, a splinted forearm and the arms in pain", { walkInjury = 1.0, arms = 0.5, armPain = 60 } },
        { "random", "injuries drawn at random each round", "random" },
    }
    local bases = {}
    for _, sc in ipairs(S) do
        if sc.name == "normal-fast-pair" or sc.name == "normal-trio" or sc.name == "road-horde" then bases[#bases + 1] = sc end
    end
    for _, base in ipairs(bases) do
        for _, h in ipairs(hurts) do
            local sc = {}
            for k, v in pairs(base) do sc[k] = v end
            sc.name, sc.about, sc.injuries, sc.kills = base.name .. "-" .. h[1], base.about .. "; " .. h[2], h[3], nil
            S[#S + 1] = sc
        end
    end
end

-- Getting clear (`clear`): won only unbitten with every zombie still about having lost the survivor, kept beyond where
-- it finds it again for as long as it remembers it (Sim's `lose`: Rules.visionRadius, Rules.forget).
S[#S + 1] = { name = "shake-shamblers", about = "Four shamblers coming from one side and bare hands: get clear of them",
    seed = 71, duration = 60, weapon = "hands", character = "average", clear = true,
    zeds = { { x = 9, y = 0, kind = "shambler" }, { x = 10, y = 2, kind = "shambler" }, { x = 10, y = -2, kind = "shambler" },
        { x = 11, y = 0.5, kind = "shambler" } } }
S[#S + 1] = { name = "shake-fast", about = "Three fast shamblers coming from one side and bare hands: get clear of them",
    seed = 72, duration = 70, weapon = "hands", character = "average", clear = true,
    zeds = { { x = 10, y = 0, kind = "fast" }, { x = 10.5, y = 1.5, kind = "fast" }, { x = 10.5, y = -1.5, kind = "fast" } } }

return S
