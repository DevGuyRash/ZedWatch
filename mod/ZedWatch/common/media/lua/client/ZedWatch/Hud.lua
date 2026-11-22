-- ZedWatch status line and threat warnings: a slim strip at the top of each local player's
-- viewport. It never takes mouse input (like the vanilla tooltip) and hides itself whenever
-- there is nothing to say. Directions are relative to where the survivor faces.

require "ISUI/ISUIElement"
local Threat = require "ZedWatch/Threat"
local Model = require "ZedWatch/Model"
local Options = require "ZedWatch/Options"

local Hud = ISUIElement:derive("ZedWatchHud")

Hud.TOP = 48          -- below the top-docked inventory and loot window title bars
Hud.PAD = 10
Hud.instances = {}

local GAIT_WORD = { sneak = "sneaking", walk = "walking", run = "jogging", sprint = "sprinting" }
local TACTIC_WORD = {
    evade = "evading", hide = "slipping out of sight", lurk = "hiding", standby = "standing guard",
    window = "escaping through a window", organize = "packing bags", shelter = "sheltering inside",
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

-- How to take control back, from the options actually in effect.
function Hud.releaseHint(opts)
    local ways = {}
    if (opts.holdRelease or 0) > 0 then ways[#ways + 1] = "hold a move key" end
    local key = Options.toggleKey()
    if key and key ~= 0 then ways[#ways + 1] = "press " .. tostring(getKeyName(key)) end
    if opts.aimRelease then ways[#ways + 1] = "aim" end
    if #ways == 0 then return nil end
    return table.concat(ways, ", ") .. " to take over"
end

function Hud.text(ctl, player)
    local s = ctl.summary
    if not s or not s.engaged then return nil end
    local opts = ctl.opts or {}
    local pursuing = #s.engaged
    if ctl.mode == "engaged" then
        local parts = { "ZedWatch: " .. (TACTIC_WORD[ctl.tactic] or tostring(ctl.tactic or "in control")) }
        if ctl.moving and ctl.gait then parts[#parts + 1] = GAIT_WORD[ctl.gait] or ctl.gait end
        if pursuing > 0 then
            parts[#parts + 1] = string.format("%d pursuing, nearest %.1f tiles", pursuing, s.nearestEngaged or 0)
            if s.fastestClass then parts[#parts + 1] = Model.CLASS_NAME[s.fastestClass] end
        end
        local hint = Hud.releaseHint(opts)
        if hint then parts[#parts + 1] = hint end
        return table.concat(parts, " | "), { 0.55, 0.9, 1 }
    end
    if ctl.assist and pursuing > 0 then
        local behind = 0
        for _, z in ipairs(s.engaged) do
            if Hud.bearing(player, z.x, z.y) == "behind" then behind = behind + 1 end
        end
        local parts = { string.format("ZedWatch: %d pursuing, nearest %.1f tiles", pursuing, s.nearestEngaged or 0) }
        if behind > 0 then parts[#parts + 1] = behind .. " behind you" end
        if (s.coverage or 0) > 0.6 then parts[#parts + 1] = "nearly surrounded" end
        if ctl.advice then parts[#parts + 1] = "safest way: " .. Hud.bearing(player, ctl.advice.x, ctl.advice.y) end
        local danger = (s.level or 0) >= Threat.DANGER
        return table.concat(parts, " | "), danger and { 1, 0.45, 0.35 } or { 1, 0.85, 0.4 }
    end
    return nil
end

function Hud:new(playerNum)
    local o = ISUIElement.new(self, 0, Hud.TOP, 10, 10)
    o.playerNum = playerNum
    o.text, o.color = nil, nil
    return o
end

-- Never consume mouse input, so clicks, right-clicks, hover and window drags pass through.
function Hud:instantiate()
    ISUIElement.instantiate(self)
    self.javaObject:setConsumeMouseEvents(false)
end

function Hud:onMouseDown() return false end
function Hud:onMouseUp() return false end
function Hud:onRightMouseDown() return false end
function Hud:onRightMouseUp() return false end
function Hud:onMouseMove() return false end
function Hud:onMouseWheel() return false end

-- Fit the strip to its text and centre it in this player's viewport (follows resolution and
-- split-screen layout changes).
function Hud:layout()
    local font = UIFont.Small
    local textWidth = getTextManager():MeasureStringX(font, self.text)
    local left, width = getPlayerScreenLeft(self.playerNum), getPlayerScreenWidth(self.playerNum)
    local w = math.min(textWidth + 2 * Hud.PAD, width - 8)
    self:setWidth(w)
    self:setHeight(getTextManager():getFontHeight(font) + 4)
    self:setX(left + (width - w) / 2)
    self:setY(getPlayerScreenTop(self.playerNum) + Hud.TOP)
end

function Hud:render()
    if not self.text then return end
    self:drawRect(0, 0, self.width, self.height, 0.5, 0, 0, 0)
    local c = self.color
    self:drawTextCentre(self.text, self.width / 2, 2, c[1], c[2], c[3], 1, UIFont.Small)
end

-- Called from the controller's player update: decide what to show, then show or hide.
function Hud.refresh(ctl, player)
    local num = player:getPlayerNum()
    local hud = Hud.instances[num]
    local ok, text, color = pcall(Hud.text, ctl, player)
    if not ok or not ctl.opts or not ctl.opts.hud then text = nil end
    if not text then
        if hud and hud:isVisible() then hud:setVisible(false) end
        return
    end
    if not hud then
        hud = Hud:new(num)
        hud:initialise()
        hud:addToUIManager()
        Hud.instances[num] = hud
    end
    if text ~= hud.text then
        hud.text, hud.color = text, color
        hud:layout()
    end
    if not hud:isVisible() then hud:setVisible(true) end
end

function Hud.remove(playerNum)
    local hud = Hud.instances[playerNum]
    if hud then
        hud:removeFromUIManager()
        Hud.instances[playerNum] = nil
    end
end

return Hud
