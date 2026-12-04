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
            parts[#parts + 1] = Hud.doing(s) .. string.format(", nearest %.1f tiles", s.nearestEngaged or 0)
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
        local parts = { "ZedWatch: " .. Hud.doing(s) .. string.format(", nearest %.1f tiles", s.nearestEngaged or 0) }
        if behind > 0 then parts[#parts + 1] = behind .. " behind you" end
        if (s.coverage or 0) > 0.6 then parts[#parts + 1] = "nearly surrounded" end
        local a = ctl.advice
        if a and a.x and a.y then parts[#parts + 1] = "safest way: " .. Hud.bearing(player, a.x, a.y) end
        local danger = (s.level or 0) >= Threat.DANGER
        return parts, danger and { 1, 0.45, 0.35 } or { 1, 0.85, 0.4 }, false
    end
    return nil
end

-- What the zombies after the survivor are doing, most pressing first: "2 chasing, 1 coming to a noise, 1 searching".
local DOING = { { "attack", "attacking" }, { "chase", "chasing" }, { "closing", "closing in" }, { "noise", "coming to a noise" }, { "search", "searching" } }
function Hud.doing(s)
    local counts = {}
    for _, z in ipairs(s.engaged or {}) do
        local a = z.activity or "chase"
        counts[a] = (counts[a] or 0) + 1
    end
    local words = {}
    for _, d in ipairs(DOING) do
        if counts[d[1]] then words[#words + 1] = counts[d[1]] .. " " .. d[2] end
    end
    -- (One remembered as after the survivor but standing where it lost it is still counted: Threat's memory.)
    local others = #(s.engaged or {})
    for _, d in ipairs(DOING) do others = others - (counts[d[1]] or 0) end
    if others > 0 then words[#words + 1] = others .. " lost you" end
    return #words > 0 and table.concat(words, ", ") or "0 pursuing"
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
    local okRing, errRing = pcall(Hud.refreshRing, ctl, player)
    if not okRing and getTimestampMs() - (Hud.lastRingErrorT or 0) > 5000 then
        Hud.lastRingErrorT = getTimestampMs()
        print("[ZedWatch] threat ring error: " .. tostring(errRing))
    end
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
    local ring = Hud.rings[playerNum]
    if ring then
        ring:removeFromUIManager()
        Hud.rings[playerNum] = nil
    end
end

-- The threat ring: around the survivor on screen, one arrow for each way zombies are, pointing at them, whether they are on
-- screen or not. Its colour says what the most pressing of them is doing about the survivor (Threat.activity), its size
-- how soon the nearest could be at it, its brightness how near; a number beside it how many there are that way.
-- Idle ones are drawn faint, and only those near enough to see the survivor (Sense's sight radius): one that has not
-- noticed it is no threat yet, but where they stand is where a way out must not lead.

Hud.SECTORS = 16
Hud.rings = {}

-- What each activity is drawn as: its colour and how pressing it is (the most pressing of a way gives the arrow its colour).
-- Each also has a shape, so the ring reads without telling colours apart: a solid arrow for one coming at the survivor
-- (attacking, chasing, closing in), an outline for one searching where it lost it, a dotted arrow for one coming to a
-- noise, a small mark for one not after it.
Hud.ACTIVITY = {
    attack    = { rank = 6, shape = "solid",   color = { 1.0, 0.18, 0.18 } },
    chase     = { rank = 5, shape = "solid",   color = { 1.0, 0.55, 0.15 } },
    closing   = { rank = 5, shape = "solid",   color = { 1.0, 0.55, 0.15 } },
    noise     = { rank = 3, shape = "dotted",  color = { 0.72, 0.52, 1.0 } },
    search    = { rank = 2, shape = "outline", color = { 1.0, 0.9, 0.3 } },
    elsewhere = { rank = 1, shape = "mark",    color = { 0.6, 0.7, 0.85 } },
    idle      = { rank = 1, shape = "mark",    color = { 0.75, 0.75, 0.75 } },
}

-- The arrows for the zombies in `zeds` (entries with x, y, z, dist, activity, ttc), the survivor at `me`, `toScreen(x, y, z)`
-- giving a point's place on screen, `sight` how far an idle one may see the survivor. Each arrow: its angle on screen
-- (radians), its activity, its count, the nearest one's distance (tiles) and time to contact (s, when after the survivor).
function Hud.arrows(me, zeds, toScreen, sight)
    local px, py = toScreen(me.x, me.y, me.z)
    local ways = {}
    for _, z in ipairs(zeds) do
        local a = z.activity
        local look = Hud.ACTIVITY[a]
        local after = look and look.shape ~= "mark"
        if look and not z.down and (after or Threat.mightSee(z, me, sight)) then
            local sx, sy = toScreen(z.x, z.y, z.z or me.z)
            -- (0-based; Threat.sector wraps the angle itself, as the game's % keeps a negative number's sign.)
            local k = Threat.sector(sx - px, sy - py, Hud.SECTORS) - 1
            local w = ways[k]
            if not w then
                w = { sector = k, angle = k * 2 * math.pi / Hud.SECTORS, count = 0, others = 0, rank = 0, nearest = math.huge, ttc = math.huge }
                ways[k] = w
            end
            -- (The number counts those after the survivor; those not after it are only marked.)
            if after then w.count = w.count + 1 else w.others = w.others + 1 end
            if look.rank > w.rank then w.rank, w.activity = look.rank, a end
            if z.dist < w.nearest then w.nearest = z.dist end
            if after and (z.ttc or math.huge) < w.ttc then w.ttc = z.ttc end
        end
    end
    local out = {}
    for k = 0, Hud.SECTORS - 1 do
        if ways[k] then out[#out + 1] = ways[k] end
    end
    return out
end

local Ring = ISUIElement:derive("ZedWatchRing")

function Ring:new(playerNum)
    local o = ISUIElement.new(self, 0, 0, 0, 0)
    o.playerNum = playerNum
    o.arrows = {}
    return o
end

function Ring:instantiate()
    ISUIElement.instantiate(self)
    self.javaObject:setConsumeMouseEvents(false)
end
function Ring:onMouseDown() return false end
function Ring:onMouseUp() return false end
function Ring:onRightMouseDown() return false end
function Ring:onRightMouseUp() return false end
function Ring:onMouseMove() return false end
function Ring:onMouseWheel() return false end

-- A line as a thin quad, in the ring's own coordinates (drawLine2 draws in the screen's, wrong in a split screen's other
-- panes).
function Ring:edge(x1, y1, x2, y2, w, r, g, b, a)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1e-6 then return end
    local nx, ny = -dy / len * w / 2, dx / len * w / 2
    self:drawPolygon(nil, x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny, r, g, b, a)
end

-- Drawn every frame from the arrows the last think made, around where the survivor stands on screen now.
function Ring:render()
    local player = getSpecificPlayer(self.playerNum)
    if not player or #self.arrows == 0 then return end
    local cx = isoToScreenX(self.playerNum, player:getX(), player:getY(), player:getZ()) - self:getAbsoluteX()
    local cy = isoToScreenY(self.playerNum, player:getX(), player:getY(), player:getZ()) - self:getAbsoluteY()
    local unit = math.min(self.vw, self.vh) / 18
    local radius = unit * 3
    for _, w in ipairs(self.arrows) do
        local look = Hud.ACTIVITY[w.activity]
        local c = look.color
        -- (Nearer is brighter; one that could be at the survivor within a few seconds, bigger.)
        local alpha = look.shape == "mark" and 0.35 or math.max(0.45, math.min(0.95, 1.1 - w.nearest / 40))
        local size = unit * ((look.shape == "mark" and 0.35) or (w.ttc < 3 and 1.0) or (w.ttc < 8 and 0.8) or 0.6)
        local ux, uy = math.cos(w.angle), math.sin(w.angle)
        local vx, vy = -uy, ux
        -- (Kept inside this player's view: near its edge the ring is drawn closer in on that side.)
        local reach = radius
        local room = unit * 1.5 + size
        if ux > 1e-6 then reach = math.min(reach, (self.vw - room - cx) / ux) elseif ux < -1e-6 then reach = math.min(reach, (room - cx) / ux) end
        if uy > 1e-6 then reach = math.min(reach, (self.vh - room - cy) / uy) elseif uy < -1e-6 then reach = math.min(reach, (room - cy) / uy) end
        reach = math.max(unit, reach)
        local bx, by = cx + ux * reach, cy + uy * reach
        local tx, ty = bx + ux * size, by + uy * size
        local half = size * 0.55
        local lx1, ly1, rx1, ry1 = bx + vx * half, by + vy * half, bx - vx * half, by - vy * half
        if look.shape == "solid" then
            self:drawPolygon(nil, tx, ty, lx1, ly1, bx + ux * size * 0.25, by + uy * size * 0.25, rx1, ry1, c[1], c[2], c[3], alpha)
        elseif look.shape == "outline" then
            local thick = math.max(1.5, unit * 0.08)
            self:edge(tx, ty, lx1, ly1, thick, c[1], c[2], c[3], alpha)
            self:edge(lx1, ly1, rx1, ry1, thick, c[1], c[2], c[3], alpha)
            self:edge(rx1, ry1, tx, ty, thick, c[1], c[2], c[3], alpha)
        elseif look.shape == "dotted" then
            self:drawPolygon(nil, tx, ty, lx1, ly1, bx + ux * size * 0.25, by + uy * size * 0.25, rx1, ry1, c[1], c[2], c[3], alpha * 0.6)
            local d = unit * 0.15
            for k = 1, 3 do
                local px, py = bx - ux * (k * d * 2), by - uy * (k * d * 2)
                self:drawRect(px - d / 2, py - d / 2, d, d, alpha, c[1], c[2], c[3])
            end
        else
            self:drawRect(bx - size / 2, by - size / 2, size, size, alpha, c[1], c[2], c[3])
        end
        if w.count > 1 then
            local lx, ly = bx + ux * (size + unit * 0.5), by + uy * (size + unit * 0.5)
            self:drawTextCentre(tostring(w.count), lx, ly - 7, c[1], c[2], c[3], math.min(1, alpha + 0.1), UIFont.Small)
        end
    end
end

-- Called with the status line: keep this player's ring's arrows current, and show it while there is anything to show.
function Hud.refreshRing(ctl, player)
    local num = player:getPlayerNum()
    local ring = Hud.rings[num]
    local arrows = {}
    -- (Worked out once for each new look at the world, a think's, not every frame, whether there is a ring yet or not.)
    local shown = ctl.opts and ctl.opts.hud and ctl.opts.threatRing ~= false
    if ctl.ringSnap == ctl.snap and ctl.ringShown == shown then return end
    ctl.ringSnap, ctl.ringShown = ctl.snap, shown
    if ctl.opts and ctl.opts.hud and ctl.opts.threatRing ~= false and ctl.snap then
        local snap = ctl.snap
        local me = snap.me
        local sight = me.seeRadius and me.seeRadius.normal
        local ok, out = pcall(Hud.arrows, me, snap.zeds, function(x, y, z) return isoToScreenX(num, x, y, z), isoToScreenY(num, x, y, z) end, sight)
        if ok then arrows = out end
    end
    if #arrows == 0 then
        if ring then
            ring.arrows, ring.snap, ring.shown = arrows, ctl.snap, ctl.opts and ctl.opts.hud
            if ring:isVisible() then ring:setVisible(false) end
        end
        return
    end
    if not ring then
        ring = Ring:new(num)
        ring:initialise()
        ring:addToUIManager()
        ring:backMost()
        Hud.rings[num] = ring
    end
    local l, t, w, h = getPlayerScreenLeft(num), getPlayerScreenTop(num), getPlayerScreenWidth(num), getPlayerScreenHeight(num)
    ring:setX(l); ring:setY(t); ring:setWidth(0); ring:setHeight(0)
    ring.vw, ring.vh = w, h
    ring.arrows, ring.snap, ring.shown = arrows, ctl.snap, ctl.opts and ctl.opts.hud
    if not ring:isVisible() then ring:setVisible(true) end
end

return Hud
