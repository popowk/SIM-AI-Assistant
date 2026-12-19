package com.popowk.simai.companion;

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

    // A single aborted accept does not imply the listening socket is broken.
    static int retryMillis(int consecutiveErrors, boolean stillListening) {
        if (!stillListening || consecutiveErrors < 1 || consecutiveErrors > 3) return -1;
        return 100 << (consecutiveErrors - 1);
    }
}
