package com.example.rlmss

import android.content.Context
import android.content.Intent
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * Bridge to the Gendac biometric scanning app (za.co.mtl.rlms).
 *
 * Outgoing:
 *   - sendClockIn: activity intent, action za.co.mtl.rlms.action.CLOCK_IN, JSON in the "payload" extra.
 *   - sendSync:   broadcast,     action za.co.mtl.rlms.action.SYNC,       JSON in the "payload" extra.
 *
 * Incoming:
 *   - ClockInResult: activity intent, action com.example.rlmss.action.CLOCK_IN_RESULT (handled in
 *     MainActivity.onCreate/onNewIntent -> handleIncomingIntent below).
 *   - SyncResult: broadcast, action com.example.rlmss.action.SYNC_RESULT (handled by GendacResultReceiver).
 *
 * Results complete the pending MethodChannel.Result for the matching request. If no request is
 * waiting (or the Flutter engine was restarted), the JSON is stored in SharedPreferences so Dart
 * can pick it up later with consumePendingClockInResult / consumePendingSyncResult.
 */
object GendacBridge {

    private const val TAG = "GendacBridge"

    const val CHANNEL = "com.example.rlmss/gendac"

    const val GENDAC_PACKAGE = "za.co.mtl.rlms"
    const val EXTRA_PAYLOAD = "payload"

    const val CLOCK_IN_ACTION = "za.co.mtl.rlms.action.CLOCK_IN"
    const val SYNC_ACTION = "za.co.mtl.rlms.action.SYNC"
    const val CLOCK_IN_RESULT_ACTION = "com.example.rlmss.action.CLOCK_IN_RESULT"
    const val SYNC_RESULT_ACTION = "com.example.rlmss.action.SYNC_RESULT"

    private const val PREFS = "gendac_bridge"
    private const val PREF_PENDING_CLOCK_IN_RESULT = "pending_clock_in_result"
    private const val PREF_PENDING_SYNC_RESULT = "pending_sync_result"

    @Volatile
    var pendingClockIn: MethodChannel.Result? = null
        private set

    @Volatile
    var pendingSync: MethodChannel.Result? = null
        private set

    fun isGendacInstalled(context: Context): Boolean = try {
        context.packageManager.getPackageInfo(GENDAC_PACKAGE, 0)
        true
    } catch (e: Exception) {
        false
    }

    /** Registers the method channel on the Flutter engine. Call from configureFlutterEngine. */
    fun configure(context: Context, engine: io.flutter.embedding.engine.FlutterEngine) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isGendacInstalled" -> result.success(isGendacInstalled(context))
                "sendClockIn" -> {
                    val json = call.arguments as? String
                    if (json.isNullOrEmpty()) {
                        result.error("INVALID_ARGUMENT", "payload JSON is required", null)
                        return@setMethodCallHandler
                    }
                    sendClockIn(context, json, result)
                }
                "sendSync" -> {
                    val json = call.arguments as? String
                    if (json.isNullOrEmpty()) {
                        result.error("INVALID_ARGUMENT", "payload JSON is required", null)
                        return@setMethodCallHandler
                    }
                    sendSync(context, json, result)
                }
                "consumePendingClockInResult" ->
                    result.success(readAndClear(context, PREF_PENDING_CLOCK_IN_RESULT))
                "consumePendingSyncResult" ->
                    result.success(readAndClear(context, PREF_PENDING_SYNC_RESULT))
                "cancelPendingSync" -> {
                    pendingSync?.error("CANCELLED", "Sync request cancelled by the caller", null)
                    pendingSync = null
                    result.success(true)
                }
                "cancelPendingClockIn" -> {
                    pendingClockIn?.error("CANCELLED", "Clock-in request cancelled by the caller", null)
                    pendingClockIn = null
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        Log.i(TAG, "Gendac bridge channel registered.")
    }

    private fun sendClockIn(context: Context, json: String, result: MethodChannel.Result) {
        try {
            if (!isGendacInstalled(context)) {
                result.error("NOT_INSTALLED", "The Gendac scanning app ($GENDAC_PACKAGE) is not installed.", null)
                return
            }
            val intent = Intent(CLOCK_IN_ACTION)
            intent.setPackage(GENDAC_PACKAGE)
            intent.addCategory(Intent.CATEGORY_DEFAULT)
            // FLAG_ACTIVITY_SINGLE_TOP: if Gendac is already on top, deliver via
            // onNewIntent (which preserves extras). FLAG_ACTIVITY_NEW_TASK alone
            // can silently drop extras when the task already exists.
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            intent.putExtra(EXTRA_PAYLOAD, json)
            pendingClockIn?.let { stale ->
                stale.error("SUPERSEDED", "A new clock-in request replaced the pending one.", null)
            }
            pendingClockIn = result
            context.startActivity(intent)
            Log.i(TAG, "CLOCK_IN sent to $GENDAC_PACKAGE ($json bytes: ${json.length}).")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start the Gendac clock-in: ${e.message}", e)
            pendingClockIn = null
            result.error("SEND_FAILED", "Could not start the Gendac app: ${e.message}", null)
        }
    }

    private fun sendSync(context: Context, json: String, result: MethodChannel.Result) {
        try {
            if (!isGendacInstalled(context)) {
                result.error("NOT_INSTALLED", "The Gendac scanning app ($GENDAC_PACKAGE) is not installed.", null)
                return
            }
            val intent = Intent(SYNC_ACTION)
            intent.setPackage(GENDAC_PACKAGE)
            intent.putExtra(EXTRA_PAYLOAD, json)
            pendingSync?.let { stale ->
                stale.error("SUPERSEDED", "A new sync request replaced the pending one.", null)
            }
            pendingSync = result
            context.sendBroadcast(intent)
            Log.i(TAG, "SYNC broadcast sent to $GENDAC_PACKAGE.")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to send the sync broadcast: ${e.message}", e)
            pendingSync = null
            result.error("SEND_FAILED", "Could not send the sync broadcast: ${e.message}", null)
        }
    }

    /**
     * Called from MainActivity.onCreate and onNewIntent. Only reacts to the
     * CLOCK_IN_RESULT action sent by the Gendac app.
     */
    fun handleIncomingIntent(context: Context, intent: Intent?) {
        if (intent == null || intent.action != CLOCK_IN_RESULT_ACTION) {
            return
        }
        val json = intent.getStringExtra(EXTRA_PAYLOAD)
        if (json.isNullOrEmpty()) {
            Log.w(TAG, "CLOCK_IN_RESULT arrived without a payload.")
            return
        }
        Log.i(TAG, "CLOCK_IN_RESULT received: ${json.take(300)}.")
        store(context, PREF_PENDING_CLOCK_IN_RESULT, json)
        val pending = pendingClockIn
        pendingClockIn = null
        pending?.success(json)
    }

    /** Called by GendacResultReceiver when the SYNC_RESULT broadcast arrives. */
    fun completeSyncResult(context: Context, json: String) {
        Log.i(TAG, "SYNC_RESULT received: ${json.take(300)}.")
        store(context, PREF_PENDING_SYNC_RESULT, json)
        val pending = pendingSync
        pendingSync = null
        pending?.success(json)
    }

    private fun store(context: Context, key: String, value: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(key, value).apply()
    }

    private fun readAndClear(context: Context, key: String): String? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val value = prefs.getString(key, null)
        if (value != null) {
            prefs.edit().remove(key).apply()
        }
        return value
    }
}
