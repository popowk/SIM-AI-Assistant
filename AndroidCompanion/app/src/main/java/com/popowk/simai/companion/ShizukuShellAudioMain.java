package com.popowk.simai.companion;

import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import dev.popowk.simai.probe.AudioStreamServer;
import dev.popowk.simai.probe.ProbeRuntime;

/** Fixed entry point for an already authorized Shizuku shell process.
 * No listener, arbitrary commands, persistent recording or new privileges. */
public final class ShizukuShellAudioMain {
    public static void main(String[] args) {
        int exit = 4;
        try {
            if (android.os.Build.VERSION.SDK_INT < 33) { System.exit(2); return; }
            int uid = android.os.Process.myUid();
            if (uid != 2000 && uid != 0) { System.exit(3); return; }
            if (args.length != 1) { System.exit(9); return; }
            ProbeRuntime.initializeUserService();
            int probe = AudioStreamServer.shellAudioProbeResult();
            if (probe != 1) { System.exit(probe); return; }
            if ("probe".equals(args[0])) { System.exit(0); return; }
            int protocol = "stream1".equals(args[0]) ? 1 :
                    "stream2".equals(args[0]) ? 2 : "stream3".equals(args[0]) ? 3 : 0;
            if (protocol == 0) { System.exit(9); return; }
            try (FileInputStream input = new FileInputStream(FileDescriptor.in);
                 FileOutputStream output = new FileOutputStream(FileDescriptor.out)) {
                AudioStreamServer.serveConnected(input, output, () -> {
                    try { input.close(); } catch (Exception ignored) {}
                    try { output.close(); } catch (Exception ignored) {}
                }, protocol);
            }
            exit = 0;
        } catch (Throwable ignored) {
            // No system exception messages, audio or caller data in logs.
        }
        System.exit(exit);
    }
}
