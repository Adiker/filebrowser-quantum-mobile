package local.qprobe;

import android.app.Instrumentation;
import android.app.backup.BackupAgent;
import android.app.backup.BackupDataInput;
import android.app.backup.BackupDataOutput;
import android.app.backup.FullBackupDataOutput;
import android.content.Context;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.os.UserHandle;
import java.io.File;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;

import static java.nio.charset.StandardCharsets.ISO_8859_1;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Standalone API 31 fixture. Never attached to the Flutter app or its data. */
public final class Probe extends Instrumentation {
    private static final class Agent extends BackupAgent {
        Agent(Context context) { attachBaseContext(context); }
        @Override public void onBackup(ParcelFileDescriptor a, BackupDataOutput b, ParcelFileDescriptor c) {}
        @Override public void onRestore(BackupDataInput a, int b, ParcelFileDescriptor c) {}

        void restore(ParcelFileDescriptor fd, long size, String domain, String filename) throws Exception {
            // Match the Android 12 binder entry point. It resolves the domain
            // to a canonical base before dispatching the File overload.
            BackupAgent.class.getDeclaredMethod("onRestoreFile", ParcelFileDescriptor.class, long.class,
                int.class, String.class, String.class, long.class, long.class)
                .invoke(this, fd, size, BackupAgent.TYPE_FILE, domain, filename, -1L, 0L);
        }
    }

    private final Map<String, File> paths = new LinkedHashMap<>();
    private boolean upgrade;

    private void addPaths(Context context, String prefix) {
        paths.put(prefix + "r", new File(context.getDataDir(), "probe.dat"));
        paths.put(prefix + "f", new File(context.getFilesDir(), "probe.dat"));
        paths.put(prefix + "db", context.getDatabasePath("probe.db"));
        paths.put(prefix + "sp", new File(context.getDataDir(), "shared_prefs/probe.xml"));
    }

    private String marker(String name) { return "QPROBE_" + name + "_END"; }

    private void seed() throws Exception {
        for (String name : paths.keySet()) {
            File f = paths.get(name);
            f.getParentFile().mkdirs();
            String text = name.endsWith("sp")
                ? "<map><string name=\"marker\">" + marker(name) + "</string></map>" : marker(name);
            Files.write(f.toPath(), text.getBytes(UTF_8));
        }
    }

    private void runProbe(Context context, int operation, Bundle result) throws Exception {
        String type = operation == 0 ? "cloud" : "d2d";
        Agent agent = new Agent(context);
        // Android 12's BackupManager.OperationType selects the XML section.
        // Use the framework's real writer and restore filter for both modes.
        BackupAgent.class.getMethod("onCreate", UserHandle.class, int.class)
            .invoke(agent, android.os.Process.myUserHandle(), operation);
        File file = new File(context.getCacheDir(), type + ".bin");
        try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_CREATE
                | ParcelFileDescriptor.MODE_TRUNCATE | ParcelFileDescriptor.MODE_WRITE_ONLY)) {
            FullBackupDataOutput out = FullBackupDataOutput.class
                .getConstructor(ParcelFileDescriptor.class, long.class, int.class)
                .newInstance(fd, 32_000_000L, operation == 1 ? 2 : 0);
            agent.onFullBackup(out);
        }
        String data = new String(Files.readAllBytes(file.toPath()), ISO_8859_1);
        int exported = 0, restored = 0;
        File source = new File(context.getCacheDir(), "source");
        for (String name : paths.keySet()) {
            if (data.contains(marker(name))) exported++;
            // Attempt restore into an empty destination even if export was excluded.
            File dest = paths.get(name);
            byte[] bytes = Files.readAllBytes(dest.toPath());
            Files.write(source.toPath(), bytes);
            Files.delete(dest.toPath());
            try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(source, ParcelFileDescriptor.MODE_READ_ONLY)) {
                agent.restore(fd, bytes.length, name, dest.getName());
            }
            if (dest.exists()) {
                if (!Arrays.equals(Files.readAllBytes(dest.toPath()), bytes)) {
                    throw new AssertionError("Corrupt restored marker: " + name);
                }
                restored++;
            }
        }
        result.putInt(type + "Export", exported);
        result.putInt(type + "Restore", restored);
        agent.onDestroy();
        seed();
    }

    @Override public void onCreate(Bundle args) {
        upgrade = "upgrade".equals(args.getString("mode"));
        start();
    }

    @Override public void onStart() {
        Bundle result = new Bundle();
        try {
            Context context = getTargetContext();
            addPaths(context, "");
            addPaths(context.createDeviceProtectedStorageContext(), "d_");
            paths.put("ef", new File(Objects.requireNonNull(context.getExternalFilesDir(null)), "probe.dat"));
            if (!upgrade) seed();
            for (String name : paths.keySet()) {
                if (!new String(Files.readAllBytes(paths.get(name).toPath()), UTF_8).contains(marker(name))) {
                    throw new AssertionError("Missing marker: " + name);
                }
            }
            result.putInt("markers", paths.size());
            int aliases = 0;
            for (File path : paths.values()) if (!path.equals(path.getCanonicalFile())) aliases++;
            result.putInt("nonCanonicalPaths", aliases);
            runProbe(context, 0, result);
            runProbe(context, 1, result);
            finish(-1, result);
        } catch (Throwable t) {
            result.putString("error", android.util.Log.getStackTraceString(t));
            finish(1, result);
        }
    }
}
