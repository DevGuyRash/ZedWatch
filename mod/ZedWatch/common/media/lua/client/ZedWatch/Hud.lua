-- ZedWatch status line and threat warnings: a slim strip at the top of each local player's
-- viewport. It never takes mouse input: it consumes no events (like the vanilla tooltip) and
-- has a zero-size hit box, because the engine hit-tests top-level elements for hover and
-- drag-and-drop even when they consume nothing. It draws from its own stored size and hides
-- itself whenever there is nothing to say. Directions are relative to the survivor's facing.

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
    fight = "fighting", rest = "resting", recover = "on the ground", arm = "equipping", treat = "bandaging", climb = "climbing",
    throw = "throwing", car = "in the car", salvage = "fetching a broken weapon's part", drop = "dropping a broken handle",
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

-- How to take control back, from the options actually in effect. The toggle key acts for
-- the keyboard player (player 1) only, so other split-screen players are not told to use it.
function Hud.releaseHint(opts, playerNum)
    local ways = {}
    if (opts.holdRelease or 0) > 0 then ways[#ways + 1] = "hold a move key" end
    local key = Options.toggleKey()
    if playerNum == 0 and key and key ~= 0 then ways[#ways + 1] = "press " .. tostring(getKeyName(key)) end
    if opts.aimRelease then ways[#ways + 1] = "aim" end
    if #ways == 0 then return nil end
    return table.concat(ways, ", ") .. " to take over"
end

-- The message as parts (first: headline, last when present: how to take control back) and
-- its colour. Parts in between are details that may be dropped to fit a narrow viewport.
function Hud.parts(ctl, player)
    local s = ctl.summary
    if not s or not s.engaged then return nil end
    local opts = ctl.opts or {}
    local pursuing = #s.engaged
    if ctl.mode == "engaged" then
        local word = TACTIC_WORD[ctl.tactic] or tostring(ctl.tactic or "in control")
        -- The climb tactic has phases: getting to the rope or ladder, tying one, climbing.
        if ctl.tactic == "climb" then
            if ctl.tie then word = "tying an escape rope"
            elseif ctl.climb and ctl.climb.stage == "approach" then
                word = "heading for a " .. (ctl.climb.opt and ctl.climb.opt.kind or "rope")
            end
        end
        local parts = { "ZedWatch: " .. word }
        if ctl.moving and ctl.gait then parts[#parts + 1] = GAIT_WORD[ctl.gait] or ctl.gait end
        if pursuing > 0 then
            parts[#parts + 1] = string.format("%d pursuing, nearest %.1f tiles", pursuing, s.nearestEngaged or 0)
            if s.fastestClass then parts[#parts + 1] = Model.CLASS_NAME[s.fastestClass] end
        end
        -- Kills since ZedWatch last took control, not a running total.
        local kills = (ctl.fight.kills or 0) - (ctl.fight.killsAtEngage or 0)
        if kills > 0 then parts[#parts + 1] = kills .. " killed" end
        local hint = Hud.releaseHint(opts, player:getPlayerNum())
        if hint then parts[#parts + 1] = hint end
        return parts, { 0.55, 0.9, 1 }, hint ~= nil
    end
    if ctl.assist and pursuing > 0 then
        local behind = 0
        for _, z in ipairs(s.engaged) do
            if z.x and z.y and Hud.bearing(player, z.x, z.y) == "behind" then behind = behind + 1 end
        end
        local parts = { string.format("ZedWatch: %d pursuing, nearest %.1f tiles", pursuing, s.nearestEngaged or 0) }
        if behind > 0 then parts[#parts + 1] = behind .. " behind you" end
        if (s.coverage or 0) > 0.6 then parts[#parts + 1] = "nearly surrounded" end
        local a = ctl.advice
        if a and a.x and a.y then parts[#parts + 1] = "safest way: " .. Hud.bearing(player, a.x, a.y) end
        local danger = (s.level or 0) >= Threat.DANGER
        return parts, danger and { 1, 0.45, 0.35 } or { 1, 0.85, 0.4 }, false
    end
    return nil
end

-- Join parts, dropping details (never the headline or the release hint) until the text fits
-- `maxWidth`; as a last resort cut characters from the headline, so how to take control
-- back stays readable, and only then from the hint itself.
function Hud.fit(parts, keepLast, maxWidth, measure)
    local list = {}
    for i, p in ipairs(parts) do list[i] = p end
    local text = table.concat(list, " | ")
    while measure(text) > maxWidth and #list > (keepLast and 2 or 1) do
        table.remove(list, keepLast and #list - 1 or #list)
        text = table.concat(list, " | ")
    end
    if keepLast and #list == 2 and measure(text) > maxWidth then
        local head, hint = list[1], list[2]
        while #head > 4 and measure(head .. "... | " .. hint) > maxWidth do
            head = string.sub(head, 1, #head - 1)
        end
        text = head .. "... | " .. hint
    end
    while measure(text) > maxWidth and #text > 4 do
        text = string.sub(text, 1, #text - 4) .. "..."
    end
    return text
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

local function measure(text) return getTextManager():MeasureStringX(UIFont.Small, text) end

-- Fit the text to this player's viewport and centre the strip in it.
function Hud:layout(parts, keepLast, viewport)
    local font = UIFont.Small
    local maxText = math.max(40, viewport.width - 8 - 2 * Hud.PAD)
    self.text = Hud.fit(parts, keepLast, maxText, measure)
    local w = measure(self.text) + 2 * Hud.PAD
    local h = getTextManager():getFontHeight(font) + 4
    self.boxW, self.boxH = w, h
    self:setWidth(0)
    self:setHeight(0)
    self:setX(viewport.left + (viewport.width - w) / 2)
    self:setY(viewport.top + math.min(Hud.TOP, math.max(0, viewport.height - h)))
end

function Hud:render()
    if not self.text or not self.boxW then return end
    self:drawRect(0, 0, self.boxW, self.boxH, 0.5, 0, 0, 0)
    local c = self.color
    self:drawTextCentre(self.text, self.boxW / 2, 2, c[1], c[2], c[3], 1, UIFont.Small)
end

-- Called from the controller's player update: decide what to show, then show or hide.
function Hud.refresh(ctl, player)
    if not ctl or not player then return end
    local num = player:getPlayerNum()
    local hud = Hud.instances[num]
    local parts, color, keepLast
    if ctl.opts and ctl.opts.hud then
        local ok, p, c, k = pcall(Hud.parts, ctl, player)
        if ok then
            parts, color, keepLast = p, c, k
        elseif getTimestampMs() - (Hud.lastErrorT or 0) > 5000 then
            Hud.lastErrorT = getTimestampMs()
            print("[ZedWatch] status line error: " .. tostring(p))
        end
    end
    if not parts then
        if hud and hud:isVisible() then hud:setVisible(false) end
        return
    end
    if not hud then
        hud = Hud:new(num)
        hud:initialise()
        hud:addToUIManager()
        Hud.instances[num] = hud
    end
    hud.color = color
    -- Re-fit when the message or this player's viewport changes (resolution, split-screen).
    local key = table.concat(parts, " | ")
    local vp = { left = getPlayerScreenLeft(num), top = getPlayerScreenTop(num),
        width = getPlayerScreenWidth(num), height = getPlayerScreenHeight(num) }
    local last = hud.viewport
    if key ~= hud.key or not last or last.left ~= vp.left or last.top ~= vp.top
        or last.width ~= vp.width or last.height ~= vp.height then
        hud.key, hud.viewport = key, vp
        hud:layout(parts, keepLast, vp)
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
