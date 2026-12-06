package md.th0rgal.orbvoice

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Bundle

/**
 * Client bridge for Monolith's unified Dynamic Island API (`MonolithIslandContract`).
 *
 * Publishes Scribe's live recording / saving state to Monolith's system-wide Dynamic Island
 * (both inner screen camera cutout and external Razr cover screen), ensuring a single unified
 * visual style across apps. Strictly disables the recording waveform animation during "Saving"
 * and "Paused" states.
 */
object MonolithIslandBridge {
    private const val ACTION_UPDATE = "de.mm20.launcher2.action.ISLAND_UPDATE"
    private const val ACTION_DISMISS = "de.mm20.launcher2.action.ISLAND_DISMISS"
    private const val ISLAND_ID = "md.th0rgal.orbvoice"

    private const val EXTRA_ACTIVE = "monolith.island.active"
    private const val EXTRA_ID = "monolith.island.id"
    private const val EXTRA_PACKAGE = "monolith.island.package"
    private const val EXTRA_STYLE = "monolith.island.style"
    private const val EXTRA_TITLE = "monolith.island.title"
    private const val EXTRA_SUBTITLE = "monolith.island.subtitle"
    private const val EXTRA_ACCENT_COLOR = "monolith.island.accent_color"
    private const val EXTRA_SHOW_WAVEFORM = "monolith.island.show_waveform"
    private const val EXTRA_WAVEFORM_LEVEL = "monolith.island.waveform_level"
    private const val EXTRA_DETAIL_TITLE = "monolith.island.detail_title"
    private const val EXTRA_DETAIL_TEXT = "monolith.island.detail_text"
    private const val EXTRA_PRIMARY_ACTION_LABEL = "monolith.island.primary_action_label"
    private const val EXTRA_STOP_ACTION_LABEL = "monolith.island.stop_action_label"
    private const val EXTRA_CONTENT_INTENT = "monolith.island.content_intent"
    private const val EXTRA_STOP_INTENT = "monolith.island.stop_intent"
    private const val EXTRA_PRIORITY = "monolith.island.priority"
    private const val EXTRA_TTL_MS = "monolith.island.ttl_ms"
    private const val EXTRA_COVER_LABEL = "monolith.island.cover_label"

    private const val COLOR_REC_RED = 0xFFE05D5D.toInt()
    private const val COLOR_SAVING_AMBER = 0xFFF59E0B.toInt()
    private const val COLOR_PAUSED_GRAY = 0xFF9A9A98.toInt()

    private val MONOLITH_PACKAGES = listOf("de.mm20.launcher2.debug", "de.mm20.launcher2")

    fun isMonolithInstalled(context: Context): Boolean {
        val pm = context.packageManager
        return MONOLITH_PACKAGES.any { pkg ->
            try {
                pm.getPackageInfo(pkg, 0)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    fun buildExtras(
        context: Context,
        state: RecorderState,
        waveformLevel: Float,
    ): Bundle {
        val openIntent = PendingIntent.getActivity(
            context,
            101,
            Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stopIntent = PendingIntent.getService(
            context,
            102,
            Intent(context, VoiceRecorderService::class.java).setAction(VoiceRecorderService.ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        val timeStr = VoiceNoteStore.formatTimestamp(state.elapsedMs)
        val speakerLabel = state.activeSpeakerIndex?.let { idx ->
            state.speakerNames[idx]?.takeIf { it.isNotBlank() } ?: "S${idx + 1}"
        } ?: "REC"

        return Bundle().apply {
            putBoolean(EXTRA_ACTIVE, state.isRecording || state.isProcessing)
            putString(EXTRA_ID, ISLAND_ID)
            putString(EXTRA_PACKAGE, context.packageName)
            putInt(EXTRA_PRIORITY, 75)
            putLong(EXTRA_TTL_MS, 20_000L)
            putString(EXTRA_PRIMARY_ACTION_LABEL, "Open")
            putParcelable(EXTRA_CONTENT_INTENT, openIntent)

            when {
                state.isProcessing -> {
                    // Saving state: amber status dot, NO recording waveform animation, no stop button
                    putString(EXTRA_STYLE, "status")
                    putString(EXTRA_TITLE, "Saving")
                    putString(EXTRA_SUBTITLE, "")
                    putInt(EXTRA_ACCENT_COLOR, COLOR_SAVING_AMBER)
                    putBoolean(EXTRA_SHOW_WAVEFORM, false)
                    putFloat(EXTRA_WAVEFORM_LEVEL, 0f)
                    putString(EXTRA_DETAIL_TITLE, "Scribe · Saving")
                    putString(EXTRA_DETAIL_TEXT, state.statusMessage.ifBlank { "Saving note to Documents/OrbVoice…" })
                    putString(EXTRA_COVER_LABEL, "Scribe · Saving")
                }
                state.isPaused -> {
                    putString(EXTRA_STYLE, "status")
                    putString(EXTRA_TITLE, "Paused")
                    putString(EXTRA_SUBTITLE, timeStr)
                    putInt(EXTRA_ACCENT_COLOR, COLOR_PAUSED_GRAY)
                    putBoolean(EXTRA_SHOW_WAVEFORM, false)
                    putFloat(EXTRA_WAVEFORM_LEVEL, 0f)
                    putString(EXTRA_DETAIL_TITLE, "Scribe · Paused")
                    putString(EXTRA_DETAIL_TEXT, "Recording paused")
                    putString(EXTRA_STOP_ACTION_LABEL, "Stop & Save")
                    putParcelable(EXTRA_STOP_INTENT, stopIntent)
                    putString(EXTRA_COVER_LABEL, "Paused · $timeStr")
                }
                else -> {
                    putString(EXTRA_STYLE, "recording")
                    putString(EXTRA_TITLE, speakerLabel)
                    putString(EXTRA_SUBTITLE, timeStr)
                    putInt(EXTRA_ACCENT_COLOR, COLOR_REC_RED)
                    putBoolean(EXTRA_SHOW_WAVEFORM, true)
                    putFloat(EXTRA_WAVEFORM_LEVEL, waveformLevel.coerceIn(0f, 1f))
                    putString(EXTRA_DETAIL_TITLE, "Scribe · Recording")
                    putString(EXTRA_DETAIL_TEXT, state.partialText.ifBlank { state.statusMessage })
                    putString(EXTRA_STOP_ACTION_LABEL, "Stop & Save")
                    putParcelable(EXTRA_STOP_INTENT, stopIntent)
                    putString(EXTRA_COVER_LABEL, "$speakerLabel · $timeStr")
                }
            }
        }
    }

    fun publish(context: Context, state: RecorderState, waveformLevel: Float) {
        if (!state.isRecording && !state.isProcessing) {
            dismiss(context)
            return
        }
        val extras = buildExtras(context, state, waveformLevel)
        for (pkg in MONOLITH_PACKAGES) {
            try {
                val intent = Intent(ACTION_UPDATE).apply {
                    setPackage(pkg)
                    putExtras(extras)
                }
                context.sendBroadcast(intent)
            } catch (_: Throwable) {
            }
        }
    }

    fun dismiss(context: Context) {
        for (pkg in MONOLITH_PACKAGES) {
            try {
                val intent = Intent(ACTION_DISMISS).apply {
                    setPackage(pkg)
                    putExtra(EXTRA_ID, ISLAND_ID)
                    putExtra(EXTRA_PACKAGE, context.packageName)
                }
                context.sendBroadcast(intent)
            } catch (_: Throwable) {
            }
        }
    }
}
