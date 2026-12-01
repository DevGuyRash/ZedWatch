-- ZedWatch entry point: wires game events to one controller per local player.
-- Client Lua only; ZedWatch has no server component and sends no server commands.

local Controller = require "ZedWatch/Controller"
local Options = require "ZedWatch/Options"
local Hud = require "ZedWatch/Hud"
local Sense = require "ZedWatch/Sense"
local Threat = require "ZedWatch/Threat"
local Fight = require "ZedWatch/Fight"
local Tactics = require "ZedWatch/Tactics"

ZedWatch = ZedWatch or {}
ZedWatch.controllers = ZedWatch.controllers or {}

local function controllerFor(player)
    local index = player:getPlayerNum()
    local ctl = ZedWatch.controllers[index]
    if not ctl or ctl.player ~= player then
        ctl = Controller.new(player)
        ctl.player = player
        ZedWatch.controllers[index] = ctl
    end
    return ctl
end

Events.OnPlayerUpdate.Add(function(player)
    if not player:isLocalPlayer() or player:isDead() then return end
    local ctl = controllerFor(player)
    Controller.update(ctl, player)
    Hud.refresh(ctl, player)
end)

local function noteInput()
    local t = Sense.now()
    for _, ctl in pairs(ZedWatch.controllers) do ctl.lastInputT = t end
end

Events.OnKeyPressed.Add(function(key)
    noteInput()
    if key == Options.toggleKey() and key ~= 0 then
        local player = getSpecificPlayer(0)
        if player and not player:isDead() then Controller.toggle(controllerFor(player), player) end
    end
end)
Events.OnMouseDown.Add(noteInput)
Events.OnRightMouseDown.Add(noteInput)
Events.OnMouseMove.Add(noteInput)

Events.OnWeaponSwing.Add(function(character)
    if instanceof(character, "IsoPlayer") and character:isLocalPlayer() then
        local ctl = controllerFor(character)
        -- ZedWatch's own swings are not the player fighting.
        local now = Sense.now()
        if now - (ctl.fight.lastStrikeT or -1e9) > 0.5 then ctl.lastAttackT = now end
    end
end)

-- A throw of ZedWatch's own goes where it aims (Tactics.throwStep): the game takes the square aimed at from the mouse as
-- a throw begins, and throws at whatever square is set when the thing leaves the hand, right after this event
-- (CombatManager.attackCollisionCheck, IsoGameCharacter.Throw).
Events.OnWeaponSwingHitPoint.Add(function(character, weapon)
    if not (instanceof(character, "IsoPlayer") and character:isLocalPlayer()) then return end
    local ctl = ZedWatch.controllers[character:getPlayerNum()]
    local at = ctl and ctl.throwAt
    if at and weapon == at.item then
        local sq = getCell():getGridSquare(at.x, at.y, at.z)
        if sq then character:setAttackTargetSquare(sq) end
    end
end)

Events.OnHitZombie.Add(function(zombie, wielder)
    if not (wielder and instanceof(wielder, "IsoPlayer") and wielder:isLocalPlayer()) then return end
    local ctl = ZedWatch.controllers[wielder:getPlayerNum()]
    if ctl then Fight.onZombieHit(ctl, zombie) end
end)

Events.OnZombieDead.Add(function(zombie)
    for _, ctl in pairs(ZedWatch.controllers) do Fight.onZombieDead(ctl, zombie) end
end)

Events.OnPlayerDeath.Add(function(player)
    if player:isLocalPlayer() then
        Tactics.unmarkAll(player:getPlayerNum())
        ZedWatch.controllers[player:getPlayerNum()] = nil
        Hud.remove(player:getPlayerNum())
    end
end)

-- Status for the HUD, other mods and the test lab.
function ZedWatch.status(player)
    local ctl = player and ZedWatch.controllers[player:getPlayerNum()]
    if not ctl then return { mode = "none" } end
    local s = ctl.summary
    return {
        mode = ctl.mode, tactic = ctl.tactic, gait = ctl.moving and ctl.gait or "stop",
        level = s and Threat.LEVEL_NAME[s.level], engaged = s and #s.engaged or 0,
        reason = ctl.reason, activity = ctl.activity, kills = ctl.fight.kills or 0,
        used = ctl.used,   -- every tactic used since the controller was created
        speedCheck = ctl.fight.speedCheck, -- the last check of the engine's combat speed against Rules
    }
end

-- Lab and power-user hooks: on, off, dump.
function ZedWatch.labCommand(player, args)
    local ctl = controllerFor(player)
    local verb = args[1]
    if verb == "on" then
        Controller.engage(ctl, player, "lab")
    elseif verb == "off" then
        Controller.release(ctl, player, "lab")
    elseif verb == "opt" then
        local value = args[3]
        if value == "true" then value = true elseif value == "false" then value = false
        elseif tonumber(value) then value = tonumber(value) end
        Options.overrides[args[2]] = value
        ctl.opts = Options.values()
        return args[2] .. "=" .. tostring(value)
    elseif verb == "reset" then
        Controller.release(ctl, player, "lab reset")
        ZedWatch.controllers[player:getPlayerNum()] = nil
        Options.overrides = {}
        return "reset"
    elseif verb == "dump" then
        local s = ctl.summary or {}
        return string.format("mode=%s tactic=%s gait=%s level=%s engaged=%d minTtc=%.1f nearest=%.1f cov=%.2f why=%s model=%s",
            ctl.mode, tostring(ctl.tactic), tostring(ctl.gait), tostring(Threat.LEVEL_NAME[s.level or 0]),
            s.engaged and #s.engaged or 0, math.min(s.minTtc or 0, 999), math.min(s.nearest or 0, 999),
            s.coverage or 0, tostring(ctl.planWhy) .. " fight=" .. tostring(ctl.fightWhy),
            string.format("w%.2f r%.2f s%.2f z%.2f/%.2f/%.2f", ctl.model.player.walk, ctl.model.player.run,
                ctl.model.player.sprint, ctl.model.zombie[1], ctl.model.zombie[2], ctl.model.zombie[3]))
    end
    local st = ZedWatch.status(player)
    return string.format("mode=%s tactic=%s gait=%s", tostring(st.mode), tostring(st.tactic), tostring(st.gait))
end
