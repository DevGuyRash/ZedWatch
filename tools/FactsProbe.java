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
import java.lang.reflect.Field;
import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassModel;
import java.lang.classfile.CodeElement;
import java.lang.classfile.Instruction;
import java.lang.classfile.Label;
import java.lang.classfile.MethodModel;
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
    // float literals it loads) or "all" (every numeric literal, ints and doubles included).
    private static final String[][] FORMULAS = {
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
    };

    // Constants of another class a rule names: class, method, parameter count, the class whose
    // static fields to list as the method loads them.
    private static final String[][] FIELDS = {
        { "zombie.CombatManager", "getDamage", "3", "zombie.characters.BodyDamage.BodyPartType" },
    };

    // Engine code a Rules value (or a live read) was taken from: class, method ("*": the whole
    // class), what depends on it.
    private static final String[][] FINGERPRINTS = {
        { "zombie.characters.IsoZombie", "getShouldAttack", "bite reach 0.72, a crawler's 1.3 (Rules.engine)" },
        { "zombie.characters.IsoZombie", "getZombieLungeSpeed", "lunge speed (profiles' lungeSpeed)" },
        { "zombie.ai.states.LungeState", "*", "lunge range 3.5 and speed (Rules.engine, profiles)" },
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
        { "zombie.CombatManager", "attackCollisionCheck", "hit lists worked out where the blow lands (Sim)" },
        { "zombie.CombatManager", "calculateAttackVars", "MinRange applied at the press (profiles' swingMinReach); a blow aimed at the floor only at a zombie on it the press finds, a stomp only within 0.6 (Rules.engine.stompReach, Sim)" },
        { "zombie.CombatManager", "calculateHitData", "which part a floor blow hits (head, body or legs by the bone the weapon meets: Sim.floorBlow)" },
        { "zombie.CombatManager", "calcValidTargets", "the target the press finds: in reach and in the look's cone, the weapon's MinAngle divided by 1.5 for a zombie on the floor (Sim)" },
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
        { "zombie.characters.Moodles.Moodle", "Update", "which moodle level an endurance is (GameFacts.moodles, Rules.enduranceLevel)" },
        { "zombie.characters.IsoGameCharacter", "hitConsequences", "a melee blow is cut to GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER before it takes health (GameFacts.combat, Rules.damage)" },
    };

    public static void main(String[] args) throws Exception {
        for (CombatConfigKey key : CombatConfigKey.values()) {
            System.out.println("config " + key.name() + " " + key.getDefaultValue() + " " + key.getMinimum() + " " + key.getMaximum());
        }
        for (String[] f : FORMULAS) {
            List<Number> constants = constants(f[0], f[1], Integer.parseInt(f[2]), f[3].equals("all"));
            StringBuilder line = new StringBuilder("formula " + shortName(f[0]) + "." + f[1]);
            for (Number c : constants) line.append(' ').append(c);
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

    // The constants a method's bytecode loads, in order: the float literals (ldc), or with `all`
    // every numeric one (ldc of any number, iconst/fconst/dconst/lconst, bipush, sipush).
    private static List<Number> constants(String className, String method, int params, boolean all) throws Exception {
        List<Number> out = new ArrayList<>();
        boolean found = false;
        for (MethodModel m : load(className).methods()) {
            if (!m.methodName().stringValue().equals(method) || m.methodTypeSymbol().parameterCount() != params) continue;
            found = true;
            m.code().ifPresent(code -> {
                for (CodeElement e : code) {
                    if (!(e instanceof ConstantInstruction c)) continue;
                    if (c instanceof ConstantInstruction.LoadConstantInstruction && c.constantValue() instanceof Float v) out.add(v);
                    else if (all && c.constantValue() instanceof Number v) out.add(v);
                }
            });
        }
        if (!found) throw new IllegalStateException("no method " + className + "." + method);
        return out;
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
