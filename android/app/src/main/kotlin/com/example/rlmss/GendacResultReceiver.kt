package com.example.rlmss

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Receives the SyncResult broadcast sent by the Gendac scanning app
 * (action com.example.rlmss.action.SYNC_RESULT) and hands the payload to GendacBridge.
 */
class GendacResultReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != GendacBridge.SYNC_RESULT_ACTION) {
            return
        }
        val json = intent.getStringExtra(GendacBridge.EXTRA_PAYLOAD)
        if (json.isNullOrEmpty()) {
            Log.w("GendacResultReceiver", "SYNC_RESULT arrived without a payload.")
            return
        }
        GendacBridge.completeSyncResult(context, json)
    }
}
