// Facts the game's own code holds, read by running it in the game's JVM, for `zw-lab facts`.
// One line per fact:
//   config <KEY> <default> <minimum> <maximum>   every key of the engine's combat configuration
//                                                (zombie.combat.CombatConfigKey: damage
//                                                multipliers, critical-hit chances, endurance
//                                                costs, ...), with the default the game ships
//   formula <class>.<method> <c1> <c2> ...       the float constants a formula's bytecode loads,
//                                                in order (read with the JDK's class-file API),
//                                                or for a rule written with small literals
//                                                (fconst_1, bipush 75, a double) every numeric
//                                                constant it loads
//   formula <class>.<variable> <c1> <c2> ...     the same of the callback a class registers for an
//                                                animation variable (a lambda, whose own compiled
//                                                name changes; its variable's does not)
//   cover <sprite> <percent> <direction>         paired close-sneak bonuses from IsoZombie.<clinit>
//   moodle <NAME> <t1> <t2> <t3> <t4> <t5>       every moodle's level thresholds
//                                                (zombie.characters.Moodles.MoodleStat: minimum,
//                                                lowest, moderate, highest, maximum)
//   fields <class>.<method> <owner> <name> ...   the constants of an enum-like class a method
//                                                loads, in order (the body parts a rule names)
//   fingerprint <class>.<method> <hash> <what>   a hash of the instructions of an engine method
//                                                (all its overloads) or state class ("*") that a
//                                                Rules value was read from: opcodes with their
//                                                constants, calls, fields, types, locals and
//                                                branch targets, but not line numbers or constant
//                                                pool slots, so recompiling unchanged code keeps it
import java.io.InputStream;
import java.nio.file.Path;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.vm.KahluaTable;
import se.krka.kahlua.vm.KahluaThread;
import java.lang.constant.DirectMethodHandleDesc;
import java.lang.reflect.Field;
import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassModel;
import java.lang.classfile.CodeElement;
import java.lang.classfile.Instruction;
import java.lang.classfile.Label;
import java.lang.classfile.MethodModel;
import java.lang.classfile.Opcode;
import java.lang.classfile.instruction.BranchInstruction;
import java.lang.classfile.instruction.ConstantInstruction;
import java.lang.classfile.instruction.FieldInstruction;
import java.lang.classfile.instruction.IncrementInstruction;
import java.lang.classfile.instruction.InvokeDynamicInstruction;
import java.lang.classfile.instruction.InvokeInstruction;
import java.lang.classfile.instruction.LabelTarget;
import java.lang.classfile.instruction.LoadInstruction;
import java.lang.classfile.instruction.LookupSwitchInstruction;
import java.lang.classfile.instruction.NewObjectInstruction;
import java.lang.classfile.instruction.NewReferenceArrayInstruction;
import java.lang.classfile.instruction.StoreInstruction;
import java.lang.classfile.instruction.SwitchCase;
import java.lang.classfile.instruction.TableSwitchInstruction;
import java.lang.classfile.instruction.TypeCheckInstruction;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import zombie.characters.Moodles.MoodleStat;
import zombie.combat.CombatConfigKey;

