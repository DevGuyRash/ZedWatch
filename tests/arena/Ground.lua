-- ZedWatch arena ground: walls, fences, gates and trees for the arena's world, from a map drawn in text. Development
-- only (never shipped).
--
-- A map is rows of characters, a square each, with `@` where the survivor starts (on ground of the kind `start` names,
-- open ground if none). Every character names a kind of
-- ground: `#` cannot be walked on (a building), `T` is a tree's square, `g` a gate (open to whatever lies beside it),
-- anything else open ground of that name. What lies between two squares of different names is given by `edges`:
--   edges = { ["y."] = "wall" }   a tall fence between `y` and `.` squares: the survivor climbs it (GameFacts.vaults.wall),
--                                 zombies do not
--   edges = { ["y."] = 0.42 }     a low fence: the survivor vaults it in that many seconds, zombies climb over it
--   edges = { ["y."] = false }    a wall: nobody gets across
-- Pairs not named have nothing between them. Beyond the map all is open.
--
-- Ground.new(spec) -> ground: the planner's `world` (walkable, cover, losClear, indoors, step: Planner.lua, Route.lua),
-- and `ground.hook`, which the Sim world calls for where a zombie goes (Sim.step's w.ground): straight at the survivor
-- while nothing is between them, else the way round, square by square; over a low fence by the engine's own climb.

local Rules = require "ZedWatch/Rules"

local Ground = {}

local floor, sqrt = math.floor, math.sqrt

function Ground.new(spec)
    local rows, edges = spec.rows, spec.edges or {}
    local h, wd = #rows, 0
    local ox, oy = 0, 0
    for j, row in ipairs(rows) do
        if #row > wd then wd = #row end
        local i = row:find("@", 1, true)
        if i then ox, oy = i, j end
    end
    local g = { spec = spec }
    -- The character of the square at (x, y) (tiles from the survivor's start, whose square is (0, 0)).
    local function at(cx, cy)
        local row = rows[cy + oy]
        if not row then return "." end
        local c = row:sub(cx + ox, cx + ox)
        if c == "@" then return spec.start or "." end
        if c == "" or c == " " then return "." end
        return c
    end
    g.at = at
    -- What lies between two squares side by side: nil nothing, false a wall, "wall" a tall fence, a number a low one.
    local function byName(a, b)
        if a == b or a == "g" or b == "g" then return nil end
        local rule = edges[a .. b]
        if rule == nil then rule = edges[b .. a] end
        return rule
    end
    -- ... or, where the map draws its edges itself (`east` and `south`: a row of characters a row of squares, for the edge
    -- to the square east of each and south of it: '.' nothing, 'x' a wall, 'w' a tall fence, a digit a step that takes
    -- that many fifths of a second; a snapshot's, `zw-lab replay`), as it draws them.
    local function drawn(rowsOf, cx, cy)
        local row = rowsOf[cy + oy]
        local ch = row and row:sub(cx + ox, cx + ox) or ""
        if ch == "" or ch == "." then return nil end
        if ch == "x" then return false end
        if ch == "w" then return "wall" end
        return tonumber(ch) / 5
    end
    local function edge(x0, y0, x1, y1)
        if spec.east and y0 == y1 and math.abs(x1 - x0) == 1 then return drawn(spec.east, math.min(x0, x1), y0) end
        if spec.south and x0 == x1 and math.abs(y1 - y0) == 1 then return drawn(spec.south, x0, math.min(y0, y1)) end
        return byName(at(x0, y0), at(x1, y1))
    end
    function g:walkable(x, y) return at(floor(x), floor(y)) ~= "#" end
    function g:cover(x, y) return at(floor(x), floor(y)) == "T" and 1 or 0 end
    function g:indoors() return false end
    local daylight = { light = 1, room = false }
    function g:spotTile() return daylight end
    -- Arena geometry is fixed for a round.
    g.zombieRouteCache = {}
    local sight = {}
    function g:losClear(x0, y0, x1, y1)
        x0, y0, x1, y1 = floor(x0), floor(y0), floor(x1), floor(y1)
        local source, target = x0 .. "," .. y0, x1 .. "," .. y1
        local row = sight[source]
        if not row then row = {}; sight[source] = row end
        if row[target] ~= nil then return row[target] end
        local d = sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
        local n = math.max(1, math.ceil(d / 0.5))
        local clear = true
        for k = 0, n do
            if at(floor(x0 + 0.5 + (x1 - x0) * k / n), floor(y0 + 0.5 + (y1 - y0) * k / n)) == "#" then
                clear = false
                break
            end
        end
        row[target] = clear
        return clear
    end
    function g:step(x0, y0, x1, y1)
        local rule = edge(x0, y0, x1, y1)
        if rule == nil then return 0 end
        if rule == false then return nil end
        if rule == "wall" then return Rules.facts.vaults.wall, "wall" end
        -- (A number is a low fence's vault: a hop, as the game's world tells it.)
        return rule, "hop"
    end

    -- Can a zombie go from one square to the one beside it, and is a low fence in the way (which it climbs)?
    local function passes(ax, ay, bx, by)
        local a, b = at(ax, ay), at(bx, by)
        if a == "#" or b == "#" then return false end
        local rule = edge(ax, ay, bx, by)
        if rule == nil then return true, false end
        if type(rule) == "number" then return true, true end
        return false
    end
    -- Is the straight line between two points free for a zombie: no wall, no fence of either kind?
    local function open(x0, y0, x1, y1)
        local d = sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
        local n = math.max(1, math.ceil(d / 0.25))
        local cx, cy = floor(x0), floor(y0)
        for k = 1, n do
            local nx, ny = floor(x0 + (x1 - x0) * k / n), floor(y0 + (y1 - y0) * k / n)
            if nx ~= cx or ny ~= cy then
                -- (Across a corner: by either of the two squares beside it.)
                if nx ~= cx and ny ~= cy then
                    local a = passes(cx, cy, nx, cy) == true and select(2, passes(cx, cy, nx, cy)) == false
                        and passes(nx, cy, nx, ny) == true and select(2, passes(nx, cy, nx, ny)) == false
                    local b = passes(cx, cy, cx, ny) == true and select(2, passes(cx, cy, cx, ny)) == false
                        and passes(cx, ny, nx, ny) == true and select(2, passes(cx, ny, nx, ny)) == false
                    if not a and not b then return false end
                else
                    local ok, fence = passes(cx, cy, nx, ny)
                    if not ok or fence then return false end
                end
                cx, cy = nx, ny
            end
        end
        return true
    end

    function g:attackClear(x0, y0, x1, y1) return open(x0, y0, x1, y1) end

    -- The squares a zombie can get to the survivor from, each with the square before it on its way there: flooded from
    -- the survivor's square whenever it changes.
    local x0, y0, x1, y1 = 1 - ox - 3, 1 - oy - 3, wd - ox + 3, h - oy + 3
    local span = x1 - x0 + 1
    local toward, fromX, fromY = {}, nil, nil
    local function key(cx, cy) return (cy - y0) * span + (cx - x0) end
    local function flood(mx, my)
        toward = {}
        if mx < x0 or mx > x1 or my < y0 or my > y1 then return end
        local queue, head = { mx, my }, 1
        toward[key(mx, my)] = { mx, my }
        while head <= #queue do
            local cx, cy = queue[head], queue[head + 1]
            head = head + 2
            for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                local nx, ny = cx + o[1], cy + o[2]
                if nx >= x0 and nx <= x1 and ny >= y0 and ny <= y1 and not toward[key(nx, ny)] and passes(nx, ny, cx, cy) then
                    toward[key(nx, ny)] = { cx, cy }
                    queue[#queue + 1], queue[#queue + 2] = nx, ny
                end
            end
        end
    end
    function g.hook(z, mx, my, ux, uy)
        if open(z.x, z.y, mx, my) then return ux, uy, false end
        local sx, sy = floor(mx), floor(my)
        if sx ~= fromX or sy ~= fromY then
            flood(sx, sy)
            fromX, fromY = sx, sy
        end
        local cx, cy = floor(z.x), floor(z.y)
        if cx < x0 or cx > x1 or cy < y0 or cy > y1 then return ux, uy, false end
        local to = toward[key(cx, cy)]
        if not to or (to[1] == cx and to[2] == cy) then return 0, 0, true end
        local _, fence = passes(cx, cy, to[1], to[2])
        if fence and not z.fence and z.climb <= 0 then
            -- A low fence on its way: it comes up to it and climbs (Sim's own).
            z.fence = { kind = "fence", x = (cx + to[1]) / 2 + 0.5, y = (cy + to[2]) / 2 + 0.5, nx = cx - to[1], ny = cy - to[2] }
        end
        local tx, ty = to[1] + 0.5 - z.x, to[2] + 0.5 - z.y
        local l = sqrt(tx * tx + ty * ty)
        if l < 1e-6 then return 0, 0, true end
        return tx / l, ty / l, true
    end
    return g
end

return Ground
