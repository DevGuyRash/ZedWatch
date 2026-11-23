// Facts the game's own code holds, read by running it in the game's JVM, for `zw-lab facts`.
// One line per fact:
//   config <KEY> <default> <minimum> <maximum>   every key of the engine's combat configuration
//                                                (zombie.combat.CombatConfigKey: damage
//                                                multipliers, critical-hit chances, endurance
//                                                costs, ...), with the default the game ships
import zombie.combat.CombatConfigKey;

public final class FactsProbe {
    public static void main(String[] args) {
        for (CombatConfigKey key : CombatConfigKey.values()) {
            System.out.println("config " + key.name() + " " + key.getDefaultValue() + " " + key.getMinimum() + " " + key.getMaximum());
        }
    }
}
