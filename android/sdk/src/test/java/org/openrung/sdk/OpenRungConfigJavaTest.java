// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertTrue;

import java.util.Collections;
import java.util.List;
import kotlin.Unit;
import kotlin.jvm.functions.Function1;
import org.junit.Test;

/** The constructors a Java caller sees. Most of this test is that it compiles. */
public class OpenRungConfigJavaTest {
    private final List<String> hosts = Collections.singletonList("api.example.org");
    private final Function1<String, Unit> logger = line -> Unit.INSTANCE;

    @Test
    public void theConstructorsFromBeforeTheTelemetryOption() {
        assertEquals(OpenRungMode.AUTO, new OpenRungConfig(hosts).getMode());
        assertNull(new OpenRungConfig(hosts, OpenRungMode.ALWAYS).getBrokerUrl());
        assertNull(new OpenRungConfig(hosts, OpenRungMode.ALWAYS, "https://broker.example").getLogger());

        OpenRungConfig config = new OpenRungConfig(hosts, OpenRungMode.ALWAYS, "https://broker.example", logger);
        assertSame(logger, config.getLogger());
        assertTrue(config.getTelemetry());
        assertNull(new OpenRungConfig(hosts, OpenRungMode.AUTO, null, (Function1<String, Unit>) null).getLogger());
    }

    @Test
    public void telemetryOff() {
        assertFalse(new OpenRungConfig(hosts, OpenRungMode.AUTO, null, false).getTelemetry());
        OpenRungConfig config = new OpenRungConfig(hosts, OpenRungMode.AUTO, null, false, logger);
        assertFalse(config.getTelemetry());
        assertSame(logger, config.getLogger());
    }
}
