// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import android.content.Context
import android.util.Log
import java.io.File

internal class AndroidPlatform(private val context: Context) : Platform {
    // Never backed up or moved to another device: the state belongs to this installation's key,
    // which never leaves this device's Keystore. The telemetry client identifier is kept here
    // too, so it is this installation's and is gone with the application's data.
    override fun stateDir(): String = File(context.noBackupFilesDir, "openrung-sdk").path

    override fun installationKey(): InstallationKey = KEY

    override fun watchNetwork(deliver: (NetworkObservation) -> Unit): AutoCloseable =
        NetworkObserver(context, ::warn, deliver)

    override fun warn(message: String, cause: Throwable?) {
        Log.w(TAG, message, cause)
    }

    private companion object {
        const val TAG = "OpenRung"
        val KEY = InstallationKey.androidKeystore()
    }
}
