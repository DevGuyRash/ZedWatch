import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.JavaFunction;
import se.krka.kahlua.vm.KahluaTable;
import se.krka.kahlua.vm.KahluaThread;
import se.krka.kahlua.vm.LuaClosure;

/**
 * Runs one ZedWatch Lua script (a unit test file or the arena) inside the game's own Kahlua
 * interpreter. Arguments: client Lua root, tests root, script name, then any arguments for
 * the script, which it reads as the global table {@code ARGS}. {@code require} resolves
 * module names against the client root first, then the tests root. {@code clock()} returns
 * seconds from a monotonic clock, for timing.
 */
public final class KahluaRunner {
    public static void main(String[] args) throws Exception {
        Path modules = Path.of(args[0]).toRealPath();
        Path tests = Path.of(args[1]).toRealPath();
        String script = args[2];
        J2SEPlatform platform = J2SEPlatform.getInstance();
        KahluaTable env = platform.newEnvironment();
        KahluaThread thread = new KahluaThread(System.out, platform, env);
        thread.debugOwnerThread = Thread.currentThread();
        KahluaTable loaded = platform.newTable();
        env.rawset("require", (JavaFunction) (frame, count) -> {
            String name = (String) frame.get(0);
            if (loaded.rawget(name) == null) {
                Path file = within(modules, name + ".lua");
                if (!Files.isRegularFile(file)) file = within(tests, name + ".lua");
                Object value = evaluate(thread, env, file);
                loaded.rawset(name, value == null ? Boolean.TRUE : value);
            }
            return frame.push(loaded.rawget(name));
        });
        KahluaTable scriptArgs = platform.newTable();
        for (int i = 3; i < args.length; i++) scriptArgs.rawset((double) (i - 2), args[i]);
        env.rawset("ARGS", scriptArgs);
        env.rawset("clock", (JavaFunction) (frame, count) -> frame.push(System.nanoTime() / 1e9));
        evaluate(thread, env, within(tests, script));
        System.out.println("KAHLUA PASS " + script);
    }

    private static Path within(Path base, String name) {
        Path path = base.resolve(name).normalize();
        if (!path.startsWith(base)) throw new IllegalArgumentException("path escapes " + base);
        return path;
    }

    private static Object evaluate(KahluaThread thread, KahluaTable env, Path file) {
        try {
            LuaClosure closure = LuaCompiler.loadstring(Files.readString(file), file.toString(), env);
            return thread.call(closure, new Object[0]);
        } catch (IOException failure) {
            throw new IllegalArgumentException("cannot load " + file, failure);
        }
    }
}
