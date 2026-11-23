-- ZedWatch destination planner. Pure Lua: all terrain knowledge comes through `world`.
--
-- world interface (Sense implements it over the live cell; tests use a grid double):
--   world:walkable(x, y, z)          -> boolean
--   world:cover(x, y, z)             -> 0 (open) .. 1 (tree); bushes and brush in between
--   world:losClear(x0, y0, x1, y1, z) -> boolean, true when sight passes between the points
--   world:indoors(x, y, z)           -> boolean
--
-- Every candidate destination is scored on what keeps a survivor alive: nobody can cut the
-- route off, the destination is not crowded or a dead end, forests are avoided unless their
-- cover is worth more than their drag, and once pursuers lose sight of us we prefer places
-- they cannot see from where they last saw us.

local Model = require "ZedWatch/Model"
local Threat = require "ZedWatch/Threat"

local Planner = {}

Planner.DIRECTIONS = 16
Planner.RADII = { 3, 6, 10, 15, 22 }
Planner.SAMPLE_STEP = 1.5
Planner.SAFETY = 1.6          -- seconds a zombie must arrive after us at any route point
Planner.LOS_CANDIDATES = 12   -- line-of-sight checks only for the best preliminary candidates
Planner.IDLE_NOTICE_DELAY = 1.2
Planner.IDLE_WEIGHT = 0.6
-- A horde (this many standing zombies within the relevant radius) closes into a ring that
-- no nearby destination escapes: look past it, and weigh every bearing by the whole horde
-- behind it, not only the nearest few dozen the route checks see.
Planner.HORDE = 30
Planner.BREAKOUT_RADII = { 30, 38 }

Planner.W = {
    progress = 3.0,     -- moving away from pursuers
    intercept = 9.0,    -- some zombie can reach a route point before us
    crowd = 2.5,        -- zombies around the destination (idle ones included)
    tree = 3.0,         -- forest drag along the route (moving through trees also scratches)
    hidden = 4.0,       -- destination out of sight of pursuers and the last-seen spot
    open = 1.5,         -- room to keep moving from the destination
    travel = 0.06,      -- per second of travel: prefer the nearer of equal options
    stick = 2.0,        -- keep the current goal unless something is clearly better
    detour = 1.0,       -- straight line blocked: the real path is longer and less certain
    entry = 2.5,        -- a door or window that can be put between us and pursuers
    enclosure = 5.0,    -- share of directions around the destination blocked by zombies
    mass = 1.0,         -- per ten zombies of a horde on the destination's bearing
}

Planner.ENCLOSURE_RADIUS = 9
Planner.ENCLOSURE_CANDIDATES = 24

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end
Planner.dist = dist

