-- ZedWatch status line and threat warnings: a slim strip at the top of the screen.
-- Directions are relative to where the survivor faces, so they read the same at any camera.

require "ISUI/ISUIElement"
local Threat = require "ZedWatch/Threat"
local Model = require "ZedWatch/Model"
local Options = require "ZedWatch/Options"

local Hud = ISUIElement:derive("ZedWatchHud")

local GAIT_WORD = { sneak = "sneaking", walk = "walking", run = "jogging", sprint = "sprinting" }
local TACTIC_WORD = {
    evade = "evading", hide = "slipping out of sight", lurk = "hiding", standby = "standing guard",
    window = "escaping through a window", organize = "packing bags",
}

-- Relative bearing of (x, y) from the player: ahead, right, behind, left.
function Hud.bearing(player, x, y)
    local fx, fy = player:getForwardDirectionX(), player:getForwardDirectionY()
    local dx, dy = x - player:getX(), y - player:getY()
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then return "here" end
    dx, dy = dx / len, dy / len
    local dot = fx * dx + fy * dy
    local cross = fx * dy - fy * dx
    if dot > 0.7 then return "ahead" end
    if dot < -0.5 then return "behind" end
    return cross > 0 and "right" or "left"
end

function Hud.keyName()
    local key = Options.toggleKey()
    if not key or key == 0 then return "the ZedWatch key" end
    return Keyboard.getKeyName(key) or "the ZedWatch key"
end

function Hud.text(ctl, player)
    local s = ctl.summary
    if not s then return nil end
    if ctl.mode == "engaged" then
        local parts = { "ZedWatch: " .. (TACTIC_WORD[ctl.tactic] or ctl.tactic) }
        if ctl.moving then parts[#parts + 1] = GAIT_WORD[ctl.gait] or ctl.gait end
        if #s.engaged > 0 then
            parts[#parts + 1] = string.format("%d pursuing, nearest %.1f tiles", #s.engaged, s.nearestEngaged)
            if s.fastestClass then parts[#parts + 1] = Model.CLASS_NAME[s.fastestClass] end
        end
        parts[#parts + 1] = "hold a move key or press " .. Hud.keyName() .. " to take over"
        return table.concat(parts, " | "), { 0.55, 0.9, 1 }
    end
    if ctl.assist and #s.engaged > 0 then
        local behind = 0
        for _, z in ipairs(s.engaged) do
            if Hud.bearing(player, z.x, z.y) == "behind" then behind = behind + 1 end
        end
        local parts = { string.format("ZedWatch: %d pursuing, nearest %.1f tiles", #s.engaged, s.nearestEngaged) }
        if behind > 0 then parts[#parts + 1] = behind .. " behind you" end
        if (s.coverage or 0) > 0.6 then parts[#parts + 1] = "nearly surrounded" end
        if ctl.advice then parts[#parts + 1] = "safest way: " .. Hud.bearing(player, ctl.advice.x, ctl.advice.y) end
        local danger = s.level >= Threat.DANGER
        return table.concat(parts, " | "), danger and { 1, 0.45, 0.35 } or { 1, 0.85, 0.4 }
    end
    return nil
end

function Hud:new()
    local width = 900
    -- Below the top-docked inventory and loot window title bars.
    local o = ISUIElement.new(self, (getCore():getScreenWidth() - width) / 2, 48, width, 22)
    o.anchorTop, o.anchorLeft = true, false
    return o
end

function Hud:onMouseDown() return false end
function Hud:onMouseUp() return false end

function Hud:render()
    if not ZedWatch or not ZedWatch.controllers then return end
    local player = getSpecificPlayer(0)
    local ctl = player and ZedWatch.controllers[0]
    if not ctl or not ctl.opts.hud then return end
    local text, color = Hud.text(ctl, player)
    if not text then return end
    self:drawRect(0, 0, self.width, self.height, 0.45, 0, 0, 0)
    self:drawTextCentre(text, self.width / 2, 2, color[1], color[2], color[3], 1, UIFont.Small)
end

function Hud.install()
    if Hud.instance then return end
    Hud.instance = Hud:new()
    Hud.instance:initialise()
    Hud.instance:addToUIManager()
    Hud.instance:setAlwaysOnTop(true)
end

return Hud
