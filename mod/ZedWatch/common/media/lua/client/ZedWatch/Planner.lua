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
function Planner.path(me, c, way, speed, gait, world, floodSpeed, risks)
    local px, py, pt, bars = {}, {}, {}, nil
    local n, t, lx, ly = 0, 0, me.x, me.y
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
                        local g = Route.flood({ x = x, y = y, z = me.z }, Route.zombieWorld(world), 1)
                        local walk = Route.walkFrom(g, lx, ly)
                        rounds[key] = walk and math.max(0, walk - dist(lx, ly, x, y)) or false
                    end
                    round = rounds[key] or nil
                end
                bars[#bars + 1] = { t = t + far / speed, holds = (wall and not round) and huge or seconds, round = round }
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
    return { n = n, x = px, y = py, t = pt, bars = bars, length = way and way.length or dist(me.x, me.y, c.x, c.y), risk = 1 - sure }
end

-- Is option a better than b? Each carries: safe (unbitten under the worst), kills and cleared (what it usually
-- removes, and by when), spent (endurance), away (it ends out of every reach), rank (its gait's), close (how near
-- anything came on the way, under the worst), slack (s until anything
-- could touch the survivor where it ends, under the worst), harm (bites it usually takes) and at (when the worst bites).
-- Times are told apart by the coarse world's step, no finer than it plays.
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
        if a.kills > 0 then
            local ac, bc = step(a.cleared), step(b.cleared)
            if ac ~= bc then return ac < bc end
            if a.spent ~= b.spent then return a.spent < b.spent end
        end
        -- (A fight that removes nothing is standing still: with nothing gained by it, whatever leaves comes first. In
        -- the game a bare-handed survivor stood and was bitten by the sprinters it had been outrunning: run p3.)
        if (a.kind == "fight") ~= (b.kind == "fight") then return b.kind == "fight" end
        -- (A fall is no bite, but it is a cost: of two safe ways the one that cannot end in one.)
        if (a.fall or 0) ~= (b.fall or 0) then return (a.fall or 0) < (b.fall or 0) end
        if a.away ~= b.away then return a.away end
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
    local speeds = { walk = v.walk or Model.playerPrior.walk, run = v.run or Model.playerPrior.run, sprint = v.sprint or Model.playerPrior.sprint }
    local canRun = me.canRun ~= false
    local jog = canRun and "run" or "walk"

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
    local ground = world.step and Route.flood(me, world, speeds[jog]) or nil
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
        local way
        if ground then way = Route.to(ground, x) end
        -- (Where the flood finds no way to it, it is still offered, straight: the game's path finder may know one the
        -- flood's squares do not show, and a rope upstairs that is never offered is never taken: run p9.)
        do
            x.way = way or nil
            local play, out, safe, at = leave(x, jog, x.act)
            -- (Standing at what it does there, nothing outpaces it: only what could reach it counts. A rope that may drop
            -- the survivor is safe as far as bites go; its chance to do so counts against it among safe ways.)
            safe = out.bites == 0 and out.slack >= interval
            local fall = 1 - (1 - (x.fall or 0)) * (1 - (play.path.risk or 0))
            add({ kind = "extra", extra = x, gait = jog, rank = Model.GAIT_RANK[jog], play = play, doom = out, fall = fall,
                away = out.away or false, safe = safe, at = out.at })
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
                local test = outrun and { fight = true, meet = play.meet, kite = play.kite, leave = committed,
                        path = play.kite and play.path or o.play.path, gait = o.gait, speed = o.play.speed, then_ = o.play.then_, sprintLeast = sprintLeast }
                    or { path = o.play.path, gait = o.gait, speed = o.play.speed, then_ = o.play.then_, sprintLeast = sprintLeast, delay = committed }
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
    -- "Only when cornered": a fight only where no way out is safe.
    if level < Combat.WINNABLE and best.kind == "fight" then
        for _, o in ipairs(options) do
            if o.kind ~= "fight" and o.safe then best = o; break end
        end
    end
    -- A way under way is kept while it is safe and what would replace it is only another way: turning from one to
    -- another costs more than the better one gains.
    local cur = ctx.current
    if cur and cur.kind == "go" and best.kind == "go" and best.safe and dist(best.c.x, best.c.y, cur.x, cur.y) > Planner.SAME then
        local kept
        for _, o in ipairs(options) do
            if o.kind == "go" and o.safe and dist(o.c.x, o.c.y, cur.x, cur.y) <= Planner.SAME and (not kept or Planner.better(o, kept)) then kept = o end
        end
        if kept then best = kept end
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

    local choice = { safe = best.safe, doom = best.doom, normal = best.normal, trapped = not anySafe }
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
    for _, z in ipairs(s.all) do hunted = hunted or z.hunting or false end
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
    elseif best.kind == "extra" then
        choice.kind, choice.extra, choice.gait, choice.speed = "extra", best.extra, best.gait, speeds[best.gait]
        choice.why = string.format("%s: %s, slack %.1fs", best.extra.name or "extra", best.safe and "safe at the worst" or "nothing is safe", best.slack)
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

-- Out of sight: the nearest square no watcher sees that the worst lets the survivor walk to. ctx as for decide, with
-- `watchers` (the zombies whose sight counts) and `gait`. Returns a go choice, or nil.
function Planner.hide(ctx)
    local v, world = ctx.view, ctx.world
    local me = v.me
    local gait = ctx.gait or "walk"
    local speed = gait == "sneak" and Model.playerPrior.sneak or v.walk or Model.playerPrior.walk
    local doom = Rollout.cast(v, Rules.doom)
    local ground = world.step and Route.flood(me, world, speed) or nil
    local list = Planner.candidates(me, world, ctx.pois, nil, Planner.RADII)
    for _, c in ipairs(list) do c.far = dist(me.x, me.y, c.x, c.y) end
    table.sort(list, function(a, b) return a.far < b.far end)
    for _, c in ipairs(list) do
        local seen = false
        for _, z in ipairs(ctx.watchers or {}) do
            if world:losClear(z.x, z.y, c.x, c.y, c.z) then seen = true; break end
        end
        local way
        if ground then way = Route.to(ground, c) end
        if not seen and way ~= false then
            local out = Rollout.play(doom, { path = Planner.path(me, c, way or nil, speed, gait, world, speed), gait = gait })
            if out.bites == 0 then
                return { kind = "go", x = c.x, y = c.y, z = c.z, way = way or nil, gait = gait, speed = speed, safe = true,
                    why = string.format("to=%.0f,%.0f out of sight", c.x, c.y) }
            end
        end
    end
    return nil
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
-- several, what is removed before it), is bitten later at the worst, has the threat removed sooner, spends less
-- endurance, is quicker to get and nearer to hand.
function Planner.betterWeapon(a, b)
    local pa, pb = a.play, b.play
    if pa.safe ~= pb.safe then return pa.safe end
    if pa.breaks ~= pb.breaks then return not pa.breaks end
    if pa.kills ~= pb.kills then return pa.kills > pb.kills end
    if math.abs(pa.dealt - pb.dealt) > 1e-9 then return pa.dealt > pb.dealt end
    if pa.at ~= pb.at then return pa.at > pb.at end
    if pa.cleared ~= pb.cleared then return pa.cleared < pb.cleared end
    if pa.spent ~= pb.spent then return pa.spent < pb.spent end
    if a.seconds ~= b.seconds then return a.seconds < b.seconds end
    return a.source < b.source
end


return Planner
