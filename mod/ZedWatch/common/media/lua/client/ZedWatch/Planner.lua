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
local Brain = require "ZedWatch/Brain"
local Sim = require "ZedWatch/Sim"
local Threat = require "ZedWatch/Threat"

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
    if current and current.x and world:walkable(current.x, current.y, me.z) then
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
-- (The objective, docs/direction.md: never bitten; within that, what threatens the survivor removed soonest at the least
-- cost. An encounter is won when nothing is after the survivor any more: every one killed, or none that still knows of
-- it. The coarse world has no zombie's sight in it, so it foretells only the first; what it removes is what it kills.)
local function step(t) return t == huge and huge or math.floor(t / Rollout.DT + 0.5) end

function Planner.better(a, b)
    if a.safe ~= b.safe then return a.safe end
    if a.safe then
        -- (Of two that are safe only by their way out, the one that usually goes unbitten. Putting a usual bite before
        -- every kill, so that leaving beats any fight foretold to take one, was measured: the coarse world foretells a
        -- bite in fights with two or three that the arena's finer one wins unbitten, and the arena's kills fell by a fifth
        -- with no bite saved.)
        if a.kills > 0 and b.kills > 0 and a.harm ~= b.harm then return a.harm < b.harm end
        if a.kills ~= b.kills then return a.kills > b.kills end
        -- (What is thrown is used up: of two that remove as many, the one that uses nothing up.)
        if (a.spends or 0) ~= (b.spends or 0) then return (a.spends or 0) < (b.spends or 0) end
        if a.kills > 0 then
            local ac, bc = step(a.cleared), step(b.cleared)
            if ac ~= bc then return ac < bc end
            if a.spent ~= b.spent then return a.spent < b.spent end
        end
        -- (A fight that removes nothing is standing still: with nothing gained by it, whatever leaves comes first. In
        -- the game a bare-handed survivor stood and was bitten by the sprinters it had been outrunning: run p3.)
        if (a.kind == "fight") ~= (b.kind == "fight") then return b.kind == "fight" end
        -- (A fall is no bite, but it is a cost: of two safe ways the one that hurts less, then the one that cannot end in
        -- one.)
        if math.abs((a.hurt or 0) - (b.hurt or 0)) > 1e-6 then return (a.hurt or 0) < (b.hurt or 0) end
        if (a.fall or 0) ~= (b.fall or 0) then return (a.fall or 0) < (b.fall or 0) end
        if a.away ~= b.away then return a.away end
        -- (Then, of two left in the open, the one that leaves more pursuers behind for good, even at the worst: kept out of
        -- where they find it again for as long as they remember it, they have lost the survivor. A refuge that holds is
        -- safe now; losing them hangs on keeping the pace.)
        if a.lost ~= b.lost then return a.lost > b.lost end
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

local GAITS = { "walk", "run", "sprint" }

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

-- Ordinary acquisition rate per second conditional on still being unseen. Geometry belongs to this plan:
-- doors, cars and the observers themselves can move before the next one.
local function sightRate(ctx, w, x, y, moving, doom, upright, forced)
    local p, me, world = ctx.spot, ctx.view.me, ctx.world
    if ctx.pause then ctx.pause() end
    if not doom and w.eligible == false then return 0 end
    if dist(w.x, w.y, x, y) > p.view then return 0 end
    if not forced and math.abs(x - w.x) + math.abs(y - w.y) > (doom and w.doomRadius or w.radius) and not p.legacy then return 0 end
    local key = math.floor(x) .. "," .. math.floor(y)
    if w.dynamic then key = math.floor(w.x) .. "," .. math.floor(w.y) .. ":" .. key end
    local owner = w.entry or w
    local lines = ctx.lines[owner]
    if not lines then lines = {}; ctx.lines[owner] = lines end
    local visible = lines[key]
    if forced then visible = true end
    if visible == nil then
        visible = world:losClear(w.x, w.y, x, y, w.z, me.z)
        lines[key] = visible
    end
    if not forced and x == me.x and y == me.y and w.here ~= nil and (not w.dynamic or (w.x == owner.x and w.y == owner.y)) then
        visible = w.here or (doom and visible)
    end
    if not visible then return 0 end
    if p.legacy then return huge end
    local tile = world:spotTile(x, y, me.z)
    local sneaking = ctx.gait == "sneak" and not upright
    local cover = sneaking and coverToward(world, tile, x, y, me.z, w) or 0
    local movement = moving and (doom and Rules.spotMovingWorst or Rules.spotWalk) or 0
    local base = Rules.spotScore(w, p, x, y, me.z, tile.light, cover, sneaking, movement, doom, false, forced)
    if base > 0 and world.vehicleBetween and world:vehicleBetween(w, x, y, me.z, ctx.pause) then
        base = Rules.spotScore(w, p, x, y, me.z, tile.light, cover, sneaking, movement, doom, true, forced)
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

Planner.HIDE_TRIED = 8
local function hide(ctx)
    local v, world, gait = ctx.view, ctx.world, ctx.gait
    local me, batches, lookup = v.me, {}, {}
    ctx.lines, ctx.rates = {}, {}
    -- Independent pursuers in a non-fighting play can be played in batches. Keep even the last watcher.
    local outsideCount, pursued = 0, ctx.refuge ~= nil
    local shut = ctx.refuge or me.shut
    for _, w in ipairs(ctx.watchers) do
        if ctx.pause then ctx.pause() end
        local z = w.entry or w
        pursued = pursued or z.engaged or z.hunting or z.targetsMe
        if shut and (z.shutOut or not shut.inside(z.x, z.y)) and not z.dead and not z.down and (not z.z or z.z == me.z) then
            outsideCount = outsideCount + 1
        end
    end
    -- Probe small batches first: a single ordinary bite settles harm for an unsafe option.
    local i, size = 1, 1
    while i <= #ctx.watchers do
        local entries = {}
        for k = i, math.min(i + size - 1, #ctx.watchers) do
            local w = ctx.watchers[k]
            local z = w.entry or w
            entries[#entries + 1], lookup[z] = z, w
        end
        local view = setmetatable({ summary = { all = entries }, outsideCount = outsideCount, refuge = ctx.refuge }, { __index = v })
        batches[#batches + 1] = { view = view }
        i, size = i + size, math.min(size * 2, Rollout.ZEDS)
        if ctx.pause then ctx.pause() end
    end
    local steps = setmetatable({ indoors = false }, { __index = me.steps or {} })
    local outdoors, indoors
    local function footsteps()
        steps.indoors = false
        outdoors = Rules.footstepRadius(gait, steps)
        steps.indoors = true
        indoors = Rules.footstepRadius(gait, steps)
    end
    footsteps()
    local function noise(x, y)
        return world:spotTile(x, y, me.z).indoors and indoors or outdoors
    end
    local bonus, memory = Rules.pursuitTimes(ctx.spot, me.forget)
    -- Compare on a common clock, leaving a full bonus and memory span after the approach.
    local duration = Rollout.HORIZON + (pursued and bonus + memory + Rollout.DT or 0)
    local function play(path, profile, cutoff, firstBite, incumbent, horizon)
        local out = { at = huge, noticed = 0, exposure = 0, hunting = 0, huntTime = 0, lost = 0 }
        local cache = {}
        local function notice(entry, x, y, moving)
            local last = cache[entry]
            if last and last.x == x and last.y == y and last.moving == moving then return last.rate end
            local rate = sightRate(ctx, lookup[entry], x, y, moving, profile == 1, gait == "walk" and moving)
            if not last then last = {}; cache[entry] = last end
            last.x, last.y, last.moving, last.rate = x, y, moving, rate
            return rate
        end
        local observers = {}
        local function observe(entry, zx, zy, x, y, moving, recent, forced, lx, ly, target)
            local w = observers[entry]
            if not w then
                w = setmetatable({dynamic = true, entry = entry}, {__index = lookup[entry]})
                observers[entry] = w
            end
            local initial = lookup[entry]
            lx, ly = lx or initial.lx, ly or initial.ly
            local slot = forced and "forcedRate" or "ordinaryRate"
            local last = w[slot]
            if last and last.x == x and last.y == y and last.zx == zx and last.zy == zy and last.lx == lx
                and last.ly == ly and last.moving == moving and last.recent == recent and last.target == target then
                return last.rate
            end
            w.x, w.y, w.lx, w.ly, w.recent = zx, zy, lx, ly, recent
            w.radius, w.doomRadius = initial.radius, initial.doomRadius or initial.radius
            if target and ctx.spot.rain then
                local tile = world:spotTile(x, y, me.z)
                local light = tile.targetLight or tile.light
                w.radius = Rules.visionRadius(light, ctx.spot.rain, ctx.spot.fog, w.sight, w.worn, w.eating)
                w.doomRadius = Rules.visionRadius(light, ctx.spot.rain, ctx.spot.fog, w.doomSight, w.worn, false)
            end
            last = last or {}
            w[slot] = last
            last.x, last.y, last.zx, last.zy, last.lx, last.ly = x, y, zx, zy, lx, ly
            last.moving, last.recent, last.target = moving, recent, target
            last.rate = sightRate(ctx, w, x, y, moving, profile == 1, gait == "walk" and moving, forced)
            return last.rate
        end
        for _, batch in ipairs(batches) do
            if ctx.pause then ctx.pause() end
            if not batch[profile] then batch[profile] = Rollout.cast(batch.view, profile == 1 and Rules.doom or Rules.normal, true, ctx.pause) end
            local span = horizon or duration
            if profile == 1 then span = math.min(out.at, span) end
            local result = Rollout.play(batch[profile], {horizon = span, gait = gait, floor = me.z, path = path,
                biteOnly = firstBite, notice = notice, noise = noise, observe = pursued and observe,
                watchers = lookup, bonus = bonus, memory = memory, pause = ctx.pause})
            out.at = math.min(out.at, result.at or huge)
            out.noticed = out.noticed + result.noticed
            out.exposure = out.exposure + result.exposure
            out.hunting = out.hunting + (result.hunting or 0)
            out.huntTime = out.huntTime + (result.huntTime or 0)
            out.lost = out.lost + (result.lost or 0)
            if not pursued and incumbent and (out.noticed > incumbent.noticed or
                (out.noticed == incumbent.noticed and out.exposure >= incumbent.exposure)) then break end
            if (cutoff and out.at < huge and step(out.at) <= step(cutoff)) or (firstBite and out.at < huge) then break end
        end
        return out
    end
    local bestD = play(nil, 1)
    local best = { kind = "hold", safe = bestD.at == huge, doom = bestD, why = "hold hiding position" }
    local bestN = play(nil, 2, nil, not best.safe)
    if best.safe then
        best.rest = not pursued
        if gait == "sneak" then
            for _, w in ipairs(ctx.watchers) do
                if sightRate(ctx, w, me.x, me.y, false, true, true) > 0 then best.rest = false; break end
            end
        end
        -- Every route shares the hold until the earliest movement onset. If that prefix
        -- already accounts for all the hold's acquisitions and exposure, no move can improve it.
        local prefix
        if not pursued and bestN.exposure > 0 then
            prefix = play(nil, 2, nil, false, nil, math.min(Rules.normal.moveStart, Rules.normal.moveTurn))
        end
        if not pursued and #v.summary.engaged == 0 and (bestN.exposure == 0 or
            (prefix and prefix.noticed == bestN.noticed and prefix.exposure == bestN.exposure)) then
            best.normal = bestN
            return best
        end
    end
    local speed = ctx.speed or Model.playerPrior[gait]
    local terrain = world
    if ctx.refuge then
        terrain = setmetatable({}, {__index = world})
        function terrain:walkable(x, y, z) return ctx.refuge.inside(x, y) and world:walkable(x, y, z) end
        function terrain:step(x, y, nx, ny, z)
            if world:step(x, y, nx, ny, z) == 0 then return 0 end
        end
    end
    local ground = world.step and Route.flood(me, terrain, speed, ctx.pause) or nil
    local list = Planner.candidates(me, world, ctx.pois, ctx.current, Planner.RADII)
    for dy = -Route.RADIUS, Route.RADIUS do
        for dx = -Route.RADIUS, Route.RADIUS do
            if ctx.pause then ctx.pause() end
            local x, y = math.floor(me.x) + dx + 0.5, math.floor(me.y) + dy + 0.5
            if (dx ~= 0 or dy ~= 0) and terrain:walkable(x, y, me.z) and (me.indoors or not world:indoors(x, y, me.z)) then
                local tile = world:spotTile(x, y, me.z)
                if ctx.refuge or (math.abs(dx) <= 1 and math.abs(dy) <= 1) or tile.N or tile.S or tile.E or tile.W then
                    list[#list + 1] = { x = x, y = y, z = me.z }
                end
            end
        end
    end
    -- Bound the endpoint shortlist's work. Full plays below still include every watcher.
    local nearby = {}
    local limit = Rollout.ZEDS
    for _, w in ipairs(ctx.watchers) do
        local far = dist(me.x, me.y, w.x, w.y)
        local j = #nearby
        if j < limit or far < nearby[j].far then
            j = math.min(j + 1, limit)
            while j > 1 and far < nearby[j-1].far do nearby[j] = nearby[j-1]; j = j-1 end
            nearby[j] = {far = far, watcher = w}
        end
        if ctx.pause then ctx.pause() end
    end
    local candidates, visited = {}, {}
    local function precedes(a, b)
        if a.risk ~= b.risk then return a.risk < b.risk end
        if (pursued or not best.safe) and a.clearance ~= b.clearance then return a.clearance > b.clearance end
        return a.far < b.far
    end
    for _, c in ipairs(list) do
        local key = c.x .. "," .. c.y
        local allowed = c.z == me.z and not visited[key] and (not ctx.refuge or (ground and ctx.refuge.inside(c.x,c.y) and (c.x ~= me.x or c.y ~= me.y)))
        for _, g in ipairs(ctx.avoid or {}) do
            if dist(c.x, c.y, g.x, g.y) < Planner.NEAR_BAD then allowed = false; break end
        end
        if allowed then
            visited[key] = true
            c.risk, c.far, c.clearance = 0, dist(me.x, me.y, c.x, c.y), huge
            for _, item in ipairs(nearby) do
                local w = item.watcher
                c.risk = c.risk + sightRate(ctx, w, c.x, c.y, false, false)
                local z = w.entry or w
                if pursued and (z.targetsMe or z.hunting or z.engaged) and w.known ~= false then
                    c.risk = c.risk + sightRate(ctx, w, c.x, c.y, false, false, false, true)
                end
                if z.z == nil or z.z == me.z then
                    c.clearance = math.min(c.clearance, dist(w.x, w.y, c.x, c.y) / (z.speed or Model.zombiePrior[Model.FAST]))
                end
            end
            local last = candidates[Planner.HIDE_TRIED]
            if not last or precedes(c, last) then
                if ground then c.way = Route.to(ground, c, ctx.refuge ~= nil) end
                if c.way ~= false and not (c.way and (c.way.moreWalls or c.way.n == 0)) then
                    local i = math.min(#candidates + 1, Planner.HIDE_TRIED)
                    while i > 1 and precedes(c, candidates[i-1]) do
                        candidates[i] = candidates[i-1]
                        i = i - 1
                    end
                    candidates[i] = c
                end
            end
        end
    end
    local function unsafe(worst, normal, order)
        return {safe=false, harm=normal.at < huge and 1 or 0, at=worst.at, kills=0, order=order}
    end
    local floodSpeed = speed
    local function consider(c)
        local way = c.way
        local path = Planner.path(me, c, way, speed, gait, world, floodSpeed, ctx.risks, ctx.pause)
        if ctx.refuge and path.t[path.n] > Rollout.HORIZON then return end
        local normal, cutoff
        if best.safe then
            cutoff = huge
        else
            normal = play(path, 2, nil, true)
            if normal.at < huge or bestN.at == huge then cutoff = bestD.at end
        end
        local worst = play(path, 1, cutoff)
        if path.failedAt and (not best.safe or worst.at == huge) then
            -- A failed climb ends on its near side. No bar from that crossing has taken effect.
            local failed = {n=path.failedAt, x=path.x, y=path.y, t=path.t, bars=path.bars}
            worst.at = math.min(worst.at, play(failed, 1, cutoff).at)
        end
        local safe = worst.at == huge
        if safe or not best.safe then
            if safe or not normal then normal = play(path, 2, nil, not safe, best.safe and bestN or nil) end
            local better = safe and (not best.safe or normal.noticed < bestN.noticed or
                (normal.noticed == bestN.noticed and normal.exposure < bestN.exposure))
            if safe and best.safe and pursued then
                if (normal.at < huge) ~= (bestN.at < huge) then better = normal.at == huge
                elseif normal.hunting ~= bestN.hunting then better = normal.hunting < bestN.hunting
                elseif normal.huntTime ~= bestN.huntTime then better = normal.huntTime < bestN.huntTime end
            end
            if not safe then better = Planner.better(unsafe(worst, normal, 2), unsafe(bestD, bestN, 1)) end
            if better then
                bestD, bestN = worst, normal
                best = { kind = "go", x = c.x, y = c.y, z = c.z, way = way, gait = gait, speed = speed,
                    safe = safe, why = "move to hiding place" }
            end
        end
    end
    for _, c in ipairs(candidates) do consider(c) end
    if not best.safe and gait == "sneak" and ctx.walkSpeed then
        gait, speed = "walk", ctx.walkSpeed
        footsteps()
        for k = 1, math.min(#candidates, Planner.REFINE) do consider(candidates[k]) end
    end
    best.doom, best.normal = bestD, bestN
    return best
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
    if ctx.spot then
        local choice = hide(ctx)
        local outcome = choice.safe and string.format("no same-floor bite within %ds", Rollout.HORIZON)
            or string.format("nothing safe, worst-case bite at %.1fs", choice.doom.at)
        choice.why = choice.why .. ", " .. outcome
        return choice
    end
    local v, world = ctx.view, ctx.world
    local me, s = v.me, v.summary
    local level = v.level or Combat.WINNABLE
    local speeds = { walk = v.walk or Model.playerPrior.walk, run = v.run or Model.playerPrior.run, sprint = v.sprint or Model.playerPrior.sprint }
    local canRun = me.canRun ~= false
    local jog = canRun and "run" or "walk"
    -- The ground about the survivor, flooded once a plan (Route.flood); and those the way to goes over a low fence, which
    -- are never walked up to (Rollout.cast's `across`): over it the survivor would meet them in their hands, while on its
    -- own side they come over to it, and lie on the floor as they land. (In the game a survivor hopped a fence to meet
    -- them, past the few tiles Sense looks for fences in: Sense.FENCE_NEAR.)
    local ground = world.step and Route.flood(me, world, speeds[jog]) or nil
    for _, z in ipairs(s.population or s.all) do z.across = ground and Route.hops(ground, z) or nil end
    local doom, normal = Rollout.cast(v, Rules.doom), Rollout.cast(v, Rules.normal)
    local interval = ctx.interval or Rules.engine.think
    -- (Where the plan may be put down and taken up a frame later: `ctx.pause`, a coroutine's yield in the game. It is
    -- put down between its stages and after every few plays, so that no frame carries more than a few.)
    local pause = ctx.pause or function() end
    local played = 0
    local function breathe()
        played = played + 1
        if played % Planner.SLICE == 0 then pause() end
    end
    local options, order = {}, 0

    -- A way is safe when the worst leaves the survivor unbitten on it and, where it ends, either the ground goes on
    -- (time to decide anew, and nothing faster behind that would catch it up within the horizon) or nothing gets there
    -- within the horizon: a way that ends against a wall with pursuers coming is a trap, however clear its few steps.
    local sprintLeast = ctx.sprintLeast or 0
    local function leave(c, gait, extra)
        local play = { path = Planner.path(me, c, c.way, speeds[gait], gait, world, speeds[jog], ctx.risks), gait = gait, speed = speeds[gait],
            then_ = speeds[jog], sprintLeast = sprintLeast, act = extra }
        local out = Rollout.play(doom, play)
        breathe()
        local safe, at = out.bites == 0, out.at
        if safe and c.onward == false then
            safe = out.time + out.slack >= Rollout.HORIZON
            at = not safe and out.time + out.slack or nil
        elseif safe then
            safe = out.slack >= interval and out.caught > Rollout.HORIZON
            at = out.caught <= Rollout.HORIZON and out.caught or nil
        end
        return play, out, safe, at
    end
    local function add(o)
        order = order + 1
        o.order = order
        o.kills, o.cleared, o.spent, o.away, o.harm = o.kills or 0, o.cleared or huge, o.spent or 0, o.away or false, o.harm or 0
        o.lost = o.lost or o.doom.lost or 0
        o.at, o.slack = o.at or o.doom.at or huge, math.min(o.doom.slack, Rollout.HORIZON)
        -- (How near the worst lets anything come, to the half tile.)
        o.close = math.floor(math.min(o.doom.close, 1e6) * 2 + 0.5)
        options[#options + 1] = o
        return o
    end
    -- What an option usually does, played once it matters.
    local function usual(o)
        if o.normal then return end
        o.normal = Rollout.play(normal, o.play)
        o.kills, o.cleared, o.spent = o.normal.kills, o.normal.cleared or huge, o.normal.spent
        o.harm = o.normal.bites + (o.fall or 0)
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
        local function try(c)
            if c.tried then return end
            c.tried = true
            for _, g in ipairs(ctx.avoid or {}) do
                if dist(c.x, c.y, g.x, g.y) < Planner.NEAR_BAD then return end
            end
            if c.reach == false then return end
            c.way = c.reach or nil
            local play, out, safe, at = leave(c, jog)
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
        local led = {}
        for dir = 0, Planner.DIRECTIONS - 1 do
            local o = first[dir] and try(first[dir])
            if o then led[#led + 1] = o end
        end
        pause()
        table.sort(led, Planner.better)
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
    if not anySafe and #s.engaged > 0 then
        for _, o in ipairs(ways(Planner.BREAKOUT_RADII)) do gone[#gone + 1] = o; anySafe = anySafe or o.safe end
    end
    table.sort(gone, Planner.better)
    -- (The leading ones, and the one under way.)
    local refine = {}
    for k = 1, math.min(Planner.REFINE, #gone) do refine[k] = gone[k] end
    for _, o in ipairs(gone) do
        if o.c.kind == "current" then refine[#refine + 1] = o end
    end
    for _, o in ipairs(refine) do
        for _, gait in ipairs(GAITS) do
            local allowed = gait ~= o.gait and (gait == "walk" or (gait == "run" and canRun) or (gait == "sprint" and ctx.sprint and canRun and me.canSprint ~= false))
            -- (A slower gait is worth playing where the jog is safe, a faster one where it is not.)
            if allowed and (Model.GAIT_RANK[gait] < o.rank) == o.safe then
                local play, out, safe, at = leave(o.c, gait)
                add({ kind = "go", c = o.c, gait = gait, rank = Model.GAIT_RANK[gait], play = play, doom = out, safe = safe, at = at, fall = play.path.risk })
            end
        end
    end

    -- What the game offers on the way (a rope, a ladder, a window, a door to shut behind): gone to at a jog, then done.
    for _, x in ipairs(ctx.extras or {}) do
        if x.refuge then
            local goal = hide(ctx.shelter)
            local gait = goal.gait or ctx.shelter.gait
            goal.origin = me
            x.goal = goal
            -- (Its plays run on until the pursuers' memory would be out, to rank where they lose the survivor; whether it is
            -- safe is judged as every other option is, over the horizon: unbitten that long under the worst is "away", and
            -- one bitten later than the next decision is safe only while a way out stays open, as behind a shut door: below.)
            for _, result in ipairs({goal.doom, goal.normal}) do
                result.bites = result.at < huge and 1 or 0
                result.slack, result.close = result.at, huge
                result.away = result.at > Rollout.HORIZON
            end
            add({kind = "extra", extra = x, gait = gait, rank = Model.GAIT_RANK[gait], normal = goal.normal, doom = goal.doom,
                safe = goal.doom.at >= interval, away = goal.doom.away and goal.normal.hunting == 0, lost = goal.normal.lost,
                moves = goal.kind == "go",
                harm = goal.normal.bites, at = goal.doom.at < huge and goal.doom.at or nil})
        elseif x.act and x.act.stays then
            -- (Staying in a car is nothing played: the survivor does nothing and goes nowhere, and nothing is at it
            -- before its seat gives, `holds` from now: Rules.carHolds. Whether it may stay is then as behind a shut door:
            -- below.)
            local holds = x.act.holds or huge
            local out = { bites = 0, kills = 0, spent = 0, time = 0, slack = holds, away = holds >= Rollout.HORIZON,
                close = huge, caught = huge, at = holds < huge and holds or nil }
            add({ kind = "extra", extra = x, gait = "walk", rank = Model.GAIT_RANK.walk, play = { act = x.act }, doom = out,
                normal = out, fall = 0, away = out.away, safe = holds >= interval, at = out.at })
        else
            -- (Where the flood finds no way to it, it is still offered, straight: the game's path finder may know one the
            -- flood's squares do not show, and a rope upstairs that is never offered is never taken: run p9.)
            x.way = ground and Route.to(ground, x) or nil
            local play, out, safe, at = leave(x, jog, x.act)
            -- (Standing at what it does there, nothing outpaces it: only what could reach it counts. A rope that may drop
            -- the survivor is safe as far as bites go; its chance to do so counts against it among safe ways, and so
            -- does what a landing costs. One that could kill it, at the worst, is no way.)
            safe = out.bites == 0 and out.slack >= interval and not x.deadly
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
    table.sort(leaving, Planner.better)
    for _, o in ipairs(options) do
        if o.kind == "extra" and o.extra.kind == "shelter" and o.safe and not o.doom.away and o.moves then
            -- (A refuge that moves the survivor deeper in borrows no way out: each is played from where it stands now,
            -- and the survivor will not be standing there.)
            o.safe, o.at = false, math.min(o.at or huge, o.doom.slack)
        elseif o.kind == "extra" and o.extra.kind == "shelter" and o.safe and not o.doom.away then
            local exit
            for k = 1, math.min(Planner.REFINE, #leaving) do
                local e = leaving[k]
                local later = { path = e.play.path, gait = e.gait, speed = e.play.speed, then_ = e.play.then_, sprintLeast = sprintLeast,
                    act = e.play.act, delay = committed0 + (v.rising or 0) }
                local out = Rollout.play(doom, later)
                breathe()
                local holds
                if e.kind == "go" then
                    holds = out.bites == 0 and (e.c.onward == false and out.time + out.slack >= Rollout.HORIZON
                        or e.c.onward ~= false and out.slack >= interval and out.caught > Rollout.HORIZON)
                else
                    holds = out.bites == 0 and out.slack >= interval and not e.extra.deadly
                end
                if holds then exit = e; break end
            end
            if exit then o.exit = exit else o.safe, o.at = false, math.min(o.at or huge, o.doom.slack) end
        end
    end

    -- At arm's length the first seconds are close combat's, which plays every move under the worst: a way out it cannot
    -- set off along unbitten is no way out, however the coarse play has it (`leaves`: Brain.leaves). In the game the plan
    -- was to run out of a house, safe by 7.5 s, while close combat found every move it had bitten, and shoved until it
    -- was (run p28, indoor-breach). The leading ways are asked in turn until one holds.
    if ctx.leaves then
        local goes = {}
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe then goes[#goes + 1] = o end
        end
        table.sort(goes, Planner.better)
        local held, soonest = false, nil
        for k = 1, math.min(2 * Planner.REFINE, #goes) do
            local o = goes[k]
            local ok, at = ctx.leaves(o.c, speeds[o.gait])
            pause()
            if ok then held = true; break end
            o.safe, o.at = false, at or 0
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
        table.sort(exits, Planner.better)
        local committed = interval + doom.swing + (Rules.doom.latency or 0) + (Rules.doom.jitter or 0)
        -- With anything in play that a jog does not leave behind (a sprinter), a way out hangs on a sprint begun in time,
        -- and what the play makes of blows struck meanwhile is not to be trusted with that: the survivor is taken to do
        -- nothing at all until it leaves. Measured in the arena: trusting it there, 8 of 330 recorded rounds and 19 of
        -- 660 unseen ones take a bite; never trusting it, one and three, but a fifth fewer zombies are killed.
        local outrun = true
        for i = 1, doom.n do
            if doom.zv[i] > speeds[jog] then outrun = false; break end
        end
        local function wayOut(play)
            for k = 1, math.min(Planner.REFINE, #exits) do
                local o = exits[k]
                -- (A throw's hands are busy until it is over and the weapon back, and what is thrown goes off meanwhile.)
            local test = outrun and { fight = true, meet = play.meet, kite = play.kite, leave = committed, hold = play.hold, blast = play.blast,
                        path = play.kite and play.path or o.play.path, gait = o.gait, speed = o.play.speed, then_ = o.play.then_, sprintLeast = sprintLeast }
                    or { path = o.play.path, gait = o.gait, speed = o.play.speed, then_ = o.play.then_, sprintLeast = sprintLeast,
                        delay = math.max(committed, play.hold or 0), blast = play.blast }
                local out = Rollout.play(doom, test)
                breathe()
                if out.bites == 0 and out.slack >= interval and out.caught > Rollout.HORIZON then return o end
                -- (Backing off, the way is the one backed off along: there is no other to try.)
                if play.kite then break end
            end
            return nil
        end
        local function fight(name, play)
            play.fight = true
            local rank = Model.GAIT_RANK.walk
            local o
            local exit = wayOut(play)
            if exit then
                -- (With a way out open the whole fight need not be played under the worst: what it usually does ranks it.)
                local usually = Rollout.play(normal, play)
                o = add({ kind = "fight", name = name, rank = rank, play = play, doom = usually, normal = usually, safe = true, exit = exit,
                    kills = usually.kills, cleared = usually.cleared, spent = usually.spent, harm = usually.bites })
                o.at, o.slack, o.close = huge, Rollout.HORIZON, 0
            else
                local out = Rollout.play(doom, play)
                o = add({ kind = "fight", name = name, rank = rank, play = play, doom = out, safe = out.bites == 0 })
                usual(o)
            end
            breathe()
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
                local k = fight("back", { kite = true, meet = true, path = path, gait = jog, speed = speeds[jog] })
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
                    local usually = Rollout.play(normal, t.normalPlay)
                    breathe()
                    local exit = usually.blastKills > 0 and wayOut(t.doomPlay)
                    if exit then
                        local o = add({ kind = "throw", name = "throw " .. (tw.name or "?"), rank = Model.GAIT_RANK.walk, play = t.normalPlay,
                            doom = usually, normal = usually, safe = true, exit = exit, spends = 1, throw = t.throw,
                            kills = usually.kills, cleared = usually.cleared or huge, spent = usually.spent, harm = usually.bites })
                        o.at, o.slack, o.close = huge, Rollout.HORIZON, 0
                    elseif usually.blastKills > 0 then
                        local out = Rollout.play(doom, t.doomPlay)
                        breathe()
                        add({ kind = "throw", name = "throw " .. (tw.name or "?"), rank = Model.GAIT_RANK.walk, play = t.normalPlay,
                            doom = out, normal = usually, safe = out.bites == 0, spends = 1, throw = t.throw, kills = usually.kills,
                            cleared = usually.cleared or huge, spent = usually.spent, harm = usually.bites })
                    end
                end
            end
        end
    end

    pause()
    -- With nothing safe, what each leading option usually comes to decides.
    table.sort(options, Planner.better)
    if options[1] and not options[1].safe then
        for k = 1, math.min(Planner.REFINE * 2, #options) do usual(options[k]) end
        table.sort(options, Planner.better)
    end
    local best = options[1]
    if not best then return { kind = "hold", safe = true, why = "nothing to do" }, options end
    -- "Only when cornered": a fight, or a throw, only where no way out is safe.
    if level < Combat.WINNABLE and (best.kind == "fight" or best.kind == "throw") then
        for _, o in ipairs(options) do
            if o.kind ~= "fight" and o.kind ~= "throw" and o.safe then best = o; break end
        end
    end
    -- A way under way is kept while it is safe and what would replace it is only another way: turning from one to
    -- another costs more than the better one gains. Not where the other leaves more pursuers behind for good: that is
    -- more removed, and a way walked to its end, the survivor standing at it, leaves none (in the arena the survivor
    -- stood where its way ended while shamblers it had left came back to it, round after round).
    local cur = ctx.current
    if cur and cur.kind == "go" and best.kind == "go" and best.safe and dist(best.c.x, best.c.y, cur.x, cur.y) > Planner.SAME then
        local kept
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe and dist(o.c.x, o.c.y, cur.x, cur.y) <= Planner.SAME and (not kept or Planner.better(o, kept)) then kept = o end
        end
        if kept and kept.lost >= best.lost then best = kept end
    end

    -- So is a way of fighting: standing, meeting and backing off come out close to one another from plan to plan, and a
    -- survivor that changes between them every time goes forward and back and strikes nothing. The one under way stands
    -- while it is safe and removes as many as the best, as unbitten. (Keeping the fight itself under way against a play
    -- that foretells no kill was tried, twice: it finishes the fights that otherwise end a kill short, and holds the
    -- survivor in a horde that builds up until it is bitten. Whether to fight is judged anew at every plan.)
    if cur and cur.kind == "fight" and best.kind == "fight" and best.safe and best.name ~= cur.name then
        for _, o in ipairs(options) do
            if o.kind == "fight" and o.name == cur.name and o.safe and o.kills >= best.kills and o.harm <= best.harm then best = o; break end
        end
    end

    -- (The option itself too, for a caller weighing decisions made from different starts against one another:
    -- Planner.better.)
    local choice = { safe = best.safe, doom = best.doom, normal = best.normal, trapped = not anySafe, option = best }
    -- The best way out, whatever is chosen: what close combat weighs its moves against.
    for _, o in ipairs(options) do
        if o.kind == "go" then
            choice.route = { x = o.c.x, y = o.c.y, z = o.c.z, way = o.c.way, gait = o.gait, speed = speeds[o.gait], safe = o.safe }
            break
        end
    end
    -- (With pursuers coming, or one knocked down that will, a fight is a fight, whatever it is foretold to kill: only with
    -- none is it holding still.
    -- In the game a bare-handed survivor "held" and stood while a sprinter it could have shoved came on: run p4.)
    local hunted = #s.engaged > 0
    for _, z in ipairs(s.population or s.all) do hunted = hunted or z.hunting or false end
    if best.kind == "fight" and (best.kills > 0 or not best.safe or hunted or best.doom.first and best.doom.first.kind == "strike") then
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
        choice.why = string.format("to=%.0f,%.0f at a %s: %s, slack %.1fs%s%s", c.x, c.y, best.gait, best.safe and "safe at the worst" or "nothing is safe",
            best.slack, best.safe and "" or string.format(", bitten at %.1fs at the worst", best.at),
            c.way and string.format(", way=%.1f%s", c.way.length, c.way.wall and " over a fence" or "") or "")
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

-- A weapon uses the coarse forecast's arrivals and shelter, with Sim resolving the exchanges:
-- a swing takes only the bodies it can actually reach in its cone, up to its engine hit count.
local function weaponFight(v, prof, R, hitsLeft, delay)
    local busy = (v.busy or 0) + delay
    local c = Rollout.cast(setmetatable({ prof = prof, character = prof.character or v.character }, { __index = v }), R)
    local opts = { rules = R, character = prof.character or v.character, learned = v.learned, busy = busy, sight = v.sight,
        strikeIn = math.max(busy, v.strikeIn or 0), shoveIn = math.max(busy, v.shoveIn or 0),
        guard = delay == 0 and v.guard or 0, shoving = v.shoving, floor = v.floor, idleFor = v.idleFor, carry = v.carry,
        walk = v.walk, run = v.run, sprint = v.sprint,
        toughness = v.toughness, proneIgnore = v.me.proneIgnore,
        horizon = Rollout.HORIZON + Rollout.APPROACH, near = huge }
    local state = Brain.state(v.me, {}, prof, opts)
    local arrivals, meet = {}, {}
    for i = 1, c.n do
        local entry = c.ref[i]
        if c.zh[i] > 0 and c.zw[i] < huge and (not c.zs[i] or c.zm[i] or v.weaponReference) then
            -- The fine forecast normally keeps just the nearest few. Convert each entry that
            -- the coarse forecast kept, in the same arrival order, so later zombies still count.
            local one = Brain.state(v.me, { entry }, prof, opts)
            local z = one.zeds[1]
            if z then
                z.noticeIn = (entry.hunting or entry.engaged or entry.targetsMe) and 0 or Threat.NOTICE
                if c.zd[i] then
                    arrivals[#arrivals + 1] = { at = c.zw[i], x = c.zx[i], y = c.zy[i], zombie = z }
                else
                    state.zeds[#state.zeds + 1] = z
                    meet[#state.zeds] = c.zm[i] and (not c.inside or c.inside(z.x, z.y))
                end
            end
        end
    end
    Order.sort(arrivals, function(a, b) return a.at < b.at end)
    local horizon = Rollout.HORIZON
    local w = Sim.world(state, R, { horizon = horizon, latency = (R.latency or 0) + (R.jitter or 0) })
    local n = #w.zs + #arrivals
    local nextArrival, contacts, dealt, effort, firstHit, remaining = 1, 0, 0, 0, nil, n
    local health, hits = {}, {}
    for i, z in ipairs(w.zs) do health[i], hits[i] = z.health, z.hits end
    local baseDamage, baseStomp = state.prof.damage, state.prof.stomp
    local endurance = v.me.endurance or 1
    local level, initialCut = Rules.enduranceLevel(endurance), Rules.enduranceDamage(endurance)
    local breaks = false
    while w.t < horizon and remaining > 0 and w.out.bites == 0 do
        while arrivals[nextArrival] and arrivals[nextArrival].at <= w.t do
            local a = arrivals[nextArrival]
            local z = a.zombie
            z.x, z.y, z.noticeIn, z.biteAt, z.outcome = a.x, a.y, 0, nil, nil
            local i = #w.zs + 1
            Sim.add(w, z, i)
            health[i], hits[i] = z.health, z.hits
            nextArrival = nextArrival + 1
        end
        if Sim.isFree(w) then
            if hitsLeft and contacts >= hitsLeft then breaks = true; break end
            state.prof.minRange = Combat.minRange(prof, remaining) or 0
            local target, eta
            for _, z in ipairs(w.zs) do
                if not z.dead and (c.canStomp or not Sim.prone(w, z)) then
                    local at = Sim.eta(w, z, w.me.x, w.me.y)
                    if not eta or at < eta then target, eta = z, at end
                end
            end
            if target then
                local m = w.me
                local kind = prof.unarmed and "stomp" or "swing"
                if Sim.prone(w, target) and Sim.canPress(w, kind) and Sim.strikeLands(w, target, kind, true) then
                    Sim.act(w, { kind = kind, target = target.i })
                elseif w.ambush ~= target or m.till <= w.t then
                    local walk = meet[target.i] and Sim.sees(w, target)
                        and (not v.canMove or v.canMove(m.x, m.y, target.x, target.y, m.walk))
                    Sim.act(w, { kind = walk and "engage" or "ambush", target = target.i, dur = horizon - w.t })
                end
            elseif w.ambush then
                -- The target went to the floor after the ambush was set. With automatic
                -- floor attacks off, cancel it and wait for another opening.
                Sim.act(w, { kind = "wait" })
            end
        end
        Sim.step(w)
        if w.out.effort ~= effort then
            effort = w.out.effort
            local left = math.max(0, endurance - effort)
            local nextLevel = Rules.enduranceLevel(left)
            if nextLevel ~= level then
                level = nextLevel
                local cut = Rules.enduranceDamage(left) / initialCut
                state.prof.damage = baseDamage * cut
                if baseStomp then state.prof.stomp = baseStomp * cut end
                if opts.character then
                    -- Rules.timed copies the character's own fields to time the new weapon.
                    local changed = { endurance = level }
                    for k, val in pairs(opts.character) do if changed[k] == nil then changed[k] = val end end
                    changed.engineSpeed = nil
                    for k, val in pairs(Rules.timed(prof, changed, R)) do state.prof[k] = val end
                end
            end
        end
        remaining, dealt = #arrivals - nextArrival + 1, 0
        for i, z in ipairs(w.zs) do
            if not z.dead then remaining = remaining + 1 end
            dealt = dealt + (1 - math.max(0, z.health) / health[i])
            contacts = contacts + z.hits - hits[i]
            hits[i] = z.hits
        end
        if not firstHit then
            if contacts > 0 or w.out.damage > 0 then firstHit = w.t end
            horizon = math.min(w.t, Rollout.APPROACH) + Rollout.HORIZON
        end
    end
    return { safe = w.out.bites == 0 and not breaks, at = w.out.firstBite or huge, kills = w.out.kills,
        breaks = breaks, dealt = dealt, contacts = contacts, spent = effort, known = n,
        cleared = n > 0 and remaining == 0 and w.t or huge }
end

-- Each landed weapon hit rolls a point of wear independently. Keep the chance of still
-- having condition after this workload and another like it (binomial, fewer losses than points).
local function conditionReserve(trials, condition, p)
    if condition > trials then return 1 end
    if condition <= 0 or p == 1 then return 0 end
    local logHit, logMiss = math.log(p), math.log(1 - p)
    local term = trials * logMiss
    local ready = math.exp(term)
    for k = 1, condition - 1 do
        term = term + math.log((trials - k + 1) / k) + logHit - logMiss
        ready = ready + math.exp(term)
    end
    return math.min(1, ready)
end

function Planner.weaponPlay(v, prof, hitsLeft, delay)
    local doom = weaponFight(v, prof, Rules.doom, hitsLeft, delay or 0)
    local normal = weaponFight(v, prof, Rules.normal, hitsLeft, delay or 0)
    local contacts, seconds = normal.contacts, normal.cleared
    if doom.known == 0 and normal.known == 0 and not prof.unarmed then
        -- With no known threat, price a zombie's worth of health using the engine's normal
        -- toughness. There is no invented opponent, arrival, layout or speed class.
        local R = Rules.normal
        local tm = Rules.timed(prof, prof.character or v.character, R)
        local damage = (prof.damage or 0) * (v.learned or 1) * R.damage * Rules.enduranceDamage(v.me.endurance)
        if damage > 0 then
            contacts = Rules.blowsToKill(Rules.zombieHealth(R, v.toughness), damage, 0, R)
            seconds = (delay or 0) + contacts * (tm.swing + tm.delay)
            if hitsLeft and contacts > hitsLeft then normal.breaks = true end
        end
    end
    local reserve = 1
    for _, wear in ipairs(prof.wear or {}) do
        reserve = reserve * conditionReserve(2 * contacts, wear.points, wear.chance)
    end
    return { safe = doom.safe, at = doom.at, doomKills = doom.kills, kills = normal.kills, dealt = normal.dealt,
        breaks = normal.breaks or doom.breaks, cleared = normal.cleared, spent = normal.spent, known = math.max(doom.known, normal.known),
        contacts = contacts, reserve = reserve, hitsLeft = hitsLeft or huge,
        rate = seconds < huge and reserve * (normal.kills > 0 and normal.kills or 1) / seconds or 0 }
end

-- Return the deciding comparison as well, so the debug log follows the actual ranking.
function Planner.betterWeapon(a, b)
    local pa, pb = a.play, b.play
    if pa.safe ~= pb.safe then return pa.safe, "safe under doom" end
    if pa.breaks ~= pb.breaks then return not pa.breaks, "lasts through the fight" end
    if pa.doomKills ~= pb.doomKills then return pa.doomKills > pb.doomKills, "kills more under doom" end
    if pa.kills ~= pb.kills then return pa.kills > pb.kills, "kills more under normal" end
    if math.abs(pa.dealt - pb.dealt) > 1e-9 then return pa.dealt > pb.dealt, "deals more damage" end
    if pa.at ~= pb.at then return pa.at > pb.at, "bitten later under doom" end
    if pa.rate ~= pb.rate then return pa.rate > pb.rate, "higher kill rate after wear and draw time" end
    if pa.kills > 0 and pa.spent ~= pb.spent then return pa.spent < pb.spent, "uses less endurance" end
    if a.seconds ~= b.seconds then return a.seconds < b.seconds, "quicker draw" end
    if a.source ~= b.source then return a.source < b.source, "closer to hand" end
    return false, "equal forecast"
end

return Planner
