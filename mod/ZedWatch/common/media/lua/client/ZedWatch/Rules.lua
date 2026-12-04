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
--           shortest staggers, no knock-downs, every fall the dice allow, the fastest lunges, the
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
-- A critical swing, decided as it is pressed, plays faster by the last constant pressedAttack loads (1.1).
local pressed = Facts.formulas["CombatManager.pressedAttack"]
SPEED.critical = pressed[6]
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

-- Repeated blows (IsoGameCharacter.Hit): from the third constant's (4th) blow a zombie takes, a
-- blow does (how many it has taken by then, this one counted, less the fourth: 2) times the fifth
-- (1.5) as much: three times, four and a half, six ... The engine counts every blow that does
-- damage, stomps too, shoves not, and never forgets one (IsoZombie.getHitTime, read live).
local repeated = Facts.formulas["IsoGameCharacter.Hit"]

-- A floor blow's part (CombatManager.calculateHitData, DoSwingCollisionBoneCheck): the first bone
-- of the list (GameFacts.poses: head, spine, calves, feet) whose place, seen from above, is nearer
-- than its constant (head and spine 0.28, calves 0.13, feet 0.23) to a point of the line the
-- survivor faces along, at tenths of the weapon's length and the first constant (0.5) together (a
-- stomp's, the second: 0.3); none: the blow does nothing. Bones are the model's, times its scale
-- in the world (Model.vectorToWorldCoords). A head hit does HEAD_HIT_DAMAGE_SPLIT_MODIFIER
-- (3) times the damage, one on the legs LEG_HIT_DAMAGE_SPLIT_MODIFIER (a twentieth).
local boneReach = Facts.formulas["CombatManager.calculateHitData"]
local boneCheck = Facts.formulas["CombatManager.DoSwingCollisionBoneCheck"]
local modelScale = Facts.formulas["Model.vectorToWorldCoords"][1]

-- A zombie on the floor stays there while anyone stands on it (ZombieOnGroundState.execute): it lies until its
-- reanimate timer runs out, started at 30 + Rand.Next(60) ticks of the thirty-FPS clock (the clock's multiplier over
-- 1.6, so thirty a second: 1.0 to 2.97 s), and whenever the timer is all but out while it is stood on, it is started
-- again; stepped off, it gets up when the timer it has runs out (run stand1 in the lab's game: 6.7 s down stood on,
-- up 0.68 s after the survivor stepped off with 0.67 s on its timer). Stood on (isBeingSteppedOn,
-- isCharacterStandingOnOther): a point of the line from where someone on their feet stands, along where they face,
-- at tenths of the second constant's first (0.3), is nearer than its constant to the zombie's spine (0.32), a calf
-- (0.18) or its head (0.28), seen from above (the bones of GameFacts.poses, in their order: head, spine, calves).
local standOn = Facts.formulas["ZombieOnGroundState.isCharacterStandingOnOther"]
local stepCheck = Facts.formulas["ZombieOnGroundState.DoCollisionBoneCheck"]
local reanimate = Facts.formulas["ZombieOnGroundState.startReanimateTimer"]
local THIRTY = 30 -- the thirty-FPS clock's ticks a second (getThirtyFPSMultiplier)

