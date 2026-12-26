package com.popowk.simai.companion;

import java.io.IOException;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.Set;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

final class TlsListenerPolicy {
    private TlsListenerPolicy() {}

    // Never queue status reads behind a long-lived stream and a slow handshake.
    // Fail fast at the existing six-client limit instead of serving stale work.
    static ThreadPoolExecutor clients(ThreadFactory threads) {
        return new ThreadPoolExecutor(2, 6, 30, TimeUnit.SECONDS,
            new SynchronousQueue<>(), threads);
    }

    // Retiring an accept socket must not close an authenticated stream or
    // interrupt a request in progress. Keep one bounded pool across rebinds.
    static ThreadPoolExecutor retire(ServerSocket listener, ThreadPoolExecutor pool,
                                     Set<Socket> clients, boolean stopping) {
        if (listener != null) try { listener.close(); } catch (IOException ignored) {}
        if (!stopping) return pool;
        for (Socket socket : clients) try { socket.close(); } catch (IOException ignored) {}
        clients.clear();
        if (pool != null) pool.shutdownNow();
        return null;
    }

    // A single aborted accept does not imply the listening socket is broken.
    static int retryMillis(int consecutiveErrors, boolean stillListening) {
        if (!stillListening || consecutiveErrors < 1 || consecutiveErrors > 3) return -1;
        return 100 << (consecutiveErrors - 1);
    }
}
