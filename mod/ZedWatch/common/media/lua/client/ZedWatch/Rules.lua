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
-- What the game's own files say about each melee weapon type (attack and shove animations:
-- clip length, playback speed, when the blow lands) comes from GameFacts.lua, generated from
-- them by `zw-lab facts`; a weapon's own values (reach, cone, damage, speed) are read from the
-- item in game (Sense.weaponProfile). So any weapon the game or a mod adds is handled by its
-- type's facts and its own script values.

local Facts = require "ZedWatch/GameFacts"
local Measured = require "ZedWatch/Measured"

local Rules = {}
Rules.facts = Facts

-- A standing zombie's bite, from its attack animations (GameFacts.bites): the start clip
-- decides the outcome at its end (measured 332 ms), the bite lands at the success clip's
-- collision check, and each clip plays at its node's speed. A crawler attacks on its own clock,
-- as the lab's traces show it (Rules.MEASURED): an attack in reach puts the survivor into a hit
-- reaction crawlerReact after it starts, for crawlerReel, and sometimes wounds it with that
-- (crawlerWound: Measured has how many of the traced attacks did, always as the reaction
-- starts); the crawler attacks again crawlerAgain after the attack began.
local bite = Facts.bites.standing
local function played(node) return node.clip / node.speed end

-- The constants IsoGameCharacter.calculateCombatSpeed loads, in bytecode order (GameFacts
-- .formulas, read from the game's own code by `zw-lab facts`, which checks their count): the
-- base, the factor for a two-hander in one hand, the penalties per endurance and per
-- heavy-load moodle level, the bonuses per weapon-skill and per Fitness level, the factor
-- for a bag in the off hand, the per-swing roll's range, the limits (greatest, then least)
-- and the heavy two-hander's bonus.
local cs = Facts.formulas["IsoGameCharacter.calculateCombatSpeed"]
local SPEED = {
    base = cs[1], oneHand = cs[2], endurance = cs[3], heavyLoad = cs[4], skill = cs[5], fitness = cs[6],
    bag = cs[7], rollLow = cs[8], rollHigh = cs[9], most = cs[10], least = cs[11], heavy = cs[12],
}
Rules.speed = SPEED

-- The constants IsoZombie.getShouldAttack loads (GameFacts.formulas): a crawler attacks a
-- target closer than the third (its own branch, by DistTo), a standing zombie one within the
-- fifth (by the vector to its target, with no wall or fence edge between); the fourth is a
-- crawler's value in a branch crawlers have already left.
local attack = Facts.formulas["IsoZombie.getShouldAttack"]

-- Where a bite comes from (IsoGameCharacter.testDotSideEnum's constants): against where the
-- survivor looks, a zombie is in front over the first (0.7: within 45.6 degrees), behind under
-- the third (-0.5), else on a side. Where it looks is its animated body and twist
-- (getLookAngleRadians), which turn after its facing: during a strike at the pace measured
-- in game (Measured.turn: the profiles' turnRate).
local sides = Facts.formulas["IsoGameCharacter.testDotSideEnum"]

-- A bite that got through, as it lands (AttackState.triggerPlayerReaction's constants): a
-- standing zombie farther than the first (1.0 tiles) or a crawler farther than the second
-- (1.3) misses; a shove voids one from the front, and one from a side when the engine's
-- Rand.Next(fourth: 100) comes out over the fifth (75): 24 times in 100.
local landing = Facts.formulas["AttackState.triggerPlayerReaction"]

-- The body turns about, a slower start, once it must turn over the second constant
-- IsoGameCharacter.shouldBeTurningAround loads (110 degrees of twist).
local turnAround = Facts.formulas["IsoGameCharacter.shouldBeTurningAround"]

-- A blow's cone (CombatManager.getNearestMeleeTargetPosAndDot's constant): the dot of a zombie
-- with where the survivor looks must reach the weapon's MinAngle, divided by this (1.5, a
-- wider cone) for a zombie on the floor.
local prone = Facts.formulas["CombatManager.getNearestMeleeTargetPosAndDot"]

-- What a blow does a zombie (CombatManager.getHitDamage, getRangeDel; IsoGameCharacter
-- .processHitDamage, hitConsequences), each constant read from the method by `zw-lab facts`:
-- the split per target in the hit list (getHitDamage's first: 0.5, the first target taking
-- twice its roll), the endurance moodle's cuts (its eighth to eleventh: 0.5, 0.2, 0.1, 0.05)
-- and the tired moodle's (its twelfth to fifteenth), what panic and stress take off a blow a
-- level (its second and third, 0.1 each, never below the fourth, 0.1), the arm pain a blow is
-- divided by (getDamage's third, 30 at most, of every tenth of a point over ten: its first and
-- second), the reach factor (getRangeDel's third, 2, times the blow's distance over the
-- weapon's MaxRange, or its fifth, 1, when that is under its fourth, 0.3), and the floor blow's
-- least multiple (processHitDamage's tenth, 5).
local hitDamage = Facts.formulas["CombatManager.getHitDamage"]
local rangeDel = Facts.formulas["CombatManager.getRangeDel"]
local processHit = Facts.formulas["IsoGameCharacter.processHitDamage"]
local rawDamage = Facts.formulas["CombatManager.getDamage"]

-- A shove's knock-down odds (the critical chance of one: IsoPlayer.calculateCritChance's
-- constants): the first (35) percent, less the ninth (5) per endurance and the tenth (5) per
-- heavy-load moodle level and the eleventh (1.3) per panic level, plus the twelfth (2) per
-- Strength level, whole percents.
local shoveOdds = Facts.formulas["IsoPlayer.calculateCritChance"]

-- A crawler's attack clips (GameFacts.bites).
local crawl = Facts.bites.crawler

-- Fixed by the engine (the same in every profile).
Rules.engine = {
    -- Bites (IsoZombie.getShouldAttack, AttackState, zombie/attack anim nodes).
    biteReach = attack[5],   -- a standing zombie starts a bite within 0.72 tiles, no wall or fence edge between
    crawlerReach = attack[3], -- a crawler within 1.3
    biteDecide = played(bite.start),                                   -- the outcome is decided
    biteLand = played(bite.start) + bite.success.hit * played(bite.success), -- the bite lands
    biteDone = played(bite.start) + played(bite.success),              -- a bite that got through is over
    biteFailDone = played(bite.start) + played(bite.fail),             -- one that missed is over
    seenToBite = bite.seen,  -- the start node needs the target seen this long (targetSeenTime)
    -- The guards (AttackState: the AttackCollisionCheck event and triggerPlayerReaction): a
    -- bite landing from the front of where the survivor looks does nothing while a strike not
    -- aimed at the floor is under way. A weapon's guards from its press, when the attack type
    -- is set (CombatManager.pressedAttack), until its swing state ends and clears it; a
    -- shove's (bare hands' attack type is none: WeaponType) by the shove flag, over the same
    -- span, and it also voids a share of the bites from a side.
    guardDot = sides[1],
    behindDot = sides[3],
    shoveSide = (landing[4] - 1 - landing[5]) / landing[4], -- share of side bites a shove voids
    landReach = landing[1],        -- a standing zombie's bite misses from farther than this as it lands
    crawlerLandReach = landing[2], -- a crawler's
    turnAround = math.rad(turnAround[2]), -- radians off past which a body come to stand turns about
    -- A body turning about goes on turning about while its twist is over the first constant
    -- shouldBeTurningAround loads (45 degrees): a turn animation, whose own rotation the body
    -- keeps for a while (the carry-on readings, Measured.turnCarry, are of strikes pressed then).
    turnAboutGoesOn = math.rad(turnAround[1]),
    -- Lunges (IsoZombie: within 3.5 tiles, same floor, a clear line). Measured about 2.5-2.6 tiles/s.
    lungeRange = 3.5,
    -- A zombie climbing in through a window can lunge through it and knock the survivor
    -- over during the last part of its climb.
    windowLunge = 1.7, windowLungeLead = 0.6,
    -- Blows (CombatManager, weapon scripts).
    -- A weapon blow on a zombie on the floor does this many times the damage at least, or the
    -- weapon's own critical multiplier if more (processHitDamage).
    floorBonus = processHit[10],
    -- A blow's cone is measured from where the survivor looks (getDotWithForwardDirection takes
    -- getLookVector: the animated body and twist, not the facing), both as the press looks for
    -- a target (calcValidTargets) and where the blow lands: the weapon's MinAngle, divided by
    -- proneCone on a zombie on the floor. The press aims a blow at the floor only at a zombie
    -- on it that it finds there, in reach and in that cone (calculateAttackVars; bare hands
    -- stomp only within stompReach); otherwise the blow is a standing one, which hits no zombie
    -- on the floor, as one aimed at the floor hits no standing one (calculateHitListWeapon).
    proneCone = prone[1],
    -- A shove hits whatever is in reach when it lands, not when it is pressed: the engine
    -- works out the hit list again at the collision (CombatManager.attackCollisionCheck), within
    -- BareHands' MaxRange 1.1 (0.2 more on a zombie lunging at us; isMeleeAttackRange). The
    -- reach measured at the collision is a profile value (shoveReach).
    shoveCone = Facts.bareHands.angle,  -- the shove's cone: bare hands' MinAngle (0.5, 60 degrees)
    shoveTooClose = 0.35,    -- a zombie this close is missed (measured: 0.3 tiles missed)
    bodyGap = 0.3,           -- zombies close in this near, centre to centre (measured: bites started at 0.32)
    stompReach = 0.6, stompTime = 0.96, stompHit = 0.32, stompDamage = 0.25,
    -- A blow's damage (Rules.damage): the weapon's damage roll times the base multiplier, plus
    -- the increment per weapon-skill level up to 10 (CombatManager.applyWeaponLevelDamageModifier,
    -- with the combat configuration's defaults read from the game's code: GameFacts.combat),
    -- split per target in the hit list, times what a zombie takes of a blow and the melee
    -- reduction (the configuration's too), and the reach factor where it lands (Rules.rangeDel).
    damageBase = Facts.combat.BASE_WEAPON_DAMAGE_MULTIPLIER,
    damageLevel = Facts.combat.WEAPON_LEVEL_DAMAGE_MULTIPLIER_INCREMENT,
    zombiesReceive = Facts.combat.NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER,
    meleeReduction = Facts.combat.GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER,
    hitSplit = hitDamage[1],
    rangeDelFactor = rangeDel[3], rangeDelLeast = rangeDel[4], rangeDelClose = rangeDel[5],
    enduranceCuts = { hitDamage[8], hitDamage[9], hitDamage[10], hitDamage[11] },
    -- What else lessens a blow (Rules.damage, Sense.blowMods): the tired moodle cuts it as
    -- endurance does; a moodle of panic or stress over the first level takes panicCut or
    -- stressCut off a level, never leaving less than cutFloor; a two-hander held in one hand
    -- rolls MinDamage less and lands oneHanded times that; and pain in the arms divides it by
    -- a tenth of it (painDivide) over painFrom, at most painMost.
    tiredCuts = { hitDamage[12], hitDamage[13], hitDamage[14], hitDamage[15] },
    panicCut = hitDamage[2], stressCut = hitDamage[3], cutFloor = hitDamage[4],
    oneHanded = Facts.combat.DAMAGE_PENALTY_ONE_HANDED_TWO_HANDED_WEAPON_MULTIPLIER,
    painFrom = rawDamage[1], painDivide = rawDamage[2], painMost = rawDamage[3],
    -- A heavy two-hander swings faster after the combat speed limits (calculateCombatSpeed),
    -- and a bag in the off hand slower.
    heavyBonus = SPEED.heavy, bagPenalty = SPEED.bag,
    -- Being dragged down: three zombies on the survivor at once.
    dragDown = 3,
    zombieHealth = 1.0,      -- a fresh default-toughness zombie (measured)
    -- ZedWatch's own think step (the controller decides this often; a frame reflex in between).
    think = 0.2,
}

-- Measured or uncertain: worst, median and best case for the survivor.
Rules.profiles = {
    doom = {
        lungeSpeed = 2.7,        -- tiles/s: measured 2.5-2.6
        hitReaction = 1.6,       -- s a hit zombie cannot bite (measured: Rules.MEASURED)
        shoveStagger = 0.62,     -- s a shoved zombie is out (measured: Rules.MEASURED)
        shovePush = 0.8,         -- tiles it reels back: measured 0.5-1.2
        hitPush = 0.2,           -- tiles a hit pushes it back
        -- Swings and shoves follow their animations (GameFacts): the blow is checked part way
        -- into the clip; these two are the measured rest.
        hitDelay = 0.04,         -- s from the animation's collision point to the blow landing (measured
                                 -- 0.01-0.035: axe 313-319 ms against 295 predicted, shove 140-160 against 125)
        release = 0.85,          -- share of the clip after which the survivor can act again (measured
                                 -- 0.80-0.83: axe 0.98 of 1.18 s, bat 0.78 of 0.97, shove 0.69 of 0.83)
        moveStart = 0.2,         -- s from standing to moving
        turnRate = 2.9,          -- radians a second the look closes on a new facing during a strike
                                 -- (measured: Rules.MEASURED)
        turnIdleRate = 2.57,     -- ... standing idle (measured); a strike aimed at the floor turns it not
                                 -- at all
        idleWait = 0.24,         -- s a body just come to stand idle waits before it turns (measured) ...
        idleWaitAbout = 0.57,    -- ... and before it turns about (measured)
        turnCarry = 0,           -- s a body still turning whose facing jumps to the other side of its
                                 -- look carries on its turn first, gaining nothing on the new facing
                                 -- (measured: Rules.MEASURED) ...
        turnCarryAngle = 0,      -- ... and how much farther off the facing its look gets meanwhile
        biteLate = 0.18,         -- s a bite lands after its clips say (measured: Rules.MEASURED);
                                 -- a guard must last this much longer to cover it
        shoveSideShare = 0,      -- share of the engine's chance that a shove voids a side bite
        latency = 0.05,          -- s from a decision to the engine acting on it ...
        jitter = 0.02,           -- ... and up to this much more (the frame it lands in; the attack
                                 -- event fires in the frame of the request, measured): plans assume
                                 -- the latest, latency + jitter, and blows that must land on a
                                 -- zombie coming in also the soonest, at once
        knockdown = 0,           -- share of the game's knock-down chance that comes true
        multiHit = false,        -- plans count on a swing's second and third targets being hit
        damage = 0.85,           -- of the expected damage a blow does
        bumpFall = 1,            -- share of bumps that end in a fall
        bumpReach = 0.65,        -- tiles: moving this close into a standing zombie bumps us
        fallTime = 1.6,          -- s down after a fall (measured: Rules.MEASURED)
        bumpTime = 0.5,          -- s halted by a bump (measured: Rules.MEASURED)
        recoil = 2.0,            -- s the survivor cannot act after a bite (measured: Rules.MEASURED)
        combatRoll = 1.1,        -- the engine's per-swing speed roll (from its bytecode: below)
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
        hitDelay = 0.025, release = 0.82, moveStart = 0.15, turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0, idleWaitAbout = 0.04, turnCarry = 0, turnCarryAngle = 0, biteLate = 0.08, shoveSideShare = 1,
        latency = 0.02, jitter = 0.02,
        knockdown = 1, multiHit = true, damage = 1, bumpFall = 0.35, bumpReach = 0.6, fallTime = 1.1, bumpTime = 0.46,
        recoil = 1.5, minRangeMargin = 0.03, rangeMargin = 0, timing = 0.08, combatRoll = 1.15,
        shoveReach = 1.0, swingMinReach = 0.4,
    },
    happy = {
        lungeSpeed = 2.4, hitReaction = 2.8, shoveStagger = 0.85, shovePush = 1.2, hitPush = 0.3,
        hitDelay = 0.015, release = 0.8, moveStart = 0.1, turnRate = 4.4, turnIdleRate = 5.4, idleWait = 0, idleWaitAbout = 0, turnCarry = 0, turnCarryAngle = 0, biteLate = 0, shoveSideShare = 1,
        latency = 0, jitter = 0,
        knockdown = 1, multiHit = true, damage = 1.15, bumpFall = 0.1, bumpReach = 0.55, fallTime = 1.0, bumpTime = 0.4,
        recoil = 1.47, minRangeMargin = 0, rangeMargin = -0.05, timing = 0.05, combatRoll = 1.2,
        shoveReach = 1.1, swingMinReach = 0.3,
    },
}

-- Measured in game (Measured.lua, written from the lab's combat traces by `zw-lab calibrate`):
-- doom takes the worst reading the game has shown, normal the median, happy the best; which
-- end is worse for the survivor is given here, and what part of a reading the engine's own
-- facts already account for (taken off, never below none). With fewer than MIN_MEASURED
-- readings, a profile keeps its own value above.
Rules.MIN_MEASURED = 20
Rules.MEASURED = {   -- profile value = { Measured quantity, which end is worse, accounted for }
    hitReaction = { "hitReaction", "shorter" },   -- a zombie reeling from a blow comes on again sooner
    shoveStagger = { "shoveStagger", "shorter" }, -- a shoved zombie comes on again sooner
    recoil = { "recoil", "longer" },              -- the survivor reels longer after a bite
    bumpTime = { "bump", "longer" },              -- a bump halts the survivor longer
    fallTime = { "fall", "longer" },              -- a fall keeps it down longer (the fall and getting up)
    turnRate = { "turn", "slower" },              -- the look turns to a new facing slower during a strike
    turnIdleRate = { "turnIdle", "slower" },      -- ... and standing idle
    idleWait = { "idleWait", "longer" },          -- a body come to stand idle waits longer before it turns
    idleWaitAbout = { "idleWaitAbout", "longer" }, -- ... or turns about
    turnCarry = { "turnCarry", "longer" },         -- a body still turning carries on its turn longer
    turnCarryAngle = { "turnCarryAngle", "longer" }, -- ... and farther
    biteLate = { "biteLand", "longer", Rules.engine.biteLand }, -- a bite lands later than its clips say
    damage = { "damage", "less" },                -- a blow does a zombie less of what the formula expects
    crawlerReact = { "crawlerReact", "shorter" },  -- a crawler's attack takes hold sooner ...
    crawlerReel = { "crawlerReel", "longer" },     -- ... for longer ...
    crawlerAgain = { "crawlerAgain", "shorter" },  -- ... and it attacks again sooner
}
for name, how in pairs(Rules.MEASURED) do
    local m = Measured[how[1]]
    if m and (m.n or 0) >= Rules.MIN_MEASURED then
        local worst, best = m.min, m.max
        if how[2] == "longer" then worst, best = m.max, m.min end
        local less = how[3]
        local function value(v) return less and math.max(0, v - less) or v end
        Rules.profiles.doom[name], Rules.profiles.normal[name], Rules.profiles.happy[name] = value(worst), value(m.median), value(best)
    end
end
Rules.measured = Measured

-- With too few readings of a crawler's attacks, its clips stand in: the survivor reels as the
-- success clip starts, for as long as from a bite, and the crawler attacks again once the clips
-- are over.
for _, p in pairs(Rules.profiles) do
    p.crawlerReact = p.crawlerReact or played(crawl.start)
    p.crawlerReel = p.crawlerReel or p.recoil
    p.crawlerAgain = p.crawlerAgain or played(crawl.start) + played(crawl.success)
end

-- The share of a crawler's attacks that wound as they take hold (Measured.crawlerWound): doom
-- every one, normal the traces' share, happy none.
local hurt = Measured.crawlerWound
Rules.profiles.doom.crawlerWound = 1
Rules.profiles.normal.crawlerWound = (hurt and hurt.took > 0) and hurt.hurt / hurt.took or 1
Rules.profiles.happy.crawlerWound = 0

-- Rolled by the engine for every swing (calculateCombatSpeed): doom the slowest roll, normal
-- the middle of the range, happy the fastest.
Rules.profiles.doom.combatRoll = SPEED.rollLow
Rules.profiles.normal.combatRoll = (SPEED.rollLow + SPEED.rollHigh) / 2
Rules.profiles.happy.combatRoll = SPEED.rollHigh
-- At best a shove reaches as far as bare hands' own MaxRange (the engine's reach, before its
-- bonus against a lunging zombie); doom and normal keep the reach measured at the collision.
Rules.profiles.happy.shoveReach = Facts.bareHands.range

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

-- Melee damage multiplier from the endurance moodle (levels at 0.75, 0.5, 0.25, 0.1 left):
-- getHitDamage's cut for its level (Rules.engine.enduranceCuts).
function Rules.enduranceDamage(endurance)
    local level = Rules.enduranceLevel(endurance)
    return level > 0 and Rules.engine.enduranceCuts[level] or 1
end

-- The endurance moodle level (0-4) for an endurance value (Moodle.Update, by the thresholds the
-- game holds: GameFacts.moodles).
function Rules.enduranceLevel(endurance)
    endurance = endurance or 1
    local thresholds = Facts.moodles.ENDURANCE
    for level = 1, 4 do
        if endurance > thresholds[level] then return level - 1 end
    end
    return 4
end

-- IsoGameCharacter.calculateCombatSpeed: 0.8 x the weapon's BaseSpeed (x 0.77 for a
-- two-hander in one hand, x the chop speed for an axe: 1.0 with the Axeman trait, else 0.8),
-- less 0.07 per endurance and per heavy-load moodle level, plus 0.03 per weapon-skill level
-- and 0.02 per Fitness level, x 0.95 with a bag in the off hand, times the per-swing roll
-- (`roll`, default the profile's) and the body temperature's modifier (`thermo`, read live in
-- game), between 0.8 and 1.6; then x 1.2 for a heavy two-hander. (Clothing and arm injuries
-- also slow it, through values the engine keeps private; in game the survivor's own swings,
-- timed as they happen, correct for them: Fight.profile.)
function Rules.combatSpeed(c, R, roll)
    R = R or Rules.doom
    c = c or {}
    local s = SPEED.base * (c.baseSpeed or 1)
    if c.oneHandedTwoHander then s = s * SPEED.oneHand end
    -- An axe swings at the survivor's chop speed (IsoGameCharacter.getChopTreeSpeed, read live in
    -- game: 1.0 with the Axeman trait, else 0.8).
    if c.axe then s = s * (c.chopSpeed or 0.8) end
    s = s - SPEED.endurance * (c.endurance or 0) - SPEED.heavyLoad * (c.heavy or 0)
        + SPEED.skill * (c.weaponLevel or 0) + SPEED.fitness * (c.fitness or 0)
    if c.bagInHand then s = s * SPEED.bag end
    s = s * (roll or R.combatRoll or SPEED.rollLow) * (c.thermo or 1)
    s = math.max(SPEED.least, math.min(SPEED.most, s))
    if c.weaponType == "heavy" and c.twoHanded then s = s * SPEED.heavy end
    return s