-- A door under zombies' thumps (ThumpState, IsoDoor.Thump): a zombie at it thumps with one of the game's thumps, picked
-- at an even chance as it starts (GameFacts.thumps: its clip and how many blows it lands in it); a blow takes the
-- zombie's strength off the door's health, but only with two or more zombies within 1.5 tiles of the thumper, itself
-- among them, and under superhuman strength twice their number more. A zombie's strength is its lore's (DoZombieStats:
-- superhuman 5, normal 3, weak 1, random 1 to 4). Smart zombies (lore cognition 1) open a door that is not locked.
local thumpRates = {}
for _, k in pairs(Facts.thumps) do thumpRates[#thumpRates + 1] = k.hits / k.seconds end
table.sort(thumpRates)
local thumpMean = 0
for _, r in ipairs(thumpRates) do thumpMean = thumpMean + r / #thumpRates end
-- A car under zombies' thumps (AttackVehicleState): one at the survivor's seat thumps the window of its door with one of
-- the game's car thumps (GameFacts.carThumps), each blow its strength off the window (VehicleWindow.damage), alone or
-- not, until it is broken; one anywhere else around the car thumps what is nearest it and never the survivor.
local carRates = {}
for _, k in pairs(Facts.carThumps) do carRates[#carRates + 1] = k.hits / k.seconds end
table.sort(carRates)
local carMean = 0
for _, r in ipairs(carRates) do carMean = carMean + r / #carRates end

-- A zombie's health as it is made, by the sandbox's toughness (IsoZombie.resetForReuse): tough,
-- normal, fragile, or random, each the least and most.
local newborn = Facts.formulas["IsoZombie.resetForReuse"]
Rules.toughness = {
    { newborn[3], newborn[3] + newborn[4] }, { newborn[5], newborn[5] + newborn[6] },
    { newborn[7], newborn[7] + newborn[8] }, { newborn[9], newborn[10] + newborn[11] },
}
Rules.TOUGHNESS_NORMAL = 2

-- Where zombies lunge from (IsoZombie's callback for the bLunge variable), a stomp's reach
-- (calculateAttackVars), and dragging down: how many attackers it takes (AddRandomDamageFromZombie's
-- fifteenth) and how near they count (getSurroundingAttackingZombies: the square of it).
local lungeFrom = Facts.formulas["IsoZombie.bLunge"]
local attackVars = Facts.formulas["CombatManager.calculateAttackVars"]
local dragged = Facts.formulas["BodyDamage.AddRandomDamageFromZombie"]
local draggers = Facts.formulas["IsoGameCharacter.getSurroundingAttackingZombies"]

-- Running into a zombie (IsoMovingObject.separate): on the run, however it comes, a survivor within the two
-- bodies' widths (IsoMovingObject's, as made, and IsoZombie's) of a zombie that is on its feet and does not
-- reel from a blow bumps it, and the zombie reels (GameFacts.reactions.bumped). Walking bumps nobody. The survivor
-- goes on as its body faces (BumpedState) and falls only sprinting; within reach of two at once (it bumps them in turn
-- every frame, and the chance grows with every one in a row until it is certain); or with a chance (Rules.bumpFall) when
-- its last bump is not over for the 21st of the 20th constant's milliseconds (1.5 s).
local separate = Facts.formulas["IsoMovingObject.separate"]
local bodyWidth, zombieWidth = Facts.formulas["IsoMovingObject.<init>"][1], Facts.formulas["IsoZombie.<init>"][14]

-- The hand of a zombie that lunges as it comes over a fence or through a window (IsoGameCharacter.attackFromWindowsLunge):
-- how near it must be to the survivor (the third constant, one tile); the survivor staggers, and falls with the
-- seventh's chance (30), changed by its moodles, skills and traits, but the seventeenth's (5) at least, in the eighteenth (100).
local lungeHit = Facts.formulas["IsoGameCharacter.attackFromWindowsLunge"]
-- Which climbers lunge (IsoZombie.shouldDoFenceLunge): those less than the sixth constant (3.9 tiles) from their
-- target as they start, but for one in the second (3).
local climbLunge = Facts.formulas["IsoZombie.shouldDoFenceLunge"]

-- What a zombie's clothes keep off a blow: half their scratch and all their bite defence on the part
-- it hits (calculateTotalDefense), times the sandbox's factor, at most its cap.
local defense = Facts.formulas["CombatManager.calculateTotalDefense"]

-- How far a blow reaches: its MaxRange, measured to the nearest of a standing zombie's head, pelvis and
-- own place (CombatManager.getNearestTargetPosAndDot), and the third constant isMeleeAttackRange loads
-- (0.2) more for one lunging at the survivor. A lunging zombie's head leans toward the survivor
-- (GameFacts.leans), so its own place may be that much farther off (Rules.lean).
local meleeRange = Facts.formulas["IsoGameCharacter.isMeleeAttackRange"]

-- How many zombies a shove hits with a weapon in hand, and bare-handed, where the sandbox lets blows hit
-- several (CombatManager.calculateHitInfoList); else a blow hits one.
local hitList = Facts.formulas["CombatManager.calculateHitInfoList"]
Rules.shoveHits, Rules.unarmedShoveHits = hitList[1], hitList[2]

-- The press aims a blow at the floor at no zombie while a standing one with a target is this near in
-- front of the survivor (CombatManager.shouldIgnoreProneZombies): the player's "ignore prone zombies"
-- option's ranges (Core.getIgnoreProneZombieRange), the second the default's (read live in game).
local proneIgnore = Facts.formulas["Core.getIgnoreProneZombieRange"]

-- A shove's knock-down odds (the critical chance of one: IsoPlayer.calculateCritChance's
-- constants): the first (35) percent, less the ninth (5) per endurance and the tenth (5) per
-- heavy-load moodle level and the eleventh (1.3) per panic level, plus the twelfth (2) per
-- Strength level, whole percents. A weapon blow's: the weapon's own, less a 21st (third) of it with a two-hander
-- in one hand, then a 23rd (fifth) of what is left (chargeTime: a press that is not held), the 24th (3) per level
-- of its skill and the 31st, 32nd and 33rd (5, 5, 1.3) the moodles'; the 35th and 37th (6) the zombies' toughness,
-- tough ones' less, fragile ones' more; between the 38th (10) and the 39th (90).
local shoveOdds = Facts.formulas["IsoPlayer.calculateCritChance"]

-- A crawler's attack clips (GameFacts.bites).
local crawl = Facts.bites.crawler

-- The engine's clock (GameTime.getMultiplier): 1.6 a thirtieth of a second (getThirtyFPSMultiplier), 48 a second. What
-- counts in its ticks: how long a zombie remembers (IsoZombie.updateInternal), how fast one burns (ReduceHealthWhenBurning).
local TICKS = Facts.formulas["GameTime.getThirtyFPSMultiplier"][1] * THIRTY

-- A throwable going off (IsoTrap.triggerExplosion, drawCircleExplosion, explosion): its blast reaches the squares whose
-- middles are within its explosion range of its own (at most the first constant drawCircleExplosion loads, 15) and whose
-- line from it is clear, not a wall and not through a shut door; everyone on them, the thrower too, takes its power (at
-- most explosion's second, 100) over its third (20) to twice that (its fourth and fifth), plus the item's extra damage.
local blast, circle = Facts.formulas["IsoTrap.explosion"], Facts.formulas["IsoTrap.drawCircleExplosion"]

-- A throw (IsoGameCharacter.Throw, IsoMolotovCocktail, IsoPhysicsObject.update): what is thrown leaves the hand at the
-- throw's hit point (GameFacts.throw) from Throw's first constant (0.6) above the floor, at its second (0.4) of the way
-- to the corner of the aimed square a tick (a thirtieth of a second), no more than the weapon's reach along either axis,
-- with its item's scatter (IsoMolotovCocktail's second, 0.2, either way on each axis). Each tick it loses update's fourth
-- (a tenth) of its speed and goes its sixth (3) times what is left of a tick of what it lost, so it comes down 2.7 times 0.4
-- of the aimed way off; it falls at update's fifth (0.005) a tick more, to IsoMolotovCocktail's fifth (0.02), at
-- update's eighth (0.4) of that a tick, and goes off as it reaches the floor, or at its own timer wherever it is.
local throwAt, flying, physics = Facts.formulas["IsoGameCharacter.Throw"], Facts.formulas["IsoMolotovCocktail.<init>"],
    Facts.formulas["IsoPhysicsObject.update"]

-- A landing (FallingConstants, IsoGameCharacter.handleLandingImpact): see Rules.fall.
local heights, impactAt = Facts.formulas["FallingConstants.<clinit>"], Facts.formulas["FallingConstants.getIsoImpactSpeedFromHeight"]
local landed = Facts.formulas["IsoGameCharacter.handleLandingImpact"]

-- Burning (ReduceHealthWhenBurning): a zombie on fire loses its fire kill rate over the first constant (20) a tick.
local burning = Facts.formulas["IsoGameCharacter.ReduceHealthWhenBurning"]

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
    -- Lunges (IsoZombie's bLunge: within this, same floor, a clear line); how fast is a zombie's own
    -- (Model.lungeSpeed: its animation's).
    lungeRange = lungeFrom[1],
    -- A lunging climber's hand counts this near the survivor (Rules.climbing), which staggers.
    lungeHand = lungeHit[3],
    climbLunge = { within = climbLunge[6], chance = 1 - 1 / climbLunge[2] },
    -- Blows (CombatManager, weapon scripts).
    -- A weapon blow on a zombie on the floor does this many times the damage at least, or the
    -- weapon's own critical multiplier if more (processHitDamage).
    floorBonus = processHit[10],
    critLeast = 2,
    -- A blow's cone is measured from where the survivor looks (getDotWithForwardDirection takes
    -- getLookVector: the animated body and twist, not the facing), both as the press looks for
    -- a target (calcValidTargets) and where the blow lands: the weapon's MinAngle, divided by
    -- proneCone on a zombie on the floor. The press aims a blow at the floor only at a zombie
    -- on it that it finds there, in reach and in that cone (calculateAttackVars; bare hands
    -- stomp only within stompReach); otherwise the blow is a standing one, which hits no zombie
    -- on the floor, as one aimed at the floor hits no standing one (calculateHitListWeapon).
    proneCone = prone[1],
    -- A blow hits whatever is in reach when it lands, not when it is pressed: the engine works
    -- out the hit list again at the collision (CombatManager.attackCollisionCheck), nearest first,
    -- within its MaxRange (bare hands': shoveReach) of each zombie's nearest part, and lungeBonus
    -- more of one lunging at the survivor. It asks for no least distance there: the weapon's MinRange counts
    -- at the press, where a standing zombie found nearer than it (its nearest part) turns the
    -- swing into a shove (calculateAttackVars; traced: 16 of 119 chosen swings).
    lungeBonus = meleeRange[3],
    shoveCone = Facts.bareHands.angle,  -- the shove's cone: bare hands' MinAngle (0.5, 60 degrees)
    -- No blow is aimed at the floor while a standing zombie with a target is this near in front of
    -- the survivor (the player's option, read live: Sense.snapshot; this is its default).
    proneIgnore = proneIgnore[2],
    bodyGap = 0.3,           -- zombies close in this near, centre to centre (measured: bites started at 0.32)
    bumpReach = bodyWidth + zombieWidth,              -- on the run the survivor bumps a zombie this near
    bumpAgain = separate[20] * separate[21] / 1000,   -- ... and may fall, the last bump this little ago
    -- A stomp (the engine's floor attack bare-handed): its reach, how long it takes and when it lands
    -- (its animation node). Its damage: the profile's roll (getHitDamage's fifth, 0.7, to 1) plus the
    -- sixth (0.2) a Strength level, times the shoes' stomp power (the seventh, 0.5, barefoot).
    stompReach = attackVars[2], stompTime = Facts.stomp.clip / Facts.stomp.speed,
    stompHit = Facts.stomp.hit * Facts.stomp.clip / Facts.stomp.speed,
    stompRoll = hitDamage[5], stompStrength = hitDamage[6], stompBare = hitDamage[7],
    -- Repeated blows, and where a floor blow lands (Rules.hitWeight, Rules.floorPart).
    repeatFrom = repeated[3], repeatLess = repeated[4], repeatTimes = repeated[5],
    partDamage = { head = Facts.combat.HEAD_HIT_DAMAGE_SPLIT_MODIFIER, body = 1, legs = Facts.combat.LEG_HIT_DAMAGE_SPLIT_MODIFIER },
    boneReach = { boneReach[2], boneReach[3], boneReach[4], boneReach[5], boneReach[6], boneReach[7] },
    floorLength = boneCheck[1], stompLength = boneCheck[2], floorSamples = boneCheck[4], modelScale = modelScale,
    -- Standing on one on the floor (above): each bone's reach, by its place in GameFacts.poses (head, spine, calves),
    -- how far ahead the step reaches and in how many points, and the least and most a reanimate timer starts at (s).
    pinReach = { standOn[4], standOn[1], standOn[2], standOn[3] }, pinAhead = stepCheck[1], pinSamples = stepCheck[2],
    lieLeast = reanimate[2] / THIRTY, lieMost = (reanimate[2] + reanimate[1] - 1) / THIRTY, thirty = THIRTY,
    -- A door's thumps (above): the blows a second of one zombie's thumps, the least, the mean and the most; how many
    -- zombies must be by the thumper for a blow to count; each lore's strength (by the sandbox's number, 1 to 4).
    thumpLeast = thumpRates[1], thumpMean = thumpMean, thumpMost = thumpRates[#thumpRates], thumpersLeast = 2,
    carThumpLeast = carRates[1], carThumpMean = carMean, carThumpMost = carRates[#carRates],
    -- Getting up (GameFacts.getUp: the least and the most of each, at its pace and quick) and out of a car.
    getUp = Facts.getUp, sitDown = Facts.sitDown, carExit = Facts.carExit, carSwitch = Facts.carSwitch,
    zombieStrength = { 5, 3, 1, { 1, 4 } }, superhuman = 1, smartCognition = 1,
    -- How long a zombie remembers the survivor once it has lost sight of it (DoZombieStats, by the sandbox's Memory 1 to 4:
    -- long, normal, short, none; 5 any of them, 6 any but long), in the clock's ticks (TICKS a second): past it, it drops
    -- it for a target (updateInternal) and is after it no more.
    memory = { 1250, 800, 500, 25 }, memoryAny = 5, memoryNotLong = 6, ticks = TICKS,
    -- Two zombies' bodies keep this far apart, centre to centre (IsoMovingObject.separate, the two widths, as with the
    -- survivor's bump): through a doorway they come one after another this far behind each other.
    zombieGap = 2 * zombieWidth,
    -- A blast (above): how far it reaches at most, the power that counts at most, and its damage over the power.
    blastMost = circle[1], powerMost = blast[2], blastLeast = 1 / blast[3], blastHighest = blast[5] / blast[4],
    -- A throw (above): where it starts, its speed over the way aimed, how it slows and falls, its scatter; and the throw
    -- itself (GameFacts.throw: its clip, at its fixed speed, and the share of it at which what is thrown leaves the hand).
    throwUp = throwAt[1], throwPace = throwAt[2], flightDecay = physics[4], flightCarry = physics[6],
    flightGravity = physics[5], flightDrop = physics[8], flightTerminal = flying[5], throwScatter = flying[2],
    throwRelease = Facts.throw.hit * Facts.throw.clip / Facts.throw.speed, throwTime = Facts.throw.clip / Facts.throw.speed,
    scratchShare = defense[1], -- of a zombie's clothes' scratch defence that counts against a blow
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
    -- After a strike the survivor may move but not strike until the melee delay its animation sets as it
    -- ends (GameFacts: delay) has run down: the engine takes 0.625 off at its clock's multiplier, 1.6 a
    -- thirtieth of a second (updateInternal, getThirtyFPSMultiplier), so thirty a second. What is left of a
    -- weapon's the shove key cuts to shoveAfter (updatePlayerControls' rule), not a shove's or a stomp's.
    delayRate = 0.625 * Facts.formulas["GameTime.getThirtyFPSMultiplier"][1] * 30, shoveAfter = 2,
    stompDelay = Facts.stomp.delay,
    -- Being dragged down: this many zombies on the survivor at once, within dragNear of it.
    dragDown = dragged[15], dragNear = math.sqrt(draggers[1]),
    -- ZedWatch's own think step (the controller decides this often; a frame reflex in between).
    think = 0.2,
}

-- Measured or uncertain: worst, median and best case for the survivor.
Rules.profiles = {
    doom = {
        lungeShare = 1.05,       -- of its animation's pace a zombie lunges at (measured: Rules.MEASURED)
        hitReaction = 1.6,       -- s a hit zombie cannot bite (measured: Rules.MEASURED)
        shoveStagger = 0.62,     -- s a shoved zombie is out (measured: Rules.MEASURED)
        shovePush = 0.55,        -- tiles it reels back (measured: Rules.MEASURED)
        hitPush = 0,             -- tiles a hit pushes it back (measured) ...
        hitPushMost = 0.2,       -- ... and the most it may, for a blow at it while it reels (measured)
        -- Swings and shoves follow their animations (GameFacts): the blow is checked part way
        -- into the clip; these two are the measured rest.
        hitDelay = 0.04,         -- s from the animation's collision point to the blow landing (measured
                                 -- 0.01-0.035: axe 313-319 ms against 295 predicted, shove 140-160 against 125)
        release = 0.85,          -- share of the clip after which the survivor can act again (measured
                                 -- 0.80-0.83: axe 0.98 of 1.18 s, bat 0.78 of 0.97, shove 0.69 of 0.83)
        moveStart = 0.22,        -- s from standing to moving (measured) ...
        moveTurn = 0.42,         -- ... and when it must turn round to go there (measured)
        moveStop = 0.14,         -- s it goes on at its pace as it comes to a stand for a strike (measured)
        moveBack = 0.77,         -- s from going one way until it goes another, over two thirds of the way round (measured)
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
        biteNear = 0.06,         -- s a zombie goes on within the reach of its bite before it starts it (measured) ...
        biteNearMost = 0.08,     -- ... and the most
        biteLate = 0.18,         -- s a bite lands after its clips say (measured: Rules.MEASURED);
                                 -- a guard must last this much longer to cover it
        shoveSideShare = 0,      -- share of the engine's chance that a shove voids a side bite
        latency = 0.05,          -- s from a decision to the engine acting on it ...
        jitter = 0.02,           -- ... and up to this much more (the frame it lands in; the attack
                                 -- event fires in the frame of the request, measured): plans assume
                                 -- the latest, latency + jitter, and blows that must land on a
                                 -- zombie coming in also the soonest, at once
        knockdown = 0,           -- share of the game's knock-down chance that comes true
        crits = 0,               -- ... and of a weapon blow's critical chance (dice only: the arena's world)
        variants = true,         -- of the attacks the engine may play, the latest and the longest
        damage = 0.85,           -- of the expected damage a blow does
        healthShare = 1,         -- where in the range its toughness gives a zombie of unknown health lies
        stompLuck = 0,           -- where in its range a stomp's roll lies
        luck = 0,                -- ... and any other roll of the engine's that goes for or against the survivor: a
                                 -- blast's damage, a landing's (0 the worst end, 1 the best)
        downFall = 2.0, downLie = 0.9, downGetUp = 2.0, -- s a knocked-down zombie falls, lies and gets up
                                 -- (measured: Rules.MEASURED)
        bumpFall = math.huge,    -- times the chance that a bump ends in a fall: any comes true
        bumpStart = 0.1,         -- s from setting off on the run until it bumps what is at hand (measured: Rules.MEASURED)
        bumpTime = 0.5,          -- s the survivor is bumping, and can do nothing else (measured) ...
        bumpPace = 2.9,          -- ... going on at this pace (tiles/s, measured)
        bumpStagger = 2.07,      -- s a bumped zombie is out (measured)
        fallTime = 1.6,          -- s down after a fall (measured: Rules.MEASURED)
        recoil = 2.0,            -- s the survivor cannot act after a bite (measured: Rules.MEASURED)
        combatRoll = 1.1,        -- the engine's per-swing speed roll (from its bytecode: below)
        rangeMargin = 0.05,      -- a blow beyond its reach minus this misses
        leanShare = 0,           -- where in its clip's range the lean of a lunging zombie lies that a blow
                                 -- reaches farther by ...
        leanMostShare = 1,       -- ... and the one that brings it inside a weapon's MinRange
        timing = 0.1,            -- a blow stops a bite only landing this much before it
        climbLate = 0.33, climbSoon = 0, -- s later than its clips say that a climbing zombie lies down, and is up (measured)
    },
    normal = {
        lungeShare = 1, healthShare = 0.5, stompLuck = 0.5, luck = 0.5, downFall = 2.1, downLie = 2.0, downGetUp = 2.3, hitReaction = 2.5, shoveStagger = 0.72, shovePush = 0.7, hitPush = 0.02, hitPushMost = 0.1,
        hitDelay = 0.025, release = 0.82, moveStart = 0.12, moveTurn = 0.25, moveStop = 0.14, moveBack = 0.37, turnRate = 3.4, turnIdleRate = 4.7, idleWait = 0, idleWaitAbout = 0.04, turnCarry = 0, turnCarryAngle = 0, biteNear = 0.06, biteNearMost = 0.06, biteLate = 0.08, shoveSideShare = 1,
        latency = 0.02, jitter = 0.02,
        knockdown = 1, crits = 1, damage = 1, bumpFall = 1, bumpStart = 0.06, bumpTime = 0.46, bumpPace = 2.9, bumpStagger = 2.1, fallTime = 1.1,
        recoil = 1.5, rangeMargin = 0, leanShare = 0.5, leanMostShare = 0.5, timing = 0.08, combatRoll = 1.15, climbLate = 0.06, climbSoon = 0.06,
    },
    happy = {
        lungeShare = 1, healthShare = 0, stompLuck = 1, luck = 1, downFall = 2.2, downLie = 2.9, downGetUp = 2.5, hitReaction = 2.8, shoveStagger = 0.85, shovePush = 1.05, hitPush = 0.13, hitPushMost = 0.13,
        hitDelay = 0.015, release = 0.8, moveStart = 0.06, moveTurn = 0.13, moveStop = 0.14, moveBack = 0.2, turnRate = 4.4, turnIdleRate = 5.4, idleWait = 0, idleWaitAbout = 0, turnCarry = 0, turnCarryAngle = 0, biteNear = 0.06, biteNearMost = 0.06, biteLate = 0, shoveSideShare = 1,
        latency = 0, jitter = 0,
        knockdown = 1, crits = 0, damage = 1.15, bumpFall = 0, bumpStart = 0.03, bumpTime = 0.4, bumpPace = 2.9, bumpStagger = 2.15, fallTime = 1.0,
        recoil = 1.47, rangeMargin = -0.05, leanShare = 1, leanMostShare = 0, timing = 0.05, combatRoll = 1.2, climbLate = 0, climbSoon = 0.33,
    },
}

-- Measured in game (Measured.lua, written from the lab's combat traces by `zw-lab calibrate`):
-- doom takes the worst reading the game has shown, normal the median, happy the best; which
-- end is worse for the survivor is given here (either: every profile takes the median), and what part of a reading the engine's own
-- facts already account for (taken off, never below none). With fewer than MIN_MEASURED
-- readings, a profile keeps its own value above.
Rules.MIN_MEASURED = 20
Rules.MEASURED = {   -- profile value = { Measured quantity, which end is worse, accounted for }
    hitReaction = { "hitReaction", "shorter" },   -- a zombie reeling from a blow comes on again sooner
    shoveStagger = { "shoveStagger", "shorter" }, -- a shoved zombie comes on again sooner
    shovePush = { "shovePush", "shorter" },       -- ... and is moved less far away
    hitPush = { "hitPush", "shorter" },           -- a blow moves a zombie less far away ...
    hitPushMost = { "hitPush", "longer" },        -- ... or farther, out of reach of the next
    moveStart = { "moveStart", "longer" },        -- the survivor gets under way later
    moveTurn = { "moveTurn", "longer" },          -- ... turning round to go
    moveStop = { "moveStop", "either" },          -- it goes on as it comes to a stand: nearer, or farther, may be worse
    moveBack = { "moveBack", "longer" },          -- on its way, it goes back, or nearly, later
    recoil = { "recoil", "longer" },              -- the survivor reels longer after a bite
    bumpStart = { "bumpStart", "longer" },        -- the survivor, setting off on the run, bumps what is at hand later
    bumpTime = { "bump", "longer" },              -- it is bumping longer ...
    bumpPace = { "bumpPace", "either" },          -- ... and goes on farther, or less far: either may be worse
    bumpStagger = { "bumpStagger", "shorter" },   -- a bumped zombie comes on again sooner
    fallTime = { "fall", "longer" },              -- a fall keeps it down longer (the fall and getting up)
    turnRate = { "turn", "slower" },              -- the look turns to a new facing slower during a strike
    turnIdleRate = { "turnIdle", "slower" },      -- ... and standing idle
    idleWait = { "idleWait", "longer" },          -- a body come to stand idle waits longer before it turns
    idleWaitAbout = { "idleWaitAbout", "longer" }, -- ... or turns about
    turnCarry = { "turnCarry", "longer" },         -- a body still turning carries on its turn longer
    turnCarryAngle = { "turnCarryAngle", "longer" }, -- ... and farther
    biteNear = { "biteNear", "either" },          -- a zombie starts its bite a moment within reach: nearer, or not, may be worse ...
    biteNearMost = { "biteNear", "longer" },      -- (... as near as it may)
    biteLate = { "biteLand", "longer", Rules.engine.biteLand }, -- a bite lands later than its clips say
    damage = { "damage", "less" },                -- a blow does a zombie less of what the formula expects
    lungeShare = { "lunge", "longer" },           -- a zombie lunges faster than its animation's pace
    downFall = { "downFall", "shorter" },         -- a knocked-down zombie is up again sooner: it falls ...
    downLie = { "downLie", "shorter" },           -- ... lies ...
    downGetUp = { "downGetUp", "shorter" },       -- ... and gets up faster
    climbLate = { "climbLate", "longer" },         -- a climbing zombie lies down later than its clips say ...
    climbSoon = { "climbLate", "shorter" },        -- ... and stands up again, and is done, less late
    crawlerReact = { "crawlerReact", "shorter" },  -- a crawler's attack takes hold sooner ...
    crawlerReactLate = { "crawlerReact", "longer" }, -- (... or later: from a survivor coming nearer)
    crawlerReel = { "crawlerReel", "longer" },     -- ... for longer ...
    crawlerAgain = { "crawlerAgain", "shorter" },  -- ... and it attacks again sooner
}
for name, how in pairs(Rules.MEASURED) do
    local m = Measured[how[1]]
    if m and (m.n or 0) >= Rules.MIN_MEASURED then
        local worst, best = m.min, m.max
        if how[2] == "longer" then worst, best = m.max, m.min
        elseif how[2] == "either" then worst, best = m.median, m.median end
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
    p.crawlerReactLate = p.crawlerReactLate or p.crawlerReact
    p.crawlerReel = p.crawlerReel or p.recoil
    p.crawlerAgain = p.crawlerAgain or played(crawl.start) + played(crawl.success)
end

-- How long a crawler reels from a blow it lives through, its attack over: the hit reaction's clip
-- for one on its back or on its front (GameFacts.reactions; two traced cases ran 0.71-0.72 s):
-- doom the shorter, happy the longer.
do
    local reel = Facts.reactions.crawler
    local short, long = played(reel.back), played(reel.front)
    if short > long then short, long = long, short end
    Rules.profiles.doom.crawlerHit, Rules.profiles.normal.crawlerHit, Rules.profiles.happy.crawlerHit = short, (short + long) / 2, long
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
-- How far a lunging zombie of walk type `walk` (nil: as most do) leans toward the survivor: how much
-- farther off than a blow's reach its own place may be (its lean, and the engine's bonus on a lunging
-- one), and how much nearer than its own place its nearest part may be, for a weapon's MinRange. (The
-- profiles hold the same for one that bites, biteLeanMost.)
local function leanAt(range, share) return (range[1] + (range[2] - range[1]) * share) * modelScale end
function Rules.lean(walk, R)
    R = R or Rules.doom
    local l = Facts.leans.lunge[walk or ""] or Facts.leans.lunge.default
    return leanAt(l, R.leanShare) + Rules.engine.lungeBonus, leanAt(l, R.leanMostShare)
end

-- The same for one that has reeled from a blow for `t` seconds: thrown back first, it leans in again, as its
-- reaction's clips have it between the two moments about then (neither, once it is over).
local reel = Facts.leans.hit
function Rules.reelLean(t, R)
    R = R or Rules.doom
    local k = math.floor(math.max(0, t) / reel.step + 1e-9) + 1
    local n = #reel.least
    if k > n then return 0, 0 end
    local after = math.min(k + 1, n)
    local range = { math.min(reel.least[k], reel.least[after]), math.max(reel.most[k], reel.most[after]) }
    return math.max(0, leanAt(range, R.leanShare)), math.max(0, leanAt(range, R.leanMostShare))
end

-- A knocked-down zombie is up again after its fall, lying and getting up; it counts as on the floor (the
-- engine's isProne: GameFacts.reactions.floor, checked against the traces) only from part way through its fall
-- (fallStands s of it) until part way through getting up (riseStands s before it comes on): doom the least time,
-- happy the most. One whose own lunge is not known lunges, and leans, as most do. A shove reaches as far as bare
-- hands' MaxRange.
local onFloor = Facts.reactions.floor
for name, p in pairs(Rules.profiles) do
    local worst = name == "doom" and 1 or name == "happy" and 0 or 0.5
    p.down = p.downFall + p.downLie + p.downGetUp
    -- How soon one that was stood on gets up once stepped off: whatever its timer has left, which, its timer started
    -- again and again as it lay stood on, is at the soonest none, at the most the longest a timer starts at, and in
    -- the median (the time left at a moment taken at random from a run of timers each lieLeast to lieMost long) a
    -- quarter of the least and most together.
    local e = Rules.engine
    p.offRise = name == "doom" and 0 or name == "happy" and e.lieMost or (e.lieLeast + e.lieMost) / 4
    -- How fast zombies thump a door: at the worst all with the quickest thump, at the best the slowest, as a rule the mean.
    p.thumpRate = name == "doom" and e.thumpMost or name == "happy" and e.thumpLeast or e.thumpMean
    p.carThumpRate = name == "doom" and e.carThumpMost or name == "happy" and e.carThumpLeast or e.carThumpMean
    p.fallStands = onFloor.fall[1] + (onFloor.fall[2] - onFloor.fall[1]) * worst
    p.riseStands = math.max(0, p.downGetUp - (onFloor.rise[2] + (onFloor.rise[1] - onFloor.rise[2]) * worst))
    p.lungeSpeed = Facts.speeds.lunge.default * p.lungeShare
    p.lungeLean, p.leanMost = Rules.lean(nil, p)
    p.biteLeanMost = { start = leanAt(Facts.leans.bite.start, p.leanMostShare), success = leanAt(Facts.leans.bite.success, p.leanMostShare) }
    -- One that has been run into, from the front or from behind.
    local bumped = Facts.leans.bumped
    bumped = { math.min(bumped.front[1], bumped.behind[1]), math.max(bumped.front[2], bumped.behind[2]) }
    p.bumpLean, p.bumpLeanMost = math.max(0, leanAt(bumped, p.leanShare)), math.max(0, leanAt(bumped, p.leanMostShare))
    -- A lunging climber's hand: how far off its own place it is, how long the survivor staggers from it, and the
    -- chance that it falls.
    local lunge, stagger = Facts.climbs.fence.lunge, Facts.climbs.stagger
    p.handOff = leanAt(lunge.hand, worst)
    p.climbStruck = Facts.climbs.struck
    p.lungeStagger = worst * math.max(stagger.front, stagger.behind) + (1 - worst) * math.min(stagger.front, stagger.behind)
    p.lungeFall = name == "doom" and 1 or (name == "happy" and lungeHit[17] or lungeHit[7]) / lungeHit[18]
    p.shoveReach = Facts.bareHands.range - p.rangeMargin
end

-- How long a zombie that is knocked down, or getting up, stays so under R: the rest of what it is at (`held` seconds into
-- the engine's `state`: falling, lying or getting up; reeling, it was struck as it lay or is falling) and what comes after.
function Rules.downLeft(state, held, R, lie)
    R, state, held = R or Rules.doom, state or "", held or 0
    local left
    if state:find("GetUp", 1, true) then left = R.downGetUp - held
    -- (Its own reanimate timer, where the game lets it be read: Sense.lieLeft.)
    elseif state:find("OnGround", 1, true) and lie then left = lie + R.downGetUp
    elseif state:find("OnGround", 1, true) then left = R.downLie - held + R.downGetUp
    elseif state:find("HitReaction", 1, true) then left = math.min(R.climbStruck, R.downFall) - held + R.downLie + R.downGetUp
    else left = R.downFall - held + R.downLie + R.downGetUp end
    return math.max(0.1, left)
end

-- A zombie's strength under the sandbox's lore (`lore`: Sense.lore) and profile R: a random lore's at its most at the
-- worst, its least at the best.
local function zombieStrength(lore, R)
    local strength = Rules.engine.zombieStrength[lore.strength or 2] or Rules.engine.zombieStrength[2]
    if type(strength) == "table" then
        strength = R.name == "doom" and strength[2] or R.name == "happy" and strength[1] or (strength[1] + strength[2]) / 2
    end
    return strength
end

-- How long (s) a shut door holds, with `health` left (the door's and its barricades': Sense.entryHealth), against `k`
-- zombies thumping it together, under the sandbox's lore (`lore`: Sense.lore, its strength and cognition) and profile
-- R: for good with fewer than two of them; not at all against smart zombies unless it is locked; else its health over
-- their blows a second.
function Rules.doorHolds(health, k, lore, R, locked)
    R, lore = R or Rules.doom, lore or {}
    local e = Rules.engine
    if lore.cognition == e.smartCognition and not locked then return 0 end
    if k < e.thumpersLeast then return math.huge end
    local blow = zombieStrength(lore, R) + (lore.strength == e.superhuman and 2 * k or 0)
    return math.max(0, health) / (k * R.thumpRate * blow)
end

-- How long (s) until a zombie is in through a window (IsoWindow.Thump): one already open or broken is climbed through
-- at once, as is one smart zombies open (not locked); a shut one takes each blow of each of the `k` thumping it, alone
-- or not, the zombie's strength off its health (`health`: its own and its barricades'), and breaks when that is gone.
-- Then the climb through, until the first is free inside (Rules.climbing).
function Rules.windowHolds(health, k, lore, R, locked, open)
    R, lore = R or Rules.doom, lore or {}
    local climb = Rules.climbing({ kind = "window" }, 0, R).over
    if k < 1 then return math.huge end
    if open or (lore.cognition == Rules.engine.smartCognition and not locked) then return climb end
    return math.max(0, health) / (k * R.thumpRate * zombieStrength(lore, R)) + climb
end

-- How long (s) a car holds the survivor in it against `k` zombies (Sense.vehicle, as AttackVehicleState.isPassengerExposed
-- has it): not at all where its seat is open to them (its door open or gone, or the door's window open, broken or gone);
-- for good where its seat has no door, or a door with no window; else, all of them at its seat at the worst, its window's
-- health over their blows a second, each its strength.
function Rules.carHolds(car, k, lore, R)
    R, lore = R or Rules.doom, lore or {}
    if car.exposed then return 0 end
    if not car.health or k < 1 then return math.huge end
    return math.max(0, car.health) / (k * R.carThumpRate * zombieStrength(lore, R))
end

-- How long (s) getting up takes (Rules.engine.getUp): from furniture or the ground, quick or at its pace, the longest at
-- the worst, the shortest at the best, as a rule between.
function Rules.getUpTime(furniture, quick, R)
    R = R or Rules.doom
    local g = Rules.engine.getUp
    local span = furniture and (quick and g.furnitureQuick or g.furniture) or (quick and g.groundQuick or g.ground)
    if R.name == "doom" then return span[2] elseif R.name == "happy" then return span[1] end
    return (span[1] + span[2]) / 2
end

-- How long (s) sitting down on the ground takes (player/sitonground's sit_in clips): the longest under doom, the shortest
-- under happy, between them under normal.
function Rules.sitDownTime(R)
    R = R or Rules.doom
    local span = Rules.engine.sitDown
    if R.name == "doom" then return span[2] elseif R.name == "happy" then return span[1] end
    return (span[1] + span[2]) / 2
end

-- How long (s) the room the survivor is shut in (Sense.shutIn) holds against `k` zombies outside it, all of them at its
-- weakest door or window (as Rules.doorHolds and windowHolds have each), and which entry that is (the gate they come
-- in by); forever, and none, when no entry of it gives to them.
function Rules.shutHolds(shut, k, R)
    local least, gate = math.huge, nil
    for _, e in ipairs(shut.entries) do
        local h = e.kind == "door" and Rules.doorHolds(e.health, k, shut.lore, R, e.locked)
            or Rules.windowHolds(e.health, k, shut.lore, R, e.locked, e.open)
        if h < least then least, gate = h, e end
    end
    return least, gate
end

-- A zombie's climb over a fence or in through a window (GameFacts.climbs, checked against the traces).
-- `climb` = { kind ("fence" or "window"), outcome (what the engine has become of it, set as it starts: "success",
-- "lunge" or "obstacle"; of anything else it is not known when it lies on the floor, and it may lunge), started
-- (it has come over the top) }, `t` seconds into coming up to the top, or (started) since it came over it. What
-- is left of it, each in seconds from now (a past one negative): over (it is done, and free), flop and up (it lies
-- on the floor from the one until the other: to be counted on, none when they are equal), check and
-- checkTo (its hand is checked between them, at `R.handOff` from its own place, nil when never), and how far it
-- still comes: `come`, tiles from `from` (it is over the top) until `by`, then `rest` until `still`.
function Rules.climbing(climb, t, R)
    R = R or Rules.doom
    local kind = Facts.climbs[climb.kind] or Facts.climbs.fence
    local c = kind[climb.outcome or ""]
    local known = c ~= nil
    c = c or kind.lunge
    local into = climb.started and t or t - kind.start
    local out = { over = c.over + R.climbSoon - into }
    out.flop, out.up = out.over, out.over
    if known then
        out.flop, out.up = c.floor[1] + R.climbLate - into, c.floor[2] + R.climbSoon - into
    end
    local by, come = c.still, c.travel
    if c.check then
        out.check, out.checkTo = c.check + R.climbSoon - into, c.check + R.climbLate - into
        by, come = c.check, c.reached
    end
    out.from, out.by, out.still = math.max(0, -into), by - into, c.still - into
    local gone = math.max(0, math.min(1, into / by))
    out.come = come * (1 - gone)
    out.rest = (c.travel - come) * (1 - (c.still > by and math.max(0, math.min(1, (into - by) / (c.still - by))) or 1))
    return out
end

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
-- endurance, heavy, drunk, pain (moodle levels), and trait flags such as clumsy, graceful,
-- obese, overweight, underweight, veryUnderweight, thickSkinned, axeman }, plus the held
-- weapon's baseSpeed, axe, oneHandedTwoHander, the survivor's chopSpeed and, in game, the engine's
-- own engineSpeed.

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

local exertion = Facts.formulas["IsoPlayer.updateEndurance"]
local sprintLevel = Facts.formulas["IsoGameCharacter.canSprint"][5]
local tiredWalkLevel = exertion[37]
local unscaledUpdates = 1 / Facts.formulas["GameTime.getRealworldSecondsSinceLastUpdate"][1]
local pacingByFitness = Facts.formulas["IsoGameCharacter.getPacingMod"]
local recoveryByFitness = Facts.formulas["IsoGameCharacter.getRecoveryMod"]

Rules.sprintFloor = Facts.moodles.ENDURANCE[sprintLevel]

function Rules.sprintLimit(reserve)
    return math.max(Rules.sprintFloor, reserve or 0)
end

-- IsoPlayer.updateEndurance, in endurance per real second. Positive rates spend endurance.
-- getPacingMod, getHyperthermiaMod and getRecoveryMod are the character's own replies in Sense.
function Rules.exertion(me, fitness)
    local c = me.exertion or {}
    fitness = fitness or 5
    local pacing = c.pacing or (fitness == 0 and pacingByFitness[21] or pacingByFitness[fitness * 2])
    local recovery = c.recovery or recoveryByFitness[fitness * 2 + 2]
    local load, fatigue = me.heavyLoad or 0, c.fatigue or 0
    local trait = c.athletic and exertion[6] or c.overweight and exertion[5] or exertion[4]
    local asthma = c.asthmatic and exertion[9] or exertion[8]
    local ticks = c.ticks or TICKS
    local runBase = c.runBase or Facts.endurance.run
    local sprintBase = c.sprintBase or Facts.endurance.sprint
    local recoverBase = c.recoverBase or Facts.endurance.recover
    local common = trait * pacing * (c.heat or 1) * asthma * ticks
    local loss = common * exertion[7] * exertion[10] * (load > 0 and exertion[10 + load] or 1)
    local stand = recoverBase * recovery * (c.regen or 1) * ticks
    local walkLoad = load > exertion[17] and
        runBase * common * exertion[23] * exertion[28] * exertion[23 + load] / exertion[29] or 0
    local tiredWalk = runBase / exertion[40] * (c.updates or unscaledUpdates)
    local sitting = Facts.formulas["IsoPlayer.updateEnduranceWhileSitting"]
    if c.unlimited then loss, stand, walkLoad, tiredWalk = 0, 0, 0, 0 end
    local sprint = sprintBase * loss
    local walkLoss = c.dragging and sprint or walkLoad
    local walkRegen = load <= exertion[38] and stand * (1 - fatigue) / exertion[39] or 0
    return {
        run = c.dragging and sprint or runBase * loss, sprint = sprint, runBase = runBase,
        walk = walkLoss - walkRegen, sneak = walkLoss * exertion[2] - walkRegen,
        tiredWalk = walkLoss + tiredWalk, tiredSneak = (walkLoss + tiredWalk) * exertion[2],
        stop = load <= exertion[33] and -stand * (1 - fatigue * exertion[32]) or 0,
        sit = -stand * Facts.formulas["ZomboidGlobals.<clinit>"][1] * (sitting[1] - fatigue * sitting[2]),
        unlimited = c.unlimited,
    }
end

-- Integrate an actual gait, including the point at which tired walking changes rate.
function Rules.travel(c, gait, e, seconds)
    local rate = c[gait]
    if gait == "walk" or gait == "sneak" then
        local boundary = Facts.moodles.ENDURANCE[tiredWalkLevel]
        local tired = gait == "walk" and c.tiredWalk or c.tiredSneak
        if e <= boundary then
            rate = tired
        elseif rate > 0 then
            local fresh = (e - boundary) / rate
            if fresh < seconds then return math.max(0, boundary - tired * (seconds - fresh)) end
        end
    end
    return math.max(0, math.min(1, e - rate * seconds))
end

-- IsoGameCharacter.calculateCombatSpeed: 0.8 x the weapon's BaseSpeed (x 0.77 for a
-- two-hander in one hand, x the chop speed for an axe: 1.0 with the Axeman trait, else 0.8),
-- less 0.07 per endurance and per heavy-load moodle level, plus 0.03 per weapon-skill level
-- and 0.02 per Fitness level, x 0.95 with a bag in the off hand, times the per-swing roll
-- (`roll`, default the profile's) and the body temperature's modifier (`thermo`, read live in
-- game), between 0.8 and 1.6; then x 1.2 for a heavy two-hander. Clothing and arm injuries
-- also slow it, through values the engine keeps private: in game the engine's own answer at its
-- fastest roll (`engineSpeed`, Sense.engineSpeed) stands for all of it but the roll.
function Rules.combatSpeed(c, R, roll)
    R = R or Rules.doom
    c = c or {}
    if c.engineSpeed then
        local k = c.weaponType == "heavy" and c.twoHanded and SPEED.heavy or 1
        return math.max(SPEED.least * k, math.min(SPEED.most * k, c.engineSpeed * (roll or R.combatRoll or SPEED.rollLow) / SPEED.rollHigh))
    end
    local s = SPEED.base * (c.baseSpeed or 1)
    if c.oneHandedTwoHander then s = s * SPEED.oneHand end
    -- An axe swings at the survivor's chop speed (IsoGameCharacter.getChopTreeSpeed, read live in
    -- game: 1.0 with the Axeman trait, else 0.8).
    if c.axe then s = s * (c.chopSpeed or 0.8) end
    s = s - SPEED.endurance * (c.endurance or 0) - SPEED.heavyLoad * (c.heavy or 0)
        + SPEED.skill * (c.weaponLevel or 0) + SPEED.fitness * (c.fitness or 0)
    if c.bagInHand then s = s * SPEED.bag end
    -- (For a weapon not in the hands, what the engine keeps private, its clothing's and arm injuries' share, measured on
    -- the one in them: Sense.privateShare.)
    s = s * (roll or R.combatRoll or SPEED.rollLow) * (c.thermo or 1) * (c.privateShare or 1)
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

-- The melee delay of an attack whose animation gives none: the two-handed attack's.
Rules.DELAY = Facts.attacks["2handed"].delay

-- The timing of character c's strikes with its weapon (c carries the weapon's weaponType,
-- baseSpeed, axe, twoHanded, oneHandedTwoHander): seconds from the moment the engine starts
-- each move until its blow lands and until the survivor can act again, under rules R.
-- `hitEarly` is the soonest a swing's blow can land at all (the engine's fastest roll, a critical
-- swing, and the least event delay): a blow planned to land on a zombie coming in must reach it
-- then too.
-- `delay`, `floorDelay` and `shoveDelay`: how long after a swing, a floor swing and a shove is over the
-- next strike may be pressed (the melee delay).
--   { swing, hitAt, hitEarly, floorSwing, floorHitAt, floorHitEarly, shove, shoveHitAt, delay, floorDelay, shoveDelay }
function Rules.timing(c, R)
    R = R or Rules.doom
    c = c or {}
    local a = Rules.attack(c.weaponType)
    local clip = clipFor(a, c, R)
    local fastest = clipFor(a, c, R, SPEED.rollHigh) / SPEED.critical
    -- The engine plays one of the type's attacks (GameFacts: default, overhead, stab, critical):
    -- under doom the one that lands latest, and the longest.
    local late, long = a.hit * clip, clip
    if R.variants and a.late then late = a.late.hit * clipFor(a.late, c, R) end
    if R.variants and a.long then long = clip * a.long / a.clip end
    local floor = a.floor or a
    local floorClip = clipFor(floor, c, R)
    local sh = Rules.shoveAnim(c.unarmed and "default" or c.weaponType)
    local shoveClip = clipFor(sh, c, R)
    return {
        swing = long * R.release, hitAt = late + R.hitDelay,
        hitEarly = a.hit * fastest + (Rules.happy and Rules.happy.hitDelay or 0),
        floorSwing = floorClip * R.release, floorHitAt = (floor.hit or a.hit) * floorClip + R.hitDelay,
        floorHitEarly = (floor.hit or a.hit) * clipFor(floor, c, R, SPEED.rollHigh) / (floor.speed == "combat" and SPEED.critical or 1)
            + (Rules.happy and Rules.happy.hitDelay or 0),
        shove = shoveClip * R.release, shoveHitAt = sh.hit * shoveClip + R.hitDelay,
        delay = (a.delay or Rules.DELAY) / R.delayRate, floorDelay = (floor.delay or a.delay or Rules.DELAY) / R.delayRate,
        shoveDelay = (sh.delay or Rules.DELAY) / R.delayRate,
    }
