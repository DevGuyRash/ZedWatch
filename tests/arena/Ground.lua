-- Arena floor plans. Each row is aligned with the ground floor's @ origin. Use # for a solid cell,
-- i for an indoor square, T for a tree and space for a hole on upper floors. Missing ground-floor
-- squares are open. Edges between tile names can be solid (false), tall fences ("wall"), or low
-- fences (vault seconds). Replay maps may also draw edges directly in east/south rows.
-- Doors name the two adjoining tiles (a and b: {x, y, floor}), and their starting health/open/locked
-- state. Stairs start at {x, y, floor, "N" or "W"} and lead three squares to a landing one floor up.
local Rules = require "ZedWatch/Rules"

local Ground = {}
local floor, abs, sqrt = math.floor, math.abs, math.sqrt
local sides = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local function key(x, y, z) return x .. "," .. y .. "," .. z end
local function edgeKey(x, y, z, nx, ny)
    return key(math.min(x, nx), math.min(y, ny), z) .. (x == nx and "s" or "e")
end

function Ground.new(spec, R, lore, rng)
    R, lore = R or Rules.doom, lore or {}
    local facts = Rules.facts
    local rows, edges = spec.rows, spec.edges or {}
    local ox, oy, width, height = 0, 0, 0, #rows
    local floors = { [0] = rows }
    for z, r in pairs(spec.floors or {}) do floors[z] = r end
    for y, row in ipairs(rows) do
        local x = row:find("@", 1, true)
        if x then ox, oy = x, y end
    end
    for _, level in pairs(floors) do
        height = math.max(height, #level)
        for _, row in ipairs(level) do width = math.max(width, #row) end
    end
    local x0, y0, x1, y1 = 1 - ox - 3, 1 - oy - 3, width - ox + 3, height - oy + 3
    local g = { spec = spec, doors = {} }
    local doors, stairs, landings = {}, {}, {}
    local revision = 0
    for _, d in ipairs(spec.doors or {}) do
        local a, b = d.a, d.b
        local door = { a = a, b = b, z = a[3] or 0, health = d.health or facts.formulas["IsoDoor.initialHealth"][1],
            open = d.open or false, locked = d.locked or false }
        doors[edgeKey(a[1], a[2], door.z, b[1], b[2])] = door
        g.doors[#g.doors + 1] = door
    end
    local rise = facts.formulas["IsoGridSquare.getApparentZ"]
    local levels = { rise[8], rise[4], rise[2], 1 }
    for _, s in ipairs(spec.stairs or {}) do
        local x, y, z, dir = s[1], s[2], s[3], s[4]
        local dx, dy = dir == "W" and -1 or 0, dir == "N" and -1 or 0
        for i = 1, #levels - 1 do
            local ax, ay = x + dx * (i - 1), y + dy * (i - 1)
            stairs[key(ax, ay, z)] = { dx = dx, dy = dy, i = i, landing = i == #levels - 1 }
        end
        local lx, ly = x + dx * (#levels - 1), y + dy * (#levels - 1)
        landings[key(lx, ly, z + 1)] = { lx - dx, ly - dy, z }
    end
    local function at(x, y, z)
        local level = floors[z]
        local col = x + ox
        local row = level and level[y + oy]
        local c = row and col > 0 and row:sub(col, col) or ""
        if c == "@" then return spec.start or "." end
        if c == "" or c == " " then return z == 0 and "." or "#" end
        return c
    end
    function g:walkable(x, y, z) return at(floor(x), floor(y), z or 0) ~= "#" end
    function g:cover(x, y, z) return at(floor(x), floor(y), z or 0) == "T" and 1 or 0 end
    function g:indoors(x, y, z) return at(floor(x), floor(y), z or 0) == "i" end

    local function drawn(rowsOf, x, y)
        local row, col = rowsOf[y + oy], x + ox
        local ch = row and col > 0 and row:sub(col, col) or ""
        if ch == "" or ch == "." then return nil end
        if ch == "x" then return false end
        if ch == "w" then return "wall" end
        return tonumber(ch) / 5
    end

    local function edge(x, y, z, nx, ny, nz)
        if not g:walkable(nx, ny, nz) or not g:walkable(x, y, z) then return false end
        local stair = spec.stairs and stairs[key(x, y, z)]
        local nextStair = spec.stairs and stairs[key(nx, ny, nz)]
        if stair and stair.landing and nx - x == stair.dx and ny - y == stair.dy then return nz == z + 1 end
        if nextStair and nextStair.landing and x - nx == nextStair.dx and y - ny == nextStair.dy then return z == nz + 1 end
        if z ~= nz then return false end
        if stair and ((nx - x) * stair.dy ~= 0 or (ny - y) * stair.dx ~= 0) then return false end
        if nextStair and ((nx - x) * nextStair.dy ~= 0 or (ny - y) * nextStair.dx ~= 0) then return false end
        if spec.doors then
            local door = doors[edgeKey(x, y, z, nx, ny)]
            if door then return (door.open or door.health <= 0) and true or door end
        end
        if z == 0 then
            if spec.east and y == ny then return drawn(spec.east, math.min(x, nx), y) end
            if spec.south and x == nx then return drawn(spec.south, x, math.min(y, ny)) end
        end
        local a, b = at(x, y, z), at(nx, ny, z)
        if a == b or a == "g" or b == "g" then return nil end
        local rule = edges[a .. b]
        if rule == nil then rule = edges[b .. a] end
        return rule
    end

    function g:step(x, y, nx, ny, z)
        z = z or 0
        local rule = edge(x, y, z, nx, ny, z)
        if rule == false then return nil end
        if rule == "wall" then return facts.vaults.wall, "wall" end
        if type(rule) == "number" then return rule, "hop" end
        if type(rule) == "table" then
            local p = self.player
            if rule.locked and not (p and self:indoors(p.x, p.y, p.z) or not p and self:indoors(x, y, z)) then return nil end
            return Rules.doorStep, "door"
        end
        return 0
    end

    local function open(rule) return rule == nil or rule == true end
    local function between(x, y, tx, ty, z, tz, allows)
        if z ~= tz and abs(x - tx) + abs(y - ty) > 1 then return false end
        local n = math.max(1, math.ceil(math.max(abs(tx - x), abs(ty - y)) / 0.25))
        local cx, cy, cz = floor(x), floor(y), z
        local fx, fy = floor(tx), floor(ty)
        for i = 1, n do
            local nx, ny = floor(x + (tx - x) * i / n), floor(y + (ty - y) * i / n)
            if nx ~= cx or ny ~= cy then
                local nz = nx == fx and ny == fy and tz or cz
                if nx ~= cx and ny ~= cy then
                    if not (allows(edge(cx, cy, cz, nx, cy, cz)) and allows(edge(nx, cy, cz, nx, ny, nz))
                        and allows(edge(cx, cy, cz, cx, ny, cz)) and allows(edge(cx, ny, cz, nx, ny, nz))) then return false end
                elseif not allows(edge(cx, cy, cz, nx, ny, nz), cx, cy, cz) then return false end
                cx, cy, cz = nx, ny, nz
            end
        end
        return cz == tz and g:walkable(tx, ty, tz)
    end
    local function transparent(rule) return open(rule) or type(rule) == "number" or rule == "wall" end
    function g:losClear(x, y, tx, ty, z, tz)
        z = z or 0
        return between(x, y, tx, ty, z, tz or z, transparent)
    end
    function g:spotTile(x, y, z) return { light = 1, indoors = self:indoors(x, y, z) } end
    function g:fits(actor, x, y) return between(actor.x, actor.y, x, y, actor.z, actor.z, open) end
    function g:unblocked(a, b) return between(a.x, a.y, b.x, b.y, a.z, b.z, open) end

    function g:place(actor)
        local x, y, z = floor(actor.x), floor(actor.y), actor.z
        local stair = spec.stairs and stairs[key(x, y, z)]
        if stair then
            local along = 1 - (stair.dx ~= 0 and actor.x - x or actor.y - y)
            actor.height = z + levels[stair.i] + along * (levels[stair.i + 1] - levels[stair.i])
        else
            actor.height = z
        end
    end

    function g:move(actor, x, y, player)
        local z, nz = actor.z, actor.z
        local ax, ay, bx, by = floor(actor.x), floor(actor.y), floor(x), floor(y)
        if spec.stairs and (ax ~= bx or ay ~= by) then
            local stair, landing = stairs[key(ax, ay, z)], landings[key(ax, ay, z)]
            if stair and stair.landing and bx - ax == stair.dx and by - ay == stair.dy then nz = z + 1 end
            if landing and bx == landing[1] and by == landing[2] then nz = landing[3] end
        end
        local opened
        local function pass(rule, sx, sy, sz)
            if open(rule) then return true end
            if player and type(rule) == "table" and (not rule.locked or self:indoors(sx, sy, sz)) then
                opened = opened or {}
                opened[#opened + 1] = rule
                return true
            end
            return false
        end
        if not between(actor.x, actor.y, x, y, z, nz, player and pass or open) then return false end
        if opened then
            for _, door in ipairs(opened) do door.open, door.locked = true, false end
            revision = revision + 1
        end
        actor.x, actor.y, actor.z = x, y, nz
        self:place(actor)
        return true
    end

    function g:contact(me, z, x, y)
        if abs((me.height or me.z) - (z.height or z.z)) >= facts.formulas["IsoZombie.getShouldAttack"][1] then return false end
        return between(x or me.x, y or me.y, z.x, z.y, me.z, z.z, open)
    end

    local function neighbors(x, y, z, visit)
        local stair, landing = stairs[key(x, y, z)], landings[key(x, y, z)]
        for _, o in ipairs(sides) do
            local nx, ny, nz = x + o[1], y + o[2], z
            if stair and stair.landing and o[1] == stair.dx and o[2] == stair.dy then nz = z + 1 end
            if landing and nx == landing[1] and ny == landing[2] then nz = landing[3] end
            visit(nx, ny, nz, edge(x, y, z, nx, ny, nz))
        end
    end

    function g:melee(me, z)
        local threshold = facts.formulas["IsoGameCharacter.isMeleeAttackRange"][1]
        return abs((me.height or me.z) - (z.height or z.z)) < threshold
            and between(me.x, me.y, z.x, z.y, me.z, z.z, open)
    end

    -- Reverse routes to the survivor. Try a route through open terrain before routing to a
    -- door that calls for thumping. Recompute when the destination or a door changes.
    local walking, breaking, dest
    local function insideBounds(x, y) return x >= x0 and x <= x1 and y >= y0 and y <= y1 end
    local function flood(x, y, z, allowDoors)
        local start = { x, y, z, distance = 0 }
        local toward, queue = { [key(x, y, z)] = start }, { start }
        local head = 1
        while head <= #queue do
            local here = queue[head]
            head = head + 1
            neighbors(here[1], here[2], here[3], function(nx, ny, nz, rule)
                if insideBounds(nx, ny) and (open(rule) or type(rule) == "number" or allowDoors and type(rule) == "table") then
                    local k = key(nx, ny, nz)
                    if not toward[k] then
                        toward[k] = here
                        queue[#queue + 1] = { nx, ny, nz, distance = here.distance + 1 }
                    end
                end
            end)
        end
        return toward
    end
    local function nextSquare(z, me)
        local mx, my = floor(me.x), floor(me.y)
        local k = key(mx, my, me.z) .. ":" .. revision
        if k ~= dest then
            dest, walking, breaking = k, flood(mx, my, me.z, false), nil
        end
        local zx, zy = floor(z.x), floor(z.y)
        local from = key(zx, zy, z.z)
        local next = walking[from]
        if not next and #g.doors > 0 then
            breaking = breaking or flood(mx, my, me.z, true)
            next = breaking[from]
        end
        return next
    end

    function g:pathLength(z, me)
        local next = nextSquare(z, me)
        return next and next.distance + sqrt((next[1] + 0.5 - z.x)^2 + (next[2] + 0.5 - z.y)^2) or nil
    end

    local clips = {}
    for name in pairs(facts.thumps) do clips[#clips + 1] = name end
    table.sort(clips, function(a, b)
        local ac, bc = facts.thumps[a], facts.thumps[b]
        local at, bt = ac.seconds / ac.hits, bc.seconds / bc.hits
        if at == bt then return a < b end
        return at < bt
    end)
    local neighborhood = facts.formulas["IsoMovingObject.lambda$getSurroundingThumpers$0"][1]
    local function thumping(w, z, door, t)
        if not z.thump or z.thump.door ~= door then
            local clip = R.name == "doom" and clips[1] or R.name == "happy" and clips[#clips]
                or clips[rng and math.floor(rng() * #clips) + 1 or math.ceil(#clips / 2)]
            z.thump = { door = door, clip = facts.thumps[clip], cycle = w.t, event = 1 }
        end
        local hit = z.thump
        while hit.cycle + hit.clip.events[hit.event] <= t and not door.open and door.health > 0 do
            local at = hit.cycle + hit.clip.events[hit.event]
            if Rules.zombieOpensDoor(lore, door.locked, g:indoors(z.x, z.y, z.z)) then
                door.open, door.locked = true, false
            else
                local count = 0
                for _, other in ipairs(w.zs) do
                    -- getSurroundingThumpers counts nearby zombies, including the thumper and
                    -- zombies whose own animation is not thumping. The engine's test uses XY.
                    if not other.dead and (other.x - z.x)^2 + (other.y - z.y)^2 < neighborhood^2 then count = count + 1 end
                end
                door.health = math.max(0, door.health - Rules.doorBlow(count, lore, R))
                door.thumps = (door.thumps or 0) + 1
            end
            hit.event = hit.event + 1
            if hit.event > #hit.clip.events then hit.event, hit.cycle = 1, hit.cycle + hit.clip.seconds end
            if door.open or door.health <= 0 then
                door.breachedAt = at
                revision = revision + 1
            end
        end
    end

    function g:steer(w, z, ux, uy, t)
        local me = w.me
        if me.z == z.z and self:fits(z, me.x, me.y) then
            z.thump = nil
            local apart = abs((me.height or me.z) - (z.height or z.z))
            return ux, uy, apart >= facts.formulas["IsoZombie.getShouldAttack"][1]
        end
        local cx, cy = floor(z.x), floor(z.y)
        local next = nextSquare(z, me)
        if not next then
            z.thump = nil
            -- Off-map arrivals can approach the finite map. Movement still checks all edges.
            if z.z == me.z and not insideBounds(cx, cy) then return ux, uy, true end
            return 0, 0, true
        end
        local nx, ny, nz = next[1], next[2], next[3]
        if nx == cx and ny == cy and nz == z.z then z.thump = nil; return 0, 0, true end
        local rule = edge(cx, cy, z.z, nx, ny, nz)
        local tx, ty = nx + 0.5, ny + 0.5
        if type(rule) == "number" and not z.fence and z.climb <= 0 then
            z.fence = { kind = "fence", x = (cx + nx) / 2 + 0.5, y = (cy + ny) / 2 + 0.5, nx = cx - nx, ny = cy - ny }
        end
        if type(rule) == "table" then
            local d = Rules.engine.zombieGap / 2
            tx, ty = (cx + nx) / 2 + 0.5 + (cx - nx) * d, (cy + ny) / 2 + 0.5 + (cy - ny) * d
            local dx, dy = tx - z.x, ty - z.y
            if dx * dx + dy * dy <= (z.speed * (t - w.t))^2 then
                z.x, z.y = tx, ty
                thumping(w, z, rule, t)
                return 0, 0, true
            end
        end
        z.thump = nil
        local dx, dy = tx - z.x, ty - z.y
        local length = sqrt(dx * dx + dy * dy)
        if length < 1e-6 then return 0, 0, true end
        return dx / length, dy / length, true
    end

    function g:shutIn(me)
        if #self.doors == 0 or not self:indoors(me.x, me.y, me.z) then return nil end
        local dest = { floor(me.x), floor(me.y), me.z }
        local queue, seen, entries, met = {dest}, { [key(dest[1], dest[2], dest[3])] = true }, {}, {}
        local head = 1
        local leaky = false
        local floorZ = me.z
        while queue[head] and not leaky do
            local x, y, z = queue[head][1], queue[head][2], queue[head][3]
            head = head + 1
            if not self:indoors(x, y, z) or stairs[key(x, y, z)] or stairs[key(x, y, z - 1)] or landings[key(x, y, z)] then return nil end
            neighbors(x, y, z, function(nx, ny, nz, rule)
                local at = key(nx, ny, nz)
                if open(rule) and not seen[at] then
                    seen[at] = true
                    if not self:indoors(nx, ny, nz) then leaky = true else queue[#queue + 1] = {nx, ny, nz} end
                elseif type(rule) == "table" and not met[rule] then
                    met[rule] = true
                    entries[#entries + 1] = { kind = "door", x = x + 0.5, y = y + 0.5, outX = nx + 0.5, outY = ny + 0.5,
                        health = rule.health, locked = rule.locked }
                end
            end)
        end
        if leaky or #entries == 0 then return nil end
        return { entries = entries, lore = lore, inside = function(x, y) return seen[key(floor(x), floor(y), floorZ)] == true end }
    end

    return g
end

return Ground
