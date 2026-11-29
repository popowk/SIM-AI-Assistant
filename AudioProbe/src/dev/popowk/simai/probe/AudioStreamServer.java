package dev.popowk.simai.probe;

import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.os.SystemClock;
import java.io.InputStream;
import java.io.DataOutputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.InetSocketAddress;
import java.util.function.BooleanSupplier;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Explicit opt-in, disposable 16 kHz mono PCM16 full-duplex cellular audio bridge.
 * Only binds 127.0.0.1, reached through user's already-authorized ADB forwarding.
 * Phone numbers, caller details, audio samples and session secret are NEVER logged.
 * Duration is bounded; no automatic call answering.
 */
public final class AudioStreamServer {
    static final int PORT = 18765;
    private static final int RATE = 16000;
    private static final int FRAME_BYTES = 640; // 20 ms * mono 16 bit
    private static final long MAX_DURATION_MS = 610000;
    private static final int MODE_SCREENING = 4;
    private static final int MODE_REDIRECT = 5;

    private AudioStreamServer() {}

    static void serve(String secret) throws Exception {
        if (secret == null || !secret.matches("[a-f0-9]{64}"))
            throw new IllegalArgumentException("SESSION_KEY_INVALID");
        try (ServerSocket server = new ServerSocket(PORT, 1,
                InetAddress.getByName("127.0.0.1"))) {
            server.setSoTimeout(15000);
            try (Socket client = server.accept()) {
                client.setTcpNoDelay(true);
                client.setSoTimeout(5000);
                InputStream input = client.getInputStream();
                OutputStream output = client.getOutputStream();
                String request = readHeader(input);
                boolean guarded = ("SIMAI_AUDIO_3_GUARDED " + secret).equals(request);
                int protocol = guarded || ("SIMAI_AUDIO_3 " + secret).equals(request) ? 3 :
                        ("SIMAI_AUDIO_2 " + secret).equals(request) ? 2 :
                        ("SIMAI_AUDIO_1 " + secret).equals(request) ? 1 : 0;
                if (protocol == 0) {
                    output.write("ERR AUTH\n".getBytes(StandardCharsets.US_ASCII));
                    return;
                }
                BooleanSupplier callGuard = null;
                if (guarded) {
                    String[] fields = readHeader(input).split(" ", -1);
                    if (fields.length != 3 || !fields[0].matches("[a-fA-F0-9-]{36}") ||
                            !fields[1].matches("[1-9][0-9]{0,9}") ||
                            !fields[2].matches("[a-f0-9]{64}")) {
                        output.write("ERR CALL_GUARD_INVALID\n".getBytes(StandardCharsets.US_ASCII));
                        return;
                    }
                    callGuard = () -> verifyOwnedCall(fields[0], fields[1], fields[2]);
                }
                serveConnected(input, output, () -> {
                    try { client.close(); } catch (Exception ignored) {}
                }, protocol, callGuard);
            }
        }
    }

    /** Non-recording idle preflight in the actual shell process. */
    public static boolean shellAudioAvailable() { return shellAudioProbeResult() == 1; }