end

-- A weapon's strikes timed for a character under R: its profile (`prof`: Sense.weaponProfile's) says what it is, the
-- character how fast it swings; without a character, a swing time the profile carries (learned in game) scales the
-- blow. One place for every grain the model is played at (Brain.state, Rollout.cast).
function Rules.timed(prof, c, R)
    local cw = {}
    for k, v in pairs(c or {}) do cw[k] = v end
    cw.weaponType, cw.unarmed = prof.weaponType or cw.weaponType, prof.unarmed
    if prof.baseSpeed then cw.baseSpeed = prof.baseSpeed end
    if prof.axe ~= nil then cw.axe = prof.axe end
    if prof.twoHanded ~= nil then cw.twoHanded = prof.twoHanded end
    local tm = Rules.timing(cw, R)
    local k = 1
    if prof.swing and not prof.unarmed and not c then k = prof.swing / tm.swing end
    return {
        swing = tm.swing * k, hitAt = tm.hitAt * k, hitEarly = tm.hitEarly * k,
        floorSwing = tm.floorSwing * k, floorHitAt = tm.floorHitAt * k, floorHitEarly = tm.floorHitEarly * k, shove = tm.shove, shoveHitAt = tm.shoveHitAt,
        delay = tm.delay, floorDelay = tm.floorDelay, shoveDelay = tm.shoveDelay,
    }, cw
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

