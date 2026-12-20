package com.erico.pocketj;

import java.io.File;
import java.io.PrintStream;
import java.lang.reflect.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.function.Predicate;

/** Invoke the official client action without SimpleInstaller's System.exit or Swing. */
public final class LoaderRunner implements InvocationHandler {
    private final Path root;
    private final Object console;
    private int step, total;
    private boolean combined;
    private String last = "";
    private LoaderRunner(Path root, Object console) { this.root = root; this.console = console; }

    private synchronized void status(String value) throws java.io.IOException {
        if (value.equals(last)) return;
        Path tmp = root.resolve("progress.tmp");
        Files.write(tmp, value.getBytes(StandardCharsets.UTF_8));
        Files.move(tmp, root.resolve("progress"), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        last = value;
    }
    private void boundary(String phase) throws Exception {
        while (Files.exists(root.resolve("pause")) && !Files.exists(root.resolve("cancel"))) {
            status("paused");
            Thread.sleep(150);
        }
        if (Files.exists(root.resolve("cancel"))) {
            status("cancelled");
            throw new InterruptedException("Installation cancelled");
        }
        status(phase);
    }
    // NeoForge 21.11 combines the remapper and binary patcher in one tool.
    // Its timings go to System.out, not the installer progress callback.
    synchronized void output(String line) {
        if (line == null) return;
        if (line.startsWith("Task: PROCESS_MINECRAFT_JAR")) combined = true;
        if (!combined || last.equals("cancelled") || last.equals("paused")) return;
        try {
            if (line.startsWith("load input zip [")) status("mapping");
            else if (line.startsWith("merge mappings [")) status("remap");
            else if (line.startsWith("deobfuscate jar [")) status("patch");
            else if (line.startsWith("applying patches [")) status("write");
            else if (line.startsWith("write output file [")) combined = false;
        } catch (java.io.IOException ignored) { /* A progress update is not an install failure. */ }

    }
    public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
        String text = args != null && args.length > 0 && args[0] instanceof String ? ((String) args[0]).trim() : "";
        if (text.startsWith("MainClass:")) boundary("processor:" + (++step) + ":" + total);
        else if (text.startsWith("Injecting profile")) boundary("profile");
        else if (text.startsWith("Considering library") || text.startsWith("Downloading libraries")) boundary("libraries");
        else if (text.startsWith("Building Processor")) boundary("prepare");
        try { return method.invoke(console, args); }
        catch (InvocationTargetException e) { throw e.getCause(); }
    }
    public static void main(String[] args) throws Exception {
        File installer = new File(args[0]), dir = new File(args[1]);
        String pkg = "net.minecraftforge.installer.";
        Class.forName(pkg + "SimpleInstaller").getField("headless").setBoolean(null, true);
        Class<?> callback = Class.forName(pkg + "actions.ProgressCallback");
        LoaderRunner runner = new LoaderRunner(dir.toPath(), callback.getField("TO_STD_OUT").get(null));
        runner.boundary("start");
        Object listener = Proxy.newProxyInstance(callback.getClassLoader(), new Class<?>[]{callback}, runner);
        Object profile = Class.forName(pkg + "json.Util").getMethod("loadInstallProfile").invoke(null);
        // Only omit the exact unsanitized download replaced by the native,
        // hash-checked Mojang mapping. Never skip Forge's --sanitize transform.
        if (args.length == 3 && "mapped".equals(args[2])) {
            Field field = Class.forName(pkg + "json.Install").getDeclaredField("processors");
            field.setAccessible(true);
            Iterator<?> processors = ((List<?>)field.get(profile)).iterator();
            while (processors.hasNext()) {
                Object processor = processors.next();
                String[] params = (String[])processor.getClass().getMethod("getArgs").invoke(processor);
                if (params.length == 8 && Arrays.equals(params, new String[]{"--task", "DOWNLOAD_MOJMAPS", "--version", params[3], "--side", "{SIDE}", "--output", "{MOJMAPS}"})) processors.remove();
            }
        }
        runner.total = ((List<?>)profile.getClass().getMethod("getProcessors", String.class).invoke(profile, "client")).size();
        Class<?> action = Class.forName(pkg + "actions.ClientInstall");
        Object client = action.getConstructor(profile.getClass(), callback).newInstance(profile, listener);
        System.setOut(new LoaderOutput(System.out, runner));
        Object result;
        try {
            result = action.getMethod("run", File.class, File.class).invoke(client, dir, installer);
        } catch (NoSuchMethodException neo) {
            Predicate<String> all = name -> true;
            result = action.getMethod("run", File.class, Predicate.class, File.class).invoke(client, dir, all, installer);
        }
        if (!Boolean.TRUE.equals(result)) throw new IllegalStateException("Client installation failed");
        runner.boundary("verify");
    }
}
