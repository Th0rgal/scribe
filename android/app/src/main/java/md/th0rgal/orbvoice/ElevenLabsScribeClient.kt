package md.th0rgal.orbvoice

import md.th0rgal.scribe.realtime.ScribeRealtimeSocket
import android.util.Log
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.asRequestBody
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Real-time WebSocket STT client for ElevenLabs Scribe v2 Realtime (`scribe_v2_realtime`).
 * Streams 16 kHz mono PCM16 chunks and delivers ~150 ms partials + VAD-committed turns.
 * Automatically marks itself unhealthy on any transport/auth failure so callers can
 * fall back seamlessly to on-device Parakeet NPU.
 */
class ElevenLabsScribeClient(
    private val apiKey: String,
    private val sampleRate: Int = 16000,
    private val vadSilenceThresholdSecs: Double = 1.3,
    private val onPartial: (String) -> Unit,
    private val onCommitted: (String) -> Unit,
    private val onFailure: (String) -> Unit = {}
) {
    companion object {
        private const val TAG = "ElevenLabsScribe"
        private val batchHttpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(120, TimeUnit.SECONDS)
                .writeTimeout(60, TimeUnit.SECONDS)
                .build()
        }

        /**
         * Post-recording batch transcription + multi-speaker diarization using ElevenLabs Scribe (`diarize=true`).
         * Groups consecutive words by `speaker_id` into clean [TranscriptSegment] turns.
         */
        fun diarizeBatch(
            apiKey: String,
            audioFile: File,
            speakerNames: Map<Int, String> = emptyMap()
        ): List<TranscriptSegment>? {
            val cleanKey = apiKey.trim()
            if (cleanKey.isEmpty() || !audioFile.isFile || audioFile.length() < 1000L) return null
            return try {
                val body = MultipartBody.Builder()
                    .setType(MultipartBody.FORM)
                    .addFormDataPart("model_id", "scribe_v1")
                    .addFormDataPart("diarize", "true")
                    .addFormDataPart("timestamps_granularity", "word")
                    .addFormDataPart(
                        "file",
                        audioFile.name,
                        audioFile.asRequestBody("audio/wav".toMediaType())
                    )
                    .build()
                val req = Request.Builder()
                    .url("https://api.elevenlabs.io/v1/speech-to-text")
                    .header("xi-api-key", cleanKey)
                    .post(body)
                    .build()
                batchHttpClient.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) {
                        Log.w(TAG, "Batch diarize HTTP ${resp.code}: ${resp.message}")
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
                            out.add(
                                TranscriptSegment(
                                    speakerIndex = idx,
                                    speakerName = label,
                                    startMs = curStartMs,
                                    endMs = curEndMs,
                                    text = txt
                                )
                            )
                        }
                        buf.clear()
                    }

                    for (i in 0 until words.length()) {
                        val w = words.optJSONObject(i) ?: continue
                        val type = w.optString("type", "word")
                        if (type != "word" && type != "spacing") continue
                        val text = w.optString("text", "")
                        val spk = w.optString("speaker_id", "speaker_0").ifBlank { "speaker_0" }
                        val sMs = (w.optDouble("start", 0.0) * 1000.0).toLong()
                        val eMs = (w.optDouble("end", 0.0) * 1000.0).toLong()
                        if (type == "word" && curSpkId != null && curSpkId != spk) {
                            flush()
                            curSpkId = spk
                            curStartMs = sMs
                        } else if (curSpkId == null && type == "word") {
                            curSpkId = spk
                            curStartMs = sMs
                        }
                        if (eMs > curEndMs) curEndMs = eMs
                        buf.append(text)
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

    private val failed = AtomicBoolean(false)
    private val closed = AtomicBoolean(false)
    @Volatile private var socket: ScribeRealtimeSocket? = null

    val isHealthy: Boolean get() = socket != null && !failed.get() && !closed.get()

    fun start(): Boolean {
        if (apiKey.isBlank()) return false
        return try {
            socket = ScribeRealtimeSocket.meeting(apiKey.trim(), sampleRate, vadSilenceThresholdSecs,
                object : ScribeRealtimeSocket.Listener {
                    override fun partial(text: String) {
                        if (isHealthy && text.isNotEmpty()) onPartial(text)
                    }

                    override fun committed(text: String) {
                        if (isHealthy && text.isNotEmpty()) onCommitted(text)
                    }

                    override fun failed() = fail()
                })
            isHealthy
        } catch (_: Exception) {
            fail()
            false
        }
    }

    private fun fail() {
        if (!closed.get() && failed.compareAndSet(false, true)) {
            socket?.cancel()
            onFailure("Scribe realtime connection failed")
        }
    }

    fun sendPcm(shorts: ShortArray, count: Int) {
        if (!isHealthy || count <= 0) return
        val pcm = ByteArray(count * 2)
        for (i in 0 until count) {
            val sample = shorts[i].toInt()
            pcm[i * 2] = sample.toByte()
            pcm[i * 2 + 1] = (sample shr 8).toByte()
        }
        if (socket?.send(pcm) != true) fail()
    }

    fun close() {
        closed.set(true)
        socket?.cancel()
        socket = null
    }
}
