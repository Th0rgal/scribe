package md.th0rgal.orbvoice

import android.content.Context
import android.util.Log
import java.util.concurrent.Executors

/**
 * Persistent Warm Engine Pool exploiting the Razr 60 Ultra's 16 GB unified LPDDR5X RAM.
 *
 * When ElevenLabs Scribe v2 is active, only the lightweight Hexagon V79 NPU speaker diarization
 * engine (WeSpeaker ResNet293-LM) is pre-warmed — skipping multi-GB local ASR model loads for
 * near-instant (< 50 ms) recording startup and much lower RAM/battery usage.
 * Local ASR models are loaded only when offline / local-only mode is selected or on fallback.
 */
object ScribeEnginePool {
    private val lock = Any()
    private val prewarmExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "scribe-prewarm").apply { isDaemon = true }
    }

    @Volatile private var speakerEngine: SpeakerDiarizer.NeuralSpeakerEngine? = null
    @Volatile private var asrEngine: LocalAsrEngine? = null
    @Volatile private var loadedAsrKey: String? = null

    data class WarmEngines(
        val speaker: SpeakerDiarizer.NeuralSpeakerEngine?,
        val asr: LocalAsrEngine?
    )

    fun resolveLanguageHint(cfg: OrbRouterConfig): String =
        cfg.sttLanguage.trim().ifBlank { "fr" }

    /** Background pre-warm on app launch so first Record tap is instant. */
    fun prewarmAsync(context: Context) {
        val appCtx = context.applicationContext
        prewarmExecutor.execute {
            try {
                val cfg = OrbRouterConfig.load(appCtx)
                if (cfg.useElevenLabs) {
                    acquireSpeakerOnly(appCtx)
                } else {
                    acquire(appCtx, cfg.localAsrModel, resolveLanguageHint(cfg))
                }
            } catch (e: Throwable) {
                Log.w("OrbVoice", "ScribeEnginePool prewarm failed: ${e.message}")
            }
        }
    }

    /** Fast path when ElevenLabs Scribe v2 is primary: loads only the lightweight NPU speaker engine. */
    fun acquireSpeakerOnly(context: Context): SpeakerDiarizer.NeuralSpeakerEngine? {
        val appCtx = context.applicationContext
        synchronized(lock) {
            if (speakerEngine == null) {
                speakerEngine = SpeakerDiarizer.NeuralSpeakerEngine.create(appCtx)
            }
            return speakerEngine
        }
    }

    /**
     * Returns warm resident NPU speaker + local ASR engines.
     * Reuses existing sessions in < 1 ms when (modelId, languageHint) matches.
     */
    fun acquire(context: Context, preferredModelId: String, languageHint: String): WarmEngines {
        val appCtx = context.applicationContext
        val key = "$preferredModelId:$languageHint"
        synchronized(lock) {
            if (speakerEngine == null) {
                speakerEngine = SpeakerDiarizer.NeuralSpeakerEngine.create(appCtx)
            }
            if (asrEngine == null || loadedAsrKey != key) {
                try { asrEngine?.close() } catch (_: Exception) {}
                asrEngine = null
                loadedAsrKey = null
                val created = LocalAsrEngine.create(
                    appCtx,
                    preferredId = preferredModelId,
                    languageHint = languageHint
                )
                asrEngine = created
                if (created != null) {
                    loadedAsrKey = key
                }
            } else {
                asrEngine?.resetVad()
            }
            return WarmEngines(speakerEngine, asrEngine)
        }
    }

    fun invalidateAsr() {
        synchronized(lock) {
            try { asrEngine?.close() } catch (_: Exception) {}
            asrEngine = null
            loadedAsrKey = null
        }
    }

    fun releaseAll() {
        synchronized(lock) {
            try { asrEngine?.close() } catch (_: Exception) {}
            try { speakerEngine?.close() } catch (_: Exception) {}
            asrEngine = null
            speakerEngine = null
            loadedAsrKey = null
        }
    }
}
