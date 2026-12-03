import java.io.IOException;
import java.lang.management.ManagementFactory;
import java.lang.management.ThreadMXBean;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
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
 * seconds from a monotonic clock, for timing. If available, {@code cpuClock()} returns
 * CPU seconds on the interpreter thread. {@code gameLua(path)} reads installed Lua
 * source relative to the game's media/lua directory.
 *
 * <p>With {@code -Dzw.workers=N} (N above 1) it runs the script N times at once, each in an
 * interpreter of its own on a thread of its own, sharing nothing but {@code claim(name)}: true
 * for the first worker to ask for that name, so that a script that asks before each piece of
 * work (the arena, before each scenario) has each piece done once, by whichever worker is
 * free. One JVM, as many cores as workers.
 */
public final class KahluaRunner {
    public static void main(String[] args) throws Exception {
        Path modules = Path.of(args[0]).toRealPath();
        Path tests = Path.of(args[1]).toRealPath();
        String script = args[2];
        int workers = Math.max(1, Integer.getInteger("zw.workers", 1));
        if (workers == 1) {
            run(modules, tests, script, args, null);
            System.out.println("KAHLUA PASS " + script);
            return;
        }
        ConcurrentHashMap<String, Boolean> claimed = new ConcurrentHashMap<>();
        List<Throwable> failures = new ArrayList<>();
        List<Thread> threads = new ArrayList<>();
        for (int i = 0; i < workers; i++) {
            Thread worker = new Thread(() -> {
                try {
                    run(modules, tests, script, args, claimed);
                } catch (Throwable failure) {
                    synchronized (failures) { failures.add(failure); }
                }
            }, "kahlua-worker-" + i);
            threads.add(worker);
            worker.start();
        }
        for (Thread worker : threads) worker.join();
        if (!failures.isEmpty()) {
            for (Throwable failure : failures) failure.printStackTrace();
            System.exit(1);
        }
        System.out.println("KAHLUA PASS " + script);
    }

    private static void run(Path modules, Path tests, String script, String[] args, ConcurrentHashMap<String, Boolean> claimed) {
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
        env.rawset("gameLua", (JavaFunction) (frame, count) -> {
            Path base = Path.of("media", "lua").toAbsolutePath();
            Path file = within(base, (String) frame.get(0));
            try {
                return frame.push(Files.readString(file));
            } catch (IOException failure) {
                throw new IllegalArgumentException("cannot load " + file, failure);
            }
        });
        env.rawset("clock", (JavaFunction) (frame, count) -> frame.push(System.nanoTime() / 1e9));
        ThreadMXBean clock = ManagementFactory.getThreadMXBean();
        if (clock.isCurrentThreadCpuTimeSupported() && clock.isThreadCpuTimeEnabled()) {
            env.rawset("cpuClock", (JavaFunction) (frame, count) -> frame.push(clock.getCurrentThreadCpuTime() / 1e9));
        }
        if (claimed != null) {
            env.rawset("claim", (JavaFunction) (frame, count) ->
                frame.push(claimed.putIfAbsent((String) frame.get(0), Boolean.TRUE) == null));
        }
        evaluate(thread, env, within(tests, script));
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
