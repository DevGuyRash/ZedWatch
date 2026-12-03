-- ZedWatch threat assessment. Pure Lua over snapshot tables produced by Sense.
--
-- A zombie snapshot entry: { id, x, y, z, vx, vy, class, walk, dist, approach, targetsMe, sees, down }
--   walk      = the engine's walk type (its pace: Model.zombieSpeed), when known
--   approach  = velocity component toward the player (tiles/s, positive = closing)
--   targetsMe = the game reports the player as its target
--   hears     = its active sound goal is at the survivor
--   sees      = line of sight from the zombie to the player is clear
--   down      = knocked down / on the floor and not an immediate threat
-- Engagement is remembered: zombies walk to where they last saw the player, so a pursuer
-- that loses sight of us is still a pursuer for as long as the game's zombies remember (the snapshot's `forget`: the
-- sandbox's Memory, Rules.forget).

local Model = require "ZedWatch/Model"
local Rules = require "ZedWatch/Rules"
local Order = require "ZedWatch/Order"

local Threat = {}

Threat.CALM, Threat.AWARE, Threat.THREAT, Threat.DANGER, Threat.CRITICAL = 0, 1, 2, 3, 4
Threat.LEVEL_NAME = { [0] = "calm", "aware", "threat", "danger", "critical" }

