-- ZedWatch planner: the one decision about what the survivor does. Pure Lua: all terrain knowledge comes through
-- `world`, everything else through the view.
--
-- One objective (docs/direction.md): never bitten; within that, what threatens the survivor removed soonest at the
-- least cost. One way of deciding: every option there is (fight where it stands, walk out to meet what comes, fight
-- backing off along a way, leave along a way at a gait, something the game offers on the way: a climb, a window, a
-- door to shut) is played forward in the model (Rollout.lua), under the worst the game has been measured to do
-- (Rules.doom) and under what it usually does (Rules.normal). An option is safe when the worst leaves the survivor
-- unbitten; among the safe ones the one that usually removes the most, soonest, at the least endurance is taken; with
-- none safe, the one that usually ends unbitten, or is bitten latest. Nothing here weighs one thing against another
-- by a typed weight, and no threshold says when a fight is too big: the play does.
--
-- world interface (Sense implements it over the live cell; tests and the arena use a grid double):
--   world:walkable(x, y, z)          -> boolean
--   world:cover(x, y, z)             -> 0 (open) .. 1 (tree)
--   world:losClear(x0, y0, x1, y1, z) -> boolean, true when sight passes between the points
--   world:indoors(x, y, z)           -> boolean
--   world:step(x0, y0, x1, y1, z)    -> Route's, where there is one: goals the straight line does not lead to are
--                                       played along the way that does

local Model = require "ZedWatch/Model"
local Rules = require "ZedWatch/Rules"
local Route = require "ZedWatch/Route"
local Combat = require "ZedWatch/Combat"
local Rollout = require "ZedWatch/Rollout"
local Order = require "ZedWatch/Order"

local Planner = {}

-- Where ways out are looked for: a search's resolution, not a judgement.
Planner.DIRECTIONS = 16
Planner.RADII = { 6, 12, 22 }
Planner.BREAKOUT_RADII = { 30, 38 }  -- ... and farther, when nothing nearer is safe
Planner.SAMPLE_STEP = 1.5
Planner.NEAR_BAD = 3.5               -- tiles: a goal this near one the path finder just failed on is not tried again yet
Planner.REFINE = 4                   -- the leading ways are played at every gait, the rest only at a jog
Planner.KITE_WAYS = 1                -- ... and the best of them fought along, backing off
Planner.SAME = 2.5                   -- tiles: a goal this near the one under way is the one under way
Planner.SLICE = 1                    -- plays between two offers to pause a plan made in slices (who makes it says when: Tactics)

local sqrt, huge = math.sqrt, math.huge

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return sqrt(dx * dx + dy * dy)
end
Planner.dist = dist

