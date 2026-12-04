package app.localbridge.relay;

import android.content.Context;
import android.os.PowerManager;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.TimeUnit;

final class RootAccess {
    private RootAccess() { }

    record Result(boolean granted, boolean batteryUnrestricted, boolean helperReady, String message) { }

    /** Called on a worker after the owner opts in, limited to this app and requested permissions. */
    static Result request(Context context, List<String> permissions, boolean allowBatteryExemption, boolean checkHelper) {
        String app = context.getPackageName();
        if (!app.matches("[A-Za-z0-9_.]+") || permissions.stream().anyMatch(p -> !p.matches("android\\.permission\\.[A-Z_]+"))) {
            throw new IllegalArgumentException("Invalid Bridge package or permission");
        }
        int user = android.os.Process.myUid() / 100_000;
        var command = new StringBuilder("id -u\n[ \"$(id -u)\" = 0 ] || exit 1\n");
        for (String permission : permissions) {
            command.append("pm grant --user ").append(user).append(' ').append(app).append(' ')
                    .append(permission).append(" >/dev/null 2>&1\n");
        }
        if (allowBatteryExemption) {
            command.append("cmd deviceidle whitelist +").append(app).append(" >/dev/null 2>&1\n");
        }
        if (checkHelper) {
            command.append('(').append(WirelessDebugAudio.helperCommand(context.getApplicationInfo().sourceDir, " --check"))
                    .append(") || :\n");
        }
        command.append("exit 0");
        java.lang.Process process = null;
        try {
            process = new ProcessBuilder("su", "-c", command.toString())
                    .redirectError(java.lang.ProcessBuilder.Redirect.DISCARD).start();
            if (!process.waitFor(45, TimeUnit.SECONDS)) {
                return new Result(false, false, false, "Root request timed out. Check your root manager and try again.");
            }
            String[] output = new String(process.getInputStream().readNBytes(256), StandardCharsets.US_ASCII)
                    .trim().split("\\R");
            if (process.exitValue() != 0 || !"0".equals(output[0])) {
                return new Result(false, false, false, "Root was denied or unavailable. Approve Bridge in your root manager.");
            }
            var power = context.getSystemService(PowerManager.class);
            boolean unrestricted = power != null && power.isIgnoringBatteryOptimizations(app);
            boolean helperReady = java.util.Arrays.asList(output).contains("bridge-helper-ready");
            return new Result(true, unrestricted, helperReady, "Root access approved.");
        } catch (IOException error) {
            return new Result(false, false, false, "Bridge could not start su. Check that a root manager is installed.");
        } catch (InterruptedException error) {
            Thread.currentThread().interrupt();
            return new Result(false, false, false, "Root request interrupted. Try again.");
        } finally {
            if (process != null && process.isAlive()) process.destroyForcibly();
        }
    }
}
