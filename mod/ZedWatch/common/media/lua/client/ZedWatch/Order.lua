-- ZedWatch order: sorting that comes out the same on every Lua. Pure Lua: no game API.
-- table.sort is not stable, and each runtime orders equals its own way (the game's interpreter one way, LuaJIT
-- another), so a choice among equals would depend on where it runs; here equals keep the order they came in.

local Order = {}

-- Sort `list` in place by `less`, equals in the order they came in.
local function stableSort(list, less)
    local at = {}
    for i, v in ipairs(list) do at[v] = i end
    table.sort(list, function(a, b)
        if less(a, b) then return true end
        if less(b, a) then return false end
        return at[a] < at[b]
    end)
    return list
end

-- Merge in Lua when the caller needs to yield. Each merge takes equal items
-- from the left run first, preserving their original order.
function Order.sort(list, less, pause)
    local n = #list
    if not pause or n <= 16 then return stableSort(list, less) end

    local source, dest, width = list, {}, 1
    while width < n do
        for start = 1, n, width * 2 do
            local mid = math.min(start + width, n + 1)
            local stop = math.min(start + width * 2, n + 1)
            local i, j = start, mid
            for k = start, stop - 1 do
                if k % 16 == 0 then pause() end
                if j >= stop or (i < mid and not less(source[j], source[i])) then
                    dest[k], i = source[i], i + 1
                else
                    dest[k], j = source[j], j + 1
                end
            end
        end
        source, dest, width = dest, source, width * 2
    end
    if source ~= list then
        for i = 1, n do
            if i % 16 == 0 then pause() end
            list[i] = source[i]
        end
    end
    return list
end

return Order
