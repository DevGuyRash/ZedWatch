-- ZedWatch fighting: carries out Combat's decisions in the world.
--   fight    the crowd is beatable (or there is no way out): swing, shove and stomp one
--            zombie at a time, stepping back to keep them from arriving together (kiting)
--   rest     nothing close and endurance low: sit on the ground to recover faster
--   arm      safe moment: equip the best melee weapon carried, replace a broken one
-- Combat (pure) decides; Fight reads the controller's snapshot and acts through Motor.

local Model = require "ZedWatch/Model"
local Combat = require "ZedWatch/Combat"
local Planner = require "ZedWatch/Planner"
local Sense = require "ZedWatch/Sense"
local Motor = require "ZedWatch/Motor"

local Fight = {}

Fight.NEAR = 12              -- zombies within this radius take part in fight decisions
Fight.EXIT_THINKS = 3        -- consecutive "not viable" verdicts before giving a fight up
Fight.ARM_INTERVAL = 8
Fight.REST_FULL = 0.95

local function log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZedWatch] " .. table.concat(parts, " "))
end

function Fight.newState()
    return { stats = {}, struck = {}, struckT = {}, swing = {}, notViable = 0 }
end

local function statsFor(f, name)
    local st = f.stats[name]
    if not st then st = Combat.newStats(); f.stats[name] = st end
    return st
end

-- The held weapon's profile with what this session has learned about it: how long a swing
-- really takes and how many hits a kill really needs.
function Fight.profile(ctl, player)
    local prof = Sense.weaponProfile(player, player:getPrimaryHandItem())
    local f = ctl.fight
    local learned = f.swing[prof.name]
    if learned then
        local copy = {}
        for k, v in pairs(prof) do copy[k] = v end
        copy.swing = learned
        prof = copy
    end
    return prof, statsFor(f, prof.name).perKill
end

-- Per frame: learn swing duration from our own attacks, and fire a pending "wait for it"
-- strike the moment the zombie walks into range (a 0.2 s think step is too coarse).
function Fight.frame(ctl, player, t)
    local f = ctl.fight
    local m = ctl.motor
    -- Any attack cancels the action queue; never strike during a climb, tie or window escape.
    if ctl.climb or ctl.tie or ctl.window then f.waitFor = nil end
    if f.swingStart then
        if not Sense.attacking(player) and t - f.swingStart > 0.15 then
            local d = t - f.swingStart
            if d > 0.3 and d < 3 then
                local prev = f.swing[f.swingName]
                f.swing[f.swingName] = prev and (prev * 0.7 + d * 0.3) or d
            end
            f.swingStart = nil
        end
        return
    end
    -- An attack request the engine could not start leaves "attack started" set, and then
    -- every later request is ignored: clear it once nothing is actually happening.
    if player:isAttackStarted() and not Sense.attacking(player) then
        f.stuckSince = f.stuckSince or t
        if t - f.stuckSince > 0.6 then
            player:setAttackStarted(false)
            player:setInitiateAttack(false)
            f.stuckSince = nil
        end
    else
        f.stuckSince = nil
    end
    local w = f.waitFor
    if not w or t > w.untilT then f.waitFor = nil; return end
    local z = w.target
    if z:isDead() then f.waitFor = nil; return end
    local d = Planner.dist(z:getX(), z:getY(), player:getX(), player:getY())
    if d <= w.range and Sense.canStrike(player) then
        f.waitFor = nil
        Fight.strike(ctl, player, z, w.name, t)
    else
        Motor.face(player, z)
    end
end

-- Predicate for Combat: was zombie z shoved within the last second (and is still close)?
function Fight.shovedRecently(f, t)
    return function(z)
        return (f.shovedT and f.shovedT[z.id] or -1e9) > t - 1.0
    end
end

