local T = require "helper"
local Model = require "ZedWatch/Model"

T.case("player observation is bounded and smoothed", function()
    -- 100 t/s is clamped to 1.9*1.6=3.04; new = 0.9*1.9 + 0.1*3.04 = 2.014
    local m = Model.new()
    m:observePlayer("walk", 100)
    T.near(m:playerSpeed("walk"), 2.014, 1e-6, "walk")
end)

T.case("zombie estimate rises fast and falls slowly", function()
    -- up: 1.3 + (2.0-1.3)*0.2 = 1.44 ; down: 1.44 + (0.65-1.44)*0.03 = 1.4163
    local m = Model.new()
    m:observeZombie(Model.FAST, 2.0)
    T.near(m:zombieSpeed(Model.FAST), 1.44, 1e-6, "after fast sample")
    m:observeZombie(Model.FAST, 0.65)
    T.near(m:zombieSpeed(Model.FAST), 1.4163, 1e-6, "after slow sample")
end)

T.case("models are independent per survivor", function()
    local a, b = Model.new(), Model.new()
    a:observePlayer("run", 5)
    T.near(b:playerSpeed("run"), 3.7, 1e-9, "untouched")
end)
