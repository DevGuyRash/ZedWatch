// Facts the game's own code holds, read by running it in the game's JVM, for `zw-lab facts`.
// One line per fact:
//   config <KEY> <default> <minimum> <maximum>   every key of the engine's combat configuration
//                                                (zombie.combat.CombatConfigKey: damage
//                                                multipliers, critical-hit chances, endurance
//                                                costs, ...), with the default the game ships
//   formula <class>.<method> <c1> <c2> ...       the float constants a formula's bytecode loads,
//                                                in order (read with the JDK's class-file API)
import java.io.InputStream;
import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassModel;
import java.lang.classfile.CodeElement;
import java.lang.classfile.MethodModel;
import java.lang.classfile.instruction.ConstantInstruction;
import java.util.ArrayList;
import java.util.List;
import zombie.combat.CombatConfigKey;

public final class FactsProbe {
    // Formulas Rules mirrors: class, method, parameter count.
    private static final String[][] FORMULAS = {
        { "zombie.characters.IsoGameCharacter", "calculateCombatSpeed", "0" },
    };

    public static void main(String[] args) throws Exception {
        for (CombatConfigKey key : CombatConfigKey.values()) {
            System.out.println("config " + key.name() + " " + key.getDefaultValue() + " " + key.getMinimum() + " " + key.getMaximum());
        }
        for (String[] f : FORMULAS) {
            List<Float> constants = floats(f[0], f[1], Integer.parseInt(f[2]));
            StringBuilder line = new StringBuilder("formula " + f[0].substring(f[0].lastIndexOf('.') + 1) + "." + f[1]);
            for (Float c : constants) line.append(' ').append(c);
            System.out.println(line);
        }
    }

    // The float constants (ldc) a method's bytecode loads, in order.
    private static List<Float> floats(String className, String method, int params) throws Exception {
        String resource = className.replace('.', '/') + ".class";
        byte[] bytes;
        try (InputStream in = FactsProbe.class.getClassLoader().getResourceAsStream(resource)) {
            if (in == null) throw new IllegalStateException("no class " + className);
            bytes = in.readAllBytes();
        }
        ClassModel model = ClassFile.of().parse(bytes);
        List<Float> out = new ArrayList<>();
        boolean found = false;
        for (MethodModel m : model.methods()) {
            if (!m.methodName().stringValue().equals(method) || m.methodTypeSymbol().parameterCount() != params) continue;
            found = true;
            m.code().ifPresent(code -> {
                for (CodeElement e : code) {
                    if (e instanceof ConstantInstruction.LoadConstantInstruction ldc && ldc.constantValue() instanceof Float v) out.add(v);
                }
            });
        }
        if (!found) throw new IllegalStateException("no method " + className + "." + method);
        return out;
    }
}
