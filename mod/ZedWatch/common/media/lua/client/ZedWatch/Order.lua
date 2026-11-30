-- ZedWatch order: sorting that comes out the same on every Lua. Pure Lua: no game API.
-- table.sort is not stable, and each runtime orders equals its own way (the game's interpreter one way, LuaJIT
-- another), so a choice among equals would depend on where it runs; here equals keep the order they came in.

local Order = {}

-- Sort `list` in place by `less`, equals in the order they came in.
function Order.sort(list, less)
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
