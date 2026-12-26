package com.popowk.simai.companion;

import java.util.concurrent.*;
import java.net.*;
import java.util.Set;
import org.junit.Test;
import static org.junit.Assert.*;

public final class TlsListenerPolicyTest {
    @Test public void acceptRecoveryIsBoundedAndHonorsShutdown() {
        assertEquals(100, TlsListenerPolicy.retryMillis(1, true));
        assertEquals(200, TlsListenerPolicy.retryMillis(2, true));
        assertEquals(400, TlsListenerPolicy.retryMillis(3, true));
        assertEquals(-1, TlsListenerPolicy.retryMillis(4, true));
        assertEquals(-1, TlsListenerPolicy.retryMillis(1, false));
    }

    @Test public void slowClientsCannotQueueStatusReadsIndefinitely() throws Exception {
        ThreadPoolExecutor pool = TlsListenerPolicy.clients(Executors.defaultThreadFactory());
        CountDownLatch release = new CountDownLatch(1);
        CountDownLatch started = new CountDownLatch(2);
        Runnable blocked = () -> {
            started.countDown();
            try { release.await(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        };
        try {
            pool.execute(blocked);
            pool.execute(blocked);
            assertTrue(started.await(3, TimeUnit.SECONDS));
            assertEquals("read", pool.submit(() -> "read").get(3, TimeUnit.SECONDS));
            assertEquals(0, pool.getQueue().size());
            assertEquals(6, pool.getMaximumPoolSize());
        } finally {
            release.countDown();
            pool.shutdownNow();
            assertTrue(pool.awaitTermination(3, TimeUnit.SECONDS));
        }
    }

    @Test public void listenerRebindPreservesEstablishedStreamUntilExplicitStop() throws Exception {
        ThreadPoolExecutor workers = TlsListenerPolicy.clients(Executors.defaultThreadFactory());
        Set<Socket> clients = ConcurrentHashMap.newKeySet();
        InetAddress local = InetAddress.getLoopbackAddress();
        try (ServerSocket listener = new ServerSocket(0, 1, local);
             Socket peer = new Socket(local, listener.getLocalPort());
             Socket accepted = listener.accept()) {
            clients.add(accepted);
            accepted.setSoTimeout(3000);
            Future<Integer> pending = workers.submit(() -> accepted.getInputStream().read());
            assertSame(workers, TlsListenerPolicy.retire(listener, workers, clients, false));
            assertTrue(listener.isClosed());
            assertTrue(clients.contains(accepted));
            peer.getOutputStream().write(42);
            peer.getOutputStream().flush();
            assertEquals(42, pending.get(3, TimeUnit.SECONDS).intValue());
            assertNull(TlsListenerPolicy.retire(null, workers, clients, true));
            assertTrue(accepted.isClosed());
            assertTrue(clients.isEmpty());
            assertTrue(workers.isShutdown());
        } finally {
            workers.shutdownNow();
        }
    }
}
