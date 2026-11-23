-- ZedWatch engine rules: the single source of truth for how Build 42.22's close combat
-- works. Pure data; no game API.
--
-- Every fact comes from the game itself: animation clip lengths, speed scales and event
-- times in media/AnimSets and media/anims_X; the IsoZombie, AttackState, LungeState,
-- StaggerBackState and CombatManager bytecode; the weapon scripts; and the lab's combat
-- trace, which stamps every state change of the survivor and of zombies near it in game.
-- Where the game rolls dice or timing varies, the measured range is kept and a profile picks
-- from it:
--   doom    every uncertain quantity at its worst for the survivor: the slowest blows, the
--           shortest staggers, no knock-downs, every bump a fall, the fastest lunges, the
--           longest recoil. ZedWatch decides with this profile, and the arena tests against
--           it, so the decisions that come out hold when luck runs against the survivor.
--   normal  the measured medians.
--   happy   the best measured case.
-- Other modules read these facts and never hard-code them. Movement speeds stay in Model.lua.

local Rules = {}

-- Fixed by the engine (the same in every profile).
Rules.engine = {
    -- Bites (IsoZombie.getShouldAttack, AttackState, zombie/attack anim nodes).
    biteReach = 0.72,        -- a standing zombie starts a bite within 0.72 tiles, no wall or fence edge between
    crawlerReach = 1.3,      -- a crawler within 1.3
    biteDecide = 0.32,       -- Zombie_Bite_Start (0.333 s at speed 1.04): the outcome is decided at its end (measured 332 ms)
    biteLand = 0.51,         -- the bite lands 20 % into Zombie_Bite_Success (1.0 s at 1.04)
    biteDone = 1.28,         -- start and success clips (measured success phase about 1 s)
    biteFailDone = 1.08,     -- start and Zombie_Bite_Fail (0.733 s at 0.96)
    seenToBite = 0.5,        -- the start node needs targetSeenTime above 0.5 s
    -- The guard (AttackState AttackCollisionCheck, IsoGameCharacter.testDotSideEnum): a bite
    -- landing from within acos(0.7) = 45.6 degrees of the survivor's facing does nothing while
    -- a weapon swing is under way, unless it is aimed at the floor. A shove leaves the attack
    -- type empty and does not guard (measured: bites landed during shoves).
    guardDot = 0.7,
    -- Lunges (IsoZombie: within 3.5 tiles, same floor, a clear line). Measured about 2.5-2.6 tiles/s.
    lungeRange = 3.5,
    -- A zombie climbing in through a window can lunge through it and knock the survivor
    -- over during the last part of its climb.
    windowLunge = 1.7, windowLungeLead = 0.6,
    -- Blows (CombatManager, weapon scripts).
    floorBonus = 5,          -- a weapon blow on a zombie on the floor does at least five times the damage
    -- A shove hits whatever is in reach when it lands, not when it is pressed: the engine
    -- works out the hit list again at the collision (CombatManager.attackCollisionCheck), within
    -- BareHands' MaxRange 1.1 (0.2 more on a zombie lunging at us; isMeleeAttackRange). The
    -- reach measured at the collision is a profile value (shoveReach).
    shoveCone = 0.5,         -- the shove's MinAngle 0.5 (60 degrees)
    shoveTooClose = 0.35,    -- a zombie this close is missed (measured: 0.3 tiles missed)
    bodyGap = 0.3,           -- zombies close in this near, centre to centre (measured: bites started at 0.32)
    shoveTime = 0.67,        -- Bob_Shove_Bat at speed 1 (with a weapon in hand)
    bareShoveTime = 0.83,    -- Bob_Shove at speed 0.8 (bare-handed)
    stompReach = 0.6, stompTime = 0.96, stompHit = 0.32, stompDamage = 0.25,
    -- Being dragged down: three zombies on the survivor at once.
    dragDown = 3,
    zombieHealth = 1.0,      -- a fresh default-toughness zombie (measured)
    swingClip = 1.0,         -- Bob_AttackBat01_Hit and the other melee clips: 1.0 s at combat speed 1
    -- ZedWatch's own think step (the controller decides this often; a frame reflex in between).
    think = 0.2,
}

