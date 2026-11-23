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
Planner.SAFETY = 1.6          -- seconds a zombie must be from any route point when we pass it
Planner.LOS_CANDIDATES = 12   -- line-of-sight checks only for the best preliminary candidates
Planner.IDLE_NOTICE_DELAY = 1.2
Planner.IDLE_WEIGHT = 0.6
-- A horde (this many standing zombies within the relevant radius) closes into a ring that
-- no nearby destination escapes: look past it, and weigh every bearing by the whole horde
-- behind it, not only the nearest few dozen the route checks see.
Planner.HORDE = 30
Planner.BREAKOUT_RADII = { 30, 38 }
-- A closing ring: pursuers on every side of the survivor (covering this share of the
-- directions around it). Every destination still inside the ring is a trap that closes in
-- seconds, so the way out is looked for past it, and enclosure weighs RING_ENCLOSURE times
-- as much.
Planner.RING = 0.75
Planner.RING_ENCLOSURE = 3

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

local sqrt, exp = math.sqrt, math.exp

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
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

-- Points along the straight route from `me` to `c`, every SAMPLE_STEP tiles (the last at c),
-- and when we reach each at mySpeed. Route checks share them.
function Planner.samples(me, c, mySpeed)
    local length = dist(me.x, me.y, c.x, c.y)
    local steps = math.max(1, math.ceil(length / Planner.SAMPLE_STEP))
    local px, py, tMe = {}, {}, {}
    for k = 1, steps do
        local f = k / steps
        px[k], py[k] = me.x + (c.x - me.x) * f, me.y + (c.y - me.y) * f
        if mySpeed then tMe[k] = (length * f) / mySpeed end
    end
    return { n = steps, x = px, y = py, t = tMe, length = length }
end

-- The zombies route checks weigh, prepared once per plan: upright ones, with the moment they
-- react (pursuers at once, idle ones after noticing), their pace and their weight.
function Planner.prepare(zeds)
    local out = {}
    for _, z in ipairs(zeds) do
        if not z.down then
            out[#out + 1] = { x = z.x, y = z.y, delay = z.engaged and 0 or Planner.IDLE_NOTICE_DELAY,
                speed = math.max(z.speed, 0.05), weight = z.engaged and 1 or Planner.IDLE_WEIGHT }
        end
    end
    return out
end

-- Route risk: for each route sample, how soon after we pass it could a zombie be on it?
-- Within SAFETY seconds counts, sooner counts more. Zombies chase where we are, as the
-- engine's path finding does, rather than heading for points ahead of us, so each one is
-- followed along its pursuit curve as we run the route. Pursuers react at once; idle zombies
-- need a moment to notice and count for less. Lunges are left to close combat (Brain), which
-- plays them out: counted here on top of the safety margin, they mark nearly every way out
-- as cut off (measured in the arena). `samples` (Planner.samples) and `prepared`
-- (Planner.prepare) may be passed in when known.
function Planner.interception(me, c, zeds, mySpeed, samples, prepared)
    samples = samples or Planner.samples(me, c, mySpeed)
    prepared = prepared or Planner.prepare(zeds)
    local steps, px, py, tMe = samples.n, samples.x, samples.y, samples.t
    local reach, safety = Model.REACH, Planner.SAFETY
    local whole = samples.length / mySpeed + safety
    local mx, my = me.x, me.y
    local dx, dy = c.x - mx, c.y - my
    local l2 = dx * dx + dy * dy
    local total = 0
    for i = 1, #prepared do
        local z = prepared[i]
        local zx, zy, delay, speed = z.x, z.y, z.delay, z.speed
        -- A zombie that cannot reach even the nearest point of the route before the whole
        -- route is done cannot cut any part of it off: skip the per-sample check (chasing
        -- us, it is never nearer a point than heading straight for it would bring it).
        local f = 0
        if l2 > 0 then
            f = ((zx - mx) * dx + (zy - my) * dy) / l2
            if f > 1 then f = 1 end
            if f < 0 then f = 0 end
        end
        local qx, qy = zx - (mx + dx * f), zy - (my + dy * f)
        local gap = sqrt(qx * qx + qy * qy) - reach
        if gap < 0 then gap = 0 end
        if delay + gap / speed < whole then
            local worst = 0
            local ux, uy, tPrev = mx, my, 0
            for k = 1, steps do
                local tk = tMe[k]
                -- Since the last sample it has chased where we were then (once it reacts).
                local run = tk - (tPrev > delay and tPrev or delay)
                if run > 0 then
                    local ex, ey = ux - zx, uy - zy
                    local d = sqrt(ex * ex + ey * ey)
                    if d > 1e-6 then
                        local len = speed * run
                        if len > d then len = d end
                        zx, zy = zx + ex / d * len, zy + ey / d * len
                    end
                end
                local ex, ey = zx - px[k], zy - py[k]
                local r = sqrt(ex * ex + ey * ey) - reach
                if r < 0 then r = 0 end
                local after = (tk < delay and delay - tk or 0) + r / speed
                local excess = (safety - after) / safety
                if excess > worst then worst = excess end
                ux, uy, tPrev = px[k], py[k], tk
            end
            if worst > 0 then
                if worst > 2 then worst = 2 end
                total = total + worst * z.weight
            end
        end
    end
    return total
