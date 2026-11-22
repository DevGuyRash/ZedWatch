-- Test double for the game's ISUIElement base class (only what Hud.lua needs to load).
ISUIElement = ISUIElement or {}
function ISUIElement:derive(name)
    local t = { Type = name }
    setmetatable(t, { __index = self })
    return t
end