-- Candidate destinations: rings around the player, points of interest, and the current goal.
function Planner.candidates(me, world, pois, current, radii)
    local out = {}
    for k, r in ipairs(radii or Planner.RADII) do
        for i = 0, Planner.DIRECTIONS - 1 do
            local a = (i + (r % 2) * 0.5) * (2 * math.pi / Planner.DIRECTIONS)
            local x = math.floor(me.x + math.cos(a) * r) + 0.5
            local y = math.floor(me.y + math.sin(a) * r) + 0.5
            -- From outside, buildings are entered only through their doors and windows (the
            -- entry candidates): an interior square behind a wall is walkable but may be
            -- unreachable, and chasing it pins the survivor against the wall.
            if world:walkable(x, y, me.z) and (me.indoors or not world:indoors(x, y, me.z)) then
                out[#out + 1] = { x = x, y = y, z = me.z, kind = "ring", ring = k, dir = i, radius = r }
            end
        end
    end
    for _, poi in ipairs(pois or {}) do
        out[#out + 1] = { x = poi.x, y = poi.y, z = poi.z or me.z, kind = poi.kind, poi = poi }
    end
    if current and current.x and dist(me.x, me.y, current.x, current.y) > Route.THERE
        and world:walkable(current.x, current.y, me.z) then
        out[#out + 1] = { x = current.x, y = current.y, z = me.z, kind = "current" }
    end
    return out
end

-- The survivor's way to `c` as a path for the rollout: its points and when it is at each going at `speed`, slower among
-- trees as the game has it (GameFacts.trees), waiting where a step takes time on top (a fence's vault, a tall fence's
-- climb), and each such crossing as a bar to what follows: a tall fence for good (zombies do not climb one), anything else
-- for as long as it took the survivor. `way` is Route.to's (nil: straight), `floodSpeed` the pace its extras were counted at.
-- What crossing them may cost is counted at its worst (`risks`: { wallFail, wallStruggle (Climb.wall), vault = { the
-- chance a vault at each gait trips: Gait.vaultRisk } }): a tall fence's first try fails where it can, a struggle's time
-- lost on the near side, and the climb itself is struggled through; a vault that can trip does, and the survivor lies
-- for as long as a fall takes on the far side. `risk` is the chance that any of it happens at all.
function Planner.path(me, c, way, speed, gait, world, floodSpeed, risks, pause)
    local px, py, pt, bars = {}, {}, {}, nil
    local n, t, lx, ly = 0, 0, me.x, me.y
    local failedAt
    local sure = 1
    local trees = Rules.facts.trees
    local slow = (gait == "walk" or gait == "sneak") and trees.walk or trees.run
    local function leg(x, y)
        local pace = speed
        if world:cover(x, y, me.z) >= 1 then pace = speed * slow end
        t = t + dist(lx, ly, x, y) / pace
        n = n + 1
        px[n], py[n], pt[n] = x, y, t
        lx, ly = x, y
    end
    if way then
        local lat = 0
        for k = 1, way.n do
            local x, y, at = way.x[k], way.y[k], way.at[k]
            local far = dist(lx, ly, x, y)
            local extra = at - lat - far
            local trips = 0
            if extra > 0.3 then
                local seconds = extra / (floodSpeed or speed)
                local wall = way.wall and way.wall.k == k
                if risks and wall then
                    local vaults = Rules.facts.vaults
                    if (risks.wallStruggle or 0) > 0 then seconds = seconds - vaults.wall + vaults.struggle end
                    if (risks.wallFail or 0) > 0 then seconds = seconds + vaults.struggle end
                    sure = sure * (1 - (risks.wallFail or 0))
                elseif risks and risks.vault then
                    trips = risks.vault[gait] or 0
                    sure = sure * (1 - trips)
                end
                t = t + seconds
                n = n + 1
                px[n], py[n], pt[n] = lx, ly, t
                if wall and risks and (risks.wallFail or 0) > 0 then failedAt = n end
                bars = bars or {}
                -- (A tall fence holds back those behind it for as long as their way round it takes them, the extra
                -- tiles over going straight across, from the near side to the far one by the ground as they walk it;
                -- for good only where no way round is within the flood's reach. In the game, and in the arena's world,
                -- they walk round: counted as gone, a fence was a refuge it was not.)
                local round
                if wall and world.step then
                    -- (Once for each crossing a plan's ways have: the ground does not change within one.)
                    local rounds = rawget(world, "zwRounds") or {}
                    rawset(world, "zwRounds", rounds)
                    local key = string.format("%d,%d,%d,%d", math.floor(lx), math.floor(ly), math.floor(x), math.floor(y))
                    if rounds[key] == nil then
                        local g = Route.flood({ x = x, y = y, z = me.z }, Route.zombieWorld(world), 1, pause)
                        local walk = Route.walkFrom(g, lx, ly)
                        rounds[key] = walk and math.max(0, walk - dist(lx, ly, x, y)) or false
                    end
                    round = rounds[key] or nil
                end
                -- (A low fence those behind climb as they come up to it, as close combat plays it: across it from where the
                -- survivor was to where it lands, the side they come from along `nx, ny`.)
                local fence
                if not wall and far > 1e-6 then
                    fence = { kind = "fence", x = (lx + x) / 2, y = (ly + y) / 2, nx = (lx - x) / far, ny = (ly - y) / far,
                        lunges = world.fenceLunge }
                end
                bars[#bars + 1] = { leg = n + 1, wall = wall and way.wall or nil, t = t + far / speed, holds = (wall and not round) and huge or seconds, round = round, fence = fence }
            end
            leg(x, y)
            if trips > 0 then
                t = t + Rules.doom.fallTime
                n = n + 1
                px[n], py[n], pt[n] = x, y, t
            end
            lat = at
        end
    else
        local length = dist(me.x, me.y, c.x, c.y)
        local steps = math.max(1, math.ceil(length / Planner.SAMPLE_STEP))
        for k = 1, steps do
            leg(me.x + (c.x - me.x) * k / steps, me.y + (c.y - me.y) * k / steps)
        end
    end
    return { n = n, failedAt = failedAt, x = px, y = py, t = pt, bars = bars, length = way and way.length or dist(me.x, me.y, c.x, c.y), risk = 1 - sure }
end

-- Is option a better than b? Each carries: safe (unbitten under the worst), kills and cleared (what it usually
-- removes, and by when), spends (what of the survivor's it uses up: a throwable), spent (endurance), hurt (health a landing
-- usually costs), fall (its chance to end on the ground), away (it ends out of every reach), rank (its gait's), close
-- (how near anything came on the way, under the worst), slack (s until anything could touch the survivor where it ends,
-- under the worst), harm (bites it usually takes) and at (when the worst bites).
-- Times are told apart by the coarse world's step, no finer than it plays.
local function step(t) return t == huge and huge or math.floor(t / Rollout.DT + 0.5) end

function Planner.better(a, b)
    if a.safe ~= b.safe then return a.safe end
    if a.safe then
        -- (Of two that are safe only by their way out, the one that usually goes unbitten. Putting a usual bite before
        -- every kill, so that leaving beats any fight foretold to take one, was measured: the coarse world foretells a
        -- bite in fights with two or three that the arena's finer one wins unbitten, and the arena's kills fell by a fifth
        -- with no bite saved.)
        local na, nb = a.normal or a.doom or {}, b.normal or b.doom or {}
        local removedA, removedB = a.kills + (a.lost or 0), b.kills + (b.lost or 0)
        if not na.pursuit and not nb.pursuit and a.kills > 0 and b.kills > 0 and a.harm ~= b.harm then return a.harm < b.harm end
        if removedA ~= removedB then return removedA > removedB end
        if a.kills > 0 and b.kills > 0 and a.harm ~= b.harm then return a.harm < b.harm end
        if a.kills ~= b.kills then return a.kills > b.kills end
        -- (What is thrown is used up: of two that remove as many, the one that uses nothing up.)
        if (a.spends or 0) ~= (b.spends or 0) then return (a.spends or 0) < (b.spends or 0) end
        if removedA > 0 then
            local ac, bc = step(math.max(a.kills > 0 and a.cleared or 0, na.lostAt or 0)),
                step(math.max(b.kills > 0 and b.cleared or 0, nb.lostAt or 0))
            if ac ~= bc then return ac < bc end
            if a.spent ~= b.spent then return a.spent < b.spent end
        end
        -- When neither play finishes a threat, damage still makes progress if
        -- the fight can be interrupted safely at the next decision.
        if removedA == 0 then
            local dealtA, dealtB = (a.normal and na.dealt) or 0, (b.normal and nb.dealt) or 0
            if dealtA ~= dealtB then return dealtA > dealtB end
        end
        -- (A fight that removes nothing is standing still: with nothing gained by it, whatever leaves comes first. In
        -- the game a bare-handed survivor stood and was bitten by the sprinters it had been outrunning: run p3.)
        if (a.kind == "fight") ~= (b.kind == "fight") then return b.kind == "fight" end
        -- (A fall is no bite, but it is a cost: of two safe ways the one that hurts less, then the one that cannot end in
        -- one.)
        if math.abs((a.hurt or 0) - (b.hurt or 0)) > 1e-6 then return (a.hurt or 0) < (b.hurt or 0) end
        if (a.fall or 0) ~= (b.fall or 0) then return (a.fall or 0) < (b.fall or 0) end
        if a.away ~= b.away then return a.away end
        if (na.noticed or 0) ~= (nb.noticed or 0) then return (na.noticed or 0) < (nb.noticed or 0) end
        if (na.hunting or 0) ~= (nb.hunting or 0) then return (na.hunting or 0) < (nb.hunting or 0) end
        if (na.targets or 0) ~= (nb.targets or 0) then return (na.targets or 0) < (nb.targets or 0) end
        -- A route can open more of the gap needed to leave sight before any
        -- pursuit has expired. Measure that at the commanded waypoint.
        if (na.pathGap or 0) ~= (nb.pathGap or 0) then return (na.pathGap or 0) > (nb.pathGap or 0) end
        local ea = na.time and na.time > 0 and na.exposure and na.exposure / na.time or 0
        local eb = nb.time and nb.time > 0 and nb.exposure and nb.exposure / nb.time or 0
        if ea ~= eb then return ea < eb end
        local ha = na.time and na.time > 0 and na.huntTime and na.huntTime / na.time or 0
        local hb = nb.time and nb.time > 0 and nb.huntTime and nb.huntTime / nb.time or 0
        if ha ~= hb then return ha < hb end
        if (a.margin or 0) ~= (b.margin or 0) then return (a.margin or 0) > (b.margin or 0) end
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.close ~= b.close then return a.close > b.close end
        if a.slack ~= b.slack then return a.slack > b.slack end
        return a.order < b.order
    end
    if a.harm ~= b.harm then return a.harm < b.harm end
    local aa, ba = step(a.at), step(b.at)
    if aa ~= ba then return aa > ba end
    if a.kills ~= b.kills then return a.kills > b.kills end
    return a.order < b.order
end

local GAITS = Model.GAITS

local function coverToward(world, tile, x, y, z, w)
    x, y = math.floor(x), math.floor(y)
    local dx, dy = math.floor(w.x) - x, math.floor(w.y) - y
    if dx == 0 and dy == 0 then return 0 end
    local dir, adjacent
    if math.abs(dx) > math.abs(dy) then
        dir, adjacent = dx > 0 and "E" or "W", "W"
        x = x + (dx > 0 and 1 or -1)
    else
        dir, adjacent = dy > 0 and "S" or "N", "N"
        y = y + (dy > 0 and 1 or -1)
    end
    return tile[dir] or world:spotTile(x, y, z)[adjacent] or 0
end

local function square(ctx, x, y, z)
    x, y = math.floor(x), math.floor(y)
    local floor = ctx.squares[z]
    if not floor then floor = {}; ctx.squares[z] = floor end
    local row = floor[x]
    if not row then row = {}; floor[x] = row end
    local tile = row[y]
    if not tile then tile = {}; row[y] = tile end
    return tile
end

local function sightLine(ctx, x0, y0, z0, x1, y1, z1)
    local source = square(ctx, x0, y0, z0)
    local target = square(ctx, x1, y1, z1)
    local lines = source.lines
    if not lines then lines = {}; source.lines = lines end
    local clear = lines[target]
    if clear == nil then
        if ctx.pause then ctx.pause() end
        clear = ctx.world:losClear(x0, y0, x1, y1, z0, z1)
        lines[target] = clear
    end
    return clear
end

-- Ordinary acquisition rate per second conditional on still being unseen. Geometry belongs to this plan:
-- doors, cars and the observers themselves can move before the next one.
local function sightRate(ctx, w, x, y, floor, moving, gait, doom, forced)
    local p, me, world = ctx.spot, ctx.seated or ctx.view.me, ctx.world
    local wz = w.z or me.z
    if not doom and w.eligible == false then return 0 end
    if dist(w.x, w.y, x, y) > p.view then return 0 end
    if not forced and math.abs(x - w.x) + math.abs(y - w.y) > (doom and w.doomRadius or w.radius) and not p.legacy then return 0 end
    local visible = forced or sightLine(ctx, w.x, w.y, wz, x, y, floor)
    local initial = w.entry or w
    if not forced and floor == me.z and x == me.x and y == me.y and w.here ~= nil and w.x == initial.x and w.y == initial.y then
        visible = w.here or (doom and visible)
    end
    if not visible then return 0 end
    if p.legacy then return huge end
    local tile = world:spotTile(x, y, floor)
    local sneaking = gait == "sneak"
    local cover = sneaking and coverToward(world, tile, x, y, floor, w) or 0
    local movement = moving and (doom and Rules.spotMovingWorst or Rules.spotWalk) or 0
    local base = Rules.spotScore(w, p, x, y, floor, tile.light, cover, sneaking, movement, doom, false, forced)
    if base > 0 and world.vehicleBetween and world:vehicleBetween(w, x, y, floor, ctx.pause) then
        base = Rules.spotScore(w, p, x, y, floor, tile.light, cover, sneaking, movement, doom, true, forced)
    end
    local rate = ctx.rates[base]
    if rate == nil then
        local chance = Rules.spotChance(base, p.multiplier or 1)
        local dt = p.frameSeconds
        rate = chance == 1 and huge or -math.log(1 - chance) * (dt and dt > 0 and 1 / dt or Rules.engine.ticks)
        ctx.rates[base] = rate
    end
    return rate
end

-- One snapshot and shared terrain caches for all options. Each play owns its own clocks and positions.
local function pursuit(ctx)
    if not ctx.spot then return nil end
    local world, me, spot = ctx.world, ctx.view.me, ctx.spot
    local lookup, observers, entries = {}, {}, {}
    ctx.squares, ctx.rates = {}, {}
    for _, w in ipairs(ctx.watchers or {}) do
        local z = w.entry or w
        lookup[z], entries[#entries + 1] = w, z
    end
    local bonus, memory, listen, soundInterval = Rules.pursuitTimes(spot, me.forget)
    local p = { watchers = lookup, entries = entries, view = spot.view, bonus = bonus, memory = memory, listen = listen, soundInterval = soundInterval, goalUntilForgotten = spot.goalUntilForgotten, pause = ctx.pause }
    function p.observe(z, zx, zy, x, y, floor, moving, gait, recent, forced, lx, ly, target, doom, zombieFloor)
        local initial = lookup[z]
        if not initial then return 0 end
        local w = observers[z]
        if not w then
            w = setmetatable({ entry = z }, { __index = initial })
            observers[z] = w
        end
        w.x, w.y, w.lx, w.ly, w.recent = zx, zy, lx or initial.lx or 1, ly or initial.ly or 0, recent
        w.z = zombieFloor or initial.z or me.z
        w.radius, w.doomRadius = initial.radius or spot.view, initial.doomRadius or initial.radius or spot.view
        if target and spot.rain then
            local tile = world:spotTile(x, y, floor)
            local light = tile.targetLight or tile.light
            if not w.radii then w.radii = {} end
            local radii = w.radii[light]
            if not radii then
                radii = {
                    Rules.visionRadius(light, spot.rain, spot.fog, w.sight, w.worn, w.eating),
                    Rules.visionRadius(light, spot.rain, spot.fog, w.doomSight, w.worn, false),
                }
                w.radii[light] = radii
            end
            w.radius, w.doomRadius = radii[1], radii[2]
        end
        return sightRate(ctx, w, x, y, floor, moving, gait, doom, forced)
    end
    function p.tile(x, y, z)
        local tile = square(ctx, x, y, z)
        if not tile.spot then tile.spot = world:spotTile(x, y, z) end
        return tile.spot
    end
    -- A chase to a known square can go around a corner. Cache reverse floods by destination tile,
    -- and only build one for a leg obstructed by terrain. Open ground uses the direct step.
    p.attackClear = world.attackClear and function(zx, zy, x, y, floor)
        return world:attackClear(zx, zy, x, y, floor)
    end
    function p.biteClear(zx, zy, x, y, floor)
        return sightLine(ctx, zx, zy, floor, x, y, floor)
            and (not p.attackClear or p.attackClear(x, y, zx, zy, floor))
    end
    function p.clear(zx, zy, x, y, floor, z, zombieFloor)
        return sightLine(ctx, zx, zy, zombieFloor or z.z or floor, x, y, floor)
    end
    if world.step then
        local terrain = Route.zombieWorld(world)
        local roads = world.zombieRouteCache
        function p.toward(zx, zy, x, y, floor, z, walled)
            if not walled and p.clear(zx, zy, x, y, floor, z, floor) then return x, y end
            local tile = square(ctx, x, y, floor)
            local key
            if not tile.road and roads then
                key = math.floor(x) .. "," .. math.floor(y) .. "," .. floor
                tile.road = roads[key]
            end
            if not tile.road then
                tile.road = Route.flood({ x = x, y = y, z = floor }, terrain, 1, ctx.pause)
                if key then roads[key] = tile.road end
            end
            return Route.toward(tile.road, zx, zy, x, y)
        end
    end
    return p
end

-- Look for places to settle using the same route flood as the other ways. A small
-- shortlist keeps a search over tiles from turning into one full play per tile.
local function coverGoals(ctx, ground, track, gait)
    local world, me = ctx.world, ctx.view.me
    local watchers, goals, distance = {}, {}, {}
    for i, w in ipairs(ctx.watchers or {}) do
        watchers[i], distance[w] = w, (w.x - me.x)^2 + (w.y - me.y)^2
    end
    Order.sort(watchers, function(a,b) return distance[a] < distance[b] end, ctx.pause)
    local function consider(x, y, poi)
        if ctx.pause then ctx.pause() end
        if not world:walkable(x, y, me.z) or (not me.indoors and world:indoors(x, y, me.z)) then return end
        local far = ground and Route.walkFrom(ground, x, y)
        if far == false or (ground and (not far or far == 0)) then return end
        far = far or dist(me.x, me.y, x, y)
        local risk = 0
        for i = 1, math.min(#watchers, Rollout.ZEDS) do
            local w = watchers[i]
            risk = risk + sightRate(ctx, w, x, y, me.z, false, gait, false)
            if ctx.pause then ctx.pause() end
        end
        goals[#goals + 1] = { x = x, y = y, z = me.z, kind = "cover", poi = poi, risk = risk, far = far }
    end
    for _, c in ipairs(ctx.pois or {}) do if not c.z or c.z == me.z then consider(c.x, c.y, c) end end
    if ctx.current and ctx.current.cover and ctx.current.z == me.z then consider(ctx.current.x, ctx.current.y) end
    local radius = ground and Route.RADIUS or 1
    for dy = -radius, radius do
        for dx = -radius, radius do
            local x, y = math.floor(me.x) + dx + 0.5, math.floor(me.y) + dy + 0.5
            if ctx.pause then ctx.pause() end
            if (dx ~= 0 or dy ~= 0) and (not ground or Route.walkFrom(ground, x, y)) then
                local tile = track.tile(x, y, me.z)
                local adjacent = math.abs(dx) <= 1 and math.abs(dy) <= 1
                if tile.N or tile.S or tile.W or tile.E or adjacent
                    or (ground and world:cover(x, y, me.z) > 0)
                    or (ground and not world:losClear(me.x, me.y, x, y, me.z)) then consider(x, y) end
            end
        end
    end
    Order.sort(goals, function(a,b)
        if a.risk ~= b.risk then return a.risk < b.risk end
        return a.far < b.far
    end, ctx.pause)
    local i = 0
    return function()
        while i < #goals do
            i = i + 1
            local c = goals[i]
            c.way = ground and Route.to(ground, c, true) or nil
            if c.way == nil or c.way and not c.way.moreWalls then return c end
        end
    end
end

-- Decide. ctx: { view (Brain's view of the moment), world, pois, current (the choice under way), avoid (goals the path
--   finder failed on: { x, y }), extras (what the game offers here, as options: { name, x, y, z, way, act = { seconds, away,
--   landing }, fall (its chance to end in one), ... }), risks (what crossing fences may cost: Planner.path), interval (s
--   until the next decision can take effect), sprint (it
--   may), explain (keep every option played) }
-- Returns the choice: { kind = "fight"|"go"|"extra"|"hold", safe, why, doom, normal (the outcomes), and for
--   fight: first (Rollout's: where to be while they come), back (the point it backs off to), meet, kite
--   go:    x, y, z, way, gait, speed
--   extra: extra (the one taken), gait, speed }, and with ctx.explain the list of everything played.
function Planner.decide(ctx)
    local v, world = ctx.view, ctx.world
    local me, s = v.me, v.summary
    local level = v.level or Combat.WINNABLE
    local speeds = { sneak = v.sneak or ctx.speed or Model.playerPrior.sneak, walk = v.walk or Model.playerPrior.walk, run = v.run or Model.playerPrior.run, sprint = v.sprint or Model.playerPrior.sprint }
    local canRun = me.canRun ~= false
    local jog = canRun and "run" or "walk"
    -- The ground about the survivor, flooded once a plan (Route.flood); and those the way to goes over a low fence, which
    -- are never walked up to (Rollout.cast's `across`): over it the survivor would meet them in their hands, while on its
    -- own side they come over to it, and lie on the floor as they land. (In the game a survivor hopped a fence to meet
    -- them, past the few tiles Sense looks for fences in: Sense.FENCE_NEAR.)
    local ground = world.step and Route.flood(me, world, speeds[jog], ctx.pause) or nil
    for _, z in ipairs(s.population or s.all) do z.across = ground and Route.hops(ground, z) or nil end
    local track = pursuit(ctx)
    local doom, normal = Rollout.cast(v, Rules.doom, track), Rollout.cast(v, Rules.normal, track)
    local crowded = track and doom.omitted
    local allDoom, allNormal = doom, normal
    if crowded then
        allDoom, allNormal = Rollout.cast(v, Rules.doom, track, true), Rollout.cast(v, Rules.normal, track, true)
    end
    local canSneak = track and ctx.sneak ~= false and ctx.gait ~= "walk"
    local quiet = canSneak and "sneak" or "walk"
    local sneakTravel = canSneak
    if sneakTravel and world.open then
        sneakTravel = false
        for _, w in ipairs(ctx.watchers or {}) do
            if w.known ~= true then sneakTravel = true; break end
        end
    end
    local interval = ctx.interval or Rules.engine.think
    -- (Where the plan may be put down and taken up a frame later: `ctx.pause`, a coroutine's yield in the game. It is
    -- put down between its stages and after every few plays, so that no frame carries more than a few.)
    local pause = ctx.pause or function() end
    local played = 0
    local function breathe()
        played = played + 1
        if played % Planner.SLICE == 0 then pause() end
    end
    local options, order, previewSent = {}, 0, false

    -- A way either settles here for the horizon, or leaves time to continue from its end.
    local function waySafety(c, play, out)
        if out.bites > 0 then return false, out.at end
        if play.settle then return true end
        if play.act then return out.slack >= interval end
        if c.onward == false then
            local at = out.time + out.slack
            return at >= Rollout.HORIZON, at < Rollout.HORIZON and at or nil
        end
        return out.slack >= interval and out.caught > Rollout.HORIZON, out.caught <= Rollout.HORIZON and out.caught or nil
    end
    local function forecastWay(c, cast, play, exit)
        local out = Rollout.play(cast, play)
        breathe()
        local safe, at
        if exit and not track then
            safe = out.bites == 0 and out.slack >= interval and out.caught > Rollout.HORIZON
            at = out.at or (not safe and out.caught or nil)
        else
            safe, at = waySafety(c, play, out)
        end
        if safe and track and play.path and play.path.failedAt then
            local path = play.path
            local failed = setmetatable({ path = { n = path.failedAt, x = path.x, y = path.y, t = path.t, bars = path.bars },
                act = false, settle = true }, { __index = play })
            local fail = Rollout.play(cast, failed)
            breathe()
            if fail.bites > 0 then out, safe, at = fail, false, fail.at end
        end
        return out, safe, at
    end
    local sprintLeast = ctx.sprintLeast or 0
    local function leave(c, gait, extra, settle, cast)
        local play = { path = Planner.path(me, c, c.way, speeds[gait], gait, world, speeds[jog], ctx.risks, ctx.pause),
            gait = gait, speed = speeds[gait], then_ = speeds[jog], sprintLeast = sprintLeast, act = extra, settle = settle,
            through = c.onward ~= false, interval = interval }
        local out, safe, at = forecastWay(c, cast or doom, play)
        return play, out, safe, at
    end
    local function add(o)
        order = order + 1
        o.order = order
        o.kills, o.cleared, o.spent, o.away, o.harm = o.kills or 0, o.cleared or huge, o.spent or 0, o.away or false, o.harm or 0
        o.lost = o.lost or (o.normal and o.normal.lost) or o.doom.lost or 0
        o.at, o.slack = o.at or o.doom.at or huge, math.min(o.doom.slack, Rollout.HORIZON)
        -- In a crowd, preserve room for the next decision when removals tie.
        if crowded and o.kind == "go" then o.margin = o.slack end
        -- (How near the worst lets anything come, to the half tile.)
        o.close = math.floor(math.min(o.doom.close, 1e6) * 2 + 0.5)
        options[#options + 1] = o
        return o
    end
    -- Give memory time to expire while carrying out the option's actual command.
    local function rankingPlay(play)
        if not track or track.memory == huge or (play.act and not play.settle) then return play end
        local horizon = Rollout.HORIZON + track.bonus + track.memory
        return setmetatable({ horizon = horizon, settle = true }, { __index = play })
    end
    local function usual(o, cast)
        if o.normal and not cast then return end
        o.normal = Rollout.play(cast or normal, rankingPlay(o.play))
        o.kills, o.cleared, o.spent = o.normal.kills, o.normal.cleared or huge, o.normal.spent
        o.harm = o.normal.bites + (o.fall or 0)
        if track then o.lost = o.normal.lost end
        breathe()
    end

    -- Ways out: every candidate at a jog under the worst, then the leading ones at every gait: the slowest that is
    -- safe is the one to go at.
    local function ways(radii, current)
        local list = {}
        local all = Planner.candidates(me, world, ctx.pois, current, radii)
        -- Does the ground go on from a goal? It does where the next ring's goal the same way lies about as much
        -- farther on by foot as it does on the map (the farthest ring's are taken to: nothing is known beyond).
        local reach, last = {}, #radii
        for _, c in ipairs(all) do
            if ground then c.reach = Route.to(ground, c) end
            if c.ring then reach[c.ring * 100 + c.dir] = c end
        end
        local function length(c) return c.reach and c.reach.length or dist(me.x, me.y, c.x, c.y) end
        for _, c in ipairs(all) do
            if c.ring and c.ring < last and c.reach ~= false then
                local on = reach[(c.ring + 1) * 100 + c.dir]
                c.onward = on ~= nil and on.reach ~= false and not (on.reach and on.reach.wall and not (c.reach and c.reach.wall))
                    and length(on) - length(c) <= dist(c.x, c.y, on.x, on.y) + Route.DETOUR
            end
        end
        local early
        local function allowed(c)
            if c.reach == false then return false end
            for _, g in ipairs(ctx.avoid or {}) do
                if dist(c.x, c.y, g.x, g.y) < Planner.NEAR_BAD then return false end
            end
            return true
        end
        local function preview(c, play, out, safe)
            if not ctx.preview or previewSent or not safe then return end
            local ok = not ctx.leaves or ctx.leaves(c, speeds[jog])
            if ok and crowded then out, ok = forecastWay(c, allDoom, play) end
            if ok then
                previewSent = true
                ctx.preview({kind = "go", x = c.x, y = c.y, z = c.z, way = c.way, gait = jog, speed = speeds[jog],
                    floor = me.z, origin = me, safe = true, doom = out, why = "first safe way out"})
            end
        end
        local function try(c)
            if c.tried then return end
            c.tried = true
            if not allowed(c) then return end
            c.way = c.reach or nil
            local play, out, safe, at
            if early and early.c == c then
                play, out, safe, at = early.play, early.out, early.safe, early.at
            else
                play, out, safe, at = leave(c, jog)
                preview(c, play, out, safe)
            end
            local o = add({ kind = "go", c = c, gait = jog, rank = Model.GAIT_RANK[jog], play = play, doom = out, safe = safe, at = at, fall = play.path.risk })
            list[#list + 1] = o
            return o
        end
        -- Every direction by one goal first (its middle ring's, or the one it has), with the points of interest and the
        -- goal under way; then the leading directions' other rings. Playing every ring of every direction costs twice
        -- the time and finds the same ways.
        local middle = math.ceil(last / 2)
        local first = {}
        for _, c in ipairs(all) do
            if not c.ring then
                try(c)
            else
                local have = first[c.dir]
                if not have or math.abs(c.ring - middle) < math.abs(have.ring - middle) then first[c.dir] = c end
            end
        end
        -- Check a promising direction before the rest when control was just taken.
        -- Keep the normal candidate order when the final plan is ranked.
        if ctx.preview and not previewSent then
            local goal, most
            for dir = 0, Planner.DIRECTIONS - 1 do
                local c = first[dir]
                if c and allowed(c) then
                    local nextIn = huge
                    for i = 1, doom.n do
                        if doom.ref[i].z == nil or doom.ref[i].z == me.z then
                            nextIn = math.min(nextIn, dist(doom.zx[i], doom.zy[i], c.x, c.y) / doom.zv[i])
                        end
                    end
                    if not goal or nextIn > most then goal, most = c, nextIn end
                end
                pause()
            end
            if goal then
                goal.way = goal.reach or nil
                local play, out, safe, at = leave(goal, jog)
                early = { c = goal, play = play, out = out, safe = safe, at = at }
                preview(goal, play, out, safe)
            end
        end
        local led = {}
        for dir = 0, Planner.DIRECTIONS - 1 do
            local o = first[dir] and try(first[dir])
            if o then led[#led + 1] = o end
        end
        pause()
        Order.sort(led, Planner.better)
        for k = 1, math.min(Planner.REFINE, #led) do
            for ring = 1, last do
                local c = reach[ring * 100 + led[k].c.dir]
                if c then try(c) end
            end
        end
        return list
    end
    local gone = ways(Planner.RADII, ctx.current and ctx.current.kind == "go" and ctx.current or nil)
    local anySafe = false
    for _, o in ipairs(gone) do anySafe = anySafe or o.safe end
    local triedBreakout = not anySafe and #s.engaged > 0
    if triedBreakout then
        for _, o in ipairs(ways(Planner.BREAKOUT_RADII)) do gone[#gone + 1] = o; anySafe = anySafe or o.safe end
    end
    Order.sort(gone, Planner.better)
    -- (The leading ones, and the one under way.)
    local refine = {}
    for k = 1, math.min(Planner.REFINE, #gone) do refine[k] = gone[k] end
    for _, o in ipairs(gone) do
        if o.c.kind == "current" then refine[#refine + 1] = o end
    end
    for _, o in ipairs(refine) do
        for _, gait in ipairs(GAITS) do
            local allowed = gait ~= o.gait and (gait == "sneak" and sneakTravel or gait == "walk" or (gait == "run" and canRun) or (gait == "sprint" and ctx.sprint and canRun and me.canSprint ~= false))
            -- (A slower gait is worth playing where the jog is safe, a faster one where it is not.)
            if allowed and (Model.GAIT_RANK[gait] < o.rank) == o.safe then
                local play, out, safe, at = leave(o.c, gait)
                add({ kind = "go", c = o.c, gait = gait, rank = Model.GAIT_RANK[gait], play = play, doom = out, safe = safe, at = at, fall = play.path.risk })
            end
        end
    end

    local function waitOrCover(c, gait, d, n, refuge)
        local play, out, safe, at
        if c then
            play, out, safe, at = leave(c, gait, nil, true, d)
        else
            play = { gait = gait, settle = true }
            out = Rollout.play(d, play)
            breathe()
            safe, at = out.bites == 0, out.at
        end
        local o = { kind = c and "go" or "hold", c = c, gait = gait, rank = c and Model.GAIT_RANK[gait] or Model.GAIT_RANK.stop,
            play = play, doom = out, safe = safe, at = at, fall = play.path and play.path.risk }
        if safe or refuge then usual(o, n) end
        if not refuge then return add(o) end
        o.order = 0
        o.close, o.slack, o.away, o.kills = out.close, out.slack, false, 0
        return o
    end
    local hiding
    if track then
        hiding = waitOrCover(nil, quiet, doom, normal)
        if crowded and hiding.safe then hiding.safe = false; hiding = waitOrCover(nil, quiet, allDoom, allNormal) end
        if not world.open and (not hiding.safe or hiding.normal.hunting > 0 or hiding.normal.exposure > 0) then
            local visited, tried = {}, 0
            for c in coverGoals(ctx, ground, track, quiet) do
                local key = c.x .. "," .. c.y
                local allowed = not visited[key]
                for _, g in ipairs(ctx.avoid or {}) do
                    if dist(c.x, c.y, g.x, g.y) < Planner.NEAR_BAD then allowed = false; break end
                end
                if allowed then
                    visited[key], tried = true, tried + 1
                    waitOrCover(c, quiet, doom, normal)
                    if quiet ~= "walk" then waitOrCover(c, "walk", doom, normal) end
                    if tried >= Planner.REFINE then break end
                end
            end
        end
    end

    -- What the game offers on the way (a rope, a ladder, a window, a door to shut behind): gone to at a jog, then done.
    for _, x in ipairs(ctx.extras or {}) do
        if x.refuge and track then
            local view = setmetatable({ refuge = x.refuge }, { __index = v })
            local d, n = Rollout.cast(view, Rules.doom, track, true), Rollout.cast(view, Rules.normal, track, true)
            local best = waitOrCover(nil, quiet, d, n, true)
            if best.normal.hunting > 0 and world.step then
                local terrain = setmetatable({}, { __index = world })
                function terrain:walkable(tx, ty, z) return x.refuge.inside(tx, ty) and world:walkable(tx, ty, z) end
                function terrain:step(tx, ty, nx, ny, z)
                    if world:step(tx, ty, nx, ny, z) == 0 then return 0 end
                end
                local ground = Route.flood(me, terrain, speeds[jog], ctx.pause)
                local goals = coverGoals(ctx, ground, track, quiet)
                for k = 1, Planner.REFINE do
                    local c = goals()
                    if not c then break end
                    local o = waitOrCover(c, quiet, d, n, true)
                    if Planner.better(o, best) then best = o end
                    if quiet ~= "walk" then
                        o = waitOrCover(c, "walk", d, n, true)
                        if Planner.better(o, best) then best = o end
                    end
                end
            end
            local worst, usually, goal = best.doom, best.normal, best.c
            x.goal = {kind = best.kind, gait = best.gait, doom = worst, normal = usually, origin = me,
                x = goal and goal.x, y = goal and goal.y, z = me.z, way = goal and goal.way}
            add({kind = "extra", extra = x, gait = best.gait, rank = best.rank, play = best.play, normal = usually, doom = worst,
                safe = best.safe or (worst.at or huge) >= interval, away = best.safe,
                lost = usually.lost, harm = usually.bites, at = worst.at, moves = goal ~= nil})
        elseif x.act and x.act.stays then
            -- A car seat protects the survivor until it gives. Pursuit advances from the seat
            -- while an exit is played from the square outside its door.
            local holds = x.act.holds or huge
            local play = { seat = holds, settle = true }
            local out = { bites = 0, kills = 0, spent = 0, time = 0, slack = holds, away = holds >= Rollout.HORIZON,
                close = huge, caught = huge, at = holds < huge and holds or nil }
            local usually = out
            if track and ctx.seated then
                local seated = setmetatable({ me = ctx.seated }, { __index = v })
                out = Rollout.play(Rollout.cast(seated, Rules.doom, track, true), play)
                breathe()
                usually = Rollout.play(Rollout.cast(seated, Rules.normal, track, true), play)
                breathe()
            end
            add({ kind = "extra", extra = x, gait = "walk", rank = Model.GAIT_RANK.walk, play = play, doom = out,
                normal = usually, fall = 0, away = out.away, safe = (out.at or huge) >= interval and holds >= interval,
                lost = usually.lost or 0, harm = usually.bites, at = out.at })
        else
            -- (Where the flood finds no way to it, it is still offered, straight: the game's path finder may know one the
            -- flood's squares do not show, and a rope upstairs that is never offered is never taken: run p9.)
            x.way = ground and Route.to(ground, x) or nil
            local play, out, safe, at = leave(x, jog, x.act)
            -- (Standing at what it does there, nothing outpaces it: only what could reach it counts. A rope that may drop
            -- the survivor is safe as far as bites go; its chance to do so counts against it among safe ways, and so
            -- does what a landing costs. One that could kill it, at the worst, is no way.)
            safe = safe and not x.deadly
            local fall = 1 - (1 - (x.fall or 0)) * (1 - (play.path.risk or 0))
            add({ kind = "extra", extra = x, gait = jog, rank = Model.GAIT_RANK[jog], play = play, doom = out, fall = fall,
                hurt = x.hurt, away = out.away or false, safe = safe, at = x.deadly and 0 or out.at })

        end
    end

    -- Behind a shut door, staying holds them off only as long as the door does: where it does not hold beyond the
    -- horizon, staying is safe only while a way out stays open past the next decision (as a fight is: below), set off
    -- along once that has fallen, and the worst still does not bite the survivor on it. Waited out until there was no
    -- time left for anything else, a door ranked above a rope the survivor had to tie until it was too late to tie one:
    -- the lab's trapped-upstairs-rope.
    -- (One set off at the next decision only gets under way once it is up, or out of the car it sits in, after it: what
    -- that takes, Fight.view's `rising`, comes on top.)
    local committed0 = interval + (Rules.doom.latency or 0) + (Rules.doom.jitter or 0)
    local leaving = {}
    for _, o in ipairs(options) do
        if o.safe and (o.kind == "go" or (o.kind == "extra" and o.extra.kind ~= "shelter")) then leaving[#leaving + 1] = o end
    end
    Order.sort(leaving, Planner.better)
    for _, o in ipairs(options) do
        if o.kind == "extra" and o.extra.kind == "shelter" and o.safe and not o.away and o.moves then
            -- (A refuge that moves the survivor deeper in borrows no way out: each is played from where it stands now,
            -- and the survivor will not be standing there.)
            o.safe, o.at = false, math.min(o.at or huge, o.doom.slack)
        elseif o.kind == "extra" and o.extra.kind == "shelter" and o.safe and not o.away then
            local exit
            for k = 1, math.min(Planner.REFINE, #leaving) do
                local e = leaving[k]
                local later = setmetatable({ delay = committed0 + (v.rising or 0) }, { __index = e.play })
                local _, safe = forecastWay(e.c or e.extra, allDoom, later)
                if safe then exit = e; break end
            end
            if exit then o.exit = exit else o.safe, o.at = false, math.min(o.at or huge, o.doom.slack) end
        end
    end

    -- At arm's length the first seconds are close combat's, which plays every move under the worst: a way out it cannot
    -- set off along unbitten is no way out, however the coarse play has it (`leaves`: Brain.leaves). In the game the plan
    -- was to run out of a house, safe by 7.5 s, while close combat found every move it had bitten, and shoved until it
    -- was (run p28, indoor-breach). The leading ways are asked in turn until one holds.
    local checkedStarts = {}
    local function canSetOff(o)
        if not ctx.leaves or o.kind ~= "go" or not o.safe then return o.safe end
        if checkedStarts[o] then return o.safe end
        pause()
        local ok, at = ctx.leaves(o.c, speeds[o.gait])
        checkedStarts[o] = true
        if not ok then o.safe, o.at = false, at or 0 end
        return o.safe
    end
    if ctx.leaves then
        local goes = {}
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe then goes[#goes + 1] = o end
        end
        Order.sort(goes, Planner.better)
        local held, soonest = false, nil
        for k = 1, math.min(2 * Planner.REFINE, #goes) do
            local o = goes[k]
            if canSetOff(o) then held = true; break end
            soonest = math.min(soonest or huge, o.at)
        end
        -- (Where it can set off along none of the leading ways, the worse ones are no better.)
        if not held then
            for _, o in ipairs(goes) do
                if o.safe then o.safe, o.at = false, soonest or 0 end
            end
        end
    end

    -- Fights: standing, walking out to meet, and backing off along the leading ways. A fight is safe when the worst
    -- leaves the survivor unbitten in it, or leaves it a way out: fought on until the next decision has fallen and a
    -- strike begun by then is over, and only then left along a way, the worst still does not bite it (close combat
    -- meanwhile plays every move under the worst itself: Brain). A survivor in the middle of a swing cannot leave:
    -- counting only to the next decision let it stand to fight two sprinters at once, a way out open as they came, and
    -- be bitten by both (the arena's road horde, and the game's).
    if level > Combat.NEVER and (not v.prof.unarmed or me.canStomp ~= false) then
        local exits = {}
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe then exits[#exits + 1] = o end
        end
        Order.sort(exits, Planner.better)
        local committed = interval + doom.swing + (Rules.doom.latency or 0) + (Rules.doom.jitter or 0)
        -- With anything in play that a jog does not leave behind (a sprinter), a way out hangs on a sprint begun in time,
        -- and what the play makes of blows struck meanwhile is not to be trusted with that: the survivor is taken to do
        -- nothing at all until it leaves. Measured in the arena: trusting it there, 8 of 330 recorded rounds and 19 of
        -- 660 unseen ones take a bite; never trusting it, one and three, but a fifth fewer zombies are killed.
        local outrun = true
        for i = 1, allDoom.n do
            if allDoom.zv[i] > speeds[jog] then outrun = false; break end
        end
        local function wayOut(play, backing, passive)
            local candidates = track and backing and { backing } or exits
            for k = 1, math.min(Planner.REFINE, #candidates) do
                local o = candidates[k]
                -- A throw and a strike both keep the hands busy before leaving.
                local test = setmetatable({ blast = play.blast, delay = math.max(committed, play.hold or 0) }, { __index = o.play })
                if outrun and not passive then
                    test.fight, test.meet, test.kite, test.leave, test.hold = true, play.meet, play.kite, committed, play.hold
                    test.path = play.kite and play.path or o.play.path
                end
                local out, safe = forecastWay(o.c, doom, test, true)
                if safe then return o, test, out end
                if play.kite then break end
            end
        end
        local function fight(name, play, backing)
            play.fight = true
            local rank = Model.GAIT_RANK.walk
            local usually = Rollout.play(normal, rankingPlay(play))
            breathe()
            -- Prove the way out without relying on strikes when the forecast
            -- predicts a bite or injury changes the timing of leaving or striking.
            local injured = v.limping or (v.character and v.character.privateShare and v.character.privateShare < 1)
            local exit, exitTest, safety = wayOut(play, backing, track and (usually.bites > 0 or injured))
            if not exit then safety = Rollout.play(doom, play); breathe() end
            local o = add({ kind = "fight", name = name, rank = rank, play = play, doom = safety, normal = usually,
                safe = safety.bites == 0, exit = exit, exitTest = exitTest, kills = usually.kills,
                cleared = usually.cleared or huge, spent = usually.spent, harm = usually.bites })
            if exit then o.at, o.slack, o.close = huge, Rollout.HORIZON, 0 end
            return o
        end
        pause()
        fight("stand", {})
        fight("meet", { meet = true })
        local kited = 0
        for _, o in ipairs(gone) do
            if kited >= Planner.KITE_WAYS then break end
            if o.gait == jog then
                kited = kited + 1
                -- (Backing off is done at a jog: a zombie within lunge range comes faster than a walk.)
                local path = Planner.path(me, o.c, o.c.way, speeds[jog], jog, world, speeds[jog])
                local k = fight("back", { kite = true, meet = true, path = path, gait = jog, speed = speeds[jog] }, o)
                k.c = o.c
            end
        end
        -- Something to throw (ctx.throwables: Sense.throwables, each described by its item): thrown where the pursuers
        -- will be as it goes off (Planner.throws), then fought on with the weapon back in the hands. A throw is a fight:
        -- safe as one is, unbitten at the worst or with a way out still open once it is over; taken only where a fight
        -- may be. It is worth what it removes itself: one whose blast as a rule kills none within the play (a fire that
        -- burns them to death only minutes on) is only a stand for as long as the throw takes, and spends what is thrown
        -- on nothing (in the game a molotov was thrown so: its play's fight after it foretold fewer bites than the meeting
        -- did, run p43).
        if #s.engaged > 0 then
            for _, tw in ipairs(ctx.throwables or {}) do
                for _, t in ipairs(Planner.throws(v, doom, normal, world, tw)) do
                    local usually = Rollout.play(normal, rankingPlay(t.normalPlay))
                    breathe()
                    local exit, exitTest, safety
                    if usually.blastKills > 0 then exit, exitTest, safety = wayOut(t.doomPlay, nil, track and usually.bites > 0) end
                    if exit then
                        local o = add({ kind = "throw", name = "throw " .. (tw.name or "?"), rank = Model.GAIT_RANK.walk, play = t.normalPlay, doomPlay = t.doomPlay,
                            doom = safety, normal = usually, safe = true, exit = exit, exitTest = exitTest, spends = 1, throw = t.throw,
                            kills = usually.kills, cleared = usually.cleared or huge, spent = usually.spent, harm = usually.bites })
                        o.at, o.slack, o.close = huge, Rollout.HORIZON, 0
                    elseif usually.blastKills > 0 then
                        local out = Rollout.play(doom, t.doomPlay)
                        breathe()
                        add({ kind = "throw", name = "throw " .. (tw.name or "?"), rank = Model.GAIT_RANK.walk, play = t.normalPlay, doomPlay = t.doomPlay,
                            doom = out, normal = usually, safe = out.bites == 0, spends = 1, throw = t.throw, kills = usually.kills,
                            cleared = usually.cleared or huge, spent = usually.spent, harm = usually.bites })
                    end
                end
            end
        end
    end

    pause()
    Order.sort(options, Planner.better)
    local evaluated = options
    if track then
        local ranked, gaits, count = {}, {}, 0
        for _, o in ipairs(options) do
            if o.normal or (o.safe and (o.kind ~= "go" or count < Planner.REFINE or not gaits[o.gait])) then
                if o.kind == "go" and not o.play.settle then count, gaits[o.gait] = count + 1, true end
                usual(o)
                ranked[#ranked + 1] = o
            end
        end
        if options[1] and not options[1].safe then
            for k = 1, math.min(Planner.REFINE * 2, #options) do
                local o = options[k]
                if not o.normal then usual(o); ranked[#ranked + 1] = o end
            end
        end
        if crowded then
            -- Keep screened ways as fallbacks if the full cast vetoes all finalists.
            for _, o in ipairs(options) do
                if o.safe and not o.normal then ranked[#ranked + 1] = o end
            end
        end
        Order.sort(ranked, function(a,b)
            if a.safe ~= b.safe then return a.safe end
            if (a.normal ~= nil) ~= (b.normal ~= nil) then return a.normal ~= nil end
            return Planner.better(a,b)
        end)
        if #ranked > 0 then options = ranked end
    elseif options[1] and not options[1].safe then
        for k = 1, math.min(Planner.REFINE * 2, #options) do usual(options[k]) end
        Order.sort(options, Planner.better)
    end
    local best = options[1]
    if not best then return { kind = "hold", safe = true, why = "nothing to do" }, options end
    -- "Only when cornered": a fight, or a throw, only where no way out is safe.
    if level < Combat.WINNABLE and (best.kind == "fight" or best.kind == "throw") then
        for _, o in ipairs(options) do
            if o.kind ~= "fight" and o.kind ~= "throw" and o.safe then best = o; break end
        end
    end
    local function confirm(o)
        if not o.safe then return false end
        if crowded and not o.doom.complete then
            local play = o.exitTest or o.doomPlay or o.play
            local out
            if o.kind == "go" or o.kind == "extra" or o.exitTest then
                local goal = o.exitTest and o.exit.c or o.c or o.extra
                out, o.safe, o.at = forecastWay(goal, allDoom, play, o.exitTest ~= nil)
                o.safe = o.safe and not (o.extra and o.extra.deadly)
            else
                out = Rollout.play(allDoom, play)
                breathe()
                o.safe, o.at = out.bites == 0, out.at
            end
            o.doom, o.at, o.slack = out, o.at or huge, out.slack
            if o.kind == "go" then o.margin = math.min(out.slack, Rollout.HORIZON) end
            if o.safe then usual(o) end
        end
        return canSetOff(o)
    end
    if crowded then
        local sprinted = {}
        local canSprint = ctx.sprint and canRun and me.canSprint ~= false
        for _, o in ipairs(evaluated) do
            if o.kind == "go" and o.gait == "sprint" then sprinted[o.c] = true end
        end
        local function retryFaster(o)
            if not canSprint or o.kind ~= "go" or o.play.settle or sprinted[o.c] then return end
            sprinted[o.c] = true
            local play, out, safe, at = leave(o.c, "sprint", nil, false, allDoom)
            if safe then
                local faster = add({kind="go", c=o.c, gait="sprint", rank=Model.GAIT_RANK.sprint,
                    play=play, doom=out, safe=true, at=at, fall=play.path.risk})
                if confirm(faster) then usual(faster); return faster end
            end
        end
        local proved
        for _, o in ipairs(options) do
            if o.safe and (level >= Combat.WINNABLE or (o.kind ~= "fight" and o.kind ~= "throw") or not best.safe) then
                if confirm(o) then
                    if not proved or Planner.better(o,proved) then proved = o end
                    break
                end
                local faster = retryFaster(o)
                if faster and (not proved or Planner.better(faster,proved)) then proved = faster end
            end
        end
        if not proved and not triedBreakout and #s.engaged > 0 then
            local farther = ways(Planner.BREAKOUT_RADII)
            Order.sort(farther, Planner.better)
            for _, o in ipairs(farther) do
                if o.safe then
                    if confirm(o) then proved = o; break end
                    proved = retryFaster(o)
                    if proved then break end
                end
            end
        end
        if proved then
            best = proved
        else
            Order.sort(options, Planner.better)
            best = options[1]
        end
    end

    if track and best.safe and not confirm(best) then
        Order.sort(options, Planner.better)
        local canFight = level >= Combat.WINNABLE
        for _, o in ipairs(options) do
            if (canFight or (o.kind ~= "fight" and o.kind ~= "throw")) and confirm(o) then
                best = o
                break
            end
        end
        if not best.safe then
            for _, o in ipairs(options) do
                if confirm(o) then best = o; break end
                if Planner.better(o,best) then best = o end
            end
        end
    end

    -- A way under way is kept while it is safe and what would replace it is only another way: turning from one to
    -- another costs more than the better one gains. Not where the other leaves more pursuers behind for good: that is
    -- more removed, and a way walked to its end, the survivor standing at it, leaves none (in the arena the survivor
    -- stood where its way ended while shamblers it had left came back to it, round after round).
    local cur = ctx.current
    if cur and cur.kind == "go" and best.kind == "go" and best.safe and dist(me.x, me.y, cur.x, cur.y) > Route.THERE
        and dist(best.c.x, best.c.y, cur.x, cur.y) > Planner.SAME then
        local kept
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe and dist(o.c.x, o.c.y, cur.x, cur.y) <= Planner.SAME and (not kept or Planner.better(o, kept)) then kept = o end
        end
        if kept and (not crowded or kept.doom.complete) and kept.lost >= best.lost and (not best.play.settle or kept.play.settle)
            and (kept.normal and kept.normal.pathGap or 0) >= (best.normal and best.normal.pathGap or 0)
            and (kept.margin or 0) >= (best.margin or 0) and canSetOff(kept) then best = kept end
    end

    -- So is a way of fighting: standing, meeting and backing off come out close to one another from plan to plan, and a
    -- survivor that changes between them every time goes forward and back and strikes nothing. The one under way stands
    -- while it is safe and removes as many as the best, as unbitten. (Keeping the fight itself under way against a play
    -- that foretells no kill was tried, twice: it finishes the fights that otherwise end a kill short, and holds the
    -- survivor in a horde that builds up until it is bitten. Whether to fight is judged anew at every plan.)
    if cur and cur.kind == "fight" and best.kind == "fight" and best.safe and best.name ~= cur.name then
        for _, o in ipairs(options) do
            if o.kind == "fight" and o.name == cur.name and o.safe and (not crowded or o.doom.complete) and o.kills >= best.kills and o.lost >= best.lost and o.harm <= best.harm then best = o; break end
        end
    end

    -- (The option itself too, for a caller weighing decisions made from different starts against one another:
    -- Planner.better.)
    local choice = { safe = best.safe, doom = best.doom, normal = best.normal, trapped = not best.safe, option = best }
    -- The best way out, whatever is chosen: what close combat weighs its moves against.
    local exit = track and best.exit and best.exit.kind == "go" and best.exit or nil
    if not exit then
        for _, o in ipairs(options) do
            if o.kind == "go" and (not crowded or o.doom.complete) then exit = o; break end
        end
    end
    if exit then
        choice.route = { x = exit.c.x, y = exit.c.y, z = exit.c.z, way = exit.c.way,
            gait = exit.gait, speed = speeds[exit.gait], safe = exit.safe }
    end
    -- (With pursuers coming, or one knocked down that will, a fight is a fight, whatever it is foretold to kill: only with
    -- none is it holding still.
    -- In the game a bare-handed survivor "held" and stood while a sprinter it could have shoved came on: run p4.)
    local hunted = #s.engaged > 0
    for _, z in ipairs(s.population or s.all) do hunted = hunted or z.hunting or false end
    if best.kind == "hold" then
        choice.kind, choice.gait, choice.why = "hold", best.gait, "hold position"
    elseif best.kind == "fight" and (best.kills > 0 or not best.safe or hunted or best.doom.first and best.doom.first.kind == "strike") then
        choice.kind, choice.name, choice.meet, choice.kite = "fight", best.name, best.play.meet, best.play.kite
        choice.first = (best.normal and best.normal.first) or best.doom.first
        if best.play.kite then
            local p = best.play.path
            choice.back = { x = p.x[math.min(p.n, 2)], y = p.y[math.min(p.n, 2)] }
        end
        choice.why = string.format("%s: %s, %d of %d in %.0fs%s", best.name, best.exit and "a way out stays open" or best.safe and "safe at the worst" or "nothing is safe",
            best.kills, doom.n, best.cleared < huge and best.cleared or Rollout.HORIZON,
            best.safe and "" or string.format(", bitten at %.1fs at the worst", best.at))
        choice.exit = best.exit ~= nil
    elseif best.kind == "fight" then
        choice.kind, choice.why = "hold", "nothing comes"
    elseif best.kind == "throw" then
        choice.kind, choice.throw = "throw", best.throw
        choice.why = string.format("%s at %d,%d: %s, %d of %d in %.0fs%s", best.name, best.throw.x, best.throw.y,
            best.exit and "a way out stays open" or best.safe and "safe at the worst" or "nothing is safe", best.kills, doom.n, best.cleared < huge and best.cleared or Rollout.HORIZON,
            best.safe and "" or string.format(", bitten at %.1fs at the worst", best.at))
    elseif best.kind == "extra" then
        choice.kind, choice.extra, choice.gait, choice.speed = "extra", best.extra, best.gait, speeds[best.gait]
        choice.why = string.format("%s: %s, slack %.1fs", best.extra.name or "extra", best.safe and "safe at the worst" or "nothing is safe", best.slack)
        if best.extra.refuge then
            choice.why = string.format("%s, %s, %d still pursuing under normal", best.extra.name,
                best.safe and "no forecast bite" or "forecast bite", best.normal.hunting)
        end
    else
        local c = best.c
        choice.kind, choice.x, choice.y, choice.z, choice.way = "go", c.x, c.y, c.z, c.way
        choice.gait, choice.speed, choice.poi = best.gait, speeds[best.gait], c.poi
        choice.cover = c.kind == "cover" or best.gait == "sneak"
        choice.why = string.format("to=%.0f,%.0f at a %s: %s, slack %.1fs%s%s", c.x, c.y, best.gait, best.safe and "safe at the worst" or "nothing is safe",
            best.slack, best.safe and "" or string.format(", bitten at %.1fs at the worst", best.at),
            c.way and string.format(", way=%.1f%s", c.way.length, c.way.wall and " over a fence" or "") or "")
    end
    choice.origin, choice.floor = me, me.z
    if options ~= evaluated then
        local included = {}
        for _, o in ipairs(options) do included[o] = true end
        for _, o in ipairs(evaluated) do if not included[o] then options[#options + 1] = o end end
    end
    return choice, options
end

-- Where to throw `tw` (Sense.throwable: { item, name, power, extra, range (its explosion's), fire, chance (its fire's
-- range and its chance to set a square alight), burn (a zombie's fire kill rate), reach (how far it can be aimed along
-- either axis), timer (ticks of its own before it goes off; 0: as it lands), fetch (s to get it into the hands), back (s
-- to get the weapon back after) }) from view v, with the doom and normal casts of the moment: aimed at each of the nearest
-- pursuers where it will be as what is thrown goes off (straight at the survivor at its pace, after what holds it: the
-- worst's), no nearer the survivor than its blast could hurt it at the worst, within reach, along a line clear of walls
-- (one met on the way sets it off there); of those, the two that take the most with them at the worst. Each as Rollout's
-- options under the worst and as usual: a fight with the hands busy until the throw is over and the weapon back, and the
-- blast when it goes off. Returns { { throw = { x, y, z (the square aimed at), land = { x, y }, at, item, name },
-- doomPlay, normalPlay } }.
Planner.THROW_AT = 8   -- the nearest pursuers aimed at: a search's breadth, not a judgement
function Planner.throws(v, doom, normal, world, tw)
    local me = v.me
    local E = Rules.engine
    local out = {}
    if doom.n == 0 or not tw.reach or tw.reach <= 0 then return out end
    local range = Rules.blastReach(tw.range or 0)
    local fire = (tw.range or 0) <= 0 and (tw.fire or 0) > 0 and Rules.blastReach(tw.fire) or 0
    if range <= 0 and fire <= 0 then return out end
    local radius = range > 0 and range or fire
    -- (Where it comes down along each axis is the aim times what the flight makes of it; the scatter puts it up to so
    -- far off that, on each axis; the blast counts from the middle of its square to each square's middle.)
    local k, _, ticks, scatter = 1, nil, nil, nil
    do
        local fx, _, tk, sc = Rules.flight(1, 0, 1e9)
        k, ticks, scatter = fx, tk, sc
    end
    local squareOff = math.sqrt(0.5)
    local off = scatter * math.sqrt(2) + squareOff
    local safeAt = radius + off
    local function release(R) return (tw.fetch or 0) + (R.latency or 0) + (R.jitter or 0) + E.throwRelease end
    local goesOff = (tw.timer or 0) > 0 and tw.timer / E.thirty or ticks / E.thirty
    local at = release(Rules.doom) + goesOff
    local hold = (tw.fetch or 0) + E.throwTime + (tw.back or 0)
    -- Where each played zombie is as it goes off, at the worst.
    local px, py, order = {}, {}, {}
    for i = 1, doom.n do
        local dx, dy = doom.zx[i] - me.x, doom.zy[i] - me.y
        local d = math.max(1e-6, sqrt(dx * dx + dy * dy))
        local left = math.max(E.biteReach, d - doom.zv[i] * math.max(0, at - doom.zw[i]))
        px[i], py[i] = me.x + dx / d * left, me.y + dy / d * left
        order[#order + 1] = i
    end
    Order.sort(order, function(a, b) return dist(me.x, me.y, doom.zx[a], doom.zy[a]) < dist(me.x, me.y, doom.zx[b], doom.zy[b]) end)
    local kill = math.max(0, radius - off)
    local picks, list = {}, {}
    for n = 1, math.min(Planner.THROW_AT, #order) do
        local i = order[n]
        local dx, dy = px[i] - me.x, py[i] - me.y
        local d = math.max(1e-6, sqrt(dx * dx + dy * dy))
        if d < safeAt then dx, dy, d = dx / d * safeAt, dy / d * safeAt, safeAt end
        -- (No farther than the aim allows along either axis.)
        local most = math.max(math.abs(dx), math.abs(dy)) / (k * tw.reach)
        if most > 1 then dx, dy, d = dx / most, dy / most, d / most end
        -- The square aimed at: the throw is at its corner (Throw takes the square's coordinates).
        local sx, sy = math.floor(me.x + dx / k + 0.5), math.floor(me.y + dy / k + 0.5)
        local lx, ly = me.x + (sx - me.x) * k, me.y + (sy - me.y) * k
        local cx, cy = math.floor(lx) + 0.5, math.floor(ly) + 0.5
        if dist(me.x, me.y, cx, cy) >= safeAt and math.abs(sx - me.x) <= tw.reach + 1 and math.abs(sy - me.y) <= tw.reach + 1
            and world:losClear(me.x, me.y, lx, ly, me.z) then
            local takes = 0
            for j = 1, doom.n do
                if dist(px[j], py[j], cx, cy) <= kill then takes = takes + 1 end
            end
            local key = sx * 100000 + sy
            if takes > 0 and not picks[key] then
                picks[key] = true
                list[#list + 1] = { sx = sx, sy = sy, cx = cx, cy = cy, lx = lx, ly = ly, takes = takes, far = dist(me.x, me.y, cx, cy) }
            end
        end
    end
    Order.sort(list, function(a, b) if a.takes ~= b.takes then return a.takes > b.takes end return a.far > b.far end)
    local function blastFor(c, R, doomed, p)
        local clear = {}
        for i = 1, c.n do clear[i] = world:losClear(p.cx, p.cy, c.zx[i], c.zy[i], me.z) end
        local b = { at = release(R) + goesOff, x = p.cx, y = p.cy, reach = safeAt, clear = clear }
        if range > 0 then
            b.kill, b.damage = doomed and kill or range, Rules.blastDamage(tw.power, tw.extra, R)
        else
            -- (A square catches only by its chance: at the worst, none that is not sure to.)
            b.kill = (doomed and (tw.chance or 0) < 100) and 0 or fire
            b.burn = tw.burn
        end
        return b
    end
    for n = 1, math.min(2, #list) do
        local p = list[n]
        out[#out + 1] = {
            throw = { x = p.sx, y = p.sy, z = me.z, land = { x = p.lx, y = p.ly }, at = at, item = tw.item, name = tw.name },
            doomPlay = { fight = true, hold = hold, blast = blastFor(doom, Rules.doom, true, p) },
            normalPlay = { fight = true, hold = hold, blast = blastFor(normal, Rules.normal, false, p) },
        }
    end
    return out
end

-- How the survivor would fare with a weapon (`prof`: Sense.weaponProfile, made of the item and the survivor's skills,
-- traits, moodles and endurance) from view `v`: the fight played forward in the coarse world (Rollout), meeting what
-- comes, under the worst (is it safe) and as usual (what it removes, how soon, at what cost); with `hitsLeft` (the
-- engine's wear: Sense.hitsLeft), one it would break in before it is done removes nothing. `delay` is what getting it into
-- the hands takes: the survivor is busy with that first, which costs only where something arrives meanwhile.
function Planner.weaponPlay(v, prof, hitsLeft, delay)
    -- (Getting it keeps the hands busy, as a strike under way does: Rollout.cast's `busy`.)
    -- (And struck as the survivor strikes with this weapon, not with the one in the hands: Sense.weaponProfile's character.)
    local w = setmetatable({ prof = prof, character = prof.character or v.character, busy = (v.busy or 0) + (delay or 0) },
        { __index = v })
    local opt = { fight = true, meet = true }
    local doom = Rollout.play(Rollout.cast(w, Rules.doom), opt)
    local normal = Rollout.play(Rollout.cast(w, Rules.normal), opt)
    local breaks = hitsLeft ~= nil and (normal.swings or 0) > hitsLeft
    return { safe = doom.bites == 0, breaks = breaks, kills = breaks and 0 or (normal.kills or 0),
        dealt = breaks and 0 or (normal.dealt or 0), at = doom.at or huge,
        cleared = breaks and huge or (normal.cleared or huge), spent = normal.spent or 0 }
end

-- Of two weapons (each { play: Planner.weaponPlay, played with the time to get it into the hands, seconds: that time,
-- source: where it is, Sense.SOURCES rank }), the better: the one fought with unbitten at the worst, then the one that
-- does not break, removes more (kills, then what its blows did of kills: where the coarse world foretells a bite against
-- several, what is removed before it), is bitten later at the worst, and of two that kill, has the threat removed
-- sooner and spends less endurance; then the one quicker to get and nearer to hand.
-- (Endurance is a cost only of what it buys, as Planner.better has it. Of two plays that kill nothing, the one that
-- swings less spends less, and the one not in the hands swings less for the time it takes to get: compared so, the
-- survivor took the pen it found over the axe in its hands, and the axe back over the pen, every think step: run p38.)
function Planner.betterWeapon(a, b)
    local pa, pb = a.play, b.play
    if pa.safe ~= pb.safe then return pa.safe end
    if pa.breaks ~= pb.breaks then return not pa.breaks end
    if pa.kills ~= pb.kills then return pa.kills > pb.kills end
    if math.abs(pa.dealt - pb.dealt) > 1e-9 then return pa.dealt > pb.dealt end
    if pa.at ~= pb.at then return pa.at > pb.at end
    if pa.kills > 0 then
        if pa.cleared ~= pb.cleared then return pa.cleared < pb.cleared end
        if pa.spent ~= pb.spent then return pa.spent < pb.spent end
    end
    if a.seconds ~= b.seconds then return a.seconds < b.seconds end
    return a.source < b.source
end


return Planner