-- Candidate destinations: rings around the player, points of interest, and the current goal.
-- `far` adds the breakout rings beyond a horde.
function Planner.candidates(me, world, pois, current, far)
    local out = {}
    local radii = Planner.RADII
    if far then
        radii = {}
        for _, r in ipairs(Planner.RADII) do radii[#radii + 1] = r end
        for _, r in ipairs(Planner.BREAKOUT_RADII) do radii[#radii + 1] = r end
    end
    for _, r in ipairs(radii) do
        for i = 0, Planner.DIRECTIONS - 1 do
            local a = (i + (r % 2) * 0.5) * (2 * math.pi / Planner.DIRECTIONS)
            local x = math.floor(me.x + math.cos(a) * r) + 0.5
            local y = math.floor(me.y + math.sin(a) * r) + 0.5
            -- From outside, buildings are entered only through their doors and windows (the
            -- entry candidates): an interior square behind a wall is walkable but may be
            -- unreachable, and chasing it pins the survivor against the wall.
            if world:walkable(x, y, me.z) and (me.indoors or not world:indoors(x, y, me.z)) then
                out[#out + 1] = { x = x, y = y, z = me.z, kind = "ring" }
            end
        end
    end
    for _, poi in ipairs(pois or {}) do
        out[#out + 1] = { x = poi.x, y = poi.y, z = poi.z or me.z, kind = poi.kind, poi = poi }
    end
    if current and world:walkable(current.x, current.y, me.z) then
        out[#out + 1] = { x = current.x, y = current.y, z = me.z, kind = "current" }
    end
    return out
end

-- Distance from (px, py) to the segment (ax, ay)-(bx, by).
local function segmentDist(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local l2 = dx * dx + dy * dy
    local f = l2 > 0 and math.max(0, math.min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) or 0
    return dist(px, py, ax + dx * f, ay + dy * f)
end

-- Route risk: for each route sample, could a zombie get there before we do (plus safety)?
-- Pursuers react at once; idle zombies need a moment to notice and count for less.
function Planner.interception(me, c, zeds, mySpeed)
    local length = dist(me.x, me.y, c.x, c.y)
    local steps = math.max(1, math.ceil(length / Planner.SAMPLE_STEP))
    local total = 0
    local whole = length / mySpeed + Planner.SAFETY
    for _, z in ipairs(zeds) do
        -- A zombie that cannot reach even the nearest point of the route before the whole
        -- route is done cannot cut any part of it off: skip the per-sample check.
        local delay = z.engaged and 0 or Planner.IDLE_NOTICE_DELAY
        local soonest = delay + math.max(0, segmentDist(z.x, z.y, me.x, me.y, c.x, c.y) - Model.REACH) / math.max(z.speed, 0.05)
        if not z.down and soonest < whole then
            local worst = 0
            for k = 1, steps do
                local f = k / steps
                local px, py = me.x + (c.x - me.x) * f, me.y + (c.y - me.y) * f
                local tMe = (length * f) / mySpeed
                local tZ = delay + math.max(0, dist(z.x, z.y, px, py) - Model.REACH) / math.max(z.speed, 0.05)
                local excess = (tMe + Planner.SAFETY - tZ) / Planner.SAFETY
                if excess > worst then worst = excess end
            end
            if worst > 0 then
                if worst > 2 then worst = 2 end
                total = total + worst * (z.engaged and 1 or Planner.IDLE_WEIGHT)
            end
        end
    end
    return total
end

function Planner.crowd(c, zeds)
    local total = 0
    for _, z in ipairs(zeds) do
        if not z.down then
            local d = dist(c.x, c.y, z.x, z.y)
            total = total + math.exp(-d / 5) * (z.engaged and 1 or Planner.IDLE_WEIGHT)
        end
    end
    return total
end

-- Mean change in distance from each pursuer per tile travelled, weighted by urgency.
function Planner.progress(me, c, engaged)
    if #engaged == 0 then return 0 end
    local length = math.max(1, dist(me.x, me.y, c.x, c.y))
    local sum, weights = 0, 0
    for _, z in ipairs(engaged) do
        local w = 1 / (1 + (z.ttc or 10))
        sum = sum + w * (dist(c.x, c.y, z.x, z.y) - z.dist) / length
        weights = weights + w
    end
    return sum / weights
end

function Planner.routeCover(me, c, world)
    local length = dist(me.x, me.y, c.x, c.y)
    local steps = math.max(1, math.ceil(length / Planner.SAMPLE_STEP))
    local total, blocked = 0, false
    for k = 1, steps do
        local f = k / steps
        local px, py = me.x + (c.x - me.x) * f, me.y + (c.y - me.y) * f
        total = total + world:cover(px, py, me.z)
        if k < steps and not world:walkable(px, py, me.z) then blocked = true end
    end
    return total / steps, blocked
end

-- Share of the circle around (x, y) blocked by non-downed zombies within `radius`, each
-- covering +-35 degrees (36 bins of 10 degrees). A destination still inside a closing ring
-- scores high; one at the ring's gap scores low.
function Planner.enclosure(x, y, zeds, radius)
    local bins, blocked = {}, 0
    for _, z in ipairs(zeds) do
        if not z.down then
            local dx, dy = z.x - x, z.y - y
            if dx * dx + dy * dy <= radius * radius then
                local centre = math.floor((math.atan2(dy, dx) + math.pi) / (2 * math.pi) * 36)
                for k = centre - 3, centre + 3 do
                    local b = (k + 36) % 36   -- Kahlua's % keeps a negative dividend's sign
                    if not bins[b] then bins[b] = true; blocked = blocked + 1 end
                end
            end
        end
    end
    return blocked / 36
end

-- Zombies of a horde on the bearing of `c` (its sector counts fully, the two beside it by
-- half), in tens.
function Planner.mass(me, c, sectors)
    local n = #sectors
    if n == 0 then return 0 end
    local k = Threat.sector(c.x - me.x, c.y - me.y, n)
    -- Kahlua's % keeps the sign of the dividend (Java semantics): wrap by hand.
    local left, right = k == 1 and n or k - 1, k == n and 1 or k + 1
    return (sectors[k] + 0.5 * (sectors[left] + sectors[right])) / 10
end

function Planner.openness(c, world)
    local free = 0
    for i = 0, 7 do
        local a = i * math.pi / 4
        if world:walkable(c.x + math.cos(a) * 3, c.y + math.sin(a) * 3, c.z) then free = free + 1 end
    end
    return free / 8
end

-- Score all candidates. ctx: { me, summary, world, pois, current, mySpeed, wantHide }
-- Returns the best candidate (with .score and .why) and the scored list.
function Planner.plan(ctx)
    local me, summary, world = ctx.me, ctx.summary, ctx.world
    local W = Planner.W
    local horde = (summary.horde or 0) >= Planner.HORDE and #summary.engaged > 0
    local list = Planner.candidates(me, world, ctx.pois, ctx.current, horde)
    local mySpeed = math.max(ctx.mySpeed or Model.playerPrior.walk, 0.3)
    -- How much concealment is worth: high when we cannot simply outpace the pursuers.
    local outpaced = summary.pursuitSpeed >= mySpeed * 0.9
    local hideValue = (#summary.engaged > 0 or ctx.wantHide) and (outpaced and 1.5 or 1.0) or 0.3
    for _, c in ipairs(list) do
        local travel = dist(me.x, me.y, c.x, c.y)
        local cover, blocked = Planner.routeCover(me, c, world)
        c.terms = {
            progress = Planner.progress(me, c, summary.engaged),
            intercept = Planner.interception(me, c, summary.all, mySpeed),
            crowd = Planner.crowd(c, summary.all),
            tree = cover + world:cover(c.x, c.y, c.z) * 0.5,
            open = Planner.openness(c, world),
            travel = travel / mySpeed,
            detour = blocked and 1 or 0,
            stick = (ctx.current and dist(c.x, c.y, ctx.current.x, ctx.current.y) < 2.5) and 1 or 0,
            entry = (c.poi and c.poi.entry) and (c.poi.safehouse and 2 or 1) or 0,
            mass = horde and Planner.mass(me, c, summary.sectors or {}) or 0,
        }
        local t = c.terms
        -- Trees cost less when they are the way to break sight of slow pursuers, but never
        -- little: moving through them slows the survivor and scratches every ~1.3 s.
        local treeWeight = W.tree * ((summary.seen and not outpaced) and 0.7 or 1)
        c.score = W.progress * t.progress - W.intercept * t.intercept - W.crowd * t.crowd
            - treeWeight * t.tree + W.open * t.open - W.travel * t.travel - W.detour * t.detour
            + W.stick * t.stick + W.entry * t.entry * hideValue - W.mass * t.mass
        if t.open < 0.4 and not (c.poi and c.poi.entry) then c.score = c.score - 2 end
        for _, bad in ipairs(ctx.avoid or {}) do
            if dist(c.x, c.y, bad.x, bad.y) < 3.5 then c.score = c.score - 6 end
        end
    end
    table.sort(list, function(a, b) return a.score > b.score end)
    -- Enclosure needs every zombie per candidate; refine the leading candidates only.
    if #summary.engaged > 0 then
        for i = 1, math.min(Planner.ENCLOSURE_CANDIDATES, #list) do
            local c = list[i]
            c.terms.enclosure = Planner.enclosure(c.x, c.y, summary.all, Planner.ENCLOSURE_RADIUS)
            c.score = c.score - W.enclosure * c.terms.enclosure
        end
        table.sort(list, function(a, b) return a.score > b.score end)
    end
    -- Line of sight is expensive; refine only the leading candidates. While hiding from
    -- zombies that have not noticed us, every nearby zombie is a potential watcher.
    local lastSeen = summary.lastSeen
    local watchers = {}
    local pool = (ctx.wantHide and #summary.engaged == 0) and summary.all or summary.engaged
    for _, z in ipairs(pool) do
        if z.dist < 20 or pool == summary.engaged then watchers[#watchers + 1] = z end
    end
    -- Each sight check is a Java call: the nearest dozen watchers decide concealment.
    table.sort(watchers, function(a, b) return a.dist < b.dist end)
    for i = #watchers, 13, -1 do watchers[i] = nil end
    for i = 1, math.min(Planner.LOS_CANDIDATES, #list) do
        local c = list[i]
        local seenBy = 0
        for _, z in ipairs(watchers) do
            if dist(z.x, z.y, c.x, c.y) < 30 and world:losClear(z.x, z.y, c.x, c.y, c.z) then
                seenBy = seenBy + 1
            end
        end
        local fromLast = lastSeen and summary.sinceSeen < Threat.ENGAGE_MEMORY
            and world:losClear(lastSeen.x, lastSeen.y, c.x, c.y, c.z) or false
        local hidden = (seenBy == 0 and not fromLast) and 1 or -math.min(seenBy, 3) * 0.3
        c.terms.hidden = hidden
        c.score = c.score + W.hidden * hidden * hideValue
    end
    table.sort(list, function(a, b) return a.score > b.score end)
    local best = list[1]
    if best then
        local t = best.terms
        best.why = string.format("to=%.0f,%.0f prog=%.2f int=%.2f crowd=%.2f encl=%.2f tree=%.2f hid=%s open=%.2f mass=%.1f",
            best.x, best.y, t.progress, t.intercept, t.crowd, t.enclosure or 0, t.tree, tostring(t.hidden), t.open, t.mass)
    end
    return best, list
end

return Planner