end

function Planner.crowd(c, zeds, prepared)
    prepared = prepared or Planner.prepare(zeds)
    local total = 0
    local cx, cy = c.x, c.y
    for i = 1, #prepared do
        local z = prepared[i]
        local ex, ey = cx - z.x, cy - z.y
        total = total + exp(-sqrt(ex * ex + ey * ey) / 5) * z.weight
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

function Planner.routeCover(me, c, world, samples)
    samples = samples or Planner.samples(me, c)
    local steps, px, py = samples.n, samples.x, samples.y
    local total, blocked = 0, false
    for k = 1, steps do
        total = total + world:cover(px[k], py[k], me.z)
        if k < steps and not world:walkable(px[k], py[k], me.z) then blocked = true end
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

local OPEN_X, OPEN_Y = {}, {}
for i = 0, 7 do
    local a = i * math.pi / 4
    OPEN_X[i + 1], OPEN_Y[i + 1] = math.cos(a) * 3, math.sin(a) * 3
end

function Planner.openness(c, world)
    local free = 0
    for i = 1, 8 do
        if world:walkable(c.x + OPEN_X[i], c.y + OPEN_Y[i], c.z) then free = free + 1 end
    end
    return free / 8
end

-- Are pursuers closing a ring around the survivor?
function Planner.closingRing(me, summary)
    return #summary.engaged >= 3
        and Planner.enclosure(me.x, me.y, summary.engaged, Planner.ENCLOSURE_RADIUS) >= Planner.RING
end

-- The pace routes are judged at: the current gait's, raised to a jog when getting out past a
-- horde or a closing ring (at a walk every way past the ring looks cut off).
function Planner.judgeSpeed(me, summary, model, gait)
    local speed = model:playerSpeed(gait)
    if #summary.engaged > 0 and me.canRun ~= false
        and ((summary.horde or 0) >= Planner.HORDE or Planner.closingRing(me, summary)) then
        speed = math.max(speed, model:playerSpeed("run"))
    end
    return speed
end

-- Score all candidates. ctx: { me, summary, world, pois, current, mySpeed, wantHide }
-- Returns the best candidate (with .score and .why) and the scored list.
function Planner.plan(ctx)
    local me, summary, world = ctx.me, ctx.summary, ctx.world
    local W = Planner.W
    local horde = (summary.horde or 0) >= Planner.HORDE and #summary.engaged > 0
    local ring = Planner.closingRing(me, summary)
    local list = Planner.candidates(me, world, ctx.pois, ctx.current, horde or ring)
    local mySpeed = math.max(ctx.mySpeed or Model.playerPrior.walk, 0.3)
    -- How much concealment is worth: high when we cannot simply outpace the pursuers.
    local outpaced = summary.pursuitSpeed >= mySpeed * 0.9
    local hideValue = (#summary.engaged > 0 or ctx.wantHide) and (outpaced and 1.5 or 1.0) or 0.3
    local prepared = Planner.prepare(summary.all)
    for _, c in ipairs(list) do
        local samples = Planner.samples(me, c, mySpeed)
        local travel = samples.length
        local cover, blocked = Planner.routeCover(me, c, world, samples)
        c.terms = {
            progress = Planner.progress(me, c, summary.engaged),
            intercept = Planner.interception(me, c, summary.all, mySpeed, samples, prepared),
            crowd = Planner.crowd(c, summary.all, prepared),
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
    -- Enclosure needs every zombie per candidate; refine the leading candidates only (in a
    -- closing ring, every candidate: the way out may score poorly before it).
    if #summary.engaged > 0 then
        local weight = W.enclosure * (ring and Planner.RING_ENCLOSURE or 1)
        for i = 1, ring and #list or math.min(Planner.ENCLOSURE_CANDIDATES, #list) do
            local c = list[i]
            c.terms.enclosure = Planner.enclosure(c.x, c.y, summary.all, Planner.ENCLOSURE_RADIUS)
            c.score = c.score - weight * c.terms.enclosure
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
        best.why = string.format("to=%.0f,%.0f prog=%.2f int=%.2f crowd=%.2f encl=%.2f tree=%.2f hid=%s open=%.2f mass=%.1f%s",
            best.x, best.y, t.progress, t.intercept, t.crowd, t.enclosure or 0, t.tree, tostring(t.hidden), t.open, t.mass,
            ring and " ring" or "")
    end
    return best, list
end

return Planner