    /** Fixed, non-recording capability checks; no raw exception or call data. */
    public static int shellAudioProbeResult() {
        try {
            if (ProbeRuntime.context().getSystemService(AudioManager.class) == null) return 5;
        } catch (Throwable failure) { return 4; }
        try {
            if (AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT) <= 0) return 6;
        } catch (Throwable failure) { return 6; }
        try {
            AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class);
            return 1;
        } catch (NoSuchMethodException missing) { return 7; }
        catch (Throwable failure) { return 8; }
    }

    /** Reused only through an already authorized Shizuku Binder socket pair.
     * No network listener or credentials are created by this entry point. */
    public static void serveConnected(InputStream input, OutputStream output, Runnable closeTransport) throws Exception {
        serveConnected(input, output, closeTransport, 1);
    }

    public static void serveConnected(InputStream input, OutputStream output, Runnable closeTransport, boolean sequenced) throws Exception {
        serveConnected(input, output, closeTransport, sequenced ? 2 : 1);
    }

    public static void serveConnected(InputStream input, OutputStream output, Runnable closeTransport, int protocol) throws Exception {
        serveConnected(input, output, closeTransport, protocol, null);
    }

    private static void serveConnected(InputStream input, OutputStream output, Runnable closeTransport,
                                       int protocol, BooleanSupplier callGuard) throws Exception {
    String phase = "CALL_MODE";
    boolean acknowledged = false;
    try {
    if (!inRealCall() || (callGuard != null && !callGuard.getAsBoolean())) {
        output.write("ERR NOT_IN_CALL\n".getBytes(StandardCharsets.US_ASCII));
        return;
    }

    phase = "FORMAT_INPUT";
    AudioFormat inputFormat = new AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(RATE)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO).build();
    phase = "FORMAT_OUTPUT";
    AudioFormat outputFormat = new AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(RATE)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build();

    phase = "DOWNLINK_BUFFER";
    int min = AudioRecord.getMinBufferSize(RATE,
            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
    if (min <= 0) {
        output.write("ERR DOWNLINK_BUFFER\n".getBytes(StandardCharsets.US_ASCII));
        return;
    }
    phase = "DOWNLINK_CREATE";
    AudioRecord record = new AudioRecord.Builder()
            .setContext(ProbeRuntime.context())
            .setAudioSource(MediaRecorder.AudioSource.VOICE_DOWNLINK)
            .setAudioFormat(inputFormat)
            .setBufferSizeInBytes(Math.max(4096, min)).build();

    AudioTrack track = null;
    try {
        if (record.getState() != AudioRecord.STATE_INITIALIZED) {
            output.write("ERR DOWNLINK_INIT\n".getBytes(StandardCharsets.US_ASCII));
            return;
        }
        phase = "UPLINK_MANAGER";
        AudioManager manager = ProbeRuntime.context()
                .getSystemService(AudioManager.class);
        phase = "UPLINK_METHOD";
        Method injection = AudioManager.class.getMethod(
                "getCallUplinkInjectionAudioTrack", AudioFormat.class);
        phase = "UPLINK_INVOKE";
        Object stream = injection.invoke(manager, outputFormat);
        if (!(stream instanceof AudioTrack)) {
            output.write("ERR UPLINK_TRACK\n".getBytes(StandardCharsets.US_ASCII));
            return;
        }
        track = (AudioTrack) stream;
        if (track.getState() != AudioTrack.STATE_INITIALIZED) {
            output.write("ERR UPLINK_INIT\n".getBytes(StandardCharsets.US_ASCII));
            return;
        }

        phase = "DOWNLINK_START";
        record.startRecording();
        phase = "UPLINK_PLAY";
        track.play();
        if (record.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) {
            output.write("ERR DOWNLINK_START\n".getBytes(StandardCharsets.US_ASCII));
            return;
        }
        phase = "HANDSHAKE_ACK";
        if (callGuard != null && !callGuard.getAsBoolean()) {
            output.write("ERR CALL_GUARD_REJECTED\n".getBytes(StandardCharsets.US_ASCII));
            return;
        }
        output.write((callGuard != null ? "OK3G\n" : protocol == 3 ? "OK3\n" : protocol == 2 ? "OK2\n" : "OK\n").getBytes(StandardCharsets.US_ASCII));
        output.flush();
        acknowledged = true;

        final AudioTrack injectionTrack = track;
        AtomicBoolean running = new AtomicBoolean(true);
        AtomicInteger acceptedUplinkFrames = new AtomicInteger();
        long deadline = SystemClock.elapsedRealtime() + MAX_DURATION_MS;
        Thread watchdog = null;
        if (callGuard != null) {
            watchdog = new Thread(() -> {
                try {
                    while (running.get() && SystemClock.elapsedRealtime() < deadline) {
                        if (!callGuard.getAsBoolean()) break;
                        Thread.sleep(250);
                    }
                } catch (Exception ignored) {
                } finally {
                    running.set(false);
                    closeTransport.run();
                }
            }, "SIMAI-USB-CallGuard");
            watchdog.setDaemon(true);
            watchdog.start();
        }
        Thread rx = new Thread(() -> {
            byte[] frame = new byte[FRAME_BYTES];
            try {
                while (running.get() && SystemClock.elapsedRealtime() < deadline) {
                    int offset = 0;
                    while (offset < frame.length) {
                        int n = input.read(frame, offset, frame.length - offset);
                        if (n < 0) throw new IllegalStateException("UPLINK_EOF");
                        offset += n;
                    }
                    int written = 0;
                    while (written < frame.length && running.get()) {
                        int n = injectionTrack.write(frame, written,
                                frame.length - written, AudioTrack.WRITE_BLOCKING);
                        if (n <= 0) throw new IllegalStateException("UPLINK_WRITE");
                        written += n;
                    }
                    if (written == frame.length) acceptedUplinkFrames.incrementAndGet();
                }
            } catch (Exception ignored) {
                // Socket closure, phone hang-up or Mac stop; never print audio.
            } finally {
                running.set(false);
                closeTransport.run();
            }
        }, "SIMAI-PCM-Uplink");

        rx.setDaemon(true);
        rx.start();
        byte[] frame = new byte[FRAME_BYTES];
        int sequence = 0;
        // Header is network byte order. Timestamp is elapsed time when a
        // complete frame has been read, not a hardware sample timestamp.
        long frameOrigin = SystemClock.elapsedRealtime();
        DataOutputStream packets = new DataOutputStream(output);
        try {
            while (running.get() && SystemClock.elapsedRealtime() < deadline) {
                if (!inRealCall()) break;
                int offset = 0;
                while (offset < frame.length && running.get()) {
                    int n = record.read(frame, offset,
                            frame.length - offset, AudioRecord.READ_BLOCKING);
                    if (n < 0) throw new IllegalStateException("DOWNLINK_READ");
                    if (n == 0) continue;
                    offset += n;
                }
                if (offset == frame.length && running.get()) {
                    if (protocol >= 2) {
                        packets.writeInt(sequence++);
                        packets.writeInt((int) (SystemClock.elapsedRealtime() - frameOrigin));
                        if (protocol >= 3) packets.writeInt(acceptedUplinkFrames.get());
                        packets.write(frame);
                    } else output.write(frame);
                }
            }
        } catch (Exception ignored) {
            // All failures close the socket and release both tracks.
        } finally {
            running.set(false);
            closeTransport.run();
            if (watchdog != null) watchdog.interrupt();
            try { rx.join(1500); } catch (InterruptedException ignored) {}
        }
    } finally {
        try { record.stop(); } catch (Exception ignored) {}
        record.release();
        if (track != null) {
            try { track.stop(); } catch (Exception ignored) {}
            track.release();
        }
    }
    } catch (Throwable failure) {
        if (!acknowledged) {
            // Only a fixed stage and exception category cross the
            // socket; never include OS exception text or call data.
            String code = "INIT_" + phase + "_" + failureCategory(failure);
            try {
                output.write(("ERR " + code + "\n").getBytes(StandardCharsets.US_ASCII));
                output.flush();
            } catch (Exception ignored) { }
        }
    }
    }

    private static String failureCategory(Throwable throwable) {
        Throwable cause = throwable;
        for (int i = 0; i < 4 && cause.getCause() != null; i++)
            cause = cause.getCause();
        if (cause instanceof SecurityException) return "PERMISSION";
        if (cause instanceof NoSuchMethodException) return "API_MISSING";
        if (cause instanceof IllegalStateException) return "ILLEGAL_STATE";
        if (cause instanceof IllegalArgumentException) return "ARGUMENT";
        if (cause instanceof java.io.IOException) return "IO_ERROR";
        return "ANDROID_EXCEPTION";
    }

    /** A private loopback request to the Companion; no secret appears in
     * command arguments, logs, URLs or the response body. */
    private static boolean verifyOwnedCall(String session, String sequence, String token) {
        try (Socket check = new Socket()) {
            check.connect(new InetSocketAddress("127.0.0.1", 18764), 700);
            check.setSoTimeout(700);
            String request = "GET /audio/guard HTTP/1.1\r\nHost: 127.0.0.1\r\n" +
                    "X-SIMAI-Token: " + token + "\r\nX-SIMAI-Expected-Session: " + session +
                    "\r\nX-SIMAI-Expected-Sequence: " + sequence + "\r\nConnection: close\r\n\r\n";
            check.getOutputStream().write(request.getBytes(StandardCharsets.US_ASCII));
            InputStream input = check.getInputStream();
            byte[] line = new byte[64];
            int count = 0;
            while (count < line.length) {
                int next = input.read();
                if (next < 0) return false;
                if (next == '\n') {
                    return "HTTP/1.1 200 OK\r".equals(new String(line, 0, count, StandardCharsets.US_ASCII));
                }
                line[count++] = (byte) next;
            }
        } catch (Exception ignored) {}
        return false;
    }

    private static String readHeader(InputStream stream) throws Exception {
        byte[] data = new byte[160];
        int used = 0;
        while (used < data.length) {
            int c = stream.read();
            if (c < 0) return "";
            if (c == '\n') return new String(data, 0, used, StandardCharsets.US_ASCII);
            if (c < 32 || c > 126) return "";
            data[used++] = (byte) c;
        }
        return "";
    }

    private static boolean inRealCall() throws Exception {
        AudioManager manager = ProbeRuntime.context().getSystemService(AudioManager.class);
        int mode = manager.getMode();
        return mode == AudioManager.MODE_IN_CALL
                || mode == MODE_SCREENING || mode == MODE_REDIRECT;
    }
}