public final class FactsProbe {
    // Formulas Rules mirrors: class, method, parameter count, and which constants: "float" (the
    // float literals it loads), "all" (every numeric literal, ints and doubles included) or "steps" (those, and
    // the fixed steps its local variables go by).
    private static final String[][] FORMULAS = {
        { "zombie.CombatManager", "attackCollisionCheck", "4", "all" },
        { "zombie.iso.objects.IsoWindow", "WeaponHit", "2", "all" },
        { "zombie.WorldSoundManager", "getBiggestSoundZomb", "5", "all" },
        { "zombie.characters.IsoGameCharacter", "calculateCombatSpeed", "0", "float" },
        { "zombie.characters.IsoZombie", "getShouldAttack", "0", "float" },
        { "zombie.characters.IsoGameCharacter", "testDotSideEnum", "1", "all" },
        { "zombie.ai.states.AttackState", "triggerPlayerReaction", "2", "all" },
        { "zombie.characters.IsoGameCharacter", "shouldBeTurningAround", "0", "float" },
        { "zombie.CombatManager", "getNearestMeleeTargetPosAndDot", "4", "float" },
        { "zombie.CombatManager", "getHitDamage", "5", "float" },
        { "zombie.CombatManager", "getDamage", "3", "float" },
        { "zombie.CombatManager", "getRangeDel", "3", "all" },
        { "zombie.characters.IsoGameCharacter", "processHitDamage", "5", "float" },
        { "zombie.characters.IsoPlayer", "calculateCritChance", "1", "all" },
        { "zombie.characters.IsoZombie", "resetForReuse", "0", "float" },
        { "zombie.characters.IsoGameCharacter", "Hit", "6", "all" },
        { "zombie.CombatManager", "calculateHitData", "4", "float" },
        { "zombie.CombatManager", "DoSwingCollisionBoneCheck", "5", "all" },
        { "zombie.CombatManager", "calculateTotalDefense", "3", "float" },
        { "zombie.CombatManager", "calculateAttackVars", "2", "float" },
        { "zombie.characters.IsoGameCharacter", "isMeleeAttackRange", "3", "float" },
        { "zombie.characters.BodyDamage.BodyDamage", "AddRandomDamageFromZombie", "3", "all" },
        { "zombie.characters.IsoGameCharacter", "getSurroundingAttackingZombies", "1", "float" },
        { "zombie.ai.states.ZombieOnGroundState", "startReanimateTimer", "1", "all" },
        { "zombie.ai.states.ZombieOnGroundState", "isCharacterStandingOnOther", "2", "float" },
        { "zombie.ai.states.ZombieOnGroundState", "DoCollisionBoneCheck", "4", "float" },
        { "zombie.core.skinnedmodel.model.Model", "vectorToWorldCoords", "5", "float" },
        { "zombie.CombatManager", "pressedAttack", "1", "float" },
        { "zombie.CombatManager", "processWeaponEndurance", "2", "float" },
        { "zombie.core.Core", "getIgnoreProneZombieRange", "0", "all" },
        { "zombie.CombatManager", "calculateHitInfoList", "1", "all" },
        { "zombie.characters.IsoPlayer", "updateEndurance", "0", "all" },
        { "zombie.characters.IsoPlayer", "updateEnduranceWhileSitting", "0", "all" },
        { "zombie.characters.IsoGameCharacter", "canSprint", "0", "all" },
        { "zombie.characters.IsoGameCharacter", "getPacingMod", "0", "all" },
        { "zombie.characters.IsoGameCharacter", "getRecoveryMod", "0", "all" },
        { "zombie.ZomboidGlobals", "<clinit>", "0", "sitting" },
        { "zombie.GameTime", "getRealworldSecondsSinceLastUpdate", "0", "float" },
        { "zombie.GameTime", "getThirtyFPSMultiplier", "0", "float" },
        { "zombie.characters.IsoGameCharacter", "attackFromWindowsLunge", "1", "all" },
        { "zombie.characters.IsoZombie", "shouldDoFenceLunge", "0", "all" },
        { "zombie.characters.IsoZombie", "isVehicleBetween", "3", "float" },
        { "zombie.popman.NetworkZombieManager", "canSpotted", "1", "float" },
        { "zombie.characters.IsoZombie", "spottedNew", "2", "all" },
        { "zombie.characters.IsoGameCharacter", "getSneakSpotMod", "0", "float" },
        { "zombie.characters.IsoZombie", "updateVisionRadius", "0", "float" },
        { "zombie.characters.IsoZombie", "getVisionRadiusAdjusted", "3", "float" },
        { "zombie.characters.IsoPlayer", "DoFootstepSound", "1", "all" },
        { "zombie.characters.IsoGameCharacter", "DoFootstepSound", "1", "float" },
        { "zombie.iso.IsoMovingObject", "separate", "0", "steps" },
        { "zombie.iso.IsoMovingObject", "<init>", "2", "float" },
        { "zombie.characters.IsoZombie", "<init>", "3", "float" },
        { "zombie.iso.objects.IsoTrap", "explosion", "1", "all" },
        { "zombie.iso.objects.IsoTrap", "drawCircleExplosion", "3", "all" },
        { "zombie.iso.IsoPhysicsObject", "update", "0", "float" },
        { "zombie.characters.IsoGameCharacter", "Throw", "1", "float" },
        { "zombie.iso.objects.IsoMolotovCocktail", "<init>", "8", "float" },
        { "zombie.characters.FallingConstants", "<clinit>", "0", "float" },
        { "zombie.characters.FallingConstants", "getIsoImpactSpeedFromHeight", "1", "float" },
        { "zombie.characters.IsoGameCharacter", "handleLandingImpact", "1", "all" },
        { "zombie.characters.IsoGameCharacter", "ReduceHealthWhenBurning", "0", "float" },
    };

    // Callbacks of animation variables Rules mirrors: the class that registers them
    // (registerVariableCallbacks), the variable, and which constants.
    private static final String[][] CALLBACKS = {
        { "zombie.characters.IsoZombie", "bLunge", "float" },
    };

    // Constants of another class a rule names: class, method, parameter count, the class whose
    // static fields to list as the method loads them.
    private static final String[][] FIELDS = {
        { "zombie.CombatManager", "getDamage", "3", "zombie.characters.BodyDamage.BodyPartType" },
        { "zombie.iso.IsoMovingObject", "separate", "0", "zombie.scripting.objects.CharacterTrait" },
    };

