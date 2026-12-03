package md.th0rgal.orbvoice

import android.util.Log
import md.th0rgal.scribe.realtime.ScribeRealtimeSocket
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.asRequestBody
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Real-time WebSocket STT client for ElevenLabs Scribe v2 Realtime (`scribe_v2_realtime`).
 *
 * Key reliability features:
 * - Coalesces 32 ms AudioRecord reads into ~160 ms PCM16 frames (6 frames/sec instead of 31/sec).
 * - Buffers up to 4 s of audio while the WebSocket handshake completes so opening words aren't lost.
 * - Automatically reconnects with exponential backoff (1s -> 2s -> 4s -> 8s -> 15s) on transient
 *   network drops, Wi-Fi/5G handoffs, or idle timeouts instead of permanently falling back to local ASR.
 * - Uses `scribe_v2` for post-recording batch diarization with accurate per-word timestamps and
 *   automatic turn splitting on >6 s silence gaps.
 */
class ElevenLabsScribeClient(
    private val apiKey: String,
    private val sampleRate: Int = 16000,
    private val vadSilenceThresholdSecs: Double = 1.3,
    private val languageCode: String = "",
    private val onReady: () -> Unit = {},
    private val onPartial: (String) -> Unit,
    private val onCommitted: (String) -> Unit,
    private val onFailure: (String) -> Unit = {}
) {
    companion object {
        private const val TAG = "ElevenLabsScribe"
        private const val FRAME_BYTES = 16000 * 2 * 160 / 1000 // 160 ms @ 16 kHz PCM16 = 5120 bytes
        private const val MAX_PENDING_BYTES = 16000 * 2 * 4    // 4 s pre-ready buffer
        private const val SAME_SPEAKER_GAP_SPLIT_MS = 6000L

        private val batchHttpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(20, TimeUnit.SECONDS)
                .readTimeout(300, TimeUnit.SECONDS)
                .writeTimeout(180, TimeUnit.SECONDS)
                .build()
        }

        /** Quick key + endpoint verification for the Settings screen. */
        fun testConnection(apiKey: String): Result<String> {
            val clean = apiKey.trim()
            if (clean.isEmpty()) return Result.failure(IllegalArgumentException("API key is empty"))
            return try {
                val req = Request.Builder()
                    .url("https://api.elevenlabs.io/v1/user/subscription")
                    .header("xi-api-key", clean)
                    .get()
                    .build()
                batchHttpClient.newCall(req).execute().use { resp ->
                    if (resp.isSuccessful) {
                        val root = JSONObject(resp.body?.string().orEmpty())
                        val tier = root.optString("tier", "active")
                        Result.success("Connected ($tier)")
                    } else if (resp.code == 401 || resp.code == 403) {
                        // Some scoped STT-only keys cannot read /v1/user/subscription; accept if key format ok
                        Result.failure(IllegalStateException("HTTP ${resp.code}: check API key permissions"))
                    } else {
                        Result.failure(IllegalStateException("HTTP ${resp.code}: ${resp.message}"))
                    }
                }
            } catch (t: Throwable) {
                Result.failure(t)
            }
        }

        /**
         * Post-recording batch transcription + multi-speaker diarization using ElevenLabs Scribe v2 (`diarize=true`).
         * Groups consecutive words by `speaker_id` into clean [TranscriptSegment] turns with accurate
         * per-word end timestamps and automatic paragraph breaks on >6 s silence gaps.
         */
        fun diarizeBatch(
            apiKey: String,
            audioFile: File,
            speakerNames: Map<Int, String> = emptyMap(),
            languageCode: String = ""
        ): List<TranscriptSegment>? {
            val cleanKey = apiKey.trim()
            if (cleanKey.isEmpty() || !audioFile.isFile || audioFile.length() < 1000L) return null
            val mime = when {
                audioFile.name.endsWith(".m4a", ignoreCase = true) -> "audio/mp4"
                audioFile.name.endsWith(".mp3", ignoreCase = true) -> "audio/mpeg"
                else -> "audio/wav"
            }
            return try {
                val form = MultipartBody.Builder()
                    .setType(MultipartBody.FORM)
                    .addFormDataPart("model_id", "scribe_v2")
                    .addFormDataPart("diarize", "true")
                    .addFormDataPart("timestamps_granularity", "word")
                val cleanLang = languageCode.trim().substringBefore('-').substringBefore('_').lowercase()
                if (cleanLang.isNotEmpty() && cleanLang != "auto") {
                    form.addFormDataPart("language_code", cleanLang)
                }
                form.addFormDataPart(
                    "file",
                    audioFile.name,
                    audioFile.asRequestBody(mime.toMediaType())
                )
                val req = Request.Builder()
                    .url("https://api.elevenlabs.io/v1/speech-to-text")
                    .header("xi-api-key", cleanKey)
                    .post(form.build())
                    .build()
                batchHttpClient.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) {
                        val errBody = resp.body?.string().orEmpty().take(240)
                        Log.w(TAG, "Batch diarize HTTP ${resp.code}: $errBody")
                        return null
                    }
                    val raw = resp.body?.string().orEmpty()
                    val root = JSONObject(raw)
                    val words = root.optJSONArray("words") ?: return null
                    val speakerMap = LinkedHashMap<String, Int>()
                    val out = ArrayList<TranscriptSegment>()
                    var curSpkId: String? = null
                    var curStartMs = 0L
                    var curEndMs = 0L
                    val buf = StringBuilder()

                    fun flush() {
                        val txt = buf.toString().trim()
                        val spk = curSpkId
                        if (txt.isNotEmpty() && spk != null) {
                            val idx = speakerMap.getOrPut(spk) { speakerMap.size }
                            val label = speakerNames[idx] ?: "Speaker ${idx + 1}"
                            val safeEnd = curEndMs.coerceAtLeast(curStartMs + 100L)
                            out.add(
                                TranscriptSegment(
                                    speakerIndex = idx,
                                    speakerName = label,
                                    startMs = curStartMs,
                                    endMs = safeEnd,
                                    text = txt
                                )
                            )
                        }
                        buf.clear()
                        curSpkId = null
                        curStartMs = 0L
                        curEndMs = 0L
                    }

                    for (i in 0 until words.length()) {
                        val w = words.optJSONObject(i) ?: continue
                        val type = w.optString("type", "word")
                        if (type != "word" && type != "spacing") continue
                        val text = w.optString("text", "")
                        val spk = w.optString("speaker_id", "speaker_0").ifBlank { "speaker_0" }
                        val sMs = (w.optDouble("start", 0.0) * 1000.0).toLong().coerceAtLeast(0L)
                        val eMs = (w.optDouble("end", 0.0) * 1000.0).toLong().coerceAtLeast(sMs)

                        if (type == "word") {
                            val speakerChanged = curSpkId != null && curSpkId != spk
                            val longSilenceGap = curSpkId != null && curEndMs > 0L && (sMs - curEndMs) > SAME_SPEAKER_GAP_SPLIT_MS
                            if (speakerChanged || longSilenceGap) {
                                flush()
                            }
                            if (curSpkId == null) {
                                curSpkId = spk
                                curStartMs = sMs
                                curEndMs = eMs
                            } else if (eMs > curEndMs) {
                                curEndMs = eMs
                            }
                            buf.append(text)
                        } else if (curSpkId != null) {
                            // Spacing only appended inside an active turn; never stretches curEndMs!
                            buf.append(text)
                        }
                    }
                    flush()
                    if (out.isNotEmpty()) out else null
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Batch diarize failed: ${t.message}")
                null
            }
        }
    }

    private val closed = AtomicBoolean(false)
    private val ready = AtomicBoolean(false)
    private val reconnecting = AtomicBoolean(false)
    private val reconnectAttempt = AtomicInteger(0)
    private val sendLock = Any()
    private val frameBuf = ByteArrayOutputStream(FRAME_BYTES * 2)
    private val pendingPreReady = ByteArrayOutputStream(FRAME_BYTES * 4)
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "elevenlabs-reconnect").apply { isDaemon = true }
    }
    @Volatile private var socket: ScribeRealtimeSocket? = null
    @Volatile var lastError: String? = null
        private set

    /** True while connected OR actively connecting/reconnecting (false only if closed or auth permanently rejected). */
    val isHealthy: Boolean get() = !closed.get() && socket != null && (ready.get() || !reconnecting.get())

    /** True specifically once `session_started` has been received on the current WebSocket. */
    val isConnected: Boolean get() = !closed.get() && socket != null && ready.get()

    fun start(): Boolean {
        if (apiKey.isBlank()) return false
        closed.set(false)
        reconnectAttempt.set(0)
        return openSocket()
    }

    private fun openSocket(): Boolean {
        if (closed.get()) return false
        return try {
            ready.set(false)
            val s = ScribeRealtimeSocket.meeting(
                apiKey = apiKey.trim(),
                sampleRate = sampleRate,
                silenceSeconds = vadSilenceThresholdSecs,
                language = languageCode,
                listener = object : ScribeRealtimeSocket.Listener {
                    override fun ready() {
                        if (closed.get()) return
                        ready.set(true)
                        reconnecting.set(false)
                        reconnectAttempt.set(0)
                        lastError = null
                        flushPreReadyLocked()
                        onReady()
                    }

                    override fun partial(text: String) {
                        if (!closed.get() && text.isNotEmpty()) onPartial(text)
                    }

                    override fun committed(text: String) {
                        if (!closed.get() && text.isNotEmpty()) onCommitted(text)
                    }

                    override fun failed(reason: String) {
                        handleSocketDrop(reason)
                    }
                }
            )
            socket = s
            true
        } catch (e: Exception) {
            handleSocketDrop(e.message ?: "connect failed")
            false
        }
    }

    private fun handleSocketDrop(reason: String) {
        if (closed.get()) return
        lastError = reason
        ready.set(false)
        val old = socket
        socket = null
        try { old?.cancel() } catch (_: Exception) {}

        // Don't hammer ElevenLabs on hard auth/quota errors
        val permanentAuthError = reason.contains("auth_error", true) ||
            reason.contains("quota_exceeded", true) ||
            reason.contains("HTTP 401") ||
            reason.contains("HTTP 403")
        if (permanentAuthError) {
            Log.e(TAG, "Permanent ElevenLabs error, disabling realtime: $reason")
            onFailure(reason)
            return
        }

        if (reconnecting.compareAndSet(false, true)) {
            val attempt = reconnectAttempt.incrementAndGet()
            val delaySec = when (attempt) {
                1 -> 1L
                2 -> 2L
                3 -> 4L
                4 -> 8L
                else -> 15L
            }
            Log.w(TAG, "Realtime dropped ($reason); scheduling reconnect #$attempt in ${delaySec}s")
            onFailure("Reconnecting ($reason)")
            try {
                scheduler.schedule({
                    if (!closed.get()) {
                        reconnecting.set(false)
                        openSocket()
                    }
                }, delaySec, TimeUnit.SECONDS)
            } catch (_: Exception) {
                reconnecting.set(false)
            }
        }
    }

    private fun flushPreReadyLocked() {
        val buffered: ByteArray
        synchronized(sendLock) {
            if (pendingPreReady.size() <= 0) return
            buffered = pendingPreReady.toByteArray()
            pendingPreReady.reset()
        }
        val s = socket ?: return
        var off = 0
        while (off < buffered.size && ready.get() && !closed.get()) {
            val len = minOf(FRAME_BYTES, buffered.size - off)
            val slice = buffered.copyOfRange(off, off + len)
            if (!s.send(slice)) {
                handleSocketDrop("send failed during flush")
                return
            }
            off += len
        }
    }

    fun sendPcm(shorts: ShortArray, count: Int) {
        if (closed.get() || count <= 0) return
        val pcm = ByteArray(count * 2)
        for (i in 0 until count) {
            val sample = shorts[i].toInt()
            pcm[i * 2] = sample.toByte()
            pcm[i * 2 + 1] = (sample shr 8).toByte()
        }
        var toSend: ByteArray? = null
        synchronized(sendLock) {
            if (!ready.get()) {
                // Buffer up to 4 s while WebSocket handshake is completing
                if (pendingPreReady.size() + pcm.size > MAX_PENDING_BYTES) {
                    pendingPreReady.reset()
                }
                pendingPreReady.write(pcm)
                return
            }
            frameBuf.write(pcm)
            if (frameBuf.size() >= FRAME_BYTES) {
                toSend = frameBuf.toByteArray()
                frameBuf.reset()
            }
        }
        val frame = toSend ?: return
        if (socket?.send(frame) != true) {
            handleSocketDrop("socket send returned false")
        }
    }

    /** Send a tiny silent keepalive frame while paused so ElevenLabs doesn't close for inactivity. */
    fun sendKeepaliveSilence() {
        if (!isConnected) return
        val silence = ByteArray(FRAME_BYTES) // 160 ms of zero PCM16
        if (socket?.send(silence) != true) {
            handleSocketDrop("keepalive failed")
        }
    }

    fun close() {
        closed.set(true)
        ready.set(false)
        val remaining: ByteArray?
        synchronized(sendLock) {
            remaining = if (frameBuf.size() > 0) frameBuf.toByteArray() else null
            frameBuf.reset()
            pendingPreReady.reset()
        }
        if (remaining != null) {
            try { socket?.send(remaining, commit = true) } catch (_: Exception) {}
        }
        try { socket?.cancel() } catch (_: Exception) {}
        socket = null
        scheduler.shutdownNow()
    }
}
