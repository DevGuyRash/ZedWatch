-- ZedWatch order: sorting that comes out the same on every Lua. Pure Lua: no game API.
-- table.sort is not stable, and each runtime orders equals its own way (the game's interpreter one way, LuaJIT
-- another), so a choice among equals would depend on where it runs; here equals keep the order they came in.

local Order = {}

-- Sort `list` in place by `less`, equals in the order they came in.
function Order.sort(list, less, pause)
    if pause then
        local buffer = {}
        local width = 1
        while width < #list do
            for start = 1, #list, 2 * width do
                local middle = math.min(start + width, #list + 1)
                local finish = math.min(start + 2 * width - 1, #list)
                local left, right = start, middle
                for i = start, finish do
                    pause()
                    if right <= finish and (left == middle or less(list[right], list[left])) then
                        buffer[i], right = list[right], right + 1
                    else
                        buffer[i], left = list[left], left + 1
                    end
                end
                for i = start, finish do
                    pause()
                    list[i] = buffer[i]
                end
            end
            width = width * 2
        end
        return list
    end
    local at = {}
    for i, v in ipairs(list) do at[v] = i end
    table.sort(list, function(a, b)
        if less(a, b) then return true end
        if less(b, a) then return false end
        return at[a] < at[b]
    end)
    return list
end

return Order
