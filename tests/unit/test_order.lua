local T = require "helper"
local Order = require "ZedWatch/Order"

-- Sorting that comes out the same on every Lua: equals keep the order they came in.

local function names(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v.name end
    return table.concat(out, " ")
end

T.case("equals keep the order they came in", function()
    -- Three at 2 and two at 1, given in this order: by distance, the two at 1 first as given, then the three as given.
    local list = { { d = 2, name = "a" }, { d = 1, name = "b" }, { d = 2, name = "c" }, { d = 2, name = "d" }, { d = 1, name = "e" } }
    Order.sort(list, function(x, y) return x.d < y.d end)
    T.eq(names(list), "b e a c d", "nearest first, equals as given")
end)

T.case("a list given the other way round sorts its equals the other way round", function()
    local list = { { d = 1, name = "e" }, { d = 2, name = "d" }, { d = 2, name = "c" }, { d = 1, name = "b" }, { d = 2, name = "a" } }
    Order.sort(list, function(x, y) return x.d < y.d end)
    T.eq(names(list), "e b d c a", "nearest first, equals as given")
end)

T.case("many equals stay in order", function()
    -- Long enough that table.sort's own partitioning would move equals about.
    local list = {}
    for i = 1, 60 do list[i] = { d = i % 3, name = tostring(i) } end
    Order.sort(list, function(x, y) return x.d < y.d end)
    for i = 2, #list do
        local a, b = list[i - 1], list[i]
        T.truthy(a.d < b.d or (a.d == b.d and tonumber(a.name) < tonumber(b.name)), "sorted at " .. i)
    end
end)

T.case("yielding while sorting a crowd preserves each run of equal entries", function()
    local entries = {}
    for i=1,113 do entries[i] = { key = i % 7, number = i } end
    local co = coroutine.create(function()
        return Order.sort(entries,function(a,b) return a.key < b.key end,coroutine.yield)
    end)
    local slices, result = 0
    repeat
        local ok
        ok, result = coroutine.resume(co)
        T.truthy(ok, tostring(result))
        slices = slices + 1
    until coroutine.status(co) == "dead"
    T.eq(result,entries)
    T.truthy(slices > 1)
    local at = 1
    for key=0,6 do
        for i=1,113 do
            if i % 7 == key then
                T.eq(entries[at].number,i)
                at = at + 1
            end
        end
    end
end)
