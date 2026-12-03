package md.th0rgal.scribe.realtime

import android.util.Log
import java.util.Base64
import java.util.concurrent.TimeUnit
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject

interface ScribePcmSocket {
    fun send(pcm: ByteArray, commit: Boolean = false): Boolean
    fun cancel()
}

/** Shared ElevenLabs Scribe v2 wire protocol used by Scribe and Orb. */
class ScribeRealtimeSocket private constructor(private val socket: WebSocket, private val sampleRate: Int) : ScribePcmSocket {
    interface Listener {
        fun ready() {}
        fun partial(text: String)
        fun committed(text: String)
        fun failed() {}
        fun failed(reason: String) { failed() }
    }

    override fun send(pcm: ByteArray, commit: Boolean): Boolean {
        val frame = JSONObject()
            .put("message_type", "input_audio_chunk")
            .put("sample_rate", sampleRate)
            .put("audio_base_64", Base64.getEncoder().encodeToString(pcm))
        if (commit) frame.put("commit", true)
        return socket.send(frame.toString())
    }

    override fun cancel() = socket.cancel()

    companion object {
        private const val TAG = "ScribeRealtime"
        private val ERROR_TYPES = setOf(
            "error", "auth_error", "quota_exceeded", "rate_limited",
            "input_error", "transcriber_error", "queue_overflow",
            "session_time_limit_exceeded", "chunk_size_exceeded",
            "insufficient_audio_activity", "commit_throttled"
        )

        private val client = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.SECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .build()

        private fun url(sampleRate: Int) =
            "https://api.elevenlabs.io/v1/speech-to-text/realtime".toHttpUrl().newBuilder()
                .addQueryParameter("model_id", "scribe_v2_realtime")
                .addQueryParameter("audio_format", "pcm_$sampleRate")

        fun dictation(token: String, language: String, listener: Listener): ScribeRealtimeSocket {
            require(token.isNotBlank())
            val url = url(16_000)
                .addQueryParameter("token", token)
                .addQueryParameter("commit_strategy", "manual")
            if (language.isNotBlank() && !language.equals("auto", ignoreCase = true)) {
                url.addQueryParameter("language_code", language.substringBefore('-').substringBefore('_').lowercase())
            }
            return connect(Request.Builder().url(url.build()).build(), 16_000, listener)
        }

        fun meeting(
            apiKey: String,
            sampleRate: Int,
            silenceSeconds: Double,
            listener: Listener,
            language: String = ""
        ): ScribeRealtimeSocket {
            require(apiKey.isNotBlank())
            val builder = url(sampleRate)
                .addQueryParameter("commit_strategy", "vad")
                .addQueryParameter("vad_silence_threshold_secs", silenceSeconds.toString())
            if (language.isNotBlank() && !language.equals("auto", ignoreCase = true)) {
                builder.addQueryParameter("language_code", language.substringBefore('-').substringBefore('_').lowercase())
            }
            return connect(Request.Builder().url(builder.build()).header("xi-api-key", apiKey).build(), sampleRate, listener)
        }

        private fun connect(request: Request, sampleRate: Int, listener: Listener): ScribeRealtimeSocket {
            val socket = client.newWebSocket(request, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    Log.i(TAG, "WebSocket opened (HTTP ${response.code})")
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    val event = try { JSONObject(text) } catch (e: org.json.JSONException) {
                        Log.w(TAG, "Malformed JSON frame: ${e.message}")
                        listener.failed("Malformed server frame")
                        return
                    }
                    val msgType = event.optString("message_type")
                    when (msgType) {
                        "session_started" -> {
                            Log.i(TAG, "session_started id=${event.optString("session_id")}")
                            listener.ready()
                        }
                        "partial_transcript" -> listener.partial(event.optString("text").trim())
                        "committed_transcript", "committed_transcript_with_timestamps" -> {
                            listener.committed(event.optString("text").trim())
                        }
                        else -> {
                            if (msgType in ERROR_TYPES || event.has("error")) {
                                val errMsg = event.optString("error").ifBlank { event.optString("message", msgType) }
                                Log.w(TAG, "Server error ($msgType): $errMsg")
                                // Non-fatal warnings like insufficient_audio_activity shouldn't kill the stream
                                if (msgType != "insufficient_audio_activity" && msgType != "commit_throttled") {
                                    listener.failed("$msgType: $errMsg")
                                }
                            }
                        }
                    }
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    Log.w(TAG, "WebSocket closing code=$code reason=$reason")
                    webSocket.close(code, null)
                    listener.failed("Closed ($code): $reason")
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    val detail = buildString {
                        if (response != null) append("HTTP ${response.code} ")
                        append(t.message ?: t.javaClass.simpleName)
                    }.trim()
                    Log.w(TAG, "WebSocket failure: $detail")
                    listener.failed(detail)
                }
            })
            return ScribeRealtimeSocket(socket, sampleRate)
        }
    }
}
