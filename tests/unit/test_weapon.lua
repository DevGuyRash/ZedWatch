local T = require "helper"
local F = require "weapon_fixture"
local Fight = require "ZedWatch/Fight"
local Motor = require "ZedWatch/Motor"
local Model = require "ZedWatch/Model"
local Rules = require "ZedWatch/Rules"
local Sim = require "ZedWatch/Sim"
local Planner = require "ZedWatch/Planner"
local Sense = require "ZedWatch/Sense"
local Tactics = require "ZedWatch/Tactics"

local function spread(n, hunting, gap)
    local zeds = {}
    for i = 1, n do zeds[i] = F.zed(.5 + gap * i, .5, hunting) end
    return zeds
end

local function weapons(f)
    return f.add("Axe"), f.add("WoodAxe"), f.add("HandAxe"), f.add("Screwdriver"), f.add("MasonsChisel")
end

local function value(f, item, zeds, endurance)
    local snap, s = F.scene(zeds, endurance)
    local function noop() end
    local ctx = Planner.weaponContext(snap.me, s, Sense.sight(0), noop)
    return Planner.weaponValue(ctx, f.profile(item), 0, noop), ctx
end

T.case("worn axes beat the screwdriver and chisel against four healthy shamblers, idle or hunting", function()
    -- Dull Axe min/max .8/1.4, so damage at 1.15 is 1.1 / .5 * .3 * 1.5 * .15 *
    -- (2 * 1.15 / 1.2) * 1.029 = .293. Five contacts (weights 1,1,1,3,4.5)
    -- cross 1.95 health. A screwdriver does .131, needs six contacts, and with
    -- .8 reach its late stab misses the pre-bite opening. The Axe's 1.36 s cycle
    -- and body/head wear odds still beat that clearance time across four targets,
    -- even paying the vanilla 50-tick equip. Wood Axe needs four blows but its heavy
    -- cycle is 2.41 s. The hatchet needs five and wears much faster (one in 15).
    F.with({}, function(f)
        local axe, wood, hand, driver, chisel = weapons(f)
        for _, hunting in ipairs({ false, true }) do
            for _, held in ipairs({ chisel, driver, axe, wood, hand }) do
                local snap, s = F.scene(spread(4, hunting, 3))
                f.hold(held)
                local c = f.controller(true)
                f.start(c, snap, s, 0)
                local winner = f.finish(c)
                T.eq(winner.item, axe, "winner from " .. held.name)
                -- At .293 per blow, three normal blows and one critical can
                -- finish early. Those shorter fights keep the first contacts
                -- of the fourth kill fresh, and five contacts still suffice.
                T.eq(winner.value.contacts, 20)
                T.eq(f.commit(c, snap, s, .2), held ~= axe)
                -- Complete logging in its own slices before asking again.
                while c.fight.arming do Fight.armStep(c) end
                if held ~= axe then
                    T.eq(f.equipped[#f.equipped], axe)
                    local log = table.concat(f.log, "\n")
                    for _, loser in ipairs({ wood, hand, driver, chisel }) do
                        T.truthy(log:find("Axe over " .. loser.name, 1, true))
                    end
                end
                f.start(c, snap, s, .2 + Fight.ARM_INTERVAL)
                local nextPick = f.finish(c)
                T.eq(nextPick.item, axe)
                T.eq(f.commit(c, snap, s, .4 + Fight.ARM_INTERVAL), false)
            end
        end
    end)
end)

T.case("a zombie on the floor is priced at blows to its head or body, not its legs", function()
    -- In the game a screwdriver was drawn over a sound axe for the one zombie lying down: priced from the strike's whole
    -- reach, a long weapon's floor blow fell on the legs, which take a twentieth. Close combat strikes it at its head
    -- where it can, else its body (Brain, Sim.headReachOf, Sim.floorReachOf), and a floor blow does at least what a
    -- standing blow does (the engine's floor multiplier), so it can take no more blows than one standing: five for a
    -- healthy shambler (the case above).
    F.with({}, function(f)
        local axe, wood, hand, driver, chisel = weapons(f)
        for _, item in ipairs({ axe, wood, hand, driver, chisel }) do
            local down = F.zed(3.5, .5, false)
            down.down = true
            local lying = value(f, item, { down })
            local standing = value(f, item, { F.zed(3.5, .5, false) })
            T.truthy(lying.expected > 0.9, item.name .. " kills the one lying down")
            T.truthy(lying.contacts <= standing.contacts, item.name .. " lying " .. lying.contacts .. " vs standing " .. standing.contacts)
        end
        -- Lying across the line of the strike (on its back, head to the north, three tiles east; the facing Sense reads in
        -- game): one placement of the body meeting and its mirror missing must not leave a sound axe with nothing, nor
        -- have a screwdriver drawn over the axe in hand (the screwdriver paying its draw, the bag's one second).
        local across = F.zed(3.5, .5, false, nil, Model.FAST)
        across.down, across.pose, across.hx, across.hy = true, "back", 0, 1
        local snap, s = F.scene({ across })
        local function noop() end
        local ctx = Planner.weaponContext(snap.me, s, Sense.sight(0), noop)
        local held = Planner.weaponValue(ctx, f.profile(axe), 0, noop)
        local drawn = Planner.weaponValue(ctx, f.profile(driver), 1.0, noop)
        T.truthy(held.expected > 0.9, "the axe kills the one lying across")
        T.truthy(held.score > drawn.score, string.format("axe held %.3f over screwdriver drawn %.3f", held.score, drawn.score))
    end)
end)

T.case("an axe outranks a screwdriver and a chisel when each must be drawn", function()
    -- With a draw's cost on every candidate (value() alone charges none), the score per second of each weapon's own
    -- effort still puts the quicker killer first.
    F.with({}, function(f)
        local axe, _, _, driver, chisel = weapons(f)
        local snap, s = F.scene(spread(3, true, 4))
        local function noop() end
        local ctx = Planner.weaponContext(snap.me, s, Sense.sight(0), noop)
        local function v(item) return Planner.weaponValue(ctx, f.profile(item), 1.0, noop).score end
        T.truthy(v(axe) > v(driver), "axe over screwdriver")
        T.truthy(v(axe) > v(chisel), "axe over chisel")
    end)
end)

T.case("the quicker killer scores higher when the zombies come slower than any weapon kills them", function()
    -- In the game a chisel was drawn over an axe, the two tied: idle shamblers far apart, every weapon done with one
    -- long before the next came, and per second of the whole encounter (waits included) every weapon clears them alike.
    -- Threats removed soonest: the axe (five blows at its 1.36 s cycle, the case above) removes each one sooner than
    -- the chisel does.
    F.with({}, function(f)
        local axe, _, _, _, chisel = weapons(f)
        -- Waiting every weapon spends alike changes neither which removes them sooner nor by how much: the axe leads
        -- the chisel by the same share against three shamblers twelve tiles apart as against one alone.
        local function lead(zeds) return value(f, axe, zeds).score / value(f, chisel, zeds).score end
        local alone, apart = lead(spread(1, false, 12)), lead(spread(3, false, 12))
        T.truthy(alone > 1, "axe over chisel against one")
        T.truthy(math.abs(apart - alone) < 0.02 * alone, string.format("lead %.3f apart vs %.3f alone", apart, alone))
    end)
end)

T.case("distant idle shamblers count even when the former forecast ended before contact", function()
    F.with({ draw = .5 }, function(f)
        local axe, _, _, driver = weapons(f)
        local snap, s = F.scene(spread(5, false, 10))
        f.hold(driver)
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
    end)
end)

T.case("an empty snapshot keeps the held weapon with zero expected clears", function()
    F.with({}, function(f)
        f.add("Axe")
        local held = f.add("MasonsChisel")
        f.hold(held)
        local snap, s = F.scene({})
        local c = f.controller()
        f.start(c, snap, s, 0)
        local picked = f.finish(c)
        T.eq(picked.item, held)
        T.eq(picked.value.expected, 0)
        T.eq(picked.value.score, 0)
        T.eq(f.commit(c, snap, s, .2), false)
    end)
end)

T.case("a healthy standing shambler needs five axe contacts without a simulated walk into shove range", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        local v = value(f, axe, { F.zed(8.5, .5, true) })
        T.eq(v.contacts, 5)
        T.truthy(v.ready > .99 and v.ready < 1)
    end)
end)

T.case("the sandbox hit count helps in a cone but does not help against spaced shamblers", function()
    -- The second hit does half the first. Two blows per swing therefore deal
    -- 1.5 times a single swing's damage to the pair, while both contacts wear the edge.
    local function work(multi, gap)
        local seconds
        F.with({ multi = multi }, function(f)
            local axe = f.add("Axe")
            local v = value(f, axe, { F.zed(4.5, .5, true), F.zed(4.5 + gap, .85, true) })
            seconds = v.work
        end)
        return seconds
    end
    T.truthy(work(true, 0) < work(false, 0))
    T.eq(work(true, 3), work(false, 3))
end)

T.case("a rear close knife kill is available even with another idle shambler in sight", function()
    F.with({ rear = true, cramped = true }, function(f)
        local axe, _, _, driver = weapons(f)
        f.hold(axe)
        local snap, s = F.scene({ F.zed(1, .5, false, true), F.zed(13, .5, false) })
        local c = f.controller()
        f.start(c, snap, s, 0)
        local picked = f.finish(c)
        T.eq(picked.item, driver)
        T.eq(picked.value.reason, "rear knife close kill")
        T.eq(picked.value.contacts, 7, "one rear stab plus six contacts on the other healthy shambler")
        T.truthy(f.commit(c, snap, s, .2))
    end)
end)

T.case("at maximum exhaustion a sledge cannot swing, and a knife can attack where an axe cannot step back", function()
    F.with({ cramped = true, endurance = 4, draw = .5 }, function(f)
        local axe, _, _, driver = weapons(f)
        local sledge = f.add("Sledgehammer")
        local snap, s = F.scene({ F.zed(1, .5, false) }, 0)
        f.hold(axe)
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, driver)
        local v = value(f, sledge, { F.zed(8, .5, true) }, 0)
        T.eq(v.score, 0)
        T.eq(v.reason, "engine forbids a swing at this exhaustion")
    end)
end)

T.case("a wall or unreachable entry cannot create an attack opening", function()
    F.with({ sight = function(x, y, zx) return zx < 2 end }, function(f)
        local a = f.add("Axe")
        local accessible = F.zed(1.6, .5, true)
        local blocked = F.zed(2.5, .5, true)
        local unreachable = F.zed(1.1, .5, true)
        unreachable.unreachable = true
        local v, ctx = value(f, a, { accessible, blocked, unreachable })
        T.eq(#ctx.targets, 1)
        T.eq(ctx.nearest, accessible)
        T.eq(v.contacts, 5)
    end)
end)

T.case("wear raises the cost of a likely break before the first full-health kill", function()
    F.with({}, function(f)
        local chisel = f.add("MasonsChisel")
        local driver = f.add("Screwdriver", 1)
        local v = value(f, driver, { F.zed(6, .5, true) })
        -- Six contacts at one-in-six wear. It delivers the sixth if it survives
        -- the preceding five. Breaking on the sixth still delivers that blow.
        T.eq(v.contacts, 6)
        T.truthy(v.ready == v.ready)
        -- A 10% critical has a 10x multiplier. Any one of the first four
        -- rolls can clear at contact four, and any of the first five at five.
        local q = 5 / 6
        T.near(v.ready, q^3 * (1 - .9^4) + q^4 * (.9^4 - .9^5) + q^5 * .9^5, 1e-9)
        f.hold(driver)
        local snap, s = F.scene({ F.zed(6, .5, true) })
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, chisel)
    end)
end)

T.case("a dull one-point axe head can break from either the head roll or the edge roll", function()
    F.with({ maintenance = 3 }, function(f)
        local axe = f.add("Axe", 7, 1, 0)
        local prof = f.profile(axe)
        -- Handle one in (35+3), head one in (floor(35*1.5)+3).
        -- Edge one in 2*floor(35/2+floor(3/2)) = one in 36.
        T.near(prof.wear[1].chance, 1 / 38, 1e-9)
        T.near(prof.wear[2].chance, 1 / 55, 1e-9)
        T.near(prof.wear[2].edgeChance, 1 / 36, 1e-9)
        local v = value(f, axe, { F.zed(6, .5, true) })
        T.eq(v.contacts, 5)
        T.truthy(v.ready == v.ready)
        -- The charged-roll penalty makes the Axe's 20% script chance 16%.
        -- Any one critical among three or four contacts can clear early.
        local q = (54 / 55) * (35 / 36)
        T.near(v.ready, q^2 * (1 - .84^3) + q^3 * (.84^3 - .84^4) + q^4 * .84^4, 1e-9)
    end)
end)

T.case("one-handed held axe is compared with equipping the same axe in both hands", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        f.hold(axe, true)
        local snap, s = F.scene(spread(3, false, 4))
        local c = f.controller()
        f.start(c, snap, s, 0)
        local choice = f.finish(c)
        T.eq(choice.item, axe)
        T.truthy(not choice.current)
        T.truthy(f.commit(c, snap, s, .2))
        T.eq(f.player:getSecondaryHandItem(), axe)
    end)
end)

T.case("a draw within six seconds of a pursuer reaches arming and the next turn lets it finish", function()
    F.with({}, function(f)
        local axe, _, _, driver = weapons(f)
        f.hold(driver)
        local snap, s = F.scene(spread(4, true, 3))
        -- Price the game action at 50 ticks, with four seconds until the first
        -- pursuer arrives. That fits the draw but misses the old packing gate.
        s.minTtc, s.armTtc = 4, 4
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        f.prove(c, snap, s, .2)
        Tactics.decide(c, f.player, snap, s, .2)
        T.eq(c.tactic, "arm")
        T.eq(f.equipped[1], axe)
        s.minTtc, s.armTtc = 2, 2
        Tactics.decide(c, f.player, snap, s, .4)
        T.eq(f.cleared, 0, "a draw already under way still fits")
        -- There is nothing else to execute after the action is cancelled.
        -- The walk-only deadline still looks generous, but a lunge has closed it.
        c.fight.swingStart = .5
        s.armTtc = .5
        Tactics.decide(c, f.player, snap, s, .6)
        T.eq(f.cleared, 1, "the same lunge-aware check must cancel the active draw")
    end)
end)

T.case("the reported three-bearing snapshot cannot swap axe to wood axe and back", function()
    F.with({ draw = .1 }, function(f)
        local axe, wood = weapons(f)
        local snap, s = F.scene({ F.zed(3, -1.75, false), F.zed(3, 2.75, false), F.zed(6, .5, false) })
        -- The contacts are separated. The Wood Axe needs four instead of five,
        -- but its 2.41 s cycle is longer than the Axe's 1.36 s cycle.
        for _, item in ipairs({ axe, wood }) do
            f.hold(item)
            local c = f.controller()
            f.start(c, snap, s, 0)
            T.eq(f.finish(c).item, axe)
            T.eq(f.commit(c, snap, s, .2), item == wood)
        end
    end)
end)

T.case("a failed engine equip does not report a completed draw", function()
    F.with({ noEquip = true }, function(f)
        local axe, _, _, driver = weapons(f)
        f.hold(driver)
        local snap, s = F.scene(spread(4, false, 3))
        local c = f.controller(true)
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        T.eq(f.commit(c, snap, s, .2), false)
        while c.fight.arming do Fight.armStep(c) end
        local lines = table.concat(f.log, "\n")
        T.truthy(lines:find("draw did not queue", 1, true))
        T.truthy(not lines:find("equipping", 1, true))
    end)
end)

T.case("a wall-blocked zombie already seen by the search does not veto the safe draw", function()
    F.with({ sight = function(_, _, x) return x > 2 end }, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver"))
        local zeds = spread(4, false, 4)
        zeds[#zeds + 1] = F.zed(1, .5, false)
        local snap, s = F.scene(zeds)
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        T.eq(#c.fight.arming.ctx.targets, 4)
        T.truthy(f.commit(c, snap, s, .2))
        T.eq(f.equipped[1], axe)
    end)
end)

T.case("an idle zombie entering close range invalidates the completed arming search", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        local driver = f.add("Screwdriver")
        f.hold(driver)
        local zeds = spread(4, false, 4)
        local snap, s = F.scene(zeds)
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        zeds[#zeds + 1] = F.zed(1, .5, false)
        local live, threats = F.scene(zeds)
        T.eq(Fight.arm(c, f.player, live, threats, .2), false)
        T.eq(f.player:getPrimaryHandItem(), driver)
        T.eq(c.fight.arming, nil)
    end)
end)

T.case("a still-usable axe whose condition changed after scoring is reassessed before drawing", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        local driver = f.add("Screwdriver")
        f.hold(driver)
        local snap, s = F.scene(spread(4, false, 4))
        local c = f.controller(true)
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        axe.head, axe.points = 1, 1
        T.truthy(Sense.usable(axe))
        T.eq(f.commit(c, snap, s, .2), false)
        while c.fight.arming do Fight.armStep(c) end
        T.eq(f.player:getPrimaryHandItem(), driver)
        T.eq(#f.equipped, 0)
        f.start(c, snap, s, .4)
        T.eq(f.finish(c).item, driver)
    end)
end)

T.case("an axe moved within its outer inventory needs a fresh transfer before it can draw", function()
    F.with({vanilla = true}, function(f)
        local axe = f.worn("Axe")
        local driver = f.add("Screwdriver")
        f.hold(driver)
        local original = axe:getContainer()
        local replacement = setmetatable({}, { __index = original })
        function axe:getOutermostContainer() return f.inv end
        local zeds = {}
        for i = 1, 4 do zeds[i] = F.zed(10.5 + 6 * (i - 1), .5, true) end
        local snap, s = F.scene(zeds)
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)

        local drawSafe = Planner.drawSafe
        Planner.drawSafe = function(...)
            local safe, position = drawSafe(...)
            axe.container = replacement
            return safe, position
        end
        local ok, queued, proof = pcall(f.prove, ctl, snap, s, .2)
        Planner.drawSafe = drawSafe
        if not ok then error(queued, 0) end
        T.eq(queued, false)
        T.eq(proof.actions[1].srcContainer, original)
        T.eq(Fight.arm(ctl, f.player, snap, s, .2), false)
        T.eq(#f.equipped, 0)
        T.eq(f.player:getPrimaryHandItem(), driver)

        local _, fresh = f.prove(ctl, snap, s, .4)
        T.eq(fresh.actions[1].srcContainer, replacement)
        T.truthy(Fight.arm(ctl, f.player, snap, s, .4))
        T.eq(f.equipped[1], axe)
    end)
end)

T.case("a worn-bag draw under the first contact keeps Axe ahead of the short tools", function()
    -- Vanilla worn-bag transfer is 120 ticks times weight (capped at 3 kg),
    -- plus 50 equip ticks, at 48 ticks/s. The 3 kg axes take 8.542 s and the
    -- hatchet 4.792 s. The first healthy shambler is 10 tiles away.
    -- Dull Axe delivers .293 at the chosen reach and needs five contacts.
    -- Chisel delivers .160 and needs six. The Axe has the better clearing
    -- pace against these healthy targets even with head and handle at three.
    -- A sharp edge only improves its early damage.
    F.with({ vanilla = true }, function(f)
        local axe = f.worn("Axe")
        local wood = f.worn("WoodAxe")
        local hand = f.worn("HandAxe")
        local chisel = f.add("MasonsChisel")
        local blade = f.add("Screwdriver")
        for _, sharpness in ipairs({0, 1}) do
            axe.edge, wood.edge, hand.edge = sharpness, sharpness, sharpness
            for _, count in ipairs({1, 2, 3, 4}) do
                for _, hunting in ipairs({false, true}) do
                    f.hold(hunting and chisel or blade)
                    local zeds = {}
                    for i = 1, count do zeds[i] = F.zed(10.5 + (i - 1) * 6, .5, hunting) end
                    local snap, s = F.scene(zeds)
                    local ctl = f.controller()
                    f.start(ctl, snap, s, 0)
                    local choice = f.finish(ctl)
                    T.eq(choice.prof.name, "Axe", "same choice for " .. count .. " healthy zombies")
                    T.eq(choice.source, Sense.SOURCES.worn)
                    T.near(choice.seconds, 410 / 48, 1e-9)
                    T.near(choice.value.draw, Rules.engine.think, 1e-9)
                    T.truthy(f.commit(ctl, snap, s, .2))
                end
            end
        end
    end)
end)

T.case("a crawler trading the nearest slot with a standing shambler does not swap Axe and Wood Axe", function()
    F.with({ draw = .5 }, function(f)
        local axe, wood, _, blade = weapons(f)
        local sample = F.zed(3.5, .5, true)
        F.scene({sample})
        -- The crawler arrives at 1.22 s. The two standing distances straddle
        -- that time within one decision. Three targets still need standing blows.
        local crawlerDist = Model.REACH + 1.22 * sample.speed
        for index, standing in ipairs({2.88, 2.94}) do
            local crawler = F.zed(.5 + crawlerDist, .5, true)
            crawler.crawling = true
            local snap, s = F.scene({crawler, F.zed(.5 + standing, .5, true), F.zed(6.5, .5, true), F.zed(9.5, .5, true)})
            local ctx = Planner.weaponContext(snap.me, s, nil, function() end)
            T.eq(ctx.nearest == crawler, index == 2)
            f.hold(index == 1 and blade or axe)
            local ctl = f.controller()
            f.start(ctl, snap, s, 0)
            T.eq(f.finish(ctl).item, axe)
            T.eq(f.commit(ctl, snap, s, .2), index == 1)
        end
        T.eq(#f.equipped, 1)
        T.truthy(f.equipped[1] ~= wood)
    end)
end)

T.case("an opening sweep saves no swings on the two targets 20 and 40 tiles away", function()
    F.with({multi = true}, function(f)
        local axe = f.add("Axe")
        local pair = { F.zed(4.5, .5, true), F.zed(4.5, .85, true) }
        local two = value(f, axe, pair)
        pair[3], pair[4] = F.zed(20.5, .5, true), F.zed(40.5, .5, true)
        local four = value(f, axe, pair)
        -- Only the 20-tile shambler arrives inside the play, and it takes
        -- at least five separate contacts. The 40-tile shambler contributes no work.
        T.truthy(four.contacts >= two.contacts + 5)
        T.truthy(four.work > two.work + 5)
    end)
end)

T.case("a wall-blocked idle neighbour cannot mask the lunge deadline at commit", function()
    F.with({ sight = function(_, _, x) return x > 1.3 end }, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver", 1))
        local zeds = { F.zed(1.14, .5, false), F.zed(7.5, .5, true),
            F.zed(13.5, .5, true), F.zed(19.5, .5, true), F.zed(25.5, .5, true) }
        local snap, s = F.scene(zeds)
        local ctl = f.controller(true)
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        zeds[2] = F.zed(2.5, .5, true)
        local live, threats = F.scene(zeds)
        T.truthy(threats.minTtc > 50 / 48 + Rules.engine.think)
        T.eq(f.commit(ctl, live, threats, .2), false)
        T.eq(#f.equipped, 0)
        T.eq(ctl.fight.arming.outcome, "draw skipped as contact closed")
    end)
end)

T.case("live ranking selects the hatchet when a closing encounter outlasts the axe draw", function()
    F.with({vanilla = true}, function(f)
        local axe, hatchet = f.worn("Axe", 13, 13, 1), f.worn("HandAxe", 10, 10, 1)
        f.add("Screwdriver")
        f.hold(f.add("MasonsChisel"))
        local far, near = {}, {}
        for i = 1, 4 do
            far[i] = F.zed(10.5 + 3 * i, .5, true)
            near[i] = F.zed(7.5 + 3 * (i - 1), .5, true)
            near[i].id = far[i].id
        end
        local snap, s = F.scene(far)
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local live, threats = F.scene(near)
        -- The 4.79 s hatchet draw fits; the 8.54 s two-handed axe draw
        -- does not. A sharp, full-condition hatchet clears this string
        -- in fewer contacts than either short tool.
        T.truthy(threats.armTtc > 230 / 48 + Rules.engine.think)
        T.truthy(threats.armTtc < 410 / 48 + Rules.engine.think)
        T.truthy(f.commit(ctl, live, threats, 6))
        T.eq(f.equipped[1], hatchet)
    end)
end)

T.case("opening a door invalidates a stop proof and an idle arrival interrupts an active draw", function()
    local open = false
    F.with({vanilla = true, sight = function(_, _, x) return x > 4 or open end}, function(f)
        local axe = f.worn("Axe")
        local blade = f.add("MasonsChisel")
        f.hold(blade)
        local snap, s = F.scene({F.zed(2.5, .5, false), F.zed(12.5, .5, true),
            F.zed(17.5, .5, true), F.zed(22.5, .5, true), F.zed(27.5, .5, true)})
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        local _, proof = f.prove(c, snap, s, .2)
        T.eq(proof.choice.item, axe)
        open = true
        T.eq(Fight.arm(c, f.player, snap, s, .4), false)
        T.eq(#f.equipped, 0)

        open = false
        c = f.controller()
        f.start(c, snap, s, 0)
        f.finish(c)
        T.truthy(f.commit(c, snap, s, .2))
        open = true
        c.fight.swingStart = .3
        Tactics.decide(c, f.player, snap, s, .4)
        T.eq(f.cleared, 1)
    end)
end)

T.case("a draw that gets slower after the stop proof must be proved at its new price", function()
    F.with({vanilla = true}, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver"))
        local snap, s = F.scene(spread(4, true, 4))
        local c = f.controller()
        f.start(c, snap, s, 0)
        T.eq(f.finish(c).item, axe)
        local _, proof = f.prove(c, snap, s, .2)
        T.eq(proof.choice.item, axe)
        -- Vanilla applies a quarter of the base action time per Unhappy level.
        proof.actions[1].adjustMaxTime = function(_, ticks) return ticks * 1.25 end
        T.eq(Fight.arm(c, f.player, snap, s, .4), false)
        T.eq(#f.equipped, 0)
    end)
end)

T.case("a rear opening exempts only the knife that can use it", function()
    F.with({ rear = true, draw = 2 }, function(f)
        local axe = f.add("Axe")
        local knife = f.add("Screwdriver")
        f.hold(f.add("MasonsChisel"))
        local snap, s = F.scene({F.zed(1, .5, false, true), F.zed(4, .5, false)})
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, knife)
        for _, c in ipairs(ctl.fight.arming.candidates) do
            if c.item == axe then T.eq(c.value, nil, "axe must fit the nearer deadline") end
        end
    end)
end)

T.case("a delayed search can finish while the encounter is still valid", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver"))
        local snap, s = F.scene(spread(4, false, 4))
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local _, proof = f.prove(ctl, snap, s, Fight.ARM_INTERVAL + .1)
        T.truthy(proof.choice)
        T.truthy(Fight.arm(ctl, f.player, snap, s, Fight.ARM_INTERVAL + .5))
        T.eq(f.equipped[1], axe)
    end)
end)

T.case("a crowd that disappears during ranking cannot cause an equip on the empty floor", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("MasonsChisel"))
        local snap, s = F.scene(spread(4, true, 6))
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local empty, clear = F.scene({})
        T.eq(f.commit(ctl, empty, clear, .4), false)
        T.eq(#f.equipped, 0)

        ctl = f.controller()
        f.start(ctl, snap, s, 0)
        f.finish(ctl)
        local _, proof = f.prove(ctl, snap, s, .2)
        T.eq(proof.choice.item, axe)
        T.eq(Fight.arm(ctl, f.player, empty, clear, .4), false)
        T.eq(#f.equipped, 0)
    end)
end)

T.case("a final edge increment can change a four-contact estimate into five", function()
    F.with({}, function(f)
        local axe = f.add("Axe", 3, 1, .05)
        local z = F.zed(10.5, .5, true)
        z.health = 1.77
        -- The first blow at .05 edge does .29687. One wear roll can spend
        -- the remaining edge because 1/13 > .05. Three more blows with the
        -- normal hit weights 1, 1, 3 then deliver 5 * .29288, short of 1.77.
        local v = value(f, axe, { z })
        T.eq(v.contacts, 5)
        T.truthy(v.ready == v.ready and v.ready < 1)
    end)
end)

T.case("the lone-standing estimate agrees with Sim on contacts and strike cycle", function()
    F.with({noCriticals = true}, function(f)
        local axe = f.add("Axe")
        local v = value(f, axe, { F.zed(10.5, .5, true) })
        local prof = f.profile(axe)
        local R = Rules.normal
        local timing = Rules.timed(prof, prof.character, R)
        for key, val in pairs(timing) do prof[key] = val end
        local w = Sim.world({ me = { x = .5, y = .5, fx = 1, fy = 0 }, prof = prof,
            zeds = { { x = .5 + prof.damageAt, y = .5, health = 1.95, noticeIn = math.huge } } }, R)
        local z = w.zs[1]
        local count, commitment = 0, 0
        -- A fixed standing target isolates the same range and hit rules. Reset
        -- the separation after pushback, and use the simulator's next press time.
        while not z.dead and count < 10 do
            z.x, z.y, z.d, z.loose = .5 + prof.damageAt, .5, prof.damageAt, 0
            local t = math.max(w.t, Sim.readyAt(w, "swing"))
            Sim.act(w, { kind = "swing", target = 1, triggered = true }, t)
            commitment = commitment + Sim.readyAt(w, "swing") - t
            while w.pending do Sim.step(w) end
            count = count + 1
        end
        T.eq(w.out.kills, 1)
        T.eq(v.contacts, z.hits)
        T.near(v.work, commitment, 1e-9)
        T.near(v.spent, w.out.effort, 1e-9)
    end)
end)

T.case("the sight cache distinguishes distant coordinates that collided in its old key", function()
    local cell, los = getCell, LosUtil
    local calls = 0
    getCell = function() return {} end
    LosUtil = { lineClear = function(_, _, _, _, x, y)
        calls = calls + 1
        if x == 0 and y == 41 then return "Clear" end
        return "Blocked"
    end }
    local ok, err = pcall(function()
        local sight = Sense.sight(0, true)
        T.eq(sight(0, 0, 0, 41), true)
        T.eq(sight(0, 0, 1, -40), false)
        T.eq(sight(0, 0, 0, 41), true)
        T.eq(calls, 2)
    end)
    getCell, LosUtil = cell, los
    if not ok then error(err, 0) end
end)

T.case("an unanswered multiplayer transfer cannot be priced or reported as a draw", function()
    local menu, vanilla, client = ISInventoryPaneContextMenu, ISTimedActionQueue, isClient
    isClient = function() return true end
    local item = { isTwoHandWeapon = function() return true end }
    local player = { getPlayerNum = function() return 0 end }
    local queue, motor = {queue = {}}, {}
    local ticks = -1
    ISTimedActionQueue = { add = function() return nil end, getTimedActionQueue = function() return queue end }
    ISInventoryPaneContextMenu = { equipWeapon = function()
        ISTimedActionQueue.add({ item = item, maxTime = ticks, twoHands = true })
    end }
    local ok, err = pcall(function()
        T.eq(Motor.seconds({ maxTime = -1 }), 0)
        T.eq(Motor.armPrice(player, item), math.huge)
        ticks = 50
        local duration, both, actions = Motor.armPrice(player, item)
        T.near(duration, 50 / 48)
        T.eq(both, true)
        T.eq(Motor.armEquip(motor, player, item, actions), false)
        T.eq(motor.action, nil)
        T.eq(#queue.queue, 0)
        ISTimedActionQueue.add = function(action)
            queue.queue[#queue.queue + 1] = action
            return queue
        end
        T.truthy(Motor.armEquip(motor, player, item, actions))
        T.near(Motor.equipRemaining(motor, player), 50 / 48)
        queue.queue[1].maxTime = -1
        T.eq(Motor.equipRemaining(motor, player), math.huge, "a pending active transfer has unknown duration")
    end)
    ISInventoryPaneContextMenu, ISTimedActionQueue, isClient = menu, vanilla, client
    if not ok then error(err, 0) end
end)

T.case("a fresh action that makes the leading draw slower is ranked at its new price", function()
    local first, second
    local previews = 0
    F.with({ draw = function(item)
        if item == first then
            previews = previews + 1
            -- The first Axe leads while its draw is half a second.
            -- After its fresh preview the otherwise identical second Axe
            -- takes .6 seconds against the first Axe's .7.
            return previews < 3 and .5 or .7
        end
        return .6
    end }, function(f)
        first, second = f.add("Axe"), f.add("Axe")
        f.hold(f.add("Screwdriver"))
        local snap, s = F.scene(spread(4, true, 4))
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, first)
        T.truthy(f.commit(ctl, snap, s, .2))
        T.eq(f.equipped[1], second)
    end)
end)

T.case("a draw that fits the contact gate still needs a safe continuation of the current flee plan", function()
    F.with({ draw = 2 }, function(f)
        local axe = f.add("Axe")
        local blade = f.add("Screwdriver")
        f.hold(blade)
        -- The shambler starts diagonally ahead of the eastbound route. An
        -- immediate jog crosses its bearing in under a second. Standing two
        -- seconds first lets it cut in, though stationary contact is over 4 s out.
        local z = F.zed(3.5, 3.1, true, nil, Model.SHAMBLER)
        local snap, s = F.scene({z})
        local speed = Model.playerPrior.run
        local plan = { kind = "go", safe = true, option = { c = { onward = true }, play = {
            path = { n = 1, x0 = .5, y0 = .5, x = {15.5}, y = {.5}, t = {15 / speed}},
            gait = "run", speed = speed } } }
        local view = { me = snap.me, summary = s, prof = f.profile(axe) }
        local ctx = Planner.weaponContext(snap.me, s, nil, function() end)
        T.truthy(ctx.time > 2 + Rules.engine.think)
        T.truthy(Planner.drawSafe(view, plan, 0))
        T.eq(Planner.drawSafe(view, plan, 2), false)
        local ctl = f.controller(true)
        ctl.plan = plan
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local queued, proof = f.prove(ctl, snap, s, .2)
        T.eq(queued, false)
        T.truthy(proof and proof.done)
        -- The refusal completes too late for a one-think draw certificate.
        -- Keeping the held weapon does not need another identical proof.
        T.eq(Fight.arm(ctl, f.player, snap, s, .6), false)
        T.eq(ctl.fight.arming.proof, proof)
        T.eq(#f.equipped, 0)
        T.eq(ctl.fight.arming.outcome, "draw skipped because the stopped plan was unsafe")
    end)
end)

T.case("the arming scan uses the closest set from Threat", function()
    local Threat = require "ZedWatch/Threat"
    local snap, s = F.scene(spread(Threat.MAX_CONSIDERED + 1, false, .25))
    local ctx = Planner.weaponContext(snap.me, s, nil, function() end)
    T.eq(#ctx.targets, Threat.MAX_CONSIDERED)
    T.eq(ctx.targets[#ctx.targets], s.all[#s.all])
end)

T.case("a pursuer crossing toward the escape route invalidates the draw proof", function()
    F.with({ draw = 2 }, function(f)
        local axe = f.add("Axe")
        local blade = f.add("Screwdriver")
        f.hold(blade)
        local start = F.zed(3.5, 4.3, true, nil, Model.FAST)
        local snap, s = F.scene({start})
        local speed = Model.playerPrior.run
        local plan = { kind = "go", safe = true, option = { c = { onward = true }, play = {
            path = { n = 1, x0 = .5, y0 = .5, x = {15.5}, y = {.5}, t = {15 / speed}},
            gait = "run", speed = speed } } }
        local ctl = f.controller()
        ctl.plan = plan
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local _, proof = f.prove(ctl, snap, s, .2)
        T.truthy(proof.choice)

        -- The same pursuer moves south across the eastbound route, rather
        -- than straight to the point where the proof holds the survivor.
        local crossing = F.zed(3.5, 4.1, true, nil, Model.FAST)
        crossing.id = start.id
        local live, threats = F.scene({crossing})
        T.eq(f.commit(ctl, live, threats, .4), false)
        T.eq(#f.equipped, 0)
        T.eq(ctl.fight.arming.outcome, "draw skipped because the stopped plan was unsafe")
    end)
end)

T.case("a direct approach already covered by the stop proof leaves the draw eligible", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver"))
        local start = F.zed(10.5, .5, true)
        local snap, s = F.scene({start})
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local _, proof = f.prove(ctl, snap, s, .2)
        T.truthy(proof.choice)

        local coming = F.zed(10.4, .5, true)
        coming.id = start.id
        local live, threats = F.scene({coming})
        T.truthy(Fight.arm(ctl, f.player, live, threats, .4))
        T.eq(f.equipped[1], axe)
    end)
end)

local function east(gait)
    local speed = Model.playerPrior[gait]
    return { kind = "go", safe = true, option = { c = { onward = true }, play = {
        path = { n = 1, x0 = .5, y0 = .5, x = { 15.5 }, y = { .5 }, t = { 15 / speed } },
        gait = gait, speed = speed } } }
end

T.case("exact twin axes keep the held one as small arrival changes cross a think interval", function()
    F.with({draw = .5}, function(f)
        local twin = f.add("Axe", 13, 13, 0)
        local held = f.add("Axe", 13, 13, 0)
        f.hold(held)
        for _, x in ipairs({ 8.8, 8.85, 8.8 }) do
            local snap, s = F.scene({ F.zed(8.5, .5, false), F.zed(x, .5, false), F.zed(9.5, .5, false) })
            local ctl = f.controller()
            f.start(ctl, snap, s, 0)
            local choice = f.finish(ctl)
            T.eq(choice.item, held)
            T.eq(f.commit(ctl, snap, s, .2), false)
            T.truthy(twin ~= held)
        end
    end)
end)

T.case("a pursuer outside the scoring cap is still an interceptor in the draw proof", function()
    F.with({ draw = 2, sight = function(_, _, x) return x < -3 or x > 0 end }, function(f)
        local Threat = require "ZedWatch/Threat"
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver", 1))
        local crowd = {}
        for i = 1, Threat.MAX_CONSIDERED - 1 do
            crowd[i] = F.zed(-1.5, .5, false)
            crowd[i].shutOut = true
        end
        local rear = F.zed(-3.35, .5, false)
        crowd[#crowd + 1] = rear
        crowd[#crowd + 1] = F.zed(3.5, 3.1, true)
        local snap, s = F.scene(crowd)
        local ctl = f.controller()
        ctl.plan = east("run")
        -- The first cut of the population contains only one visible zombie.
        local ctx = Planner.weaponContext(snap.me, s, Sense.sight(0), function() end)
        T.eq(#ctx.targets, 1)
        T.eq(ctx.targets[1].id, rear.id)
        local immediate = { me = snap.me, summary = { population = { crowd[#crowd] } }, prof = f.profile(axe) }
        local capped = {me = snap.me, summary = {all = s.all}, prof = immediate.prof}
        T.truthy(Planner.drawSafe(capped, ctl.plan, 2 + Rules.engine.think + Rules.doom.timing))
        T.truthy(Planner.drawSafe(immediate, ctl.plan, 0))
        T.eq(Planner.drawSafe(immediate, ctl.plan, 2 + Rules.engine.think + Rules.doom.timing), false)
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        T.eq(f.commit(ctl, snap, s, .2), false)
        T.eq(#f.equipped, 0)
    end)
end)

T.case("an unsafe stop leaves a quicker viable weapon eligible in the same search", function()
    F.with({ draw = function(item) return item.name == "Axe" and 2 or .1 end }, function(f)
        local axe = f.add("Axe")
        local hand = f.add("HandAxe", 10, 10)
        f.hold(f.add("Screwdriver", 1))
        local snap, s = F.scene({ F.zed(3.5, 3.1, true) })
        local ctl = f.controller(true)
        ctl.plan = east("run")
        f.start(ctl, snap, s, 0)
        local nominal = f.finish(ctl)
        local proved, proof = f.prove(ctl, snap, s, .2)
        T.eq(proved, false)
        -- Hand Axe is geometrically weaker and only reaches 1.1 tiles, but
        -- its short draw leaves time to pass the pursuer on the current route.
        T.eq(proof.choice and proof.choice.item, hand)
        T.truthy(Fight.arm(ctl, f.player, snap, s, .2))
        T.eq(f.equipped[1], hand)
        T.eq(nominal.item, axe)
    end)
end)

T.case("a stop proof while walking applies at the next think position", function()
    F.with({ draw = .5 }, function(f)
        local axe = f.add("Axe")
        f.hold(f.add("Screwdriver", 1))
        local z = F.zed(-10.5, .5, true)
        local snap, s = F.scene({z})
        local ctl = f.controller()
        ctl.plan, ctl.moving = east("walk"), true
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        local _, proof = f.prove(ctl, snap, s, .2)
        T.eq(proof.choice and proof.choice.item, axe)
        local live = { me = {} }
        for key, v in pairs(snap.me) do live.me[key] = v end
        live.me.x = snap.me.x + Model.playerPrior.walk * Rules.engine.think
        T.truthy(Fight.arm(ctl, f.player, live, s, .4))
        T.eq(f.equipped[1], axe)
    end)
end)

T.case("the vanilla hotbar draw and a multiplayer bag transfer carry their real separate prices", function()
    F.with({ vanilla = true, mp = true, ping = 80 }, function(f)
        local axe, wood, hatchet = f.worn("Axe"), f.worn("WoodAxe"), f.worn("HandAxe")
        local hand = f.add("HandAxe")
        local chisel = f.add("MasonsChisel")
        f.add("Screwdriver")
        hand.attached = true
        f.hold(chisel)
        local ping = Sense.armPing()
        local seconds, _, actions = Motor.armPrice(f.player, axe, false, ping)
        -- For bag -> main, the vanilla capacity share is one, at three kg.
        -- 360 transfer ticks plus 50 equip ticks, with the measured round trip.
        T.near(seconds, (360 + 50) / 48 + .08, 1e-9)
        T.eq(actions[1].maxTime, -1)
        T.near(Motor.armPrice(f.player, wood, false, ping), (360 + 50) / 48 + .08, 1e-9)
        T.near(Motor.armPrice(f.player, hatchet, false, ping), (180 + 50) / 48 + .08, 1e-9)
        local hotbar, _, hotbarActions = Motor.armPrice(f.player, hand, true)
        T.near(hotbar, 20 / 48, 1e-9)
        T.eq(#hotbarActions, 1)
        T.eq(f.refreshes, 0, "pricing does not rebuild the live inventory")
        T.truthy(Motor.captured(function() ISHotbar:equipItem(hand) end))
        T.eq(f.refreshes, 1, "ordinary hotbar calls retain the vanilla refresh")
        hand.points = 0
        local snap, s = F.scene({F.zed(10.5, .5, true), F.zed(16.5, .5, true),
            F.zed(22.5, .5, true), F.zed(28.5, .5, true)})
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        T.truthy(f.commit(ctl, snap, s, .2))
        local floor = { getType = function() return "floor" end, isInCharacterInventory = function() return false end,
            isVehicleSeat = function() return false end }
        hand.worldItem, hand.container = {}, floor
        T.near(Motor.fetchSeconds(f.player, hand), 21 / 48, 1e-9)
        T.eq(Motor.armPrice(f.player, hand, false, ping), math.huge)
    end)
end)

T.case("a running equip uses the adjusted ticks once, while queued equip still needs adjustment", function()
    local oldQueue, oldDuration, oldClock = ISTimedActionQueue, getItemTransactionDuration, getTimestampMs
    local action = { maxTime = 75, zedwatch = true, action = {},
        getJobDelta = function() return .4 end, adjustMaxTime = function(_, t) return t * 1.5 end }
    local queue = { queue = { action } }
    ISTimedActionQueue = { getTimedActionQueue = function() return queue end }
    local ok, err = pcall(function()
        T.near(Motor.equipRemaining({action = {label = "equip", action = action}}, {}), 45 / 48, 1e-9)
        action.action, action.maxTime = nil, 50
        local motor = { action = { label = "equip", action = action } }
        T.near(Motor.equipRemaining(motor, {}), 75 / 48, 1e-9)
        action.action, action.maxTime, action.transactionId, action.zwTransferSeconds = {}, -1, 9, 7.58
        local ticks = 0
        getTimestampMs = function() return 1000 end
        getItemTransactionDuration = function(id) T.eq(id, 9); return ticks end
        T.near(Motor.equipRemaining(motor, {}), 7.58, 1e-9)
        ticks = 360
        T.near(Motor.equipRemaining(motor, {}), 216 / 48, 1e-9)
    end)
    ISTimedActionQueue, getItemTransactionDuration, getTimestampMs = oldQueue, oldDuration, oldClock
    if not ok then error(err, 0) end
end)

T.case("a diverse inventory can draw within the actual contact window at 30 and 60 fps", function()
    local measured = ARGS and ARGS[1] == "measure"
    local function check(fps, extra)
        F.with({vanilla = true, liveView = true, now = function() return clock() * 1000 end}, function(f)
            for i = 1, 6 do
                f.add("Axe", i + 4, i + 5, (i - 1) / 5)
                f.add("HandAxe", i + 3, i + 2, i / 6)
                f.add("WoodAxe", i + 3, i + 5, i / 6)
            end
            for i = 1, extra do
                local sharpness = i / (extra + 1)
                local kind = i % 3
                if kind == 0 then f.add("Axe", 4 + i % 10, 5 + i % 9, sharpness)
                elseif kind == 1 then f.add("HandAxe", 3 + i % 8, 3 + i % 8, sharpness)
                else f.add("WoodAxe", 4 + i % 12, 4 + i % 12, sharpness) end
            end
            local blade = f.add("Screwdriver")
            f.add("MasonsChisel")
            f.hold(blade)
            local crowd = {}
            for i = 1, 100 do crowd[i] = F.zed(25.5 + 1.5 * (i % 15), .5 + .7 * (i % 7), true) end
            local snap, s = F.scene(crowd)
            local ctl = f.controller()
            ctl.frameMs = 1000 / fps
            local think = Rules.engine.think
            -- The game has 50 equip ticks at 48 ticks per second here.
            local lastStart = s.armTtc - 50 / 48 - think
            local queuedAt, slices, frames, cpu, frameCpu = nil, {}, {}, {}, {}
            local cpuTime = measured and cpuClock
            for frame = 0, math.floor(lastStart * fps) do
                local t = frame / fps
                local start = measured and clock()
                local cpuStart = cpuTime and cpuTime()
                Fight.armStep(ctl, t)
                local elapsed = measured and clock() - start
                local elapsedCpu = cpuTime and cpuTime() - cpuStart
                local queued
                if frame % math.floor(fps * think) == 0 then
                    local live = {}
                    for i, z in ipairs(crowd) do
                        local dx, dy = z.x - .5, z.y - .5
                        local d = math.sqrt(dx * dx + dy * dy)
                        local advance = math.max(0, d - Model.zombiePrior[Model.SHAMBLER] * t) / d
                        live[i] = F.zed(.5 + dx * advance, .5 + dy * advance, true)
                        live[i].id = z.id
                    end
                    local job = ctl.fight.arming
                    local proof = job and job.proof
                    snap, s = F.scene(live, nil, proof and proof.done and proof or nil, t)
                    local beforeArm = measured and clock()
                    local beforeCpu = cpuTime and cpuTime()
                    queued = Fight.arm(ctl, f.player, snap, s, t)
                    if measured then elapsed = elapsed + (clock() - beforeArm) end
                    if cpuTime then elapsedCpu = elapsedCpu + cpuTime() - beforeCpu end
                end
                if measured then
                    slices[#slices + 1] = elapsed * 1000
                    frames[#frames + 1] = (clock() - start) * 1000
                    if cpuTime then
                        cpu[#cpu + 1] = elapsedCpu * 1000
                        frameCpu[#frameCpu + 1] = (cpuTime() - cpuStart) * 1000
                    end
                end
                if queued then queuedAt = frame; break end
            end
            if measured then
                table.sort(slices, function(a, b) return a < b end)
                table.sort(frames, function(a, b) return a < b end)
                table.sort(cpu, function(a, b) return a < b end)
                table.sort(frameCpu, function(a, b) return a < b end)
                local p95 = math.ceil(#slices * .95)
                print(string.format(
                    "ARM BENCH %d fps, 100 zombies, %d distinct weapons, %s frames, arm %.3f ms p95 %.3f ms max, fixture %.3f ms p95, arm CPU %s ms p95 %s ms max, fixture CPU %s ms p95",
                    fps, 20 + extra, tostring(queuedAt), slices[p95], slices[#slices], frames[p95],
                    cpu[p95] and string.format("%.3f", cpu[p95]) or "unavailable",
                    cpu[#cpu] and string.format("%.3f", cpu[#cpu]) or "unavailable",
                    frameCpu[p95] and string.format("%.3f", frameCpu[p95]) or "unavailable"))
            end
            local job = ctl.fight.arming
            local proof = job and job.proof
            T.truthy(queuedAt and queuedAt / fps < lastStart, string.format(
                "the draw must fit after search and proof at %d fps (choice %s, outcome %s, proof %s, safe %s): %s",
                fps, job and job.choice and job.choice.prof.name or "-", job and job.outcome or "-",
                proof and tostring(proof.at) or "-", proof and proof.choice and proof.choice.prof.name or "-",
                table.concat(f.log, "\n")))
            T.truthy(f.equipped[#f.equipped]:isOfWeaponCategory(WeaponCategory.AXE))
        end)
    end
    for _, fps in ipairs({30, 60}) do
        check(fps, 0)
        if measured then check(fps, 80) end
    end
end)

T.case("standing recovery cannot explain the eight-shambler choice if each opening is already occupied", function()
    F.with({}, function(f)
        local axe, chisel = f.add("Axe", 4, 4, 0), f.add("MasonsChisel")
        local crowd = {}
        for i = 1, 8 do crowd[i] = F.zed(11.5 + i, .5, true) end
        local snap, s = F.scene(crowd)
        local function noop() end
        local ctx = Planner.weaponContext(snap.me, s, nil, noop)
        -- IsoPlayer.updateEndurance uses the standing recovery global
        -- .000031 per engine tick, at fitness five's 1.2 multiplier.
        local gaps = 0
        ctx.recoverEndurance = function(endurance, seconds)
            gaps = gaps + seconds
            return math.min(1, endurance + seconds * .000031 * 48 * 1.2)
        end
        local a = Planner.weaponValue(ctx, f.profile(axe), 0, noop)
        local c = Planner.weaponValue(ctx, f.profile(chisel), 0, noop)
        T.eq(gaps, 0)
        T.truthy(a.score > c.score, "the axe has more clears inside the planner's working horizon")
    end)
end)

T.case("a neighbour crossing the sweep boundary cannot buy two changes of weapon", function()
    F.with({multi = true, draw = .5}, function(f)
        local sweep = f.add("Axe", 13, 13, 1)
        local single = f.add("Axe", 13, 13, 1)
        function single:getMaxHitCount() return 1 end
        function single:getBaseSpeed() return 1.05 end
        for _, held in ipairs({sweep, single}) do
            f.hold(held)
            local ctl = f.controller()
            local before = #f.equipped
            for index, off in ipairs({-.025, .025, -.025, .025}) do
                local a = F.zed(8.5, .5, true)
                local z = F.zed(a.x + Rules.doom.hitPushMost + off, .5, true)
                local snap, s = F.scene({a, z})
                local time = (index - 1) * (Fight.ARM_INTERVAL + Rules.engine.think)
                f.start(ctl, snap, s, time)
                f.finish(ctl)
                f.commit(ctl, snap, s, time + .2)
                while ctl.fight.arming do Fight.armStep(ctl) end
            end
            T.truthy(#f.equipped - before <= 1, "crossing the same uncertain sweep edge cannot justify a return swap")
        end
    end)
end)

T.case("a survivor arms while quiet when it can see an idle shambler", function()
    F.with({vanilla = true}, function(f)
        local axe = f.worn("Axe")
        local snap, s = F.scene({F.zed(15.5, 4.5, false)})
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, axe)
        T.truthy(f.commit(ctl, snap, s, .2))
        T.eq(f.equipped[1], axe)
    end)
end)

T.case("a weapon with an invented item type and category can win by its stats", function()
    F.with({}, function(f)
        local blade = f.add("Screwdriver")
        f.add("MasonsChisel")
        local hook = f.add("HandAxe", 16)
        local inventedCategory = "Quorvexy"
        hook.name, hook.edge, hook.head = "Obsidian Barrow Hook", nil, nil
        function hook:getType() return "BarrowHook" end
        function hook:getFullType() return "MadeUp.BarrowHook" end
        function hook:isOfWeaponCategory(category) return category == inventedCategory end
        function hook:getMinDamage() return .9 end
        function hook:getMaxDamage() return 2.2 end
        function hook:getMaxRange() return 1.3 end
        function hook:getBaseSpeed() return 1.05 end
        function hook:getConditionLowerChance() return 45 end
        function hook:getConditionMax() return 16 end
        function hook:getCriticalChance() return 20 end
        f.hold(blade)
        local snap, s = F.scene(spread(4, true, 3))
        local ctl = f.controller()
        f.start(ctl, snap, s, 0)
        T.eq(f.finish(ctl).item, hook)
        T.truthy(f.commit(ctl, snap, s, .2))
        T.eq(f.equipped[1], hook)
    end)
end)

T.case("critical finishes and handle wear preserve 93.24 percent of healthy kills", function()
    F.with({}, function(f)
        local item = f.add("MasonsChisel", 2)
        function item:getMinDamage() return 1.5 end
        function item:getMaxDamage() return 1.7 end
        function item:getCriticalChance() return 60 end
        function item:getCriticalDamageMultiplier() return 5 end
        function item:getConditionLowerChance() return 2 end
        local z = F.zed(12.5, .5, true)
        z.hits = 2
        local v = value(f, item, {z})
        -- Each critical hit kills at 48%. Two ordinary hits still leave
        -- enough health for a third; two wear rolls before that break it.
        T.eq(v.contacts, 3)
        T.near(v.ready, 1 - (.52 * .5)^2, 1e-9)
    end)
end)

local function strike(w, target)
    local t = math.max(w.t, Sim.readyAt(w, "swing"))
    Sim.act(w, { kind = "swing", target = target, triggered = true }, t)
    local cycle = Sim.readyAt(w, "swing") - t
    T.truthy(w.pending and w.pending.kind == "swing")
    while w.pending do Sim.step(w) end
    return cycle
end

T.case("the floor estimate and Sim clear the same clothed head pose in the same cycles", function()
    F.with({}, function(f)
        local axe = f.add("Axe")
        local prof = f.profile(axe)
        local z = F.zed(.5 + .6, .5, true)
        z.crawling, z.hx, z.hy, z.takesHead = true, -1, 0, .7
        local estimate = value(f, axe, {z})
        local w = Sim.world({ me = {x = .5, y = .5, fx = 1, fy = 0, endurance = 1},
            prof = prof, character = prof.character,
            zeds = {{x = z.x, y = z.y, health = 1.95, noticeIn = math.huge, crawling = true,
                hx = -1, hy = 0, takesHead = .7}} }, Rules.normal)
        local time = 0
        for _ = 1, 6 do
            if w.zs[1].dead then break end
            time = time + strike(w, 1)
        end
        T.eq(w.out.kills, 1)
        T.eq(estimate.contacts, w.zs[1].hits)
        T.near(estimate.work, time, 1e-9)
    end)
end)

T.case("an opening sweep uses the next zombie's range in both Sim and the estimate", function()
    F.with({multi = true, noCriticals = true}, function(f)
        local axe = f.add("Axe")
        local prof = f.profile(axe)
        local first, second = F.zed(4.5, .5, true), F.zed(4.57, .58, true)
        local estimate = value(f, axe, {first, second})
        local contact = prof.damageAt - Rules.doom.hitPushMost
        local w = Sim.world({ me = {x = .5, y = .5, fx = 1, fy = 0, endurance = 1},
            prof = prof, character = prof.character, zeds = {
                {x = .5 + contact, y = .5, health = 1.95, noticeIn = math.huge},
                {x = .57 + contact, y = .58, health = 1.95, noticeIn = math.huge}} }, Rules.normal)
        local time = strike(w, 1)
        -- The wider target is the second contact in the hit list. It takes
        -- half a first blow at sqrt((contact+.07)^2+.08^2), which is *farther*
        -- than the first target, before its own solo attacks at full reach.
        local r = Rules.normal
        local expected = prof.damage * r.damage * math.sqrt((contact + .07)^2 + .08^2) / prof.damageAt / 2
        T.near(1.95 - w.zs[2].health, expected, 1e-9)
        for i = 1, 2 do
            local z, other = w.zs[i], w.zs[3 - i]
            other.x, other.y = 20, .5
            for _ = 1, 10 do
                if z.dead then break end
                z.x, z.y, z.d, z.loose = .5 + prof.damageAt, .5, prof.damageAt, 0
                time = time + strike(w, i)
            end
        end
        T.eq(w.out.kills, 2)
        T.eq(estimate.contacts, w.zs[1].hits + w.zs[2].hits)
        T.near(estimate.work, time, 1e-9)
        T.near(estimate.spent, w.out.effort, 1e-9)
    end)
end)

T.case("fighting through the first exhaustion moodle changes damage and the next cycle in Sim", function()
    F.with({noCriticals = true}, function(f)
        local axe = f.add("Axe")
        local prof = f.profile(axe)
        local start = .76
        local estimate = value(f, axe, { F.zed(8.5, .5, true) }, start)
        local w = Sim.world({ me = {x = .5, y = .5, fx = 1, fy = 0, endurance = start},
            prof = prof, character = prof.character,
            zeds = { {x = .5 + prof.damageAt, y = .5, health = 1.95, noticeIn = math.huge} } }, Rules.normal)
        local z, total, first = w.zs[1], 0
        for i = 1, 10 do
            if z.dead then break end
            z.x, z.y, z.d, z.loose = .5 + prof.damageAt, .5, prof.damageAt, 0
            local cycle = strike(w, 1)
            if i == 1 then
                first = cycle
                T.truthy(w.endurance < .75)
            elseif i == 2 then
                T.truthy(cycle > first)
                T.near(1.95 - z.health, prof.damage * Rules.normal.damage * 1.5, 1e-9)
            end
            total = total + cycle
        end
        T.eq(w.out.kills, 1)
        T.eq(estimate.contacts, z.hits)
        T.near(estimate.work, total, 1e-9)
        T.near(estimate.spent, w.out.effort, 1e-9)
    end)
end)

T.case("the reviewed five-centimetre crossing does not swap the short blade and Wood Axe back and forth", function()
    F.with({ multi = true, draw = .5 }, function(f)
        f.add("Axe", 1, 3)
        f.add("WoodAxe", 1, 3)
        f.add("HandAxe", 1, 3)
        f.hold(f.add("Screwdriver"))
        f.add("MasonsChisel")
        local ctl = f.controller()
        local crawlers = { { 5.28, 1.34 }, { 6.62, 2.36 }, { 4.87, 1.84 } }
        for i, dy in ipairs({1.98, 2.03, 1.98, 2.03}) do
            local standing = F.zed(4.96, dy, true)
            local zeds = { standing }
            for _, xy in ipairs(crawlers) do
                local zed = F.zed(xy[1], xy[2], true)
                zed.crawling = true
                zeds[#zeds + 1] = zed
            end
            local snap, summary = F.scene(zeds)
            local t = (i - 1) * (Fight.ARM_INTERVAL + 2 * Rules.engine.think)
            f.start(ctl, snap, summary, t)
            f.finish(ctl)
            f.commit(ctl, snap, summary, t + .2)
            while ctl.fight.arming do Fight.armStep(ctl) end
            T.truthy(#f.equipped <= 1, "a change smaller than one think's approach should not trade the weapons")
        end
    end)
end)
