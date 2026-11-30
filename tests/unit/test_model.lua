local T = require "helper"
local Model = require "ZedWatch/Model"
local Facts = require "ZedWatch/GameFacts"

T.case("player observation is bounded and smoothed", function()
    -- 100 t/s is clamped to 1.9*1.6=3.04; new = 0.9*1.9 + 0.1*3.04 = 2.014
    local m = Model.new()
    m:observePlayer("walk", 100)
    T.near(m:playerSpeed("walk"), 2.014, 1e-6, "walk")
end)

-- The game's own animations (zombie/walktoward and zombie/lunge nodes: each clip's root motion
-- over its length, at the node's speed, times the sets' motion scale 1.6). Walk5 carries 0.3662
-- in 1.0 s, played at 0.8: 0.4687 tiles/s for slow1; Walk2 0.63 in 1.0 s at 0.64: 0.6446 for slow2;
-- Walk3 0.991 in 1.0 s at 0.92: 1.4593 for type 5, the fastest of the fast ones, at 0.8 1.2689 for
-- type 3. The lunge clip carries 0.9914 in 0.6667 s, at 0.64: 1.5227; a sprinter's 1.8898 in
-- 0.6667 s at 0.9: 4.0819; a crawler's 0.6595 in 1.0 s at 0.64: 0.6753.
T.case("zombie estimate rises fast and falls slowly", function()
    -- up: 1.4593 + (2.0 - 1.4593) * 0.2 = 1.56744; down (0.65 held at half the prior, 0.72965):
    -- 1.56744 + (0.72965 - 1.56744) * 0.03 = 1.54231
    local m = Model.new()
    m:observeZombie(Model.FAST, 2.0)
    T.near(m:zombieSpeed(Model.FAST), 1.56744, 1e-4, "after fast sample")
    m:observeZombie(Model.FAST, 0.65)
    T.near(m:zombieSpeed(Model.FAST), 1.54231, 1e-4, "after slow sample")
end)

T.case("a zombie goes at its walk type's pace, scaled by what its class has shown", function()
    local m = Model.new()
    T.near(m:zombieSpeed(Model.SHAMBLER, "slow1"), 0.4687, 1e-4, "slow1")
    T.near(m:zombieSpeed(Model.SHAMBLER, "slow2"), 0.6446, 1e-4, "slow2")
    T.near(m:zombieSpeed(Model.SHAMBLER), 0.6446, 1e-4, "a shambler of unknown type: the fastest")
    T.near(m:zombieSpeed(Model.FAST, "3"), 1.2689, 1e-4, "type 3")
    T.near(m:zombieSpeed(Model.CRAWLER, "slow1"), 0.6753, 1e-4, "a crawler crawls whatever its walk type")
    T.near(m:lungeSpeed(Model.SHAMBLER, "slow1"), 1.5227, 1e-4, "a shambler's lunge")
    T.near(m:lungeSpeed(Model.SPRINTER, "sprint2"), 4.0819, 1e-4, "a sprinter's")
    T.near(m:lungeSpeed(Model.CRAWLER, "slow1"), 0.6753, 1e-4, "a crawler has none")
    -- Type 3 seen at twice its pace, 2.5378, is judged as the class's fastest at twice its own
    -- (2.9186, held at 1.8 times the prior: 2.62674): 1.4593 + (2.62674 - 1.4593) * 0.2 = 1.69279,
    -- 1.16 times the prior, and so are the others of its class.
    m:observeZombie(Model.FAST, 2.5378, "3")
    T.near(m:zombieSpeed(Model.FAST, "3"), 1.2689 * 1.16, 1e-3, "type 3 after")
    T.near(m:zombieSpeed(Model.FAST, "1"), 1.217 * 1.16, 1e-3, "type 1 after")
    T.near(m:zombieSpeed(Model.SHAMBLER, "slow1"), 0.4687, 1e-4, "another class is untouched")
end)

T.case("models are independent per survivor", function()
    local a, b = Model.new(), Model.new()
    a:observePlayer("run", 5)
    T.near(b:playerSpeed("run"), 3.7, 1e-9, "untouched")
end)

T.case("a timed action takes the ticks it names, as the survivor's moods have them, at the engine's clock", function()
    -- The engine's clock runs 1.6 a thirtieth of a second: 48 ticks a second.
    local Motor = require "ZedWatch/Motor"
    T.near(Motor.seconds({ maxTime = 120 }), 2.5, 1e-9, "as it says")
    T.near(Motor.seconds({ maxTime = 120, adjustMaxTime = function(_, ticks) return ticks * 1.5 end }), 3.75, 1e-9, "unhappy hands")
    T.near(Motor.seconds({ maxTime = 1, adjustMaxTime = function() error("instant") end }), 1 / 48, 1e-9, "at once")
    T.eq(Motor.seconds({ maxTime = -1 }), 0, "one without an end of its own")
end)

T.case("a limp slows each gait as the game's own limping clips go", function()
    -- GameFacts.limps.walk at full speed (WalkSpeed 1): the walk 1.8142, a light limp (WalkInjury 0.5) 1.5118, a heavy
    -- one (1) 0.7559, either leg. Halfway to a light limp the blend is halfway between the walk and it.
    local P = Facts.limps.walk.points
    local walk, light, heavy = P[5][3], P[1][3], P[3][3]
    T.near(Model.limpShare("walk", 0.5, 1), light / walk, 1e-6, "light limp")
    T.near(Model.limpShare("walk", -0.5, 1), light / walk, 1e-6, "light limp, the left leg")
    T.near(Model.limpShare("walk", 0.25, 1), (walk + light) / 2 / walk, 1e-6, "a quarter")
    T.near(Model.limpShare("walk", 1, 1), heavy / walk, 1e-6, "heavy limp")
    T.eq(Model.limpShare("walk", 0, 1), 1, "unhurt")
    -- What is seen while limping is learned of the survivor unhurt: the walk it then gives is the limp's share of that.
    local m = Model.new()
    m:setLimp(1, 1, "walk")
    local unhurt = m.player.walk
    for _ = 1, 200 do m:observePlayer("walk", unhurt * heavy / walk) end
    T.near(m.player.walk, unhurt, 1e-6, "learned unhurt")
    T.near(m:playerSpeed("walk"), unhurt * heavy / walk, 1e-6, "walks at the limp's share of it")
end)

T.case("a change of injury or recovery immediately changes the learned gait's pace", function()
    local m = Model.new()
    local p = Facts.limps.walk.points
    m:setLimp(1, 1, "walk")
    T.near(m:limpOf("walk"), p[3][3] / p[5][3], 1e-9, "heavy limp")
    m:setLimp(0.5, 1, "walk")
    T.near(m:limpOf("walk"), p[1][3] / p[5][3], 1e-9, "light limp")
    m:setLimp(0, 1, "walk")
    T.eq(m:limpOf("walk"), 1, "recovered")
end)