-- Measured or uncertain: worst, median and best case for the survivor.
Rules.profiles = {
    doom = {
        lungeSpeed = 2.7,        -- tiles/s: measured 2.5-2.6
        hitReaction = 1.6,       -- s a hit zombie cannot bite: measured 1.67-3.3 (median 2.8)
        shoveStagger = 0.62,     -- s a shoved zombie is out: measured 0.65-0.87 (median 0.72)
        shovePush = 0.8,         -- tiles it reels back: measured 0.5-1.2
        hitPush = 0.2,           -- tiles a hit pushes it back
        swingHit = 0.40,         -- the blow lands this fraction of the swing in: measured 0.31-0.6 (axe median 0.35)
        shoveHit = 0.17,         -- s into a shove: measured 0.13-0.16
        moveStart = 0.2,         -- s from standing to moving
        turn = 0.15,             -- s before the guard covers a direction just turned to
        latency = 0.05,          -- s from a decision to the engine acting on it
        knockdown = 0,           -- share of the game's knock-down chance that comes true
        damage = 0.85,           -- of the expected damage a blow does
        bumpFall = 1,            -- share of bumps that end in a fall
        bumpReach = 0.65,        -- tiles: moving this close into a standing zombie bumps us
        fallTime = 1.6,          -- s down after a fall (measured getting up 1.1 s)
        bumpTime = 0.5,          -- s halted by a bump (measured 0.46)
        recoil = 2.0,            -- s the survivor cannot act after a bite: measured 1.47-2.94 (median 1.5)
        combatRoll = 1.1,        -- the engine's per-swing speed roll, 1.1-1.2 (IsoGameCharacter.calculateCombatSpeed)
        minRangeMargin = 0.05,   -- a blow inside MinRange plus this misses
        rangeMargin = 0.05,      -- ... and one beyond MaxRange minus this
        timing = 0.1,            -- a blow stops a bite only landing this much before it
        shoveReach = 0.85,       -- a shove connects with a zombie within this when it lands (measured: hits
                                 -- at 0.77 and 0.84 tiles from shoves pressed at 1.11 and 1.18; the
                                 -- engine's own reach is 1.1)
        swingMinReach = 0.5,     -- a swing misses a zombie closer than this when the blow lands (weapon
                                 -- MinRange is 0.61, but 27 of 30 swings pressed at 0.4-0.6 tiles hit)
    },
    normal = {
        lungeSpeed = 2.5, hitReaction = 2.5, shoveStagger = 0.72, shovePush = 1.0, hitPush = 0.2,
        swingHit = 0.35, shoveHit = 0.15, moveStart = 0.15, turn = 0.1, latency = 0.02,
        knockdown = 1, damage = 1, bumpFall = 0.35, bumpReach = 0.6, fallTime = 1.1, bumpTime = 0.46,
        recoil = 1.5, minRangeMargin = 0.03, rangeMargin = 0, timing = 0.08, combatRoll = 1.15,
        shoveReach = 1.0, swingMinReach = 0.4,
    },
    happy = {
        lungeSpeed = 2.4, hitReaction = 2.8, shoveStagger = 0.85, shovePush = 1.2, hitPush = 0.3,
        swingHit = 0.31, shoveHit = 0.13, moveStart = 0.1, turn = 0.05, latency = 0,
        knockdown = 1, damage = 1.15, bumpFall = 0.1, bumpReach = 0.55, fallTime = 1.0, bumpTime = 0.4,
        recoil = 1.47, minRangeMargin = 0, rangeMargin = -0.05, timing = 0.05, combatRoll = 1.2,
        shoveReach = 1.1, swingMinReach = 0.3,
    },
}

local merged = {}

-- The rules under one profile: engine facts and the profile's values in one table.
function Rules.profile(name)
    name = name or "doom"
    if not merged[name] then
        local p = Rules.profiles[name]
        if not p then error("unknown rules profile " .. tostring(name)) end
        local r = { name = name }
        for k, v in pairs(Rules.engine) do r[k] = v end
        for k, v in pairs(p) do r[k] = v end
        merged[name] = r
    end
    return merged[name]
end

-- A profile with some values replaced (tests, evolution): a fresh table every call.
function Rules.with(name, changes)
    local r = {}
    for k, v in pairs(Rules.profile(name)) do r[k] = v end
    for k, v in pairs(changes or {}) do r[k] = v end
    return r
end

-- The character ------------------------------------------------------------------------
-- A character table (built by Sense.character, or by a test) holds perk levels, moodle
-- levels and traits: { strength, fitness, nimble, sprinting, lightfooted, sneak, weaponLevel,
-- endurance, heavy, drunk, pain (moodle levels), torsoPain, and trait flags such as clumsy,
-- graceful, obese, overweight, underweight, veryUnderweight, thickSkinned, axeman }, plus the
-- held weapon's baseSpeed, axe, oneHandedTwoHander and the survivor's chopSpeed.

-- Melee damage multiplier from the endurance moodle (levels at 0.75, 0.5, 0.25, 0.1 left).
function Rules.enduranceDamage(endurance)
    endurance = endurance or 1
    if endurance > 0.75 then return 1 end
    if endurance > 0.5 then return 0.5 end
    if endurance > 0.25 then return 0.2 end
    if endurance > 0.1 then return 0.1 end
    return 0.05
end

-- The endurance moodle level (0-4) for an endurance value.
function Rules.enduranceLevel(endurance)
    endurance = endurance or 1
    return (endurance > 0.75 and 0) or (endurance > 0.5 and 1) or (endurance > 0.25 and 2) or (endurance > 0.1 and 3) or 4
end

-- IsoGameCharacter.calculateCombatSpeed: 0.8 x the weapon's BaseSpeed (x 0.77 for a
-- two-hander in one hand, x chop speed for axes, which the Axeman trait raises), less 0.07
-- per endurance and per heavy-load moodle level, plus 0.03 per weapon-skill level and 0.02
-- per Fitness level, times the per-swing roll, between 0.8 and 1.6. (Arm injuries and body
-- temperature also slow it; the profile's roll stands in for them.)
function Rules.combatSpeed(c, R)
    R = R or Rules.doom
    c = c or {}
    local s = 0.8 * (c.baseSpeed or 1)
    if c.oneHandedTwoHander then s = s * 0.77 end
    if c.axe then s = s * (c.chopSpeed or 1) end
    s = s - 0.07 * (c.endurance or 0) - 0.07 * (c.heavy or 0) + 0.03 * (c.weaponLevel or 0) + 0.02 * (c.fitness or 0)
    s = s * (R.combatRoll or 1.1)
    return math.max(0.8, math.min(1.6, s))
end

-- Seconds a swing takes: the 1.0 s melee clip at the character's combat speed (measured: an
-- axe at skill 0 and Fitness 5 swings in 0.95-1.08 s).
function Rules.swingSeconds(c, R)
    R = R or Rules.doom
    return R.swingClip / Rules.combatSpeed(c, R)