end

-- The attack and shove animations for a weapon type (GameFacts), defaulting to the
-- two-handed attack and the bare-handed shove.
function Rules.attack(weaponType)
    return Facts.attacks[weaponType or "2handed"] or Facts.attacks["2handed"]
end

function Rules.shoveAnim(weaponType)
    return Facts.shoves[weaponType or "default"] or Facts.shoves.default
end

-- Seconds an animation node runs for character c: its clip at its fixed speed, or at the
-- character's combat speed.
local function clipFor(node, c, R, roll)
    if node.speed == "combat" then return node.clip / Rules.combatSpeed(c, R, roll) end
    return node.clip / (node.speed or 1)
end

-- The timing of character c's strikes with its weapon (c carries the weapon's weaponType,
-- baseSpeed, axe, twoHanded, oneHandedTwoHander): seconds from the moment the engine starts
-- each move until its blow lands and until the survivor can act again, under rules R.
-- `hitEarly` is the soonest a swing's blow can land at all (the engine's fastest roll and
-- event delay): a blow planned to land on a zombie coming in must reach it then too.
--   { swing, hitAt, hitEarly, floorSwing, floorHitAt, shove, shoveHitAt }
function Rules.timing(c, R)
    R = R or Rules.doom
    c = c or {}
    local a = Rules.attack(c.weaponType)
    local clip = clipFor(a, c, R)
    local fastest = clipFor(a, c, R, SPEED.rollHigh)
    local floor = a.floor or a
    local floorClip = clipFor(floor, c, R)
    local sh = Rules.shoveAnim(c.unarmed and "default" or c.weaponType)
    local shoveClip = clipFor(sh, c, R)
    return {
        swing = clip * R.release, hitAt = a.hit * clip + R.hitDelay,
        hitEarly = a.hit * fastest + (Rules.happy and Rules.happy.hitDelay or 0),
        floorSwing = floorClip * R.release, floorHitAt = (floor.hit or a.hit) * floorClip + R.hitDelay,
        shove = shoveClip * R.release, shoveHitAt = sh.hit * shoveClip + R.hitDelay,
    }