function Fight.strike(ctl, player, z, name, t)
    local f = ctl.fight
    if f.last and f.last.kind == "shove" then
        f.shovedT = f.shovedT or {}
        f.shovedT[z] = t
    end
    Motor.strike(ctl.motor, player, z)
    ctl.moving = false
    f.swingStart, f.swingName = t, name
    f.struck[z] = (f.struck[z] or 0) + 1
    f.lastStrikeT = t
    f.strikeEndurance = ctl.snap and ctl.snap.me.endurance
    if ctl.opts.debug then
        log(string.format("strike %s d=%.2f", tostring(f.last and f.last.kind), Planner.dist(z:getX(), z:getY(), player:getX(), player:getY())))
    end
end

-- A zombie died: if we had been hitting it lately, count the kill and learn how many blows
-- a kill takes. Zombies hit long ago (the game reuses zombie objects) do not count.
Fight.CREDIT_SECONDS = 10

-- The game reports a blow that landed (OnHitZombie): only zombies actually hit count.
function Fight.onZombieHit(ctl, zombie)
    if ctl.fight.struck[zombie] then ctl.fight.struckT[zombie] = Sense.now() end
end

function Fight.onZombieDead(ctl, zombie)
    local f = ctl.fight
    local n = f.struck[zombie]
    if not n then return end
    local recent = (f.struckT[zombie] or -1e9) > Sense.now() - Fight.CREDIT_SECONDS
    f.struck[zombie], f.struckT[zombie] = nil, nil
    if not recent then return end
    f.kills = (f.kills or 0) + 1
    Combat.observeKill(statsFor(f, f.swingName or "hands"), n, f.strikeEndurance)
end

-- Closest approach of zombie z to the segment from (x0, y0) to (x1, y1).
local function passDistance(x0, y0, x1, y1, z)
    local dx, dy = x1 - x0, y1 - y0
    local l2 = dx * dx + dy * dy
    local f = l2 > 0 and math.max(0, math.min(1, ((z.x - x0) * dx + (z.y - y0) * dy) / l2)) or 0
    return Planner.dist(x0 + dx * f, y0 + dy * f, z.x, z.y)
end

-- Step-back destination: the nearby open square that keeps every zombie farthest away in
-- time, away from walls, corners and trees that would pin or slow us, reached without
-- brushing past a standing zombie.
function Fight.retreatPoint(me, zeds, world)
    local best, bestScore
    for _, r in ipairs({ 1.6, 3.0 }) do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local x, y = me.x + math.cos(a) * r, me.y + math.sin(a) * r
            local brushes = false
            for _, z in ipairs(zeds) do
                if not z.down and passDistance(me.x, me.y, x, y, z) < 1.0 then brushes = true; break end
            end
            if not brushes and world:walkable(x, y, me.z) and Motor.lineClear(me.x, me.y, x, y, me.z) then
                local p = { x = x, y = y }
                local worst = Combat.othersTime(p, zeds, nil)
                local open = 0
                for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                    if world:walkable(x + o[1], y + o[2], me.z) then open = open + 1 end
                end
                local score = math.min(worst, 8) + open * 0.35 - r * 0.1 - world:cover(x, y, me.z) * 1.5
                if not bestScore or score > bestScore then best, bestScore = p, score end
            end
        end
    end
    return best
end

-- A knocked-down zombie close enough to finish off.
function Fight.downedNear(s)
    for _, z in ipairs(s.all) do
        if z.down and z.dist < 4 then return true end
    end
    return false
end

