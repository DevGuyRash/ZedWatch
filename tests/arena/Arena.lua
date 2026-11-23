-- ZedWatch arena: whole fights in the hermetic Sim world, with ZedWatch's own decision code
-- in the loop. Development only (never shipped).
--
-- Each fight runs the world under a Rules profile (doom by default: every uncertain timing
-- and roll at its worst for the survivor) with a seeded random source that rolls the dice
-- the profile leaves to chance and starts every action up to `jitter` seconds late. The
-- survivor is driven exactly as in the game: every think step Threat assesses what Sim
-- observes, Brain.fightStep decides whether and how to fight (Combat's verdict with
-- hysteresis, simulated moves at close quarters, positioning farther out), and otherwise
-- the survivor escapes along Planner's route at Gait's pace with Brain.escapeStep; between
-- think steps Brain.reflex strikes a zombie at hand. Brain plans with the doom rules too, so
-- what is tested is whether its worst-case plans survive a world that is no kinder.
--
-- Arena.run(scenario) -> result. A scenario:
--   { name, about, profile ("doom"|"normal"|"happy"), rules (overrides), seed, jitter,
--     duration (s), character (Arena.CHARACTERS or a table), weapon (Arena.WEAPONS name),
--     endurance (0..1), level (Combat level), zeds = { spec }, waves = { { t, spec... } } }
-- A zombie spec: { x, y (relative to the survivor), kind = "shambler"|"fast"|"sprinter"|
--   "crawler", noticeIn, health, climbLeft }.

local Rules = require "ZedWatch/Rules"
local Sim = require "ZedWatch/Sim"
local Brain = require "ZedWatch/Brain"
local Combat = require "ZedWatch/Combat"
local Threat = require "ZedWatch/Threat"
local Planner = require "ZedWatch/Planner"
local Gait = require "ZedWatch/Gait"
local Model = require "ZedWatch/Model"

local Arena = {}