-- The profile describes the first contact at damageAt. Sim and the arming
-- estimate share the reach adjustment, hit-list split and floor multiplier.
function Rules.weaponBlow(prof, distance, rank, R, base, share)
    local reach = prof.maxRange or prof.range
    local at = prof.damageAt or (prof.range - R.rangeMargin)
    return (base or prof.damage) * (share or R.damage)
        * Rules.rangeDel(distance, reach) / Rules.rangeDel(at, reach) / (rank or 1)
end

function Rules.weaponCriticalMultiplier(prof, R)
    return math.max(R.critLeast, prof.critMultiplier or 0)
end

-- At each possible earlier finish, consider which single criticals would
-- have made the contacts so far lethal. Damage and odds can change between
-- runs as the edge and endurance change. Ignore combinations of small
-- criticals and rolls beyond the encounter's playing window.
function Rules.criticalSavings(health, hits, runs, multiplier, horizon, R, pause)
    local saved, time, elapsed, clear = 0, 0, 0, 0
    local rolls, finishes, n = {}, {}, 0
    for _, run in ipairs(runs) do
        for _ = 1, run.contacts do
            pause()
            n = n + 1
            elapsed = elapsed + run.cycle
            saved, time = saved + clear, time + clear * run.cycle
            hits = hits + 1
            local damage = run.damage * Rules.hitWeight(hits, R)
            health = health - damage
            if health <= 1e-9 then
                finishes[#finishes + 1] = { contacts = n, probability = 1 - clear }
                return saved, time, finishes
            end
            if elapsed <= horizon then
                rolls[#rolls + 1] = { extra = damage * (multiplier - 1), miss = 1 - run.chance }
                local remains = 1
                for _, roll in ipairs(rolls) do
                    if roll.extra >= health then remains = remains * roll.miss end
                end
                local now = 1 - remains
                if now > clear then finishes[#finishes + 1] = { contacts = n, probability = now - clear } end
                clear = now
            else
                -- The possible early finishes have already been collected.
                -- The remaining ordinary work supplies the last finish.
                local count = 0
                for _, tail in ipairs(runs) do
                    local next = count + tail.contacts
                    local rest = math.max(0, next - math.max(n, count))
                    time = time + rest * clear * tail.cycle
                    count = next
                end
                saved = saved + (count - n) * clear
                finishes[#finishes + 1] = { contacts = count, probability = 1 - clear }
                return saved, time, finishes
            end
        end
    end
    return saved, time, finishes
end

function Rules.weaponFloorMultiplier(prof, R)
    return math.max(R.floorBonus, prof.critMultiplier or 0)
end

-- The pose and covered part used by a floor contact, shared with Sim.
Rules.weaponLength = 0.4
function Rules.floorPose(z, ux, uy)
    if z.hx then return z.pose or (z.crawling and "crawl") or "back", z.hx, z.hy end
    if z.crawling then return "crawl", -ux, -uy end
    return "back", ux, uy
end

function Rules.floorBlow(prof, z, me, d, k, R, base, rng)
    local dx, dy = z.x - me.x, z.y - me.y
    local length = math.sqrt(dx * dx + dy * dy)
    local ux, uy = me.fx or 1, me.fy or 0
    if length > 1e-6 then ux, uy = dx / length, dy / length end
    local pose, hx, hy = Rules.floorPose(z, ux, uy)
    local tool = not prof.unarmed and (prof.length or Rules.weaponLength) or nil
    local least
    local function part(off, mirror)
        local p = Rules.floorPart(pose, hx, hy, ux * off, uy * off, ux, uy, tool, mirror, R)
        local v = p and R.partDamage[p] * ((p == "head" and z.takesHead or p == "legs" and z.takesLegs or z.takes) or 1) or 0
        if not least or v < least then least = v end
    end
    part(d, 1)
    if not rng then
        part(d, -1); part(d + R.rangeMargin, 1); part(d + R.rangeMargin, -1)
    end
    local damage
    if prof.unarmed then
        damage = (prof.stomp or Rules.stomp(nil, R)) * Rules.rangeDel(d, prof.maxRange or prof.range or 1)
    else
        local share = (rng and (R.crits or 0) > 0) and 1 or R.damage
        damage = Rules.weaponBlow(prof, d, k, R, base, share) * Rules.weaponFloorMultiplier(prof, R)
    end
    return damage * least
end

-- InventoryItem.getSharpnessMultiplier scales the part above the minimum
-- by (sharpness + 1) / 2. Recover that part from the actual item's live damage.
function Rules.edgeDamage(minimum, maximum, originalEdge, edge)
    return minimum + (maximum - minimum) * (1 + edge) / (1 + originalEdge)
end

-- What the n-th blow a zombie takes does, over the first (Rules.engine.repeatFrom).
function Rules.hitWeight(n, R)
    R = R or Rules.engine
    if n < R.repeatFrom then return 1 end
    return (n - R.repeatLess) * R.repeatTimes
end

-- Sum the weights of a run of contacts, allowing an estimate to change damage
-- at an edge loss or endurance threshold without stepping every identical blow.
function Rules.hitWeights(count, taken, R)
    local plain = math.min(count, math.max(0, R.repeatFrom - 1 - taken))
    local rest = count - plain
    return plain + R.repeatTimes * rest * (taken + plain - R.repeatLess + (rest + 1) / 2)
end

-- How many blows, each doing `perBlow` but for that, take `health` off a zombie that has taken
-- `taken` before (a whole number; a huge one if they never do).
function Rules.blowsToKill(health, perBlow, taken, R)
    if health <= 0 then return 0 end
    if (perBlow or 0) <= 0 then return 1e9 end
    R, taken = R or Rules.engine, taken or 0
    local target = health - 1e-9
    local plain = math.max(0, R.repeatFrom - 1 - taken)
    if target <= plain * perBlow then return math.max(1, math.ceil(target / perBlow)) end
    local left = target - plain * perBlow
    -- The next n weights sum to repeatTimes * n * (offset + n/2).
    local offset = taken + plain - R.repeatLess + 0.5
    -- Scale before squaring so a tiny per-blow damage can still give a finite count.
    local span = math.sqrt(left) / math.sqrt(perBlow) * math.sqrt(2 / R.repeatTimes)
    local ratio = offset / span
    local n = math.floor(span / (math.sqrt(1 + ratio * ratio) + ratio) + 0.5)
    if perBlow * n * R.repeatTimes * (offset + n * 0.5) < left then n = n + 1 end
    return plain + n
end

-- The health of a zombie of the sandbox's `toughness` (default: normal) when its own is not known.
function Rules.zombieHealth(R, toughness)
    local range = Rules.toughness[toughness or Rules.TOUGHNESS_NORMAL] or Rules.toughness[Rules.TOUGHNESS_NORMAL]
    return range[1] + (range[2] - range[1]) * ((R or Rules.doom).healthShare or 0.5)
end

-- The damage a stomp does a zombie's body, landing at reach factor 1: the roll plus the survivor's
-- Strength, by its shoes' stomp power (c.stompPower, nil barefoot), with the tired moodle's cut, what a
-- zombie takes, an unskilled blow's level factor and the melee reduction.
function Rules.stomp(c, R)
    R = R or Rules.doom
    c = c or {}
    local roll = R.stompRoll + (1 - R.stompRoll) * (R.stompLuck or 0)
    local blow = (roll + R.stompStrength * (c.strength or 5)) * (c.stompPower or R.stompBare)
    local tired = c.tired or 0
    if tired > 0 then blow = blow * (R.tiredCuts[tired] or R.tiredCuts[#R.tiredCuts]) end
    return blow * R.damageBase * R.zombiesReceive * R.meleeReduction
end

-- How far a blow aimed at the floor reaches with a weapon (bare hands stomp: Rules.engine.stompReach): its reach and the
-- tenth of a tile the engine's floor check adds.
function Rules.floorReach(prof, R)
    return prof.range - R.rangeMargin + 0.1
end

-- The part of a zombie lying in `pose` ("back", "front" or "crawl": GameFacts.poses) that a floor blow
-- hits, or nil for none: the zombie (zx, zy) from the survivor, its head toward (hx, hy), the
-- survivor facing (fx, fy), with a weapon `length` long (nil: a stomp). `mirror`: -1 for the
-- pose's other side.
function Rules.floorPart(pose, hx, hy, zx, zy, fx, fy, length, mirror, R)
    R = R or Rules.engine
    local reach = length and length + R.floorLength or R.stompLength
    local bones = Facts.poses[pose] or Facts.poses.back
    local samples = R.floorSamples
    local scale = reach * (fx * fx + fy * fy)
    local project = scale ~= 0 and samples / scale or 0
    for i, bone in ipairs(bones) do
        local along, side = bone[2] * R.modelScale, bone[3] * R.modelScale * (mirror or 1)
        local bx, by = zx + hx * along - hy * side, zy + hy * along + hx * side
        local r2 = R.boneReach[i] * R.boneReach[i]
        -- Squared distance along the strike is convex. Test the engine samples bracketing its minimum.
        local before = math.max(1, math.min(samples, math.floor((bx * fx + by * fy) * project)))
        for k = before, math.min(samples, before + 1) do
            local s = reach * k / samples
            local dx, dy = bx - fx * s, by - fy * s
            if dx * dx + dy * dy < r2 then return bone[1] end
        end
    end
    return nil
end

-- The endurance (of the 0..1 bar) a blow costs (CombatManager.processWeaponEndurance, every swing,
-- and applyMeleeEnduranceLoss, each zombie it hits): the weapon's `weight` times its and the
-- survivor's fatigue modifiers (`fatigue`, together) and its endurance modifier `mod`, by the
-- engine's scales, and a two-hander's penalty in one hand (`wrongHands`); the traits' multiplier on
-- the swing. The hit's share counts in full, as a blow that does the weapon's greatest damage.
local swingCost = Facts.formulas["CombatManager.processWeaponEndurance"]
function Rules.swingEndurance(c)
    local K = Facts.combat
    local weight, share = c.weight or 1, (c.fatigue or 1) * (c.mod or 1)
    local swingPenalty = c.wrongHands and weight / swingCost[1] / swingCost[2] or 0
    local swing = (weight * swingCost[3] * share * swingCost[4] + swingPenalty) * swingCost[5] * (c.trait or 1)
    local hitPenalty = c.wrongHands and weight / K.ENDURANCE_LOSS_TWO_HANDED_PENALTY_DIVISOR / K.ENDURANCE_LOSS_TWO_HANDED_PENALTY_SCALE or 0
    local hit = (weight * K.ENDURANCE_LOSS_BASE_SCALE * share * K.ENDURANCE_LOSS_WEIGHT_MODIFIER + hitPenalty) * K.ENDURANCE_LOSS_FINAL_MULTIPLIER
    return swing + hit, hit
end

-- The share of a blow a zombie's clothes let through where their defence is `scratch` and `bite`
-- (percent), under the sandbox's armour `factor` and `cap` (calculateTotalDefense, applyTotalDefense).
function Rules.letsThrough(scratch, bite, factor, cap)
    local total = (scratch * Rules.engine.scratchShare + bite) * factor
    if total > math.min(cap, 100) then total = math.min(cap, 100) end
    return 1 - total / 100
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

-- What the chance that a bump ends in a fall starts from, for character c (separate): Fitness and Strength, less
-- drunkenness, by its build and its grace (the traits the rule names, in its order: GameFacts.fields) and the pain in
-- its belly.
local BUILD = { CLUMSY = "clumsy", GRACEFUL = "graceful", VERY_UNDERWEIGHT = "veryUnderweight", UNDERWEIGHT = "underweight",
    OBESE = "obese", OVERWEIGHT = "overweight" }
function Rules.bumpBase(c)
    c = c or {}
    local base = separate[25] + (c.fitness or 5) + (c.strength or 5) - separate[27] * (c.drunk or 0)
    for k, trait in ipairs(Facts.fields["IsoMovingObject.separate"]) do
        if c[BUILD[trait]] then base = base + separate[27 + k] end
    end
    local pain = c.bellyPain or 0
    if pain > separate[35] then base = math.floor(base - (pain - separate[37]) / separate[38]) end
    return base
end

-- The chance that the survivor falls as it bumps a zombie, not sprinting, for the n-th time without a break of
-- bumpAgain between (the first break starts the count at none).
function Rules.bumpFall(base, n)
    return 1 / math.max(separate[40], math.min(separate[39], base - separate[26] * n))
end

-- The shove's knock-down roll (shoveOdds: IsoPlayer.calculateCritChance).
function Rules.shoveKnock(c)
    c = c or {}
    local p = shoveOdds[1] - shoveOdds[9] * (c.endurance or 0) - shoveOdds[10] * (c.heavy or 0)
        - shoveOdds[11] * (c.panic or 0) + shoveOdds[12] * (c.strength or 5)
    return math.max(0, math.min(1, math.floor(p) / 100))
end

-- A weapon blow's critical chance (0..1) with a weapon of critical chance `crit` (percent): `c` as Rules.combatSpeed's,
-- with { oneHandedTwoHander, weaponLevel }, `toughness` the zombies' (the sandbox's: 1 tough, 3 fragile).
function Rules.critChance(crit, c, toughness)
    c = c or {}
    local o, p = shoveOdds, crit or 0
    if c.oneHandedTwoHander then p = p - p / o[21] end
    p = p - p / o[23] + o[24] * (c.weaponLevel or 0) - o[31] * (c.endurance or 0) - o[32] * (c.heavy or 0) - o[33] * (c.panic or 0)
    if toughness == 1 then p = p - o[35] elseif toughness == 3 then p = p + o[37] end
    return math.floor(math.max(o[38], math.min(o[39], p))) / 100
end

-- How far a zombie sees its target (IsoZombie.updateVisionRadius and getVisionRadiusAdjusted): 20 tiles, less the larger
-- of the darkness on the target's square (5 tiles for no light at all) and the weather's (2.5 for full rain, 7 for full
-- fog), times 1.75 for eagle eyes and 0.35 for poor ones (`sight`: the sandbox's Sight, 1 eagle, 3 poor), never under 10
-- nor over 20 tiles. First acquisition uses ambient daylight unless the zombie already targets a player. Rollout
-- uses the target-lit radius and memory span as its coarse forecast of losing a pursuer. A forced engine check
-- can override the ordinary score beyond this radius.
local vision = Facts.formulas["IsoZombie.updateVisionRadius"]
local visionBy = Facts.formulas["IsoZombie.getVisionRadiusAdjusted"]
function Rules.sightClasses(sight)
    if sight == 4 then return 1, 2 end
    if sight == 1 or sight == 3 then return sight, sight end
    return 2, 2
end

function Rules.visionRadius(light, rain, fog, sight, worn, eating)
    -- (updateVisionRadius loads 2.5 and 7 for rain and fog, 5 for darkness twice, then 10 and 20 for the clamp;
    -- getVisionRadiusAdjusted 20, then 1.75 and 0.35 for eagle and poor eyes.)
    local dark = (1 - math.max(0, math.min(1, light or 1))) * vision[3]
    local r = visionBy[1] - math.max(dark, vision[1] * (rain or 0) + vision[2] * (fog or 0))
    if sight == 1 then r = r * visionBy[2] elseif sight == 3 then r = r * visionBy[3] end
    r = r / (worn or 1)
    if eating then r = r * visionBy[4] end
    return math.max(vision[5], math.min(vision[6], r))
end

-- Base probability per engine tick of an ordinary acquisition, conditional on an eligible LOS update.
-- f indexes the loads of spottedNew in execution order. Forced memory calls belong to pursuers.
local f = Facts.formulas["IsoZombie.spottedNew"]
local sneak = Facts.formulas["IsoGameCharacter.getSneakSpotMod"]
Rules.spotBonusTicks = f[85]
Rules.spotWalk = f[32]
Rules.spotMovingWorst = f[36]
function Rules.spotScore(w, p, x, y, z, light, cover, sneaking, movement, doom, vehicle, forced)
    local dx, dy = x - w.x, y - w.y
    local manhattan = math.abs(dx) + math.abs(dy)
    if (not forced and manhattan > (doom and w.doomRadius or w.radius)) or (not doom and w.targetDistance and manhattan > w.targetDistance) then return 0 end
    local d = math.sqrt(dx * dx + dy * dy)
    if d > p.view then return 0 end
    local a = math.min(f[9] * d, p.viewMax)
    local score = f[1] * math.min(1, math.max(0, light)) / (1 + f[6] * math.abs(z - w.z))
    if not forced and a > f[11] then
        local dot = doom and 1 or (dx * w.lx + dy * w.ly) / d
        if dot < f[12] then return 0
        elseif dot < f[14] then score = score / f[15]
        elseif dot < f[16] then score = score / f[17]
        elseif dot < f[18] then score = score / f[19]
        elseif dot <= f[20] then score = score * f[21]
        elseif dot <= f[22] then score = score * f[23]
        elseif dot <= f[24] then score = score * f[25]
        else score = score * f[26] end
    end
    score = score * (movement == f[32] and f[33] or movement == f[34] and f[35] or movement == f[36] and f[37] or f[31])
    if a < f[38] and not sneaking and (doom or not p.aiming) then score = score * f[39] end
    if sneaking then score = score * (p.sneakMod or sneak[1] * sneak[12]) end
    if forced then score = f[42] end
    if doom or w.recent then score = score * f[44] end
    local sight = doom and w.doomSight or w.sight
    if sight == f[45] then score = score * f[46] elseif sight == f[47] then score = score * f[48] end
    if p.inactive and not doom then score = score * f[49] end
    if p.conspicuous then score = score * f[52] elseif p.inconspicuous then score = score * f[51] end
    if sneaking then score = score * (1 - cover / f[1]) end
    if vehicle then score = score * (d < f[54] and f[55] or 0) end
    score = score / (w.worn or 1)
    if w.eating and not doom then score = score * f[59] end
    return math.min(f[61], math.floor(score)) / f[62]
end

-- Round to a Java float at the discrete draw boundaries. Called once per distinct score in a plan.
local function float(x)
    if x == 0 then return 0 end
    local power = 2 ^ math.floor(math.log(x) / math.log(2))
    if power > x then power = power / 2 end
    -- Adding a double 29 exponent bits higher leaves 24 significant bits of x, rounded to nearest even.
    local shift = power * 2^29
    return (shift + x) - shift
end

function Rules.spotChance(base, multiplier)
    if base == 0 or multiplier <= 0 then return 0 end
    local threshold = float(float(1 - float(1 - float(base)) ^ multiplier) * f[67])
    -- k / 100 is rounded to float before the strict comparison. Only the integer nearest the boundary
    -- needs checking; every smaller k wins and every larger one loses.
    local k = math.floor(threshold * f[69] + 0.5)
    if float(k / f[69]) < threshold then k = k + 1 end
    return math.min(k, f[68]) / f[68]
end

-- What a blow is heard by (CombatManager.attackCollisionCheck): every one that lands on a zombie is a sound of `always`
-- tiles; one time in `oftenIn` (and always for a stomp) one of `often` comes with it, else one time in `loudIn` one of
-- `loud`. `knife`: a knife's kill from behind, alone.
local hitSound = Facts.formulas["CombatManager.attackCollisionCheck"]
Rules.blowSounds = { knife = hitSound[50], always = hitSound[57], oftenIn = hitSound[60], often = hitSound[61],
    loudIn = hitSound[64], loud = hitSound[65] }

-- How far the k-th blow of a fight has been heard so far, the loudest of its sounds as R's luck has the rolls: at the
-- worst the loudest any of them may make, as usual the loudest at least as likely as not by now, at the best only what
-- is certain. A stomp's is never the loud one.
function Rules.blowHeard(k, stomp, R)
    local S = Rules.blowSounds
    local often = stomp and 1 or 1 / S.oftenIn
    local loud = stomp and 0 or (1 - often) / S.loudIn
    local luck = R.luck or 0
    local function reached(p)
        local q = 1 - (1 - p) ^ k
        return q > 0 and q >= luck
    end
    if reached(loud) then return S.loud end
    if reached(often + loud) then return S.often end
    return S.always
end

-- Whether a zombie (`l`: where it stands, its floor, the sandbox's hearing for it and the room it is in, false
-- outdoors, nil not known) hears a sound of `radius` made at (x, y) on floor z in `room`
-- (WorldSoundManager.getBiggestSoundZomb): within the radius times its hearing, floors counting three times their
-- height, and what is left of it beyond a wall: farther by a share between rooms, and more so between in and out.
-- (How far a window broken is heard: IsoWindow.WeaponHit.)
Rules.windowSound = Facts.formulas["IsoWindow.WeaponHit"][5]
local heard = Facts.formulas["WorldSoundManager.getBiggestSoundZomb"]
function Rules.hears(radius, x, y, z, room, l)
    local floor = math.floor
    local dx, dy, dz = l.x - floor(x), l.y - floor(y), ((l.z or z) - z) * heard[4]
    local reach = radius * (l.hearing or 1)
    local d2, r2 = dx * dx + dy * dy + dz * dz, reach * reach
    if r2 <= 0 or d2 > r2 then return false end
    local share = d2 / r2
    if room ~= nil and l.room ~= nil and room ~= l.room then
        share = share * heard[6]
        if not room or not l.room then share = share * heard[7] end
    end
    return share < 1
end

-- How far the survivor's footsteps carry, in tiles (IsoPlayer.DoFootstepSound, IsoGameCharacter.DoFootstepSound): a
-- gait's loudness (0.25 sneaking, 0.5 walking, 0.75 running, 1 sprinting), times 1.4, times 0.6 Graceful and 1.2 Clumsy,
-- half barefoot, times its Lightfoot
-- (getLightfootMod) and 2 less its Nimble (getNimbleMod), and sneaking its sneak's share (getSneakSpotMod): ten tiles
-- to the unit, rounded up, half that in a room. `steps`: Sense's { lightfoot, nimble, sneakMod, graceful, clumsy,
-- barefoot, indoors }, or nothing for a survivor of no traits in shoes outdoors. A zombie within it hears each step.
local loudness = Facts.formulas["IsoPlayer.DoFootstepSound"]
local footsteps = Facts.formulas["IsoGameCharacter.DoFootstepSound"]
function Rules.footstepRadius(gait, steps)
    -- (The player's loads, after its animations' switch, 0.25 sneaking at a walk and at a run, 0.5 strafing and walking,
    -- 0.75 running and 1 sprinting; a character's, after another's loudness, 1.4, 0.6 Graceful, 1.2 Clumsy, 0.5
    -- barefoot, 10 tiles a unit, 0.5 in a room.)
    steps = steps or {}
    local loud = gait == "sneak" and loudness[9] or gait == "run" and loudness[13] or gait == "sprint" and loudness[14] or loudness[12]
    local f = loud * footsteps[7]
    if steps.graceful then f = f * footsteps[8] end
    if steps.clumsy then f = f * footsteps[9] end
    if steps.barefoot then f = f * footsteps[10] end
    f = f * (steps.lightfoot or 1) * (2 - (steps.nimble or 1))
    if gait == "sneak" then f = f * (steps.sneakMod or 1) end
    local r = math.ceil(footsteps[11] * f - 1e-9)
    if steps.indoors then r = math.floor(r * footsteps[12]) end
    return r
end

-- How long (s) a zombie of the sandbox's lore (Sense.lore: memory, the sandbox's Memory) goes on after the survivor once
-- it has lost sight of it: its memory (Rules.engine.memory), the longest one of that lore may have.
function Rules.forget(lore)
    local E = Rules.engine
    local m = lore and lore.memory or 2
    local ticks = E.memory[m]
    if m == E.memoryAny then ticks = E.memory[1] elseif m == E.memoryNotLong then ticks = E.memory[2] end
    return (ticks or E.memory[2]) / E.ticks
end

-- Both sight clocks advance in GameTime multiplier units per update. The snapshot's
-- forget span is expressed at the ordinary engine clock; convert it to this frame's rate.
function Rules.pursuitTimes(spot, forget)
    local ticks = Rules.engine.ticks
    if (spot.frameSeconds or 0) > 0 and (spot.multiplier or 0) > 0 then
        ticks = spot.multiplier / spot.frameSeconds
    end
    return Rules.spotBonusTicks / ticks, (forget or Rules.forget()) * Rules.engine.ticks / ticks
end

-- What a blast of `power` (and the item's `extra`) does to one on a square it reaches, where R's luck has the roll.
function Rules.blastDamage(power, extra, R)
    local E = Rules.engine
    local p = math.min(power or 0, E.powerMost)
    local least, most = p * E.blastLeast, p * E.blastHighest
    return least + (most - least) * (R.luck or 0) + (extra or 0)
end

-- How far a blast of `range` reaches (tiles from the middle of its square to a square's middle): no farther than the
-- engine lets one.
function Rules.blastReach(range)
    return math.min(range or 0, Rules.engine.blastMost)
end

-- A throw at a square `aimed` tiles off (along each axis: ax, ay), from a thrower standing on a floor: where it comes
-- down (dx, dy from the thrower), the ticks it is in the air, and how far its scatter may put it off that (tiles, along
-- each axis). The reach the weapon has bounds the aim along either axis (Throw), not the throw's length.
function Rules.flight(ax, ay, reach)
    local E = Rules.engine
    local function bound(a) return math.max(-reach, math.min(reach, a)) end
    ax, ay = bound(ax), bound(ay)
    -- (Its height over the floor as it falls: down at gravity, to its terminal speed.)
    local z, vz, ticks = E.throwUp, 0, 0
    while z > 0 and ticks < 1000 do
        ticks = ticks + 1
        vz = math.max(vz - E.flightGravity, E.flightTerminal)
        z = z + vz * E.flightDrop
    end
    -- (What it has flown by then: 2.7 times its start speed, less what it has yet to fly.)
    local carry = E.flightCarry * (1 - E.flightDecay) * (1 - (1 - E.flightDecay) ^ ticks)
    local k = E.throwPace * carry
    return ax * k, ay * k, ticks, E.throwScatter * carry
end

-- What a landing from `floors` floors does to the survivor `f` (Sense.faller: load, its share of what it can carry;
-- natural, ground of earth or grass; obese, overweight (or the underweight ends of them); fitness, nimble levels), where
-- R's luck has the roll: health lost, whether it kills, and whether it is more than a light landing (the survivor goes
-- down on its knees and drops what it holds). A landing at the speed a body falling that far reaches (the engine's fall
-- acceleration: FallingConstants) under half a floor's does nothing; its health loss is its speed over a hard fall's
-- (1.5 floors), eased (1 - (1 - x)^2), times handleLandingImpact's second constant (115), a roll of its third to fourth
-- (0.5 to 1), the load (at most its fifth, 1.8), its sixth (0.8) on natural ground, its eighth (1.4) for an obese or
-- emaciated body or its ninth (1.2) for an overweight or very underweight one, and its twelfth (a twentieth) less for every
-- level of Fitness and its fifteenth for every level of Nimble (but at least its tenth and thirteenth, a tenth); one in its
-- first (80) less Nimble is spared it. Over 3.5 floors' speed it kills, unless the roll spares it.
function Rules.fall(floors, f, R)
    local accel = impactAt[1]
    local function speed(h) return math.sqrt(2 * accel * h) end
    local v = speed(floors)
    if v < speed(heights[2]) then return 0, false, false end
    local alpha = v / speed(heights[3])
    local eased = 1 - (1 - alpha) * (1 - alpha)
    local luck = R.luck or 0
    local roll = landed[4] - (landed[4] - landed[3]) * luck
    local load = math.min(landed[5], f.load or 0)
    local loss = eased * landed[2] * roll * load
    if f.natural then loss = loss * landed[6] end
    if f.obese then loss = loss * landed[8] elseif f.overweight then loss = loss * landed[9] end
    loss = loss * math.max(landed[10], 1 - (f.fitness or 0) * landed[12]) * math.max(landed[13], 1 - (f.nimble or 0) * landed[15])
    -- (Spared one time in 80 less Nimble: at the worst never, as likely as not that share of the time.)
    local spared = luck > 0 and 1 / math.max(1, landed[1] - (f.nimble or 0)) or 0
    local kills = v >= speed(heights[5]) and spared < 1
    return loss * (1 - spared), kills, v >= speed(heights[3])
end

-- Seconds a zombie with `health` takes to burn to death, at its fire kill rate (read live: getFireKillRate).
function Rules.burnSeconds(health, rate)
    if not rate or rate <= 0 then return math.huge end
    return health / (rate / burning[1] * TICKS)
end

Rules.doom = Rules.profile("doom")
Rules.normal = Rules.profile("normal")
Rules.happy = Rules.profile("happy")

return Rules
