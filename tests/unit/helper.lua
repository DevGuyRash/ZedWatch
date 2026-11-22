-- Minimal assertions for Kahlua unit runs. Each passing case prints "ok <name>".
local T = {}

function T.case(name, fn)
    local ok, err = pcall(fn)
    if not ok then error("FAILED " .. name .. ": " .. tostring(err), 0) end
    print("ok " .. name)
end

function T.eq(actual, expected, what)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", what or "value", tostring(expected), tostring(actual)), 0)
    end
end

function T.near(actual, expected, eps, what)
    if math.abs(actual - expected) > (eps or 1e-3) then
        error(string.format("%s: expected %.4f, got %.4f", what or "value", expected, actual), 0)
    end
end

function T.truthy(v, what) if not v then error((what or "condition") .. " was false", 0) end end

-- Grid world double for the Planner. opts: blocked(x,y), cover(x,y), wall(x0,y0,x1,y1) -> bool
function T.world(opts)
    opts = opts or {}
    local w = {}
    function w:walkable(x, y) return not (opts.blocked and opts.blocked(x, y)) end
    function w:cover(x, y) return opts.cover and opts.cover(x, y) or 0 end
    function w:indoors() return false end
    function w:losClear(x0, y0, x1, y1) return not (opts.wall and opts.wall(x0, y0, x1, y1)) end
    return w
end

-- A zombie snapshot entry.
function T.zed(id, x, y, class, extra)
    local z = { id = id, x = x, y = y, z = 0, class = class, down = false }
    z.dist = math.sqrt(x * x + y * y)
    for k, v in pairs(extra or {}) do z[k] = v end
    return z
end

return T
