// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The ordering the network observer relies on, without Android. */
class OutboxTest {
    @Test
    fun valuesArriveInOrderOnAnotherThread() {
        val received = CopyOnWriteArrayList<Int>()
        val done = CountDownLatch(100)
        val caller = Thread.currentThread()
        var sameThread = false
        val outbox = Outbox<Int>("test-outbox") {
            if (Thread.currentThread() === caller) sameThread = true
            received += it
            done.countDown()
        }
        repeat(100) { outbox.post(it) }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals((0 until 100).toList(), received.toList())
        assertFalse(sameThread)
        outbox.close()
    }

    @Test
    fun nothingIsDeliveredOnceCloseHasReturned() {
        val received = CopyOnWriteArrayList<Int>()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val outbox = Outbox<Int>("test-outbox") {
            received += it
            entered.countDown()
            release.await()
        }
        outbox.post(1) // under way when close is called
        outbox.post(2) // waiting behind it
        assertTrue(entered.await(5, TimeUnit.SECONDS))

        val closed = CountDownLatch(1)
        val closer = thread {
            outbox.close()
            closed.countDown()
        }
        // close waits for the call that is under way.
        assertFalse(closed.await(200, TimeUnit.MILLISECONDS))
        release.countDown()
        assertTrue(closed.await(5, TimeUnit.SECONDS))
        closer.join()

        outbox.post(3)
        Thread.sleep(200)
        assertEquals(listOf(1), received.toList())
    }

    @Test
    fun closingTwiceAndFromTheReceiverIsHarmless() {
        val delivered = CountDownLatch(1)
        lateinit var outbox: Outbox<Int>
        outbox = Outbox("test-outbox") {
            outbox.close()
            delivered.countDown()
        }
        outbox.post(1)
        assertTrue(delivered.await(5, TimeUnit.SECONDS))
        outbox.close()
    }
}