end

-- The shove's knock-down roll: 35 + 2 x Strength percent, less 5 per endurance and per
-- heavy-load moodle level (CombatManager).
function Rules.shoveKnock(c)
    c = c or {}
    local p = (35 + 2 * (c.strength or 5) - 5 * (c.endurance or 0) - 5 * (c.heavy or 0)) / 100
    return math.max(0, math.min(1, p))
end

-- The chance a crawler's lunge knocks the survivor over (IsoGameCharacter): 30 percent,
-- plus 3 per drunk and per endurance moodle level and 5 per heavy-load level, less 2 per
-- Fitness level and 1 per Nimble level, plus lower-torso pain above 20 (per 10), +10
-- Clumsy, -10 Graceful, +30 Very Underweight (the engine checks it twice), -10 Obese,
-- -5 Overweight; never below 5.
function Rules.crawlerTrip(c)
    c = c or {}
    local p = 30 + 3 * (c.drunk or 0) + 3 * (c.endurance or 0) + 5 * (c.heavy or 0)
        - 2 * (c.fitness or 5) - (c.nimble or 0)
    if (c.torsoPain or 0) > 20 then p = p + math.floor(((c.torsoPain or 0) - 20) / 10) end
    if c.clumsy then p = p + 10 end
    if c.graceful then p = p - 10 end
    if c.veryUnderweight then p = p + 30 end
    if c.obese then p = p - 10 end
    if c.overweight then p = p - 5 end
    return math.max(5, p) / 100
end

Rules.doom = Rules.profile("doom")
Rules.normal = Rules.profile("normal")
Rules.happy = Rules.profile("happy")

return Rules
