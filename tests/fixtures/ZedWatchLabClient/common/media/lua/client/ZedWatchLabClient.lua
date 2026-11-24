-- ZedWatch lab client fixture. Development only: never shipped in the ZedWatch package.
-- Joins the lab's loopback server, creates a character, then executes sequence-numbered
-- commands from Lua/zwlab-client-cmd.txt and prints [ZWLAB] lines for the Rust lab.

ZWLab = ZWLab or { lastSeq = 0, telemetry = false, nextTelemetry = 0, hits = 0, events = {} }
local Lab = ZWLab

local function say(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    print("[ZWLAB] " .. table.concat(parts, " "))
end
Lab.say = say

local function readLines(name)
    local reader = getFileReader(name, false)
    if not reader then return nil end
    local lines = {}
    while true do
        local line = reader:readLine()
        if not line then break end
        lines[#lines + 1] = line
    end
    reader:close()
    return lines
end

-- Connection and character creation -------------------------------------------------

local connecting = false
Events.OnMainMenuEnter.Add(function()
    if connecting then return end
    local lines = readLines("zwlab-connect.txt")
    if not lines or #lines < 4 then return end
    connecting = true
    say("CONNECTING", lines[1], lines[2])
    ConnectToServer.instance:connect(MainScreen.instance.bottomPanel, "", lines[3], lines[4],
        lines[1], lines[1], lines[2], "", false, true, 1)
end)

local lastScreen
Events.OnFETick.Add(function()
    local main = MainScreen.instance
    if not main then return end
    local screen
    if MapSpawnSelect.instance and MapSpawnSelect.instance:isVisible() then
        screen = "spawn"
        MapSpawnSelect.instance:useDefaultSpawnRegion()
        MapSpawnSelect.instance:onOptionMouseDown({ internal = "NEXT" })
    elseif WorldSelect.instance and WorldSelect.instance:isVisible() then
        screen = "world"
        WorldSelect.instance:onOptionMouseDown({ internal = "NEXT" })
    elseif main.charCreationProfession and main.charCreationProfession:isVisible() then
        screen = "profession"
        main.charCreationProfession:onOptionMouseDown({ internal = "NEXT" })
    elseif main.charCreationMain and main.charCreationMain:isVisible() then
        screen = "character"
        main.charCreationMain:onOptionMouseDown({ internal = "RANDOM" })
        main.charCreationMain:onOptionMouseDown({ internal = "NEXT" })
    end
    if screen and screen ~= lastScreen then say("SCREEN", screen) end
    lastScreen = screen or lastScreen
end)

-- Helpers available to `lua` commands ---------------------------------------------------

function Lab.player() return getSpecificPlayer(0) end

function Lab.zombiesNear(radius)
    local p = Lab.player()
    local list = getCell():getZombieList()
    local out = {}
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d <= radius and not z:isDead() then out[#out + 1] = z end
    end
    return out
end

local function healthSummary(p)
    local body = p:getBodyDamage()
    return string.format("hp=%.1f wounds=%d", body:getOverallBodyHealth(), body:getNumPartsScratched()
        + body:getNumPartsBitten() + body:getNumPartsBleeding())
end

function Lab.status()
    local p = Lab.player()
    if not p then return "noplayer" end
    local zs = Lab.zombiesNear(60)
    local near, close = 0, 999
    for _, z in ipairs(zs) do
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d < 10 then near = near + 1 end
        if d < close then close = d end
    end
    local zw = ZedWatch and ZedWatch.status and ZedWatch.status(p) or {}
    local weapon = p:getPrimaryHandItem()
    local used = {}
    for k in pairs(zw.used or {}) do used[#used + 1] = k end
    table.sort(used)
    return string.format("x=%.2f y=%.2f z=%d %s end=%.3f wt=%.1f/%d zeds=%d near10=%d closest=%.1f hits=%d kills=%d dead=%s zw=%s gait=%s tactic=%s weapon=%s used=%s%s",
        p:getX(), p:getY(), p:getZ(), healthSummary(p), p:getStats():get(CharacterStat.ENDURANCE),
        p:getInventoryWeight(), p:getMaxWeight(), #zs, near, close, Lab.hits, Lab.kills or 0, tostring(p:isDead()),
        tostring(zw.mode), tostring(zw.gait), tostring(zw.tactic), weapon and weapon:getType() or "none", #used > 0 and table.concat(used, ",") or "-",
        Lab.profileSummary(p, weapon) .. Lab.speedCheckSummary(zw.speedCheck))
end

-- ZedWatch's own last check of the engine's combat speed against Rules' formula.
function Lab.speedCheckSummary(check)
    if not check or not check.live then return "" end
    return string.format(" check=%.3f/%.3f-%.3f%s", check.live, check.least, check.most, check.drift and string.format(" drift=%.3f", check.drift) or "")
end

-- What ZedWatch reads live about the survivor and the weapon in hand (Sense): the blow's
-- expected damage with the engine's multipliers, the swing's timing, the combat speed, and
-- the engine's own combat speed for this swing (calculateCombatSpeed, rolled).
function Lab.profileSummary(p, weapon)
    local ok, text = pcall(function()
        local Sense = require "ZedWatch/Sense"
        local Rules = require "ZedWatch/Rules"
        local prof = Sense.weaponProfile(p, weapon)
        local c = Sense.character(p, (not prof.unarmed) and weapon or nil)
        local cfg = Sense.damageRules()
        -- What lessens a blow (Sense.blowMods: the arms' pain divisor, the traits' multiplier, the
        -- panic, stress and tired moodles) and the reads the engine did not answer.
        local blow = (not prof.unarmed) and Sense.blowMods(p, weapon, c) or {}
        local unread = {}
        for name in pairs(Sense.unread) do unread[#unread + 1] = name end
        table.sort(unread)
        return string.format(" dmg=%.3f mods=%.3f cfg=%.3f/%.3f swing=%.3f speed=%.3f thermo=%.3f engine=%.3f blow=%.2f/%.2f/%d/%d/%d unread=%s", prof.damage or 0,
            (not prof.unarmed) and Sense.damageMods(p, weapon) or 1, cfg.damageBase, cfg.damageLevel, prof.swing or 0,
            Rules.combatSpeed(c, Rules.doom), c.thermo or 1, p:calculateCombatSpeed(),
            blow.pain or 1, blow.trait or 1, blow.panic or 0, blow.stress or 0, blow.tired or 0, #unread > 0 and table.concat(unread, ",") or "-")
    end)
    return ok and text or (" profile=" .. tostring(text))
end

-- Commands ------------------------------------------------------------------------------

local commands = {}

function commands.ping() return "pong" end

function commands.status() return Lab.status() end

function commands.telemetry(args) Lab.telemetry = args[1] ~= "off"; return tostring(Lab.telemetry) end

function commands.tp(args)
    local p = Lab.player()
    local x, y, z = tonumber(args[1]), tonumber(args[2]), tonumber(args[3] or 0)
    p:teleportTo(x, y, z)
    return string.format("%.1f,%.1f,%d", x, y, z)
end

function commands.heal()
    local p = Lab.player()
    p:getBodyDamage():RestoreToFullHealth()
    p:getStats():set(CharacterStat.ENDURANCE, 1.0)
    Lab.hits = 0
    return healthSummary(p)
end

function commands.resetHits() Lab.hits, Lab.kills = 0, 0; return "0" end

-- Kills near the survivor, from the game's own death event.
Events.OnZombieDead.Add(function(zombie)
    local p = Lab.player()
    if p and IsoUtils.DistanceTo(zombie:getX(), zombie:getY(), p:getX(), p:getY()) < 30 then
        Lab.kills = (Lab.kills or 0) + 1
        say("KILL", Lab.kills)
    end
end)

-- equip <fullType>: equip a carried weapon the vanilla way (both hands for two-handers).
-- Lab items are created on the server (`give`), where inventories are authoritative.
function commands.equip(args)
    local p = Lab.player()
    local item = p:getInventory():getFirstTypeRecurse(args[1])
    if not item then return "not carried" end
    ISTimedActionQueue.add(ISEquipWeaponAction:new(p, item, 20, true, item:isTwoHandWeapon()))
    return item:getFullType()
end

-- wear <fullType>: put on a carried bag or garment with the vanilla action.
function commands.wear(args)
    local p = Lab.player()
    local item = p:getInventory():getFirstTypeRecurse(args[1])
    if not item then return "not carried" end
    ISTimedActionQueue.add(ISWearClothing:new(p, item))
    return item:getFullType()
end

-- Drop whatever the lab put in the survivor's hands before the server removes the items.
function commands.unequip()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    p:setPrimaryHandItem(nil)
    p:setSecondaryHandItem(nil)
    return "ok"
end

Lab.deaths = Lab.deaths or 0

-- Make zombies within `radius` notice the player through the engine's own spotting logic
-- (the worst case: every zombie is already hunting us).
function commands.aggro(args)
    local p = Lab.player()
    local n = 0
    for _, z in ipairs(Lab.zombiesNear(tonumber(args[1] or 40))) do
        z:spotted(p, true)
        n = n + 1
    end
    return n
end

-- A generic stationary timed action that ZedWatch knows nothing about (stands in for tree
-- chopping, crafting, gardening or a modded activity).
ZWLabBusyAction = ISBaseTimedAction:derive("ZWLabBusyAction")
function ZWLabBusyAction:isValid() return true end
function ZWLabBusyAction:update() self.character:setMetabolicTarget(Metabolics.HeavyWork) end
function ZWLabBusyAction:start() self:setActionAnim("Loot") end
function ZWLabBusyAction:perform() ISBaseTimedAction.perform(self) end
function ZWLabBusyAction:new(character, ticks)
    local o = ISBaseTimedAction.new(self, character)
    o.maxTime = ticks
    o.stopOnWalk = false
    o.stopOnRun = false
    return o
end

function commands.busy(args)
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ZWLabBusyAction:new(p, tonumber(args[1] or 100000)))
    return "busy"
end

function commands.sit()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ISSitOnGround:new(p))
    return "sitting"
end

-- Standing and idle. A survivor left sitting (ZedWatch rests between fights) stands up the
-- vanilla way; only clearing the flag would leave it in the get-up animation when the next
-- scenario starts.
function commands.idle()
    local p = Lab.player()
    ISTimedActionQueue.clear(p)
    if p:isSitOnGround() or p:isSittingOnFurniture() then p:setVariable("forceGetUp", true) end
    return "idle sitting=" .. tostring(p:isSitOnGround())
end

function commands.activity()
    local p = Lab.player()
    local q = ISTimedActionQueue.getTimedActionQueue(p).queue
    return string.format("sit=%s action=%s", tostring(p:isSitOnGround()), tostring(q[1] and q[1].Type))
end

-- Hold aim (as a player readying a weapon does) so ZedWatch sees the survivor fighting.
function commands.aim(args)
    local on = args[1] ~= "off"
    Lab.player():setForceAim(on)
    return tostring(on)
end

-- Swing like a fighter: raise the game's own OnWeaponSwing event every 1.2 s while on.
function commands.fight(args)
    Lab.fighting = args[1] ~= "off"
    return tostring(Lab.fighting)
end

Events.OnTick.Add(function()
    if not Lab.fighting then return end
    local now = getTimestampMs()
    if now < (Lab.nextSwing or 0) then return end
    Lab.nextSwing = now + 1200
    local p = Lab.player()
    if p then triggerEvent("OnWeaponSwing", p, p:getPrimaryHandItem()) end
end)

-- Undo `encumber`: drop the lab's planks and its school bag.
function commands.unencumber()
    local p = Lab.player()
    local inv = p:getInventory()
    local removed = 0
    for _, kind in ipairs({ "Base.Plank" }) do
        local items = inv:getAllTypeRecurse(kind)
        for i = items:size() - 1, 0, -1 do
            local item = items:get(i)
            item:getContainer():Remove(item)
            removed = removed + 1
        end
    end
    local back = p:getClothingItem_Back()
    if back and back:getFullType() == "Base.Bag_Schoolbag" then
        p:removeWornItem(back)
        inv:Remove(back)
    end
    return string.format("removed=%d weight=%.1f", removed, p:getInventoryWeight())
end

function commands.endurance(args)
    Lab.player():getStats():set(CharacterStat.ENDURANCE, tonumber(args[1]))
    return args[1]
end

-- Carry `kg` of loose items plus a worn backpack, to exercise encumbrance handling.
function commands.encumber(args)
    local p = Lab.player()
    local inv = p:getInventory()
    local kg = tonumber(args[1] or 20)
    if not p:getClothingItem_Back() then
        local bag = inv:AddItem("Base.Bag_Schoolbag")
        -- Containers are worn at canBeEquipped() (for example "Back"), as ISWearClothing does.
        if bag then p:setWornItem(bag:canBeEquipped(), bag) end
    end
    local added = 0
    while added < kg do
        local item = inv:AddItem("Base.Plank")
        if not item then break end
        added = added + item:getActualWeight()
    end
    local back = p:getClothingItem_Back()
    return string.format("weight=%.1f/%d back=%s", p:getInventoryWeight(), p:getMaxWeight(), tostring(back and back:getFullType()))
end

-- Remove zombies the client still knows about near the player (server removal can leave
-- stale copies on the owning client).
function commands.cleanup(args)
    local p = Lab.player()
    local n = 0
    for _, z in ipairs(Lab.zombiesNear(tonumber(args[1] or 120))) do
        z:removeFromWorld()
        z:removeFromSquare()
        n = n + 1
    end
    return n
end

-- Terrain within `radius` of the player: share of tree, bush, building and loaded squares.
function commands.terrain(args)
    local p = Lab.player()
    local r = tonumber(args[1] or 10)
    local cx, cy, cz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    local total, trees, bushes, inside, loaded = 0, 0, 0, 0, 0
    for dy = -r, r do
        for dx = -r, r do
            total = total + 1
            local sq = getCell():getGridSquare(cx + dx, cy + dy, cz)
            if sq then
                loaded = loaded + 1
                if sq:HasTree() then trees = trees + 1 elseif sq:hasBush() then bushes = bushes + 1 end
                if sq:getBuilding() then inside = inside + 1 end
            end
        end
    end
    return string.format("trees=%.0f%% bushes=%.0f%% buildings=%.0f%% loaded=%.0f%% here=%s", 100 * trees / total,
        100 * bushes / total, 100 * inside / total, 100 * loaded / total, p:getCurrentBuilding() and "indoors" or "outdoors")
end

function commands.zw(args)
    if not (ZedWatch and ZedWatch.labCommand) then return "ZedWatch missing" end
    return tostring(ZedWatch.labCommand(Lab.player(), args))
end

function commands.lua(_, rest)
    local chunk, err = loadstring(rest)
    if not chunk then return "compile error: " .. tostring(err) end
    local ok, result = pcall(chunk)
    if not ok then return "error: " .. tostring(result) end
    return tostring(result)
end

-- Run a Lua file from the cache's Lua folder (probes written by the lab).
function Lab.runFile(name)
    local lines = readLines(name)
    if not lines then return "missing " .. name end
    local chunk, err = loadstring(table.concat(lines, "\n"))
    if not chunk then return "compile error: " .. tostring(err) end
    local ok, result = pcall(chunk)
    return tostring(ok) .. " " .. tostring(result)
end

function commands.run(args) return Lab.runFile(args[1]) end

local function execute(line)
    local seq, verb, rest = line:match("^(%d+)%s+(%S+)%s*(.*)$")
    seq = tonumber(seq)
    if not seq or seq <= Lab.lastSeq then return end
    Lab.lastSeq = seq
    local args = {}
    for word in rest:gmatch("%S+") do args[#args + 1] = word end
    local handler = commands[verb]
    local ok, result
    if handler then ok, result = pcall(handler, args, rest) else ok, result = false, "unknown command" end
    say("ACK", seq, ok and "ok" or "fail", verb, tostring(result))
end

local ready = false
Events.OnPlayerUpdate.Add(function(player)
    if player ~= getSpecificPlayer(0) then return end
    if not ready then
        ready = true
        -- The lab's click-to-start press can open the character panel; keep the view clear.
        local info = getPlayerInfoPanel and getPlayerInfoPanel(0)
        if info and info:isVisible() then info:setVisible(false) end
        say("READY", Lab.status())
    end
    Lab.trackHealth(player)
    Lab.traceStates(player)
    local now = getTimestampMs()
    if Lab.telemetry and now >= Lab.nextTelemetry then
        Lab.nextTelemetry = now + 500
        say("T", now, Lab.status())
    end
end)

-- Combat trace: every state change of the survivor and of each zombie within four tiles,
-- stamped with the game clock in milliseconds, plus landed blows and swings. ZedWatch's
-- close-combat model is calibrated against these timings (bite start to outcome to damage,
-- hit reactions, shove staggers, lunges).
Lab.zstate = {}
function Lab.traceStates(p)
    local now = getTimestampMs()
    local ps = p:getCurrentStateName() or ""
    local atk = p:getVariableString("AttackType") or ""
    local key = ps .. "|" .. atk .. "|" .. tostring(p:isDoShove()) .. "|" .. tostring(p:isAimAtFloor())
    local fx, fy = p:getForwardDirectionX(), p:getForwardDirectionY()
    -- Where the survivor looks: its animated body and twist (getLookAngleRadians), which turn
    -- after the facing at their own pace. The engine's guard and bite sides are taken from
    -- it (IsoGameCharacter.testDotSideEnum), not from the facing.
    local la = p:getLookAngleRadians()
    local lx, ly = math.cos(la), math.sin(la)
    if key ~= Lab.pstate then
        Lab.pstate = key
        say("PSTATE", now, ps, atk ~= "" and atk or "-", string.format("face=%.2f,%.2f", fx, fy),
            string.format("look=%.2f,%.2f", lx, ly), "shove=" .. tostring(p:isDoShove()), "floor=" .. tostring(p:isAimAtFloor()))
    end
    -- The look catching up with a turn: the angle between look and facing (degrees) every
    -- frame it is over 2, and once when it has settled.
    local gap = math.deg(math.acos(math.max(-1, math.min(1, lx * fx + ly * fy))))
    if gap > 2 or Lab.lookGap then
        say("LOOK", now, string.format("%.1f", gap))
        Lab.lookGap = gap > 2 or nil
    end
    local seen = {}
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local d = IsoUtils.DistanceTo(z:getX(), z:getY(), p:getX(), p:getY())
        if d <= 4 and not z:isDead() then
            local id = z:getOnlineID()
            seen[id] = true
            local st = z:getCurrentStateName() or ""
            local oc = z:getAttackOutcome() or ""
            local k = st .. "|" .. oc
            if Lab.zstate[id] ~= k then
                Lab.zstate[id] = k
                -- dot: where it stands against the survivor's facing (1 dead ahead); a swing only
                -- hits within its weapon's MinAngle, about 0.72-0.75. look: against where the
                -- survivor looks, which decides the guard and the side a bite comes from.
                local dx, dy = z:getX() - p:getX(), z:getY() - p:getY()
                local dot = d > 1e-3 and (dx * fx + dy * fy) / d or 1
                local ldot = d > 1e-3 and (dx * lx + dy * ly) / d or 1
                say("ZSTATE", now, id, st, oc ~= "" and oc or "-", string.format("d=%.2f", d),
                    string.format("hp=%.2f", z:getHealth()), string.format("seen=%.1f", z:getTargetSeenTime()),
                    string.format("dot=%.2f", dot), string.format("look=%.2f", ldot), "crawl=" .. tostring(z:isCrawling()))
            elseif st == "AttackState" and oc == "success" then
                -- A bite that got through, every frame until its clip ends: where it stands
                -- against the look when it lands (the guard's test) and against the facing,
                -- which no state change shows.
                local dx, dy = z:getX() - p:getX(), z:getY() - p:getY()
                say("ZBITE", now, id, string.format("d=%.2f", d),
                    string.format("look=%.2f", d > 1e-3 and (dx * lx + dy * ly) / d or 1),
                    string.format("dot=%.2f", d > 1e-3 and (dx * fx + dy * fy) / d or 1))
            end
        end
    end
    for id in pairs(Lab.zstate) do
        if not seen[id] then Lab.zstate[id] = nil end
    end
end

Events.OnHitZombie.Add(function(zombie, attacker)
    local p = Lab.player()
    if not p or attacker ~= p then return end
    say("ZHIT", getTimestampMs(), zombie:getOnlineID(),
        string.format("d=%.2f", IsoUtils.DistanceTo(zombie:getX(), zombie:getY(), p:getX(), p:getY())),
        string.format("hp=%.2f", zombie:getHealth()))
end)

Events.OnWeaponSwing.Add(function(character, weapon)
    if character ~= Lab.player() then return end
    say("SWING", getTimestampMs(), weapon and weapon:getType() or "hands", tostring(character:isDoShove()))
end)

-- Damage is measured from body health: in multiplayer the damage events are not raised on
-- the client, but the replicated health and wound counts are authoritative for scoring.
function Lab.trackHealth(p)
    local body = p:getBodyDamage()
    local hp = body:getOverallBodyHealth()
    local wounds = body:getNumPartsScratched() + body:getNumPartsBitten() + body:getNumPartsBleeding()
    -- A new wound or a sudden drop is a zombie hit only with a zombie in attack range; slow
    -- bleeding is not, and wounds with no zombie near are vegetation scratches (Build 42).
    if Lab.lastHp and (hp < Lab.lastHp - 3 or wounds > (Lab.lastWounds or 0)) then
        local near = false
        for _, z in ipairs(Lab.zombiesNear(2.5)) do near = true end
        local detail = string.format("hp=%.1f->%.1f wounds=%d->%d", Lab.lastHp, hp, Lab.lastWounds or 0, wounds)
        if near then
            Lab.hits = Lab.hits + 1
            say("DAMAGE", detail, Lab.status())
        else
            Lab.scratches = (Lab.scratches or 0) + 1
            say("SCRATCH", detail, Lab.status())
        end
    end
    Lab.lastHp, Lab.lastWounds = hp, wounds
end

Events.OnBeingHitByZombie.Add(function(character)
    if character == getSpecificPlayer(0) then say("ZOMBIEHIT", Lab.status()) end
end)

Events.OnPlayerDeath.Add(function(player)
    if player == getSpecificPlayer(0) then
        Lab.deaths = Lab.deaths + 1
        Lab.respawnAt = getTimestampMs() + 3000
        say("DEATH", Lab.status())
    end
end)

-- Commands are polled from OnTick so they still run while the player is dead.
Events.OnTick.Add(function()
    if not ready then return end
    local now = getTimestampMs()
    if now < (Lab.nextPoll or 0) then return end
    Lab.nextPoll = now + 100
    local lines = readLines("zwlab-client-cmd.txt")
    if lines and lines[1] then execute(lines[1]) end
end)

-- After a death, continue with a new random character so a run of scenarios can go on.
Events.OnTick.Add(function()
    if not Lab.respawnAt or getTimestampMs() < Lab.respawnAt then return end
    local post = ISPostDeathUI.instance[0]
    if post and post:isVisible() then post:onRespawn() end
    local creation = CoopCharacterCreation.instance
    if creation then
        if CoopMapSpawnSelect.instance and not CoopMapSpawnSelect.instance.selectedRegion
            and CoopMapSpawnSelect.instance.useDefaultSpawnRegion then
            CoopMapSpawnSelect.instance:useDefaultSpawnRegion()
        end
        creation:accept()
    end
    local p = getSpecificPlayer(0)
    if p and not p:isDead() then
        Lab.respawnAt = nil
        Lab.lastHp, Lab.lastWounds = nil, nil
        say("RESPAWNED", Lab.status())
    end
end)

if getCore().setOptionShowSurvivalGuide then getCore():setOptionShowSurvivalGuide(false) end