-- Zombies that matter for the next few seconds of fighting.
local function nearby(s)
    local out = {}
    for _, z in ipairs(s.all) do
        if z.dist <= Fight.NEAR then out[#out + 1] = z end
    end
    return out
end
Fight.nearby = nearby

-- Carry out one Combat decision. Returns the decision.
local function act(ctl, player, snap, s, t, prof, zeds, learned)
    local me = snap.me
    local f = ctl.fight
    local level = ctl.opts.combatLevel or Combat.WINNABLE
    local d = Combat.choose(me, zeds, prof, {
        kill = level >= Combat.WINNABLE and Combat.killSeconds(prof, learned, me.endurance, me) or nil,
        walk = ctl.model:playerSpeed("walk"),
        shovedRecently = Fight.shovedRecently(f, t),
    })
    f.last = d
    if d.kind == "swing" or d.kind == "shove" or d.kind == "stomp" then
        Fight.strike(ctl, player, d.target.id, prof.name, t)
    elseif d.kind == "wait" then
        if ctl.moving then Motor.stop(ctl.motor, player); ctl.moving = false end
        ctl.goal = nil
        f.waitFor = { target = d.target.id, range = Combat.strikeRange(prof, d.target), name = prof.name, untilT = t + 0.6 }
        Motor.face(player, d.target.id)
    elseif d.kind == "advance" then
        ctl.gait = "walk"
        ctl.goal = { x = d.to.x, y = d.to.y, z = me.z, why = "meeting a lone zombie" }
        Motor.goTo(ctl.motor, player, d.to.x, d.to.y, me.z, t)
        ctl.moving = true
        f.waitFor = { target = d.target.id, range = Combat.strikeRange(prof, d.target), name = prof.name, untilT = t + 0.6 }
    elseif d.kind == "approach" then
        ctl.gait = "walk"
        ctl.goal = { x = d.target.x, y = d.target.y, z = me.z, why = "finishing a downed zombie" }
        Motor.goTo(ctl.motor, player, d.target.x, d.target.y, me.z, t, d.reach)
        ctl.moving = true
        -- Strike the moment it is in reach, without waiting for the next think step.
        f.waitFor = { target = d.target.id, range = d.reach + 0.05, name = prof.name, untilT = t + 0.6 }
    elseif d.kind == "retreat" or d.kind == "break" then
        local p = Fight.retreatPoint(me, zeds, Sense.world())
        if p then
            local fast = d.kind == "break"
            for _, z in ipairs(zeds) do
                if not z.down and z.class == Model.FAST and z.d and z.d < 5 then fast = true end
                if not z.down and z.class == Model.SPRINTER and z.d and z.d < 12 then fast = true end
            end
            ctl.gait = fast and "run" or "walk"
            ctl.goal = { x = p.x, y = p.y, z = me.z, why = "stepping back: " .. d.why }
            Motor.goTo(ctl.motor, player, p.x, p.y, me.z, t)
            ctl.moving = true
        else
            d.stalled = true
        end
    end
    return d
end

-- Fight when Combat says it can be won (or there is no way out). Returns true while the
-- fight owns the turn.
function Fight.step(ctl, player, snap, s, t, cornered)
    local f = ctl.fight
    local me = snap.me
    local prof, learned = Fight.profile(ctl, player)
    local ok, why = Combat.viable(s, me, prof, ctl.opts.combatLevel or Combat.WINNABLE, cornered, learned)
    if ok then
        f.notViable = 0
    elseif ctl.tactic == "fight" and f.notViable < Fight.EXIT_THINKS and why ~= "several sprinters"
        and s.nearest > 4 then
        -- A short grace avoids flapping between fighting and leaving, but not with a
        -- zombie close: then every moment spent standing makes the escape harder.
        f.notViable = f.notViable + 1
        ok = true
    end
    if not ok then
        if ctl.tactic == "fight" then log("fight over:", why) end
        f.waitFor = nil
        return false
    end
    -- Cornered by a crowd the fight cannot win: it only strikes what is at arm's length.
    -- Moving stays with the escape planner and its gait (a fight's own step back is a walk
    -- or a jog, which a crowd closes on), so the turn is the fight's only while it strikes.
    if why == "cornered" then
        if me.sitting then Motor.standUp(player); return true end
        if not Sense.canStrike(player) then return ctl.tactic == "fight" end
        local d = Combat.choose(me, nearby(s), prof, { shovedRecently = Fight.shovedRecently(f, t) })
        f.last = d
        if d.kind ~= "swing" and d.kind ~= "shove" and d.kind ~= "stomp" then return false end
        if ctl.tactic ~= "fight" then log("fighting:", why, "with", prof.name) end
        ctl.tactic, ctl.fightWhy = "fight", why
        Fight.strike(ctl, player, d.target.id, prof.name, t)
        ctl.planWhy = d.kind .. ": " .. d.why
        return true
    end
    if ctl.tactic ~= "fight" then log("fighting:", why, "with", prof.name) end
    ctl.tactic, ctl.fightWhy = "fight", why
    if me.sitting then Motor.standUp(player); return true end
    if not Sense.canStrike(player) then return true end
    local d = act(ctl, player, snap, s, t, prof, nearby(s), learned)
    ctl.planWhy = d.kind .. ": " .. d.why
    -- Nowhere to step back to: the escape planner looks further than a step.
    if d.stalled then return false end
    return true
end

-- While running away: a zombie at arm's length gets shoved (or hit) when that is safe, and
-- a lone leader of a chasing line gets hit when nothing else is close (kiting). Returns
-- true when a strike was made.
function Fight.opportunity(ctl, player, snap, s, t)
    local level = ctl.opts.combatLevel or Combat.WINNABLE
    if not Sense.canStrike(player) then return false end
    local prof = Fight.profile(ctl, player)
    local zeds = nearby(s)
    local d = Combat.choose(snap.me, zeds, prof, { shovedRecently = Fight.shovedRecently(ctl.fight, t) })
    ctl.fight.last = d
    -- "break" and everything else: keep running; the planner picks the way out.
    if d.kind ~= "swing" and d.kind ~= "shove" then return false end
    -- A shove at bite range is self-defence, made even when fighting is switched off.
    if level == Combat.NEVER and not (d.kind == "shove" and d.target.d <= Combat.GRAB) then return false end
    local close = d.target.d and d.target.d <= Model.REACH + 0.25
    if not close and level < Combat.WINNABLE then return false end
    Fight.strike(ctl, player, d.target.id, prof.name, t)
    ctl.planWhy = "strike while escaping: " .. d.why
    return true
end

-- With nothing chasing and endurance to spare, walk up to a lone idle zombie (no other
-- within 8 tiles of it) so it is dealt with on our terms, before it notices us; a blow on
-- an unaware zombie from behind is far more likely to be critical. "Clear the area" hunts
-- within 15 tiles; "winnable" only deals with one already within 4. Returns true while
-- hunting.
Fight.HUNT_RADIUS = 15
Fight.CLOSE_RADIUS = 4

function Fight.hunt(ctl, player, snap, s, t)
    local level = ctl.opts.combatLevel or 0
    if level < Combat.WINNABLE or #s.engaged > 0 then return false end
    local radius = level >= Combat.CLEAR and Fight.HUNT_RADIUS or Fight.CLOSE_RADIUS
    local me = snap.me
    if (me.endurance or 1) < Combat.REST_ENDURANCE or me.down then return false end
    if Sense.weaponProfile(player, player:getPrimaryHandItem()).unarmed and me.canStomp == false then return false end
    local target
    for _, z in ipairs(s.idle) do
        if not z.down and z.dist < radius and (not target or z.dist < target.dist) then
            local alone = true
            for _, o in ipairs(s.all) do
                if o ~= z and not o.down and Planner.dist(o.x, o.y, z.x, z.y) < 8 then alone = false; break end
            end
            if alone then target = z end
        end
    end
    if not target then return false end
    ctl.tactic = "fight"
    Motor.standUp(player)
    local prof = Fight.profile(ctl, player)
    -- The first blow must land: strike well inside weapon range, not at its edge.
    local reach = math.max(0.6, prof.range - 0.3)
    if target.dist <= reach then
        if Sense.canStrike(player) then
            ctl.fight.last = { kind = "hunt" }
            Fight.strike(ctl, player, target.id, prof.name, t)
            ctl.planWhy = "striking an unaware zombie"
        end
        return true
    end
    -- Sneak up when allowed: quieter, and it stays unaware longer.
    ctl.gait = ctl.opts.allowSneak and "sneak" or "walk"
    if not ctl.goal or Planner.dist(ctl.goal.x, ctl.goal.y, target.x, target.y) > 1.0 or ctl.motor.status ~= "working" then
        ctl.goal = { x = target.x, y = target.y, z = me.z, why = "clearing a lone zombie" }
        Motor.goTo(ctl.motor, player, target.x, target.y, me.z, t, math.max(0.5, reach - 0.1))
        ctl.moving = true
    end
    ctl.fight.waitFor = { target = target.id, range = reach, name = prof.name, untilT = t + 0.6 }
    return true
end

-- Sit down to recover when nothing is close; stand when rested. Returns true while resting.
function Fight.rest(ctl, player, snap, s, t)
    local me = snap.me
    if not ctl.opts.rest then return false end
    local sitting = me.sitting
    if sitting and (me.endurance or 1) >= Fight.REST_FULL then
        Motor.standUp(player)
        return false
    end
    if not sitting and (me.endurance or 1) >= Combat.REST_ENDURANCE then return false end
    if #s.engaged > 0 or s.nearest < 15 then
        if sitting then Motor.standUp(player) end
        return false
    end
    if not sitting and not Motor.actionBusy(ctl.motor, player) then
        Motor.sit(ctl.motor, player)
        log(string.format("resting (endurance %.2f)", me.endurance or 0))
    end
    ctl.tactic = "rest"
    ctl.moving = false
    return true
end

-- Bandage the worst open wound when there is time: an escape that ends bleeding out is
-- not an escape. Bleeding parts first, then any unbandaged injury. Uses any item the game
-- accepts as a bandage, from the main inventory or a worn bag (vanilla actions).
Fight.TREAT_SECONDS = 6      -- one bandage, with margin (vanilla: 120 ticks minus Doctor skill)

function Fight.treat(ctl, player, s, t)
    if t < (ctl.fight.treatRetryT or 0) then return false end
    if #s.engaged > 0 and s.minTtc < Fight.TREAT_SECONDS + 6 then return false end
    if s.nearest < 6 then return false end
    local parts = player:getBodyDamage():getBodyParts()
    local part, bleeding
    for i = 0, parts:size() - 1 do
        local p = parts:get(i)
        if not p:bandaged() then
            if p:bleeding() and not bleeding then part, bleeding = p, true
            elseif not part and (p:scratched() or p:isCut() or p:bitten() or p:isDeepWounded()) then part = p end
        end
    end
    if not part then return false end
    ctl.fight.treatRetryT = t + 3
    local inv = player:getInventory()
    local bandage
    local function look(container)
        local items = container:getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            if item:isCanBandage() and (not bandage or item:getBandagePower() > bandage:getBandagePower()) then bandage = item end
        end
    end
    look(inv)
    if not bandage then
        local worn = player:getWornItems()
        for i = 0, worn:size() - 1 do
            local item = worn:getItemByIndex(i)
            if item and instanceof(item, "InventoryContainer") then look(item:getInventory()) end
        end
    end
    if not bandage then ctl.fight.treatRetryT = t + 20; return false end
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    if bandage:getContainer() ~= inv then
        local move = ISInventoryTransferAction:new(player, bandage, bandage:getContainer(), inv)
        move.zedwatch = true
        ISTimedActionQueue.add(move)
    end
    Motor.queue(ctl.motor, player, ISApplyBandage:new(player, player, bandage, part, true), "treat")
    ctl.tactic = "treat"
    log("bandaging", tostring(part:getType()), bleeding and "(bleeding)" or "")
    return true
end

-- Equip the best weapon carried when there is time. Returns true when an equip was queued.
function Fight.arm(ctl, player, s, t)
    if not ctl.opts.swapWeapons or t < (ctl.fight.armRetryT or 0) then return false end
    if #s.engaged > 0 and s.minTtc < 8 then return false end
    ctl.fight.armRetryT = t + Fight.ARM_INTERVAL
    local current = Sense.weaponProfile(player, player:getPrimaryHandItem())
    local best, bestScore = Combat.best(Sense.weapons(player))
    if not best or best.item == current.item then return false end
    if not current.unarmed and bestScore < Combat.score(current) * 1.3 then return false end
    -- A two-handed weapon would drop what is in the other hand; only for weapons.
    Motor.stop(ctl.motor, player)
    ctl.moving = false
    Motor.equip(ctl.motor, player, best.item)
    ctl.tactic = "arm"
    log("equipping", best.name, current.unarmed and "(empty-handed)" or ("over " .. current.name))
    return true
end

return Fight