    // Engine code a Rules value (or a live read) was taken from: class, method ("*": the whole
    // class), what depends on it.
    private static final String[][] FINGERPRINTS = {
        { "zombie.iso.objects.IsoWindow", "WeaponHit", "a window broken is a sound of 20 tiles at it (Rules.windowSound)" },
        { "zombie.WorldSoundManager", "getBiggestSoundZomb", "a zombie hears a sound within its radius times its hearing, a floor counting 3, farther by 1.2 between rooms and 1.4 between in and out (Rules.hears)" },
                { "zombie.characters.IsoZombie", "getShouldAttack", "bite reach 0.72, a crawler's 1.3 (Rules.engine)" },
        { "zombie.ai.states.ClimbOverWallState", "setParams", "a tall fence's climb: it fails one time in the fail chance and struggles one in half of it, and never under the sandbox's easy climbing (Climb.wall)" },
        { "zombie.characters.IsoZombie", "getZombieLungeSpeed", "lunge speed (profiles' lungeSpeed)" },
        { "zombie.ai.states.LungeState", "*", "lunge range 3.5 and speed (Rules.engine, profiles)" },
        { "zombie.ai.states.ThumpState", "*", "a thump lands a blow on the door at its clip's ThumpFrame event, one kind of thump picked as it starts (GameFacts.thumps, Rules.doorHolds)" },
        { "zombie.iso.objects.IsoDoor", "Thump", "a blow does the zombie's strength off the door's health only with two or more zombies within 1.5 tiles of the thumper, and twice their number more under superhuman strength; a smart zombie opens a door that is not locked (Rules.doorHolds)" },
        { "zombie.characters.IsoZombie", "DoZombieStats", "a zombie's strength by the sandbox's lore: superhuman 5, normal 3, weak 1, random 1 to 4 (Rules.engine.zombieStrength); its memory: long 1250, normal 800, short 500, none 25 ticks, random any of them, random but long the last three (Rules.engine.memory); random sight draws 1 to 3 or 2 to 3 (Rules.sightClasses)" },
        { "zombie.iso.objects.IsoWindow", "Thump", "each blow takes the zombie's strength off the window's health, one zombie alone or not, and it breaks when that is gone; a smart zombie opens one that is not locked (Rules.windowHolds)" },
        { "zombie.iso.IsoMovingObject", "getSurroundingThumpers", "the zombies within 1.5 tiles of the thumper, itself among them (Rules.doorHolds)" },
        { "zombie.ai.states.ZombieOnGroundState", "*", "a downed zombie lies until its reanimate timer runs out, and one stood on has it started again whenever it is all but out (Rules.pin, Sim, Sense.lieLeft)" },
        { "zombie.characters.IsoGameCharacter", "isBeingSteppedOn", "anyone on their feet in the nine squares about it whose step meets its spine, a calf or its head (Rules.pin, Sense)" },
        { "zombie.ai.states.AttackState", "*", "the bite's outcome and landing, the swing's and the shove's guards, the reach a bite lands within (Rules.engine, GameFacts.bites, GameFacts.formulas)" },
        { "zombie.ai.states.StaggerBackState", "*", "a shove's stagger (Measured.shoveStagger)" },
        { "zombie.ai.states.ZombieHitReactionState", "*", "a blow's hit reaction (Measured.hitReaction)" },
        { "zombie.ai.states.PlayerHitReactionState", "*", "the survivor's recoil (Measured.recoil)" },
        { "zombie.ai.states.SwipeStatePlayer", "*", "the survivor's strike: timing, release, the attack type and shove flag cleared as it ends, which ends the guard (GameFacts.attacks, profiles' release, Sim)" },
        { "zombie.CombatManager", "pressedAttack", "the attack type set at the press, which a swing's guard needs from then on (Sim)" },
        { "zombie.inventory.types.WeaponType", "<clinit>", "each weapon type's attack types: bare hands' (every shove's) is none, so a shove guards by the shove flag instead (Sim)" },
        { "zombie.characters.IsoGameCharacter", "getLookAngleRadians", "where the survivor looks: the animated body and its twist, not the facing; the guard's direction and a blow's (Sim, Sense.lookAngle)" },
        { "zombie.characters.IsoGameCharacter", "getDotWithForwardDirection", "a blow's cone is measured from the look (getLookVector), not the facing (Sim, Brain, Fight)" },
        { "zombie.characters.IsoGameCharacter", "applyDeltas", "how fast the body and its twist turn after the facing (Measured.turn)" },
        { "zombie.core.skinnedmodel.animation.AnimationPlayer", "interpolateBodyAngle", "the body's turn toward the facing (Measured.turn)" },
        { "zombie.core.skinnedmodel.animation.AnimationPlayer", "doAnglesInternal", "the body's turn step per frame (Measured.turn)" },
        { "zombie.characters.IsoGameCharacter", "shouldBeTurning", "when the body turns at all: not during a floor strike (Sim)" },
        { "zombie.characters.IsoGameCharacter", "shouldBeTurningAround", "a turn-around over 110 degrees of twist, which waits longer to start (GameFacts.formulas, Measured.idleWaitAbout)" },
        { "zombie.characters.IsoGameCharacter", "calculateCombatSpeed", "combat speed (Rules.combatSpeed, GameFacts.formulas)" },
        { "zombie.characters.IsoGameCharacter", "getHittingMod", "Strength's damage multiplier (read live: Sense.damageMods)" },
        { "zombie.characters.IsoGameCharacter", "isMeleeAttackRange", "a blow's reach at the collision, +0.2 on a lunging zombie (Rules.engine)" },
        { "zombie.characters.IsoGameCharacter", "testDotSideEnum", "the guard's front (over 0.7) and a bite's behind (under -0.5) (GameFacts.formulas)" },
        { "zombie.characters.IsoGameCharacter", "testDefense", "the bite defence roll, counted as never under doom" },
        { "zombie.characters.IsoGameCharacter", "getSurroundingAttackingZombies", "three attackers drag the survivor down (Rules.engine.dragDown)" },
        { "zombie.inventory.types.HandWeapon", "getDamageMod", "the weapon skill's damage multiplier (read live: Sense.damageMods)" },
        { "zombie.inventory.types.HandWeapon", "getRangeMod", "the weapon skill's reach multiplier (read live: Sense.weaponProfile)" },
        { "zombie.inventory.types.HandWeapon", "getMaxRange", "a weapon's reach (read live: Sense.weaponProfile)" },
        { "zombie.inventory.types.WeaponType", "getWeaponType", "a weapon's type, which picks its animations (Sense.weaponType, GameFacts)" },
        { "zombie.CombatManager", "attackCollisionCheck", "hit lists worked out where the blow lands (Sim); a throwable leaves the hand there, right after OnWeaponSwingHitPoint, for the square the thrower aims at (Motor.throw); a blow that lands is a sound of 8, one in 3 (a stomp always) with 10, else one in 7 with 16, a knife kill 4 (Rules.blowSounds)" },
        { "zombie.CombatManager", "calculateAttackVars", "a standing zombie the press finds nearer than MinRange turns the swing into a shove; a blow aimed at the floor only at a zombie on it the press finds, and at none while it finds a standing one, a stomp only within 0.6 (Rules.engine.stompReach, Sim)" },
        { "zombie.CombatManager", "calculateHitData", "which part a floor blow hits (head, body or legs by the bone the weapon meets: Sim.floorBlow)" },
        { "zombie.CombatManager", "calcValidTargets", "the target the press finds: in reach and in the look's cone, the weapon's MinAngle divided by 1.5 for a zombie on the floor, with no one on it while a standing one is near (Sim)" },
        { "zombie.CombatManager", "shouldIgnoreProneZombies", "no blow is aimed at the floor while a standing zombie with a target is near in front (Rules.engine.proneIgnore, Sim)" },
        { "zombie.CombatManager", "getNearestTargetPosAndDot", "a blow's distance is to the nearest of a standing zombie's head, pelvis and own place (GameFacts.leans, Rules.lean)" },
        { "zombie.combat.MeleeTargetComparator", "compare", "which zombie a blow takes: the nearest standing one; on the floor one getting up, then a crawler, then the nearest (Sim)" },
        { "zombie.iso.LosUtil", "lineClear", "a blow does not pass where the line of squares to its zombie is blocked: a wall, a tree's square on a diagonal (Sense.sightClear, Sim)" },
        { "zombie.CombatManager", "getNearestMeleeTargetPosAndDot", "a blow's cone where it lands: from the look, the weapon's MinAngle divided by 1.5 on a zombie on the floor (GameFacts.formulas, Rules.engine.proneCone)" },
        { "zombie.CombatManager", "calculateHitListWeapon", "a standing blow hits only standing zombies, one aimed at the floor only those on it (Sim)" },
        { "zombie.CombatManager", "calcHitListShove", "a shove hits standing zombies in the look's cone, a stomp those on the floor (Sim)" },
        { "zombie.CombatManager", "applyWeaponLevelDamageModifier", "damage per weapon level (Rules.damage, GameFacts.combat)" },
        { "zombie.CombatManager", "getDamage", "a blow's damage roll, times the weapon skill's and Strength's multipliers (read live: Sense.damageMods), less pain (Rules.damage)" },
        { "zombie.CombatManager", "getHitDamage", "a blow's split: halved per later target, panic, stress, the endurance and tired moodles (GameFacts.formulas, Rules.damage, Sim)" },
        { "zombie.CombatManager", "getRangeDel", "a blow does more the farther it lands: twice its distance over MaxRange (GameFacts.formulas, Rules.rangeDel)" },
        { "zombie.CombatManager", "applyPlayerReceivedDamageModifier", "zombies take NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER of a blow (GameFacts.combat, Rules.damage)" },
        { "zombie.characters.IsoGameCharacter", "processHitDamage", "a blow on one facing away does more; the weapon level's multiplier; a floor blow at least the second-last constant times (GameFacts.formulas, Rules.damage)" },
        { "zombie.characters.IsoPlayer", "calculateCritChance", "a shove's knock-down odds (GameFacts.formulas, Rules.shoveKnock)" },
        { "zombie.characters.IsoPlayer", "updateEndurance", "movement and recovery by gait, load, fatigue and traits; tired walking spends per update (GameFacts.formulas, Rules.exertion)" },
        { "zombie.characters.IsoPlayer", "updateEnduranceWhileSitting", "seated recovery scales with fatigue and the sandbox (GameFacts.formulas, Rules.exertion)" },
        { "zombie.Lua.LuaManager$GlobalObject", "getServerFPS", "nominal server update rate for the unscaled tired-walk drain (Sense.snapshot, Rules.exertion)" },
        { "zombie.characters.IsoGameCharacter", "canSprint", "endurance moodle that stops a sprint (Rules.sprintFloor)" },
        { "zombie.characters.IsoGameCharacter", "getPacingMod", "fitness pacing (Sense.snapshot, Rules.exertion)" },
        { "zombie.characters.IsoGameCharacter", "getRecoveryMod", "fitness recovery plus player trait and nutrition effects (Sense.snapshot, Rules.exertion)" },
        { "zombie.characters.IsoGameCharacter", "getHyperthermiaMod", "heat exertion multiplier (Sense.snapshot)" },
        { "zombie.SandboxOptions", "getEnduranceRegenMultiplier", "sandbox recovery multiplier (Sense.snapshot)" },
        { "zombie.ZomboidGlobals", "Load", "running, sprinting and standing rates read from defines.lua (GameFacts.endurance, Sense.snapshot)" },
        { "zombie.ZomboidGlobals", "<clinit>", "sitting recovery multiplier (Rules.exertion)" },
        { "zombie.GameTime", "getRealworldSecondsSinceLastUpdate", "reference update interval and the live seconds used to convert the game multiplier (Sense.snapshot, Rules.exertion)" },
        { "zombie.characters.Moodles.Moodle", "Update", "which moodle level an endurance is (GameFacts.moodles, Rules.enduranceLevel)" },
        { "zombie.characters.IsoGameCharacter", "Hit", "from the fourth blow a zombie takes, each does (how many it has taken less 2) times 1.5 (GameFacts.formulas, Rules.hitWeight)" },
        { "zombie.CombatManager", "DoSwingCollisionBoneCheck", "where a floor blow reaches for the bones that decide its part (GameFacts.formulas, Rules.floorPart)" },
        { "zombie.CombatManager", "calculateTotalDefense", "what a zombie's clothes keep off a blow (Sense.armour)" },
        { "zombie.CombatManager", "processWeaponEndurance", "the endurance a swing costs (GameFacts.formulas, Rules.swingEndurance)" },
        { "zombie.CombatManager", "applyMeleeEnduranceLoss", "the endurance a blow that hits costs besides (GameFacts.combat, Rules.swingEndurance)" },
        { "zombie.CombatManager", "applyMeleeHitLocationDamage", "a head hit triples a blow and a leg hit cuts it to a twentieth (GameFacts.combat, Rules.partDamage)" },
        { "zombie.characters.IsoZombie", "resetForReuse", "a zombie's health by the sandbox's toughness (GameFacts.formulas, Rules.zombieHealth)" },
        { "zombie.characters.BodyDamage.BodyDamage", "AddRandomDamageFromZombie", "how many attackers drag the survivor down (GameFacts.formulas, Rules.engine.dragDown)" },
        { "zombie.characters.IsoGameCharacter", "hitConsequences", "a melee blow is cut to GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER before it takes health (GameFacts.combat, Rules.damage)" },
        { "zombie.ai.states.ClimbOverFenceState", "*", "how a zombie climbs over a fence: its outcome, set as it starts, and when it is on the floor (GameFacts.climbs, Rules.climbing, Sense)" },
        { "zombie.ai.states.ClimbThroughWindowState", "*", "the same through a window (GameFacts.climbs, Rules.climbing, Sense)" },
        { "zombie.characters.IsoGameCharacter", "attackFromWindowsLunge", "a lunging climber's hand, checked once, staggers the survivor or fells it (GameFacts.formulas, Rules.engine.lungeHand)" },
        { "zombie.characters.IsoZombie", "shouldDoFenceLunge", "which climbers lunge: near their target, two in three (GameFacts.formulas, Rules.engine.climbLunge)" },
        { "zombie.characters.IsoZombie", "updateVisionRadius", "how far a zombie sees its target: 20 tiles less its square's darkness, or rain and fog, 10 at the least (GameFacts.formulas, Rules.visionRadius)" },
        { "zombie.characters.IsoZombie", "getVisionRadiusAdjusted", "... by the sandbox's or its own sight: eagle eyes 1.75 times, poor 0.35 (GameFacts.formulas, Rules.visionRadius)" },
        { "zombie.characters.IsoPlayer", "DoFootstepSound", "how loud the survivor's footsteps are at each gait (GameFacts.formulas, Rules.footstepRadius)" },
        { "zombie.characters.IsoGameCharacter", "DoFootstepSound", "how far footsteps carry: their loudness, traits, shoes, Lightfoot and Nimble, ten tiles a unit, half in a room (GameFacts.formulas, Rules.footstepRadius)" },
        { "zombie.popman.NetworkZombieManager", "canSpotted", "network acquisition states and competing target distance (Sense, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "isVehicleBetween", "segment for vehicle concealment (Sense, Rules.spotScore)" },
        { "zombie.characters.IsoPlayer", "updateLOS", "ordinary local sight opportunities (Sense, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "closeSneakBonusCoeff", "first matching cover sprite (Sense, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "getObstacleMod", "direction and adjacent square for sneak cover (Sense, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "spottedNew", "ordinary sight score and timed draw (Rules.spotScore, Rules.spotChance); forced checks override facing and the Manhattan cutoff before cover (Rollout approximates pursuit with radius and memory)" },
        { "zombie.characters.IsoGameCharacter", "getSneakSpotMod", "spotting multiplier by Sneak level (GameFacts.formulas, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "<clinit>", "cover sprites, their directions and spotting bonuses (GameFacts.cover, Rules.spotScore)" },
        { "zombie.characters.IsoZombie", "checkClimbOverFenceHit", "a blow on one that has come over the top, not on the floor yet, puts it there (Sim)" },
        { "zombie.characters.IsoZombie", "checkClimbThroughWindowHit", "the same through a window (Sim)" },
        { "zombie.characters.IsoZombie", "climbFenceWindowHit", "... on its front (Sim)" },
        { "zombie.iso.IsoMovingObject", "separate", "a survivor running into a zombie: how near, when it falls (GameFacts.formulas, Rules.engine.bumpReach, Rules.bumpFall, Sim)" },
        { "zombie.ai.states.BumpedState", "*", "a survivor bumping goes on as it goes, one that falls does not; a bumped zombie reels (GameFacts.reactions.bumped, Measured.bump, Sim)" },
        { "zombie.characters.IsoZombie", "updateInternal", "a zombie drops its target once it has not seen it for longer than its memory, counted in ticks of the clock's multiplier (Rules.forget, Threat)" },
        { "zombie.iso.objects.IsoTrap", "triggerExplosion", "a throwable goes off by its ranges: explosion, fire, smoke and noise, each where its own is above nothing (Sense.throwable, Rules.blast)" },
        { "zombie.iso.objects.IsoTrap", "drawCircleExplosion", "a blast reaches the squares within its range, at most 15, whose line from it is clear and not through a shut door (Rules.blast)" },
        { "zombie.iso.objects.IsoTrap", "explosion", "everyone on a square the blast reaches takes its power over 20 to twice that, the power at most 100, the thrower too (Rules.blast)" },
        { "zombie.iso.IsoPhysicsObject", "update", "a thrown thing flies on at a tenth less speed each thirtieth of a second and falls at its gravity to its terminal speed (Rules.flight)" },
        { "zombie.characters.IsoGameCharacter", "Throw", "a throw at the aimed square, no farther than the weapon's reach along either axis, from 0.6 up, at 0.4 of the way a tick (Rules.flight)" },
        { "zombie.iso.objects.IsoMolotovCocktail", "*", "a thrown thing goes off as it lands, or at its own timer, with its item's scatter (Rules.flight)" },
        { "zombie.characters.FallingConstants", "*", "how hard a landing is by the height fallen (Rules.fall)" },
        { "zombie.characters.IsoGameCharacter", "handleLandingImpact", "what a landing does: its impact eased over a hard fall's, at most 115 health, by the load, the ground, the body and Fitness and Nimble (Rules.fall)" },
        { "zombie.characters.IsoGameCharacter", "ReduceHealthWhenBurning", "a burning zombie loses its fire kill rate over 20 a tick (Rules.burn)" },
    };

    public static void main(String[] args) throws Exception {
        var platform = J2SEPlatform.getInstance();
        var env = platform.newEnvironment();
        var thread = new KahluaThread(System.out, platform, env);
        thread.debugOwnerThread = Thread.currentThread();
        KahluaRunner.evaluate(thread, env, Path.of(args[0]));
        var defines = (KahluaTable) env.rawget("ZomboidGlobals");
        for (String key : List.of("RunningEnduranceReduce", "SprintingEnduranceReduce", "ImobileEnduranceIncrease")) {
            if (!(defines.rawget(key) instanceof Double value) || !Double.isFinite(value) || value < 0) {
                throw new IllegalStateException("invalid ZomboidGlobals." + key);
            }
            System.out.println("endurance " + key + " " + value);
        }
        for (CombatConfigKey key : CombatConfigKey.values()) {
            System.out.println("config " + key.name() + " " + key.getDefaultValue() + " " + key.getMinimum() + " " + key.getMaximum());
        }
        for (String[] f : FORMULAS) {
            List<Number> constants = constants(f[0], f[1], Integer.parseInt(f[2]), f[3]);
            StringBuilder line = new StringBuilder("formula " + shortName(f[0]) + "." + f[1]);
            for (Number c : constants) line.append(' ').append(c);
            System.out.println(line);
        }
        for (String[] f : CALLBACKS) {
            StringBuilder line = new StringBuilder("formula " + shortName(f[0]) + "." + f[1]);
            for (Number c : callback(f[0], f[1], f[2])) line.append(' ').append(c);
            System.out.println(line);
        }
        for (Field f : MoodleStat.class.getDeclaredFields()) {
            if (f.getType() != MoodleStat.class) continue;
            MoodleStat m = (MoodleStat) f.get(null);
            System.out.println("moodle " + f.getName() + " " + m.getMinimumThreshold() + " " + m.getLowestThreshold() + " "
                    + m.getModerateThreshold() + " " + m.getHighestThreshold() + " " + m.getMaximumThreshold());
        }
        for (String[] f : FIELDS) {
            StringBuilder line = new StringBuilder("fields " + shortName(f[0]) + "." + f[1] + " " + shortName(f[3]));
            for (String name : fields(f[0], f[1], Integer.parseInt(f[2]), f[3])) line.append(' ').append(name);
            System.out.println(line);
        }
        StringBuilder states = new StringBuilder("fields NetworkZombieManager.canSpotted State");
        for (MethodModel m : load("zombie.popman.NetworkZombieManager").methods()) {
            if (!m.methodName().stringValue().equals("canSpotted")) continue;
            for (CodeElement e : m.code().orElseThrow()) {
                if (e instanceof InvokeInstruction call && call.name().stringValue().equals("instance")) {
                    String owner = call.owner().asInternalName();
                    states.append(' ').append(owner.substring(owner.lastIndexOf('/') + 1));
                }
            }
        }
        System.out.println(states);
        cover();
        for (String[] f : FINGERPRINTS) {
            System.out.println("fingerprint " + shortName(f[0]) + "." + f[1] + " " + fingerprint(f[0], f[1]) + " " + f[2]);
        }
    }

    private static String shortName(String className) {
        return className.substring(className.lastIndexOf('.') + 1);
    }

    private static ClassModel load(String className) throws Exception {
        String resource = className.replace('.', '/') + ".class";
        try (InputStream in = FactsProbe.class.getClassLoader().getResourceAsStream(resource)) {
            if (in == null) throw new IllegalStateException("no class " + className);
            return ClassFile.of().parse(in.readAllBytes());
        }
    }

    // The static fields of class `owner` a method loads, in order.
    private static List<String> fields(String className, String method, int params, String owner) throws Exception {
        List<String> out = new ArrayList<>();
        boolean found = false;
        for (MethodModel m : load(className).methods()) {
            if (!m.methodName().stringValue().equals(method) || m.methodTypeSymbol().parameterCount() != params) continue;
            found = true;
            m.code().ifPresent(code -> {
                for (CodeElement e : code) {
                    if (e instanceof FieldInstruction f && f.owner().asInternalName().equals(owner.replace('.', '/'))) {
                        out.add(f.name().stringValue());
                    }
                }
            });
        }
        if (!found) throw new IllegalStateException("no method " + className + "." + method + " with " + params + " parameters");
        return out;
    }

    private static boolean calls(Instruction instruction, String owner, String name) {
        return instruction instanceof InvokeInstruction call && call.opcode() == Opcode.INVOKESTATIC
                && call.owner().asInternalName().equals(owner) && call.name().stringValue().equals(name);
    }

    // Work back from the named putstatic through Map.ofEntries' literal entry array.
    private static <T> Map<String, T> coverMap(List<Instruction> ops, String field, Class<T> type) {
        for (int i = 0; i < ops.size(); i++) {
            if (!(ops.get(i) instanceof FieldInstruction f) || f.opcode() != Opcode.PUTSTATIC
                    || !f.owner().asInternalName().equals("zombie/characters/IsoZombie") || !f.name().stringValue().equals(field)) continue;
            int pos = i - 1;
            if (!calls(ops.get(pos--), "java/util/Map", "ofEntries")) break;
            Map<String, T> entries = new HashMap<>();
            while (ops.get(pos).opcode() == Opcode.AASTORE) {
                pos--;
                if (!calls(ops.get(pos--), "java/util/Map", "entry")) break;
                if (type == Float.class && !calls(ops.get(pos--), "java/lang/Float", "valueOf")) break;
                if (!(ops.get(pos--) instanceof ConstantInstruction value) || !type.isInstance(value.constantValue())
                        || !(ops.get(pos--) instanceof ConstantInstruction key) || !(key.constantValue() instanceof String sprite)
                        || !(ops.get(pos--) instanceof ConstantInstruction index) || !(index.constantValue() instanceof Integer)
                        || ops.get(pos--).opcode() != Opcode.DUP) break;
                if (entries.put(sprite, type.cast(value.constantValue())) != null) throw new IllegalStateException("duplicate " + sprite + " in " + field);
            }
            if (ops.get(pos) instanceof NewReferenceArrayInstruction array && array.componentType().asInternalName().equals("java/util/Map$Entry")
                    && ops.get(pos - 1) instanceof ConstantInstruction count && Integer.valueOf(entries.size()).equals(count.constantValue())) return entries;
            break;
        }
        throw new IllegalStateException("cannot read IsoZombie." + field + " from its static initializer");
    }

    private static void cover() throws Exception {
        MethodModel init = load("zombie.characters.IsoZombie").methods().stream().filter(m -> m.methodName().stringValue().equals("<clinit>")).findFirst().orElseThrow();
        List<Instruction> ops = init.code().orElseThrow().elementList().stream().filter(Instruction.class::isInstance).map(Instruction.class::cast).toList();
        var directions = coverMap(ops, "temporaryMapCloseSneakBonusDir", String.class);
        var percents = coverMap(ops, "temporaryMapCloseSneakBonusValue", Float.class);
        if (!directions.keySet().equals(percents.keySet())) throw new IllegalStateException("IsoZombie's cover maps name different sprites");
        for (String sprite : directions.keySet()) {
            System.out.println("cover " + sprite + " " + percents.get(sprite) + " " + directions.get(sprite));
        }
    }

    // The constants a method's bytecode loads, in order: the float literals (ldc), or with `all`
    // every numeric one (ldc of any number, iconst/fconst/dconst/lconst, bipush, sipush).
    private static List<Number> constants(String className, String method, int params, String which) throws Exception {
        List<Number> out = new ArrayList<>();
        boolean all = !which.equals("float"), steps = which.equals("steps");
        boolean found = false;
        for (MethodModel m : load(className).methods()) {
            if (!m.methodName().stringValue().equals(method) || m.methodTypeSymbol().parameterCount() != params) continue;
            found = true;
            m.code().ifPresent(code -> {
                Number last = null;
                for (CodeElement e : code) {
                    if (which.equals("sitting")) {
                        if (e instanceof ConstantInstruction c && c.constantValue() instanceof Number v) last = v;
                        else if (e instanceof FieldInstruction field && field.opcode() == Opcode.PUTSTATIC
                                && field.name().stringValue().equals("sittingEnduranceMultiplier")) {
                            if (last == null) throw new IllegalStateException("no sittingEnduranceMultiplier literal");
                            out.add(last);
                        } else if (e instanceof Instruction) last = null;
                        continue;
                    }
                    if (steps && e instanceof IncrementInstruction i) out.add(i.constant());
                    if (!(e instanceof ConstantInstruction c)) continue;
                    if (c instanceof ConstantInstruction.LoadConstantInstruction && c.constantValue() instanceof Float v) out.add(v);
                    else if (all && c.constantValue() instanceof Number v) out.add(v);
                }
            });
        }
        if (!found) throw new IllegalStateException("no method " + className + "." + method);
        return out;
    }

    // The constants of the callback `className` registers for animation variable `variable` (any
    // case): the lambda its registerVariableCallbacks makes right after naming it.
    private static List<Number> callback(String className, String variable, String which) throws Exception {
        ClassModel model = load(className);
        for (MethodModel m : model.methods()) {
            if (!m.methodName().stringValue().equals("registerVariableCallbacks") || m.code().isEmpty()) continue;
            boolean named = false;
            for (CodeElement e : m.code().get()) {
                if (e instanceof ConstantInstruction c && c.constantValue() instanceof String name) named = name.equalsIgnoreCase(variable);
                if (!named || !(e instanceof InvokeDynamicInstruction d)) continue;
                for (var arg : d.bootstrapArgs()) {
                    if (arg instanceof DirectMethodHandleDesc h && h.methodName().startsWith("lambda$")) {
                        return constants(className, h.methodName(), h.invocationType().parameterCount() - 1, which);
                    }
                }
            }
        }
        throw new IllegalStateException("no callback for " + variable + " in " + className);
    }

    // A hash of the instructions of every overload of `method` ("*": every method), in
    // descriptor order: 12 hex digits of SHA-256.
    private static String fingerprint(String className, String method) throws Exception {
        List<MethodModel> methods = new ArrayList<>();
        for (MethodModel m : load(className).methods()) {
            if (method.equals("*") || m.methodName().stringValue().equals(method)) methods.add(m);
        }
        if (methods.isEmpty()) throw new IllegalStateException("no method " + className + "." + method);
        methods.sort(Comparator.comparing((MethodModel m) -> m.methodName().stringValue()).thenComparing(m -> m.methodType().stringValue()));
        StringBuilder text = new StringBuilder();
        for (MethodModel m : methods) {
            text.append(m.methodName().stringValue()).append(m.methodType().stringValue()).append('\n');
            m.code().ifPresent(code -> render(code.elementList(), text));
        }
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(text.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
        return HexFormat.of().formatHex(digest).substring(0, 12);
    }

    // One line per instruction: its opcode and symbolic operands, branch targets as label
    // numbers in order of appearance; line numbers and other debug entries left out.
    private static void render(List<CodeElement> elements, StringBuilder out) {
        Map<Label, Integer> labels = new HashMap<>();
        for (CodeElement e : elements) {
            if (e instanceof LabelTarget t) labels.put(t.label(), labels.size());
        }
        for (CodeElement e : elements) {
            if (e instanceof LabelTarget t) {
                out.append("L").append(labels.get(t.label())).append(":\n");
                continue;
            }
            if (!(e instanceof Instruction i)) continue;
            out.append(i.opcode().name());
            switch (i) {
                case InvokeInstruction v -> out.append(' ').append(v.owner().asInternalName()).append('.').append(v.name().stringValue()).append(v.type().stringValue());
                case InvokeDynamicInstruction v -> out.append(' ').append(v.name().stringValue()).append(v.type().stringValue());
                case FieldInstruction v -> out.append(' ').append(v.owner().asInternalName()).append('.').append(v.name().stringValue()).append(':').append(v.type().stringValue());
                case ConstantInstruction v -> out.append(' ').append(v.constantValue());
                case LoadInstruction v -> out.append(' ').append(v.slot());
                case StoreInstruction v -> out.append(' ').append(v.slot());
                case IncrementInstruction v -> out.append(' ').append(v.slot()).append(' ').append(v.constant());
                case BranchInstruction v -> out.append(" L").append(labels.get(v.target()));
                case TypeCheckInstruction v -> out.append(' ').append(v.type().asInternalName());
                case NewObjectInstruction v -> out.append(' ').append(v.className().asInternalName());
                case NewReferenceArrayInstruction v -> out.append(' ').append(v.componentType().asInternalName());
                case TableSwitchInstruction v -> {
                    out.append(" L").append(labels.get(v.defaultTarget()));
                    for (SwitchCase c : v.cases()) out.append(' ').append(c.caseValue()).append(":L").append(labels.get(c.target()));
                }
                case LookupSwitchInstruction v -> {
                    out.append(" L").append(labels.get(v.defaultTarget()));
                    for (SwitchCase c : v.cases()) out.append(' ').append(c.caseValue()).append(":L").append(labels.get(c.target()));
                }
                default -> {}
            }
            out.append('\n');
        }
    }
}