end

-- Seconds a swing commits the survivor (Rules.timing's swing).
function Rules.swingSeconds(c, R)
    return Rules.timing(c, R).swing
end

-- The damage a blow does a zombie on average, as the first in its hit list and at reach
-- factor 1 (Rules.rangeDel): the weapon's mean roll at its weapon level, split, times what a
-- zombie takes of a blow and the melee reduction (CombatManager.getHitDamage,
-- IsoGameCharacter.processHitDamage, hitConsequences). `mods` (Sense.blowMods), all optional,
-- are what else changes it (getDamage, getHitDamage, applyOneHandedDamagePenalty): `roll`, the
-- roll's multiplier (the weapon's skill's and the strength's), `pain` the arm pain it is divided
-- by, `trait` the traits' multiplier, `oneHanded`, a two-hander held in one hand (its roll less
-- MinDamage), the moodle levels `panic`, `stress` and `tired`. The endurance moodle's cut
-- (Rules.enduranceDamage) is left to the caller, which knows the endurance.
function Rules.damage(minDamage, maxDamage, level, R, mods)
    R = R or Rules.doom
    mods = mods or {}
    level = math.max(0, math.min(10, level or 0))
    local lo, hi = minDamage or 0, maxDamage or 0
    local blow = (lo + hi) / 2 * (mods.roll or 1)
    if mods.oneHanded and hi > lo then blow = blow - lo end
    blow = blow / (mods.pain or 1) * (mods.trait or 1) / R.hitSplit
    local panic, stress = mods.panic or 0, mods.stress or 0
    local cut = (panic > 1 and R.panicCut * panic or 0) + (stress > 1 and R.stressCut * stress or 0)
    blow = blow - cut
    if cut > 0 and blow < 0 then blow = R.cutFloor end
    local tired = mods.tired or 0
    if tired > 0 then blow = blow * (R.tiredCuts[tired] or R.tiredCuts[#R.tiredCuts]) end
    return blow * (R.damageBase + R.damageLevel * level) * (mods.oneHanded and R.oneHanded or 1)
        * R.zombiesReceive * R.meleeReduction
end

-- What pain in the arms and hands (`pain`, the sum of their parts' pain) divides a blow's
-- damage by (getDamage).
function Rules.painDivide(pain)
    pain = pain or 0
    if pain <= Rules.engine.painFrom then return 1 end
    return math.max(1, math.min(Rules.engine.painMost, pain / Rules.engine.painDivide))
end

-- The reach factor of a blow landing `d` tiles off with a weapon of MaxRange `maxRange`
-- (CombatManager.getRangeDel): a blow does more the farther it lands.
function Rules.rangeDel(d, maxRange, R)
    R = R or Rules.engine
    local del = R.rangeDelFactor * d / maxRange
    if del < R.rangeDelLeast then del = R.rangeDelClose end
    return del
end

-- The shove's knock-down roll (shoveOdds: IsoPlayer.calculateCritChance).
function Rules.shoveKnock(c)
    c = c or {}
    local p = shoveOdds[1] - shoveOdds[9] * (c.endurance or 0) - shoveOdds[10] * (c.heavy or 0)
        - shoveOdds[11] * (c.panic or 0) + shoveOdds[12] * (c.strength or 5)
    return math.max(0, math.min(1, math.floor(p) / 100))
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
