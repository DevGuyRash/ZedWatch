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

-- The threat ring: around the survivor on screen, one crescent for each way zombies are, whether they are on screen or
-- not, the way shooters draw where harm comes from (an arc on a ring about the centre, pointing out at its source) and
-- stealth games draw who is onto you. Each crescent spans the zombies of its way and points at the nearest with a
-- chevron on its outer edge; its colour says what the most pressing of them is doing about the survivor
-- (Threat.activity), its thickness how soon the nearest could be at it, its brightness how near; a number beside it how
-- many there are that way. One about to reach the survivor pulses, and the edge of the screen on its side glows; a way
-- newly come under threat sends out a ping once. Idle ones are only a faint thin mark, and only those near enough to see
-- the survivor (Sense's sight radius) or that the survivor can see: one that has not noticed it is no threat yet, but
-- where they stand is where a way out must not lead. All of it is translucent, over the world rather than in front of it.

Hud.SECTORS = 12
Hud.rings = {}

-- What each activity is drawn as: its colour and how pressing it is (the most pressing of a way gives the crescent its
-- colour). Each also has a shape, so the ring reads without telling colours apart: a solid crescent for one coming at the
-- survivor (attacking, chasing, closing in), a hollow one for one searching where it lost it, a dashed one for one coming
-- to a noise, a faint mark for one not after it.
Hud.ACTIVITY = {
    attack    = { rank = 6, shape = "solid",   color = { 1.0, 0.18, 0.18 } },
    chase     = { rank = 5, shape = "solid",   color = { 1.0, 0.55, 0.15 } },
    closing   = { rank = 5, shape = "solid",   color = { 1.0, 0.55, 0.15 } },
    noise     = { rank = 3, shape = "dotted",  color = { 0.72, 0.52, 1.0 } },
    search    = { rank = 2, shape = "outline", color = { 1.0, 0.9, 0.3 } },
    elsewhere = { rank = 1, shape = "mark",    color = { 0.6, 0.7, 0.85 } },
    idle      = { rank = 1, shape = "mark",    color = { 0.75, 0.75, 0.75 } },
}

-- How the ring is drawn (geometry and look, not anything about zombies). It lies on the ground about the survivor's feet,
-- RADIUS tiles out, so it shows as the game's own ground rings do, an ellipse in the isometric view, keeps to the camera's
-- zoom and points along the world's own bearings. The core is this share of a band texture's height (tools/
-- hud_textures.py: 2 * CORE); an arc is laid in strips this many radians long, short enough that their chords read as a
-- curve; two ways' crescents keep this gap; a crescent is never narrower than this; and the most the ring covers the world
-- it is drawn over (it is translucent).
Hud.RADIUS = 1.8
Hud.CORE_SHARE = 0.4
Hud.STEP = math.rad(3)
Hud.GAP = math.rad(4)
Hud.MIN_SPAN = math.rad(16)
Hud.OPACITY = 0.85
-- (A ping widens for this long, in ms; one about to reach the survivor pulses this often a second; "about to" is within
-- this many seconds.)
Hud.PING_MS = 600
Hud.PULSE_HZ = 2
Hud.SOON = 3

-- Wrap an angle into [-pi, pi). (Never with %: the game's % keeps a negative number's sign.)
local function wrap(a)
    return a - 2 * math.pi * math.floor((a + math.pi) / (2 * math.pi))
end

-- The ways for the zombies in `zeds` (entries with x, y, z, dist, activity, ttc), the survivor at `me`, `sight` how far
-- an idle one may see the survivor, `toScreen(x, y, z)` (when given) where the game draws a point. Each way: its sector
-- and centre bearing in the world (radians, from +x toward +y), the spread of its zombies about that centre (lo, hi), the
-- bearing of its nearest one after the survivor (near; of its nearest one at all when none is), its activity, its count,
-- the nearest one's distance (tiles) and time to contact (s, when after the survivor). One on another floor is taken at
-- the bearing on the ground that the game draws it toward (a floor up shows higher on screen), so the ring points where
-- the player sees it.
function Hud.arrows(me, zeds, sight, toScreen)
    local ways = {}
    local p0x, p0y, exx, exy, eyx, eyy
    if toScreen then
        p0x, p0y = toScreen(me.x, me.y, me.z)
        local ax, ay = toScreen(me.x + 1, me.y, me.z)
        local bx, by = toScreen(me.x, me.y + 1, me.z)
        exx, exy, eyx, eyy = ax - p0x, ay - p0y, bx - p0x, by - p0y
    end
    for _, z in ipairs(zeds) do
        local a = z.activity
        local look = Hud.ACTIVITY[a]
        local after = look and look.shape ~= "mark"
        -- (Every one in the survivor's own sight is shown too, idle or not: a zombie the player can see and the ring does
        -- not show reads as one ZedWatch has missed.)
        if look and not z.down and (after or z.visible or Threat.mightSee(z, me, sight)) then
            local dx, dy = z.x - me.x, z.y - me.y
            local det = exx and (exx * eyy - exy * eyx) or 0
            if (z.z or me.z) ~= me.z and math.abs(det) > 1e-9 then
                -- (Where it shows on screen, as a step on this floor's ground: the screen step solved for the two ground axes.)
                local sx, sy = toScreen(z.x, z.y, z.z)
                sx, sy = sx - p0x, sy - p0y
                dx, dy = (sx * eyy - sy * eyx) / det, (exx * sy - exy * sx) / det
            end
            -- (0-based; Threat.sector wraps the angle itself, as the game's % keeps a negative number's sign.)
            local k = Threat.sector(dx, dy, Hud.SECTORS) - 1
            local w = ways[k]
            if not w then
                w = { sector = k, angle = k * 2 * math.pi / Hud.SECTORS, count = 0, others = 0, rank = 0, nearest = math.huge,
                    ttc = math.huge, lo = math.huge, hi = -math.huge }
                ways[k] = w
            end
            local ang = math.atan2(dy, dx)
            local off = wrap(ang - w.angle)
            if off < w.lo then w.lo = off end
            if off > w.hi then w.hi = off end
            -- (The number counts those after the survivor; those not after it are only marked.)
            if after then w.count = w.count + 1 else w.others = w.others + 1 end
            if look.rank > w.rank then w.rank, w.activity = look.rank, a end
            if z.dist < w.nearest then w.nearest = z.dist end
            -- (The chevron points at the nearest one after the survivor, or at the nearest one when none of the way is.)
            local key = after and z.dist or z.dist + 1e6
            if key < (w.nearKey or math.huge) then w.nearKey, w.near = key, ang end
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
    o.pings = {}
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

-- The ring's textures (media/textures/ZedWatch, made by tools/hud_textures.py, the chevron drawn for it), loaded once.
local textures = {}
local function texture(name)
    local t = textures[name]
    if t == nil then
        t = getTexture("media/textures/ZedWatch/" .. name .. ".png") or false
        textures[name] = t
    end
    return t or nil
end

-- A texture on the quad TL, TR, BR, BL (in the ring's own coordinates: drawLine2 and the like draw in the screen's,
-- wrong in a split screen's other panes), tinted c at alpha a.
function Ring:quad(t, x1, y1, x2, y2, x3, y3, x4, y4, c, a)
    self:drawPolygon(t, x1, y1, x2, y2, x3, y3, x4, y4, c[1], c[2], c[3], a)
end

-- A crescent on the ground about (wx, wy), `r` tiles out, from bearing a0 to a1, its band `height` tiles across (glow
-- included), in `shape`'s textures: strips of the band along the arc (every other one for a dashed shape), closed by a
-- half-disc cap at each end. `at(x, y)` places a point of the ground on the ring's own coordinates.
function Ring:arc(at, wx, wy, r, a0, a1, height, shape, c, a)
    local hollow = shape == "outline"
    local band, cap = texture(hollow and "outline" or "band"), texture(hollow and "outline_cap" or "cap")
    if not band then return end
    local ro, ri = r + height / 2, r - height / 2
    local n = math.max(1, math.ceil((a1 - a0) / Hud.STEP))
    local step = (a1 - a0) / n
    for i = 0, n - 1 do
        if shape ~= "dotted" or i % 2 == 0 then
            local t0, t1 = a0 + i * step, a0 + (i + 1) * step
            local c0, s0, c1, s1 = math.cos(t0), math.sin(t0), math.cos(t1), math.sin(t1)
            local x1, y1 = at(wx + c0 * ro, wy + s0 * ro)
            local x2, y2 = at(wx + c1 * ro, wy + s1 * ro)
            local x3, y3 = at(wx + c1 * ri, wy + s1 * ri)
            local x4, y4 = at(wx + c0 * ri, wy + s0 * ri)
            self:quad(band, x1, y1, x2, y2, x3, y3, x4, y4, c, a)
        end
    end
    if cap and shape ~= "dotted" then
        local half = height / 2
        for e = 0, 1 do
            local t, out = e == 0 and a0 or a1, e == 0 and -1 or 1
            local ct, st = math.cos(t), math.sin(t)
            -- (Onward along the arc's tangent past its end, the way the cap's half-disc faces.)
            local tx, ty = -st * out * half, ct * out * half
            local ox, oy, ix, iy = wx + ct * ro, wy + st * ro, wx + ct * ri, wy + st * ri
            local x1, y1 = at(ox, oy)
            local x2, y2 = at(ox + tx, oy + ty)
            local x3, y3 = at(ix + tx, iy + ty)
            local x4, y4 = at(ix, iy)
            self:quad(cap, x1, y1, x2, y2, x3, y3, x4, y4, c, a)
        end
    end
end

-- A square texture of side s centred on (x, y), its top turned to point along (ux, uy).
function Ring:pointed(t, x, y, s, ux, uy, c, a)
    local rx, ry = -uy * s / 2, ux * s / 2
    local fx, fy = ux * s / 2, uy * s / 2
    self:quad(t, x - rx + fx, y - ry + fy, x + rx + fx, y + ry + fy, x + rx - fx, y + ry - fy, x - rx - fx, y - ry - fy, c, a)
end

-- The glow along the edge of the view where the ray from (cx, cy) along (ux, uy) leaves it: the texture's bottom on the
-- edge, its top inward.
function Ring:edgeGlow(cx, cy, ux, uy, unit, c, a)
    local t = texture("edge")
    if not t then return end
    local vw, vh = self.vw, self.vh
    local reach = math.huge
    if ux > 1e-6 then reach = math.min(reach, (vw - cx) / ux) elseif ux < -1e-6 then reach = math.min(reach, -cx / ux) end
    if uy > 1e-6 then reach = math.min(reach, (vh - cy) / uy) elseif uy < -1e-6 then reach = math.min(reach, -cy / uy) end
    local hx, hy = cx + ux * reach, cy + uy * reach
    local len, depth = math.min(vw, vh) * 0.5, unit * 1.6
    local function along(v, room) return math.max(len / 2, math.min(room - len / 2, v)) end
    if hx >= vw - 1 then
        hy = along(hy, vh)
        self:quad(t, vw - depth, hy - len / 2, vw - depth, hy + len / 2, vw, hy + len / 2, vw, hy - len / 2, c, a)
    elseif hx <= 1 then
        hy = along(hy, vh)
        self:quad(t, depth, hy + len / 2, depth, hy - len / 2, 0, hy - len / 2, 0, hy + len / 2, c, a)
    elseif hy <= 1 then
        hx = along(hx, vw)
        self:quad(t, hx - len / 2, depth, hx + len / 2, depth, hx + len / 2, 0, hx - len / 2, 0, c, a)
    else
        hx = along(hx, vw)
        self:quad(t, hx - len / 2, vh - depth, hx + len / 2, vh - depth, hx + len / 2, vh, hx - len / 2, vh, c, a)
    end
end

-- Text with a dark outline under it, readable over night and day alike.
function Ring:label(text, x, y, c, a)
    local h = getTextManager():getFontHeight(UIFont.Medium)
    for _, o in ipairs({ { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { -1, -1 }, { 1, 1 } }) do
        self:drawTextCentre(text, x + o[1], y + o[2] - h / 2, 0, 0, 0, a * 0.85, UIFont.Medium)
    end
    self:drawTextCentre(text, x, y - h / 2, c[1], c[2], c[3], a, UIFont.Medium)
end

-- Drawn every frame from the ways the last think made, on the ground about where the survivor stands now.
function Ring:render()
    local num = self.playerNum
    local player = getSpecificPlayer(num)
    if not player or #self.arrows == 0 then return end
    local now = getTimestampMs()
    local px, py, pz = player:getX(), player:getY(), player:getZ()
    local ax, ay = self:getAbsoluteX(), self:getAbsoluteY()
    local function at(x, y) return isoToScreenX(num, x, y, pz) - ax, isoToScreenY(num, x, y, pz) - ay end
    local cx, cy = at(px, py)
    -- (A tile's width on screen now, for what is sized on screen: the chevron, the ping, the edge's glow.)
    local ex, ey = at(px + 1, py)
    local tile = math.sqrt((ex - cx) ^ 2 + (ey - cy) ^ 2)
    local function toward(x, y)
        local dx, dy = x - cx, y - cy
        local d = math.sqrt(dx * dx + dy * dy)
        if d < 1e-6 then return 0, -1 end
        return dx / d, dy / d
    end
    local pulse = 0.5 + 0.5 * math.sin(now / 1000 * 2 * math.pi * Hud.PULSE_HZ)
    -- (Kept inside this player's pane, as split screen draws every pane's HUD in one pass with no clipping: where the
    -- ring's outermost reach, its count labels, would leave the view, the whole ring is drawn smaller.)
    local r, reach, fit = Hud.RADIUS, Hud.RADIUS + 1.1, 1
    for k = 0, 11 do
        local b = k * math.pi / 6
        local x, y = at(px + math.cos(b) * reach, py + math.sin(b) * reach)
        local dx, dy = x - cx, y - cy
        if x > self.vw and dx > 0 then fit = math.min(fit, (self.vw - cx) / dx) end
        if x < 0 and dx < 0 then fit = math.min(fit, -cx / dx) end
        if y > self.vh and dy > 0 then fit = math.min(fit, (self.vh - cy) / dy) end
        if y < 0 and dy < 0 then fit = math.min(fit, -cy / dy) end
    end
    if fit < 1 then r = math.max(0, reach * fit - 1.1) end
    local urgent
    for _, w in ipairs(self.arrows) do
        local look = Hud.ACTIVITY[w.activity]
        local c = look.color
        local mark = look.shape == "mark"
        -- (Nearer is brighter; one about to be at the survivor thicker, and pulsing.)
        local alpha = Hud.OPACITY * (mark and 0.5 or math.max(0.55, math.min(1, 1.15 - w.nearest / 40)))
        local soon = not mark and (w.activity == "attack" or w.ttc < Hud.SOON)
        if soon then
            alpha = alpha * (0.7 + 0.3 * pulse)
            if not urgent or w.rank > urgent.rank or (w.rank == urgent.rank and w.ttc < urgent.ttc) then urgent = w end
        end
        local core = (mark and 0.08) or (w.ttc < Hud.SOON and 0.22) or (w.ttc < 8 and 0.17) or 0.13
        local height = core / Hud.CORE_SHARE
        -- (The spread of its zombies, kept to its own sector less the gap, never narrower than MIN_SPAN.)
        local half = math.pi / Hud.SECTORS - Hud.GAP / 2
        local lo, hi = math.max(-half, w.lo - Hud.MIN_SPAN / 4), math.min(half, w.hi + Hud.MIN_SPAN / 4)
        if hi - lo < Hud.MIN_SPAN then
            local mid = (lo + hi) / 2
            lo, hi = math.max(-half, mid - Hud.MIN_SPAN / 2), math.min(half, mid + Hud.MIN_SPAN / 2)
        end
        self:arc(at, px, py, r, w.angle + lo, w.angle + hi, height, look.shape, c, alpha)
        if not mark then
            local chevron = texture("chevron")
            local b = w.near or w.angle
            local size = (0.38 + core * 1.6) * tile
            local out = r + height * 0.35 + 0.12
            local hx, hy = at(px + math.cos(b) * out, py + math.sin(b) * out)
            local ux, uy = toward(hx, hy)
            if chevron then self:pointed(chevron, hx + ux * size * 0.3, hy + uy * size * 0.3, size, ux, uy, c, alpha) end
            if w.count > 1 then
                local lx, ly = at(px + math.cos(w.angle) * (out + 0.55), py + math.sin(w.angle) * (out + 0.55))
                self:label(tostring(w.count), lx, ly, c, math.min(Hud.OPACITY, alpha + 0.15))
            end
        end
    end
    if urgent then
        local b = urgent.near or urgent.angle
        local ux, uy = toward(at(px + math.cos(b), py + math.sin(b)))
        self:edgeGlow(cx, cy, ux, uy, tile, Hud.ACTIVITY[urgent.activity].color, Hud.OPACITY * (0.35 + 0.35 * pulse))
    end
    -- (A ping where a way has newly come under threat: a ring widening on the ground's ring and fading as it goes.)
    local ping, kept = texture("ping"), {}
    for _, p in ipairs(self.pings) do
        local age = now - p.start
        if age < Hud.PING_MS then
            kept[#kept + 1] = p
            if ping then
                local t = age / Hud.PING_MS
                local x, y = at(px + math.cos(p.angle) * r, py + math.sin(p.angle) * r)
                self:pointed(ping, x, y, tile * (0.4 + 1.4 * t), 0, -1, p.color, Hud.OPACITY * 0.8 * (1 - t))
            end
        end
    end
    self.pings = kept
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
        local ok, out = pcall(Hud.arrows, me, snap.zeds, sight, function(x, y, z) return isoToScreenX(num, x, y, z), isoToScreenY(num, x, y, z) end)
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
    -- (A ping for each way newly come under threat: one coming at the survivor where none was, or none as pressing.)
    local before = {}
    for _, w in ipairs(ring.arrows or {}) do before[w.sector] = w.rank end
    for _, w in ipairs(arrows) do
        local look = Hud.ACTIVITY[w.activity]
        if look.shape ~= "mark" and w.rank > (before[w.sector] or 0) and w.rank >= Hud.ACTIVITY.chase.rank then
            ring.pings[#ring.pings + 1] = { angle = w.near or w.angle, start = getTimestampMs(), color = look.color }
        end
    end
    ring.arrows, ring.snap, ring.shown = arrows, ctl.snap, ctl.opts and ctl.opts.hud
    if not ring:isVisible() then ring:setVisible(true) end
end

return Hud