local maxSight = Rules.visionRadius(1, 0, 0, 1)
Threat.MAX_CONSIDERED = 60     -- planning looks at the nearest zombies only (big hordes)
Threat.STAIRS_DETOUR = 6       -- extra tiles for a pursuer one floor away (find the stairs)
Threat.WATCH_GAP = 1           -- seconds a zombie may go unwatched and still be timed from when it was last seen
Threat.SECTORS = 16            -- bearings the horde count is split into (matches the planner)
-- Seconds an idle zombie is taken to need to notice the survivor and turn to come: ZedWatch's estimate, the one every
-- module that times arrivals uses (the engine's own `seen`, the time a zombie must have watched its target before it
-- may bite, is Rules').
Threat.NOTICE = 1.2

-- Time until zombie z could touch us. Zombies that have not noticed us need a moment first;
-- downed ones need to stand up and climbing ones to be done with it.
function Threat.reachTime(me, z)
    local dx, dy = me.x - z.x, me.y - z.y
    local d = math.max(0, math.sqrt(dx * dx + dy * dy) - Model.REACH)
    local R = Rules.doom
    local delay = not (z.engaged or z.hunting) and Threat.NOTICE or 0
    if z.climbing then delay = delay + math.max(0, Rules.climbing(z.climb or { kind = "window" }, z.stateFor or 0, R).over)
    elseif z.down or (z.state or ""):find("GetUp", 1, true) then delay = delay + Rules.downLeft(z.state, z.stateFor, R, z.lieLeft) end
    if z.staggered then
        local hit = z.state and z.state:find("HitReaction", 1, true)
        local bumped = z.state and z.state:find("Bumped", 1, true)
        delay = delay + (hit and R.hitReaction or bumped and R.bumpStagger or R.shoveStagger) - math.min(z.stateFor or 0, 0.5)
    end
    local pace = math.max(z.speed or Model.zombiePrior[Model.SHAMBLER], 0.05)
    local lunge = not z.crawling and (z.lunging and d or math.min(d, math.max(0, R.lungeRange - Model.REACH))) or 0
    return delay + (d - lunge) / pace + lunge / math.max(pace, z.lunge or R.lungeSpeed)
end

-- During the handoff Doom has already allowed an earlier, direct approach
-- toward the standing survivor. Sideways movement changes the route that
-- was proved. Keep the proof only within its own positional margin.
function Threat.sameArmApproach(was, z, me, elapsed)
    if z.z ~= was.z or z.state ~= was.state or z.outcome ~= was.outcome
        or z.crawling ~= was.crawling or z.down ~= was.down or z.prone ~= was.prone
        or z.health ~= was.health or z.hits ~= was.hits or z.takes ~= was.takes
        or z.shutOut ~= was.shutOut or (z.speed or 0) > (was.speed or 0)
        or (z.lunge or 0) > (was.lunge or 0) then return false end
    if (z.hunting or z.engaged) and not (was.hunting or was.engaged) then return false end
    local oldFence, fence = was.fence, z.fence
    if (oldFence == nil) ~= (fence == nil)
        or (fence and (fence.x ~= oldFence.x or fence.y ~= oldFence.y or fence.kind ~= oldFence.kind
            or fence.nx ~= oldFence.nx or fence.ny ~= oldFence.ny or fence.lunges ~= oldFence.lunges)) then return false end
    local margin = Rules.doom.rangeMargin
    local dx, dy = z.x - was.x, z.y - was.y
    if dx * dx + dy * dy <= margin * margin then return true end
    if not (was.hunting or was.engaged) or was.biting or was.down or was.staggered or was.climbing then return false end
    local x, y = me.x - was.x, me.y - was.y
    local distance = math.sqrt(x * x + y * y)
    if distance <= margin then return false end
    local along = (dx * x + dy * y) / distance
    local sideways = (dx * y - dy * x) / distance
    local pace = math.max(was.speed or 0, (not was.crawling and was.lunge) or 0) * elapsed
    return math.abs(sideways) <= margin and along >= 0 and along <= math.min(pace, distance) + margin
end

-- Sector (1..n) of the bearing (dx, dy): sector k is centred on angle (k - 1) * 2pi / n.
function Threat.sector(dx, dy, n)
    n = n or Threat.SECTORS
    local a = math.atan2(dy, dx)
    if a < 0 then a = a + 2 * math.pi end
    return math.floor(a / (2 * math.pi) * n + 0.5) % n + 1
end

-- What a zombie is doing (`state`, its engine state, reeling or not), seen at time t with `hits` blows
-- taken so far, after it was last seen as `w` = { state, since, t, hits, struck } (nil: never), which is
-- brought up to date and returned: since when (`since`) it has been doing it. A change may have come right
-- after it was last seen (not longer than WATCH_GAP ago, or nothing is known of when). A reaction starts over with every blow, its state the same (traced: a zombie comes
-- on 1.78-1.95 s after the last of them): from the blow itself when it was ours (`struck`: when our last
-- landed on it), else right after it was last seen.
function Threat.watched(w, state, reeling, hits, t)
    if not w or t - w.t > Threat.WATCH_GAP then return { state = state, since = t, t = t, hits = hits, struck = w and w.struck } end
    local since = w.since
    if w.state ~= state then since = w.t end
    if reeling then
        if w.struck and w.struck >= w.t then since = w.struck
        elseif w.hits and hits and hits > w.hits then since = math.max(since, w.t) end
    end
    w.state, w.since, w.t, w.hits = state, since, t, hits
    return w
end

function Threat.newMemory()
    return { engagedUntil = {}, lastSeen = nil, lastSeenT = -1e9 }
end

-- Replicated positions can repeat between updates. Measure a displacement over the
-- interval between distinct reports, and carry that velocity for one observed interval.
-- The position remains the latest one the client actually has.
function Threat.remoteMotion(z, me, previous, current)
    current.moved = current.t
    if not previous or not previous.moved or current.t <= previous.t then return end
    if current.x ~= previous.x or current.y ~= previous.y then
        current.interval = current.t - previous.moved
        current.vx = (current.x - previous.x) / current.interval
        current.vy = (current.y - previous.y) / current.interval
    else
        current.moved, current.interval = previous.moved, previous.interval
        if not current.interval or current.t - current.moved > current.interval then return end
        current.vx, current.vy = previous.vx, previous.vy
    end
    z.vx, z.vy = current.vx, current.vy
    local dx, dy = me.x - current.x, me.y - current.y
    if z.dist > 0 then z.approach = (dx * z.vx + dy * z.vy) / z.dist end
    -- With no replicated target, a measured course through the survivor's reach is
    -- evidence even at a distance. Require a body's width of measured motion.
    local v2 = z.vx*z.vx + z.vy*z.vy
    local cross = dx*z.vy - dy*z.vx
    z.onCourse = me.z == z.z and (z.approach or 0) > 0 and v2 * current.interval^2 >= Rules.engine.bodyGap^2
        and cross*cross <= Model.REACH^2 * v2
end

-- A zombie whose AI this client runs reports its target reliably, so wandering toward us is
-- not pursuit. For zombies simulated elsewhere (remote) the target may not be replicated and
-- closing speed is the evidence instead.
-- What zombie z is doing about the survivor, as the engine has it (Sense's reads):
--   "down"      on the floor;
--   "attack"    lunging or biting;
--   "chase"     it targets the survivor and sees it or knows where it is (IsoZombie.isTargetLocationKnown), or follows a
--               path to it;
--   "search"    it targets the survivor but has lost where it is: it goes to where it last knew it to be (moving) or
--               stands where it lost it;
--   "noise"     on its way to a noise the survivor made;
--   "closing"   simulated by another client, its measured course through the survivor's reach (Threat.remoteMotion);
--   "elsewhere" after another target, or on its way to a sound no player made;
--   "idle"      none of these: it has not noticed the survivor.
function Threat.activity(z)
    if z.down then return "down" end
    if z.otherTarget and not z.targetsMe then return "elsewhere" end
    if z.lunging or z.biting then return "attack" end
    if z.targetsMe then return (z.sees or z.knows or z.pathToMe) and "chase" or "search" end
    if z.pathToMe then return "chase" end
    if z.hears then return "noise" end
    if z.soundElsewhere then return "elsewhere" end
    -- (Simulated by another client its target may not be replicated: coming at the survivor by its replicated places,
    -- its course through its reach, or closing in from near enough to matter, it is taken to be after it. A pursuer
    -- missed is a bite; one wrongly counted, only a plan too careful. Until a lab with two clients shows what the server
    -- replicates, the old reading stands.)
    if z.remote and not z.soundElsewhere and z.sameFloor ~= false
        and (z.onCourse or (z.approach or 0) > 0.35 and (z.dist or math.huge) < 25) then
        return "closing"
    end
    return "idle"
end

-- Is z coming at the survivor now (not merely remembered as after it)?
function Threat.coming(z)
    if z.down then return false end
    local a = z.activity or "chase"
    if a == "noise" then return z.approach == nil or z.approach > 0 end
    return a == "attack" or a == "chase" or a == "closing" or (a == "search" and z.moving ~= false)
end

-- Could z, not after the survivor, see it where it is: on its floor and within sight (`radius`, Rules.visionRadius as
-- Sense reads it: the light, the weather, the sandbox)? (Whether its line is clear is the caller's to ask the world.)
function Threat.mightSee(z, me, radius)
    return not z.down and radius ~= nil and (z.z == nil or z.z == me.z) and (z.dist or math.huge) <= radius
end

-- Is z after the survivor now? Coming at it, or on its way to where it was or to a noise it made; one that has lost it
-- and stands where it did is not coming (it is remembered for as long as the engine remembers: Threat.assess), nor one
-- that merely wanders the survivor's way (in multiplayer a remote zombie's target may not be replicated: only a measured
-- course through its reach counts there).
local function engagedEvidence(z, me)
    local a = z.activity or Threat.activity(z)
    if a == "attack" or a == "chase" or a == "closing" then return true end
    if a == "search" then return z.moving ~= false end
    -- (On its way to a noise a player made, which in multiplayer may be another's: coming, unless it is going away.)
    if a == "noise" then return z.approach == nil or z.approach > 0 end
    return false
end

local function angleOf(dx, dy)
    return math.atan2(dy, dx)
end

-- Fraction of the circle around the player covered by zombies within `radius`, each
-- blocking a +-35 degree wedge. 1.0 means no free direction remains.
function Threat.coverage(me, zeds, radius)
    local wedges = {}
    for _, z in ipairs(zeds) do
        if z.dist <= radius and not z.down and not z.otherFloor then
            wedges[#wedges + 1] = angleOf(z.x - me.x, z.y - me.y)
        end
    end
    if #wedges == 0 then return 0 end
    local steps, blocked = 72, 0
    local half = math.rad(35)
    for i = 0, steps - 1 do
        local a = -math.pi + (i + 0.5) * (2 * math.pi / steps)
        for _, w in ipairs(wedges) do
            local d = math.abs(a - w)
            if d > math.pi then d = 2 * math.pi - d end
            if d <= half then blocked = blocked + 1; break end
        end
    end
    return blocked / steps
end

function Threat.assess(snap, model, memory, armProof, arming)
    local me, now = snap.me, snap.t
    -- (s a pursuer stays one without fresh evidence: as long as the game's zombies remember.)
    local span = snap.forget or Rules.forget(nil)
    local s = {
        engaged = {}, idle = {}, all = {},
        nearest = 1e9, nearestEngaged = 1e9, minTtc = 1e9, armTtc = arming and math.huge or nil,
        fastestClass = nil, pursuitSpeed = 0, seen = false, adjacent = 0,
        level = Threat.CALM, coverage = 0,
        -- Every standing zombie within the relevant radius by bearing, counted before the
        -- planning list is cut to the nearest few dozen: a horde behind its front rank.
        horde = 0, sectors = {},
    }
    for k = 1, Threat.SECTORS do s.sectors[k] = 0 end
    -- Forget pursuers whose memory expired (keeps the table from growing all session).
    for id, untilT in pairs(memory.engagedUntil) do
        if untilT <= now then memory.engagedUntil[id] = nil end
    end
    -- Shut in a room (Sense.shutIn), one outside it is at the survivor no sooner than the room gives, at the worst to
    -- every one of them at once (Rules.shutHolds).
    local shutFor = 0
    if me.shut then
        local k = 0
        for _, z in ipairs(snap.zeds) do
            if z.shutOut and not z.down then k = k + 1 end
        end
        shutFor = Rules.shutHolds(me.shut, k, Rules.doom)
        s.shut, s.shutFor = me.shut, shutFor
    end
    -- In a car (Sense.vehicle), every zombie is outside it and none is at the survivor before its seat gives
    -- (Rules.carHolds), at the worst to all of them at once.
    local carFor = 0
    if me.vehicle then
        local k = 0
        for _, z in ipairs(snap.zeds) do
            if not z.down and (z.z == nil or z.z == me.z) then k = k + 1 end
        end
        carFor = Rules.carHolds(me.vehicle, k, me.vehicle.lore, Rules.doom)
        s.carFor = carFor
    end
    local sightNearby = false
    s.armWitness = armProof and true or nil
    for _, z in ipairs(snap.zeds) do
        if z.dist <= maxSight then sightNearby = true end
        local track = z.track or z.id
        if engagedEvidence(z, me) then
            memory.engagedUntil[track] = now + span
        elseif z.otherTarget or (not z.remote and z.activity and not z.targetsMe and not z.pathToMe and not z.hears) then
            -- (One this client runs reports its target as it is: once it has none of the survivor, it has forgotten it,
            -- and so does ZedWatch, rather than going on after it for the rest of the memory span.)
            memory.engagedUntil[track] = nil
        end
        z.hunting = (memory.engagedUntil[track] or -1) > now
        z.engaged = z.hunting and not z.down
        z.otherFloor = z.z ~= nil and z.z ~= me.z
        if z.sees and not z.down then s.seen = true end
        z.speed, z.lunge = model:zombieSpeed(z.class, z.walk), model:lungeSpeed(z.class, z.walk)
        if arming and not z.otherFloor then z.armArrival = Threat.reachTime(me, z) end
        if armProof and s.armWitness and not z.otherFloor then
            local was = armProof.seen[z.id]
            s.armWitness = was ~= nil and Threat.sameArmApproach(was, z, armProof.me, now - armProof.at)
        end
        z.lean, z.leanMost = Rules.lean(z.walk or Model.walkOf(z.class))
        local d = z.dist
        if z.otherFloor then
            -- (Its way here goes by the stairs: the engine's own path where it has one. What is reckoned by distance
            -- reckons that way, as one floor off is not at hand however near it stands; `flat` keeps how far off it is.)
            d = z.pathLength and math.max(d, z.pathLength) or d + Threat.STAIRS_DETOUR * math.abs(z.z - me.z)
            z.flat, z.dist = z.dist, d
        end
        z.ttc = math.max(0, d - Model.REACH) / math.max(z.speed, 0.05) + (z.shutOut and shutFor or 0) + carFor
        if z.engaged then
            s.engaged[#s.engaged + 1] = z
            s.nearestEngaged = math.min(s.nearestEngaged, d)
            s.minTtc = math.min(s.minTtc, z.ttc)
            if arming then
                local arrival = z.otherFloor and z.ttc or z.armArrival + (z.shutOut and shutFor or 0) + carFor
                s.armTtc = math.min(s.armTtc, arrival)
            end
        end
        if not z.otherFloor then
            s.all[#s.all + 1] = z
            if z.dist < s.nearest then s.nearest = z.dist end
            if z.dist <= Model.REACH + 0.5 and not z.down and not z.shutOut and carFor == 0 then s.adjacent = s.adjacent + 1 end
            if not z.down then
                s.horde = s.horde + 1
                local k = Threat.sector(z.x - me.x, z.y - me.y)
                s.sectors[k] = s.sectors[k] + 1
            end
            if z.engaged then
                -- Far, slow pursuers do not set the pace; a sprinter at 30 tiles does.
                local relevant = z.ttc < 20
                if relevant and z.speed > s.pursuitSpeed then
                    s.pursuitSpeed = z.speed
                    s.fastestClass = z.class
                end
            else
                s.idle[#s.idle + 1] = z
            end
        end
    end
    s.population = s.all
    s.coverage = Threat.coverage(me, s.population, 6)
    if #s.population > Threat.MAX_CONSIDERED then
        -- Keep the whole floor for strategic rollouts and counts, the nearest set for close combat.
        local nearest = {}
        for i, z in ipairs(s.population) do nearest[i] = z end
        Order.sort(nearest, function(a, b) return a.dist < b.dist end)
        for i = #nearest, Threat.MAX_CONSIDERED + 1, -1 do
            local z = nearest[i]
            if arming and not z.hunting and not z.shutOut then
                s.armIdleTail = math.min(s.armIdleTail or math.huge, z.armArrival)
            end
            nearest[i] = nil
        end
        s.all = nearest
    end
    if s.seen then
        memory.lastSeen = { x = me.x, y = me.y, z = me.z }
        memory.lastSeenT = now
    end
    -- Encirclement at a wider radius: a ring forming at 8-12 tiles is the moment to leave.
    s.enclosure = Threat.coverage(me, s.engaged, 12)
    if s.adjacent > 0 or s.minTtc < 1.5 then
        s.level = Threat.CRITICAL
    elseif s.minTtc < 4.5 then
        s.level = Threat.DANGER
    elseif #s.engaged > 0 then
        s.level = Threat.THREAT
    elseif sightNearby then
        s.level = Threat.AWARE
    end
    s.sinceSeen = now - memory.lastSeenT
    s.lastSeen = memory.lastSeen
    return s
end

return Threat
