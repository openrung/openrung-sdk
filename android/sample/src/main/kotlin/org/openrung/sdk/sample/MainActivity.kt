// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.sample

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.RadioGroup
import android.widget.TextView
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.openrung.sdk.OpenRung
import org.openrung.sdk.OpenRungConfig
import org.openrung.sdk.OpenRungMode
import org.openrung.sdk.openRung

/**
 * The whole integration on one screen: declare hosts, start the SDK, send requests through a
 * client built with the helper, and show the state.
 *
 * Everything on the screen can also be set from the command line. Hosts or a mode start the
 * SDK, and a URL is fetched:
 *
 *     adb shell am start -n org.openrung.sdk.sample/.MainActivity \
 *         --es hosts 'example.org' --es mode auto --es url 'https://example.org/'
 *     adb shell am start -n org.openrung.sdk.sample/.MainActivity --es url 'https://example.com/'
 *
 * `--ez telemetry false` with hosts or a mode starts the SDK with its telemetry off.
 *
 * State changes and results are also written to the log under the tag "OpenRungSample".
 */
class MainActivity : Activity() {
    private val scope = MainScope()
    private lateinit var hosts: EditText
    private lateinit var mode: RadioGroup
    private lateinit var url: EditText
    private lateinit var state: TextView
    private lateinit var result: TextView
    private lateinit var telemetry: CheckBox
    private lateinit var log: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.main)
        hosts = findViewById(R.id.hosts)
        mode = findViewById(R.id.mode)
        telemetry = findViewById(R.id.telemetry)
        url = findViewById(R.id.url)
        state = findViewById(R.id.state)
        result = findViewById(R.id.result)
        log = findViewById(R.id.log)

        findViewById<Button>(R.id.start).setOnClickListener { start() }
        findViewById<Button>(R.id.stop).setOnClickListener { OpenRung.stop() }
        findViewById<Button>(R.id.fetch).setOnClickListener { fetch() }

        // The state is a StateFlow: collect it wherever the application shows it.
        scope.launch {
            OpenRung.state.collect { current ->
                state.text = getString(R.string.state_label, current.name.lowercase())
                Log.i(TAG, "state: ${current.name.lowercase()}")
            }
        }

        if (savedInstanceState == null) runIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        runIntent(intent)
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    /**
     * Applies what the command line set. Hosts or a mode start the SDK (again); a URL is
     * fetched. A URL alone is fetched with the SDK as it is.
     */
    private fun runIntent(intent: Intent) {
        val requestedHosts = intent.getStringExtra("hosts")
        val requestedMode = intent.getStringExtra("mode")
        requestedHosts?.let(hosts::setText)
        when (requestedMode) {
            "auto" -> mode.check(R.id.mode_auto)
            "always" -> mode.check(R.id.mode_always)
            "off" -> mode.check(R.id.mode_off)
        }
        if (intent.hasExtra("telemetry")) telemetry.isChecked = intent.getBooleanExtra("telemetry", true)
        if (requestedHosts != null || requestedMode != null) start()
        intent.getStringExtra("url")?.let {
            url.setText(it)
            fetch()
        }
    }

    private fun start() {
        val config = OpenRungConfig(
            hosts = hosts.text.split(',').map(String::trim).filter(String::isNotEmpty),
            mode = when (mode.checkedRadioButtonId) {
                R.id.mode_always -> OpenRungMode.ALWAYS
                R.id.mode_off -> OpenRungMode.OFF
                else -> OpenRungMode.AUTO
            },
            // A sample shows the engine's log. A released application would leave this out:
            // the lines name the relays this installation was given.
            logger = { line ->
                Log.i(TAG, "engine: $line")
                runOnUiThread { log.append(line + "\n") }
            },
            // On unless the application turns it off; the README lists what it carries.
            telemetry = telemetry.isChecked,
        )
        try {
            // An application with one configuration calls this once, from Application.onCreate.
            // The first call in a process loads the native library; the log shows what it cost.
            val began = SystemClock.elapsedRealtime()
            val started = OpenRung.start(this, config)
            Log.i(TAG, "start returned $started after ${SystemClock.elapsedRealtime() - began} ms")
            if (!started) {
                result.setText(R.string.sdk_unavailable)
            }
        } catch (refused: IllegalArgumentException) {
            result.text = getString(R.string.config_refused, refused.message)
            Log.w(TAG, "configuration refused: ${refused.message}")
        }
    }

    private fun fetch() {
        val target = url.text.toString().trim()
        result.text = getString(R.string.result_fetching, target)
        scope.launch {
            val started = SystemClock.elapsedRealtime()
            val text = try {
                val request = Request.Builder().url(target).build()
                withContext(Dispatchers.IO) {
                    client.newCall(request).execute().use { response ->
                        val body = response.body?.string().orEmpty()
                        val elapsed = SystemClock.elapsedRealtime() - started
                        getString(R.string.result_ok, response.code, response.protocol.toString(), elapsed, body.take(BODY_PREVIEW))
                    }
                }
            } catch (failure: IOException) {
                // The helper never retries. Whether to try again is the application's decision.
                getString(R.string.result_failed, SystemClock.elapsedRealtime() - started, failure.toString())
            } catch (failure: IllegalArgumentException) {
                getString(R.string.result_failed, 0L, failure.toString())
            }
            result.text = text
            Log.i(TAG, "fetch $target: ${text.replace('\n', ' ')}")
        }
    }

    private companion object {
        const val TAG = "OpenRungSample"
        const val BODY_PREVIEW = 300

        // One client for the whole application, built once, with the helper applied last.
        //
        // The timeouts are longer than OkHttp's defaults on purpose. The first connection to a
        // declared host whose direct path is refused waits for the direct attempt to fail and
        // then for a relay, which can take longer than the default 10 seconds. With the defaults
        // that first request fails and a later one succeeds.
        val client: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .readTimeout(45, TimeUnit.SECONDS)
                .callTimeout(90, TimeUnit.SECONDS)
                .openRung()
                .build()
        }
    }
}