-- Zombie classes (Model's priors: sprinter 4.1, fast 1.3, shambler 0.6, crawler 0.35 tiles/s).
Arena.KINDS = {
    sprinter = { class = Model.SPRINTER }, fast = { class = Model.FAST },
    shambler = { class = Model.SHAMBLER }, crawler = { class = Model.CRAWLER, crawling = true },
}

-- Characters (perks, moodles and traits as Sense.character reads them).
Arena.CHARACTERS = {
    -- Weak and unfit, unskilled, tired and loaded, clumsy: everything against the survivor.
    doomed = { strength = 2, fitness = 2, nimble = 0, weaponLevel = 0, endurance = 1, heavy = 1, clumsy = true },
    average = { strength = 5, fitness = 5, nimble = 0, weaponLevel = 0, endurance = 0, heavy = 0 },
    veteran = { strength = 8, fitness = 8, nimble = 4, weaponLevel = 6, endurance = 0, heavy = 0, graceful = true },
}

-- Weapons (the game's scripts: MaxRange, MinRange, MinAngle, MaxHitcount, BaseSpeed; damage
-- per hit is (MinDamage + MaxDamage) / 2 x 0.3 at skill 0, measured about 0.3-0.4 for the axe).
Arena.WEAPONS = {
    axe = { name = "Axe", range = 1.2, minRange = 0.61, angle = 0.72, hits = 2, baseSpeed = 1.0, axe = true, damage = 0.42, endurance = 0.01 },
    bat = { name = "BaseballBat", range = 1.25, minRange = 0.61, angle = 0.75, hits = 2, baseSpeed = 1.0, damage = 0.285, endurance = 0.01 },
    crowbar = { name = "Crowbar", range = 1.25, minRange = 0.61, angle = 0.75, hits = 3, baseSpeed = 1.0, damage = 0.26, endurance = 0.01 },
    spear = { name = "SpearCrafted", range = 1.4, minRange = 0.98, angle = 0.8, hits = 2, baseSpeed = 1.0, damage = 0.36, endurance = 0.01 },
    hands = { name = "hands", unarmed = true, range = 1.1, minRange = 0, angle = 0.5, hits = 1, swing = 0.83, damage = 0, endurance = 0.006 },
}

-- A deterministic random source (a linear congruential generator).
function Arena.rng(seed)
    local s = seed % 2147483648
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

-- Open ground for the planner: everything walkable, no cover, clear sight.
local openWorld = {}
function openWorld:walkable() return true end
function openWorld:cover() return 0 end
function openWorld:losClear() return true end
function openWorld:indoors() return false end

local function zombieOf(spec, x0, y0, model)
    local k = Arena.KINDS[spec.kind or "shambler"]
    return {
        x = x0 + spec.x, y = y0 + spec.y, speed = model:zombieSpeed(k.class), crawling = k.crawling or false,
        noticeIn = spec.noticeIn or 0, seen = spec.seen or 1, health = spec.health or 1, climbLeft = spec.climbLeft or 0,
        class = k.class,
    }
end

-- Round r of a scenario: round 0 as written; later rounds reseed the dice and turn the whole
-- scene by up to 20 degrees, and move each zombie (but those climbing in through a window,
-- which is where it is) up to a tenth nearer or farther and 0.3 tiles aside. A brain that
-- survives one arrangement by luck of timing meets the arrangements around it.
function Arena.variant(sc, r)
    if (r or 0) == 0 then return sc end
    local v = {}
    for k, val in pairs(sc) do v[k] = val end
    v.seed = (sc.seed or 1) + 7919 * r
    local rnd = Arena.rng(v.seed * 31 + 17)
    local turn = (rnd() * 2 - 1) * math.rad(20)
    local c, s = math.cos(turn), math.sin(turn)
    local function move(spec)
        local out = {}
        for k, val in pairs(spec) do out[k] = val end
        local x, y = spec.x, spec.y
        if not spec.climbLeft then
            local d = math.sqrt(x * x + y * y)
            local scale = 1 + (rnd() * 2 - 1) * 0.1
            local side = (rnd() * 2 - 1) * 0.3
            if d > 1e-6 then x, y = x * scale - y / d * side, y * scale + x / d * side end
        end
        out.x, out.y = x * c - y * s, x * s + y * c
        return out
    end
    v.zeds = {}
    for i, spec in ipairs(sc.zeds or {}) do v.zeds[i] = move(spec) end
    if sc.waves then
        v.waves = {}
        for i, wave in ipairs(sc.waves) do
            local nw = { t = wave.t }
            for j, spec in ipairs(wave) do nw[j] = move(spec) end
            v.waves[i] = nw
        end
    end
    return v
end

-- Run one fight. Returns { name, survived, bites, firstBite, dead, kills, spawned, time,
-- decisions, msMean, msP95, msMax, falls, bumps, fingerprint }.
function Arena.run(sc)
    local R = Rules.with(sc.profile or "doom", sc.rules)
    local planRules = Rules.doom
    local rng = Arena.rng(sc.seed or 1)
    local model = Model.new()
    local char = {}
    for k, v in pairs(type(sc.character) == "table" and sc.character or Arena.CHARACTERS[sc.character or "average"]) do char[k] = v end
    local weapon = {}
    for k, v in pairs(Arena.WEAPONS[sc.weapon or "axe"]) do weapon[k] = v end
    char.baseSpeed, char.axe = weapon.baseSpeed, weapon.axe
    -- The world's swing is the character's, at the world's roll; Brain learns it as the game does.
    if not weapon.unarmed then weapon.swing = Rules.swingSeconds(char, R) end
    local endurance = sc.endurance or 1
    local level = sc.level or Combat.WINNABLE
    local me0 = { x = 0, y = 0, fx = 1, fy = 0, busy = 0, moving = false,
        walk = model:playerSpeed("walk"), run = model:playerSpeed("run"), sprint = model:playerSpeed("sprint") }
    local w = Sim.world({ me = me0, zeds = {}, prof = weapon, shoveKnock = Rules.shoveKnock(char) }, R,
        { rng = rng, jitter = sc.jitter or R.latency or 0.05, latency = R.latency or 0, horizon = 1e9 })
    local spawned, classes = 0, {}
    local function spawn(spec)
        local z = zombieOf(spec, w.me.x, w.me.y, model)
        local added = Sim.add(w, z)
        classes[added.i] = z.class
        spawned = spawned + 1
    end
    for _, spec in ipairs(sc.zeds or {}) do spawn(spec) end
    local waves = {}
    for _, wave in ipairs(sc.waves or {}) do waves[#waves + 1] = wave end
    table.sort(waves, function(a, b) return a.t < b.t end)

    local memory = Threat.newMemory()
    local fight = {}
    local gaitState = Gait.newState()
    local tactic, routeGoal, planT, trappedT, lastRoute = nil, nil, -1e9, -1e9, nil
    local tThink = 0
    local stats = { decisions = 0, ms = 0, msMax = 0, all = {} }
    local onlyShove = level == Combat.NEVER

    local trace = sc.trace
    local function say(...)
        if not trace then return end
        local parts = { string.format("%6.2f", w.t) }
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        print("TRACE " .. table.concat(parts, " "))
    end
    local lastBites = 0

    -- Brain's actions in the world: entries carry the world's zombie index as their id.
    local function apply(a, why)
        if trace then
            local z = a.entry and w.zs[a.entry.id]
            say("act", a.kind, z and string.format("z%d d=%.2f", z.i, Sim.dist(z.x, z.y, w.me.x, w.me.y)) or "",
                a.x and string.format("to=%.1f,%.1f v%.1f", a.x, a.y, a.speed or 0) or "", why or "")
        end
        local act = {}
        for k, v in pairs(a) do act[k] = v end
        if a.entry then act.target = a.entry.id end
        act.entry = nil
        Sim.act(w, act)
    end

    -- A fingerprint of the survivor's path: equal runs give equal fingerprints, so a scenario
    -- run alone and in the whole set can be compared (the arena must be hermetic).
    local fp = 0
    local duration = sc.duration or 30
    while w.t < duration - 1e-9 and not w.out.dead do
        while waves[1] and waves[1].t <= w.t + 1e-9 do
            for _, spec in ipairs(waves[1]) do spawn(spec) end
            table.remove(waves, 1)
        end
        -- The frame reflex: standing and free, a zombie at hand is struck at once. (Thinking
        -- instead, with the whole simulation, at the moment the survivor is free again was
        -- measured worse: 116 against 128 of 130 rounds survived.)
        if Sim.isFree(w) and not w.me.moving then
            local kind, target = Brain.reflex(w.me, Sim.observe(w), weapon, { onlyShove = onlyShove })
            if kind then apply({ kind = kind, entry = target }, "reflex") end
        end
        if w.t >= tThink - 1e-9 then
            tThink = tThink + R.think
            local entries = Sim.observe(w)
            for _, e in ipairs(entries) do e.class, e.sees = classes[e.id], true end
            local mx, my = w.me.x, w.me.y
            local snap = { t = w.t, me = { x = mx, y = my, z = 0 }, zeds = entries }
            local s = Threat.assess(snap, model, memory)
            local me = { x = mx, y = my, z = 0, fx = w.me.fx, fy = w.me.fy, endurance = endurance,
                strength = char.strength, heavyLoad = char.heavy, canStomp = true }
            local view = {
                me = me, summary = s, prof = weapon, character = char, level = level,
                cornered = (s.coverage or 0) > 0.75 or trappedT > w.t - 2, fighting = tactic == "fight",
                free = Sim.isFree(w), busy = math.max(0, w.me.free - w.t), moving = w.me.moving,
                walk = me0.walk, run = me0.run, sprint = me0.sprint, routeGoal = routeGoal, rules = planRules,
                explain = trace == "explain",
            }
            local function explain(out)
                if trace == "explain" and out and out.explain then
                    for _, line in ipairs(out.explain) do say("   cand", line) end
                end
            end
            local c0 = clock and clock() or 0
            local r = Brain.fightStep(view, fight)
            explain(r.out)
            if trace and r.state then
                local parts = {}
                for _, z in ipairs(r.state.zeds) do
                    parts[#parts + 1] = string.format("[%.2f,%.2f v%.2f n%.1f s%.1f st%.2f dn%.1f b%s %s%s]", z.x - mx, z.y - my, z.speed,
                        z.noticeIn, z.seen, z.staggerLeft, z.downLeft, z.biteAt and string.format("%.2f", z.biteAt) or "-",
                        tostring(z.outcome), z.crawling and " crawl" or "")
                end
                say("state", r.mode, string.format("busy=%.2f moving=%s", r.state.me.busy, tostring(r.state.me.moving)), table.concat(parts, " "))
            end
            if r.own then
                tactic = "fight"
                if r.action then apply(r.action, r.why) end
            elseif #s.engaged > 0 then
                tactic = "evade"
                local gait = Gait.choose(gaitState, s, me, model, { allowSprint = true, minSprintEndurance = 0.25 }, w.t, false)
                if w.t - planT >= 0.6 then
                    local best = Planner.plan({ me = { x = mx, y = my, z = 0 }, summary = s, world = openWorld,
                        current = routeGoal, mySpeed = Planner.judgeSpeed(me, s, model, gait) })
                    if best then
                        if best.terms.intercept > 1.2 or (s.coverage or 0) > 0.75 then trappedT = w.t end
                        local routeGait = Gait.forRoute(s, me, best, model, { allowSprint = true }, true, true)
                        if Model.GAIT_RANK[routeGait] > Model.GAIT_RANK[gait] then gait = routeGait end
                        routeGoal = { x = best.x, y = best.y, speed = model:playerSpeed(gait) }
                    end
                    planT = w.t
                end
                view.routeGoal = routeGoal
                local a, why, _, eout = Brain.escapeStep(view)
                explain(eout)
                if a then
                    apply(a, why)
                    lastRoute = nil
                elseif routeGoal and Sim.isFree(w) and (lastRoute ~= routeGoal or not w.me.moving) then
                    apply({ kind = "move", x = routeGoal.x, y = routeGoal.y, speed = routeGoal.speed, dur = 0.6 })
                    lastRoute = routeGoal
                end
            else
                tactic = nil
            end
            local ms = ((clock and clock() or 0) - c0) * 1000
            stats.decisions = stats.decisions + 1
            stats.ms = stats.ms + ms
            stats.all[#stats.all + 1] = ms
            if ms > stats.msMax then stats.msMax = ms end
        end
        Sim.step(w)
        fp = (fp * 31 + (math.floor(w.me.x * 1000) + 1e6) * 7 + math.floor(w.me.y * 1000) + 1e6) % 1000000007
        if trace == "steps" then
            local near = {}
            for _, z in ipairs(w.zs) do
                local d = Sim.dist(z.x, z.y, w.me.x, w.me.y)
                if not z.dead and d < 2 then near[#near + 1] = string.format("z%d %.2f st%.1f%s", z.i, d, z.stagger, z.biteT0 and " biting" or "") end
            end
            if #near > 0 then
                say("step", string.format("me=%.2f,%.2f v=%.1f,%.1f moving=%s free=%.2f", w.me.x, w.me.y, w.me.vx, w.me.vy,
                    tostring(w.me.moving), w.me.free), table.concat(near, " | "), "bumps=" .. w.out.bumps)
            end
        end
        if trace and w.out.bites > lastBites then
            lastBites = w.out.bites
            local near = {}
            for _, z in ipairs(w.zs) do
                if not z.dead then
                    near[#near + 1] = string.format("z%d d=%.2f st=%.1f bite=%s", z.i, Sim.dist(z.x, z.y, w.me.x, w.me.y), z.stagger,
                        z.biteT0 and string.format("%.2f", w.t - z.biteT0) or "-")
                end
            end
            say("BITTEN", "free=" .. string.format("%.2f", w.me.free), "moving=" .. tostring(w.me.moving), table.concat(near, " "))
        end
    end
    table.sort(stats.all)
    local p95 = stats.all[math.max(1, math.ceil(#stats.all * 0.95))] or 0
    local alive = 0
    for _, z in ipairs(w.zs) do if not z.dead then alive = alive + 1 end end
    local out = w.out
    return {
        name = sc.name, profile = R.name or sc.profile or "doom", survived = out.bites == 0 and not out.dead,
        bites = out.bites, firstBite = out.firstBite, dead = out.dead, kills = out.kills, spawned = spawned, alive = alive,
        time = w.t, decisions = stats.decisions, msMean = stats.decisions > 0 and stats.ms / stats.decisions or 0,
        msMax = stats.msMax, msP95 = p95, falls = out.falls, bumps = out.bumps, fingerprint = fp,
    }
end

return Arena
