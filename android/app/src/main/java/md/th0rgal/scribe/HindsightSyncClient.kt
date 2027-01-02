package md.th0rgal.scribe

import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Automatically syncs Scribe text & voice notes into Thomas's Hindsight `thomas` bank
 * under a dedicated `scribe/` folder/namespace so they are backed up and queryable by assistants.
 */
object HindsightSyncClient {
    const val DEFAULT_API_URL = "https://memory.thomas.md"
    const val DEFAULT_BANK = "thomas"
    const val DEFAULT_FOLDER = "scribe"

    data class SyncResult(val ok: Boolean, val documentId: String, val error: String? = null)

    fun sha256(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    fun isPrivate(markdown: String): Boolean {
        val lower = markdown.lowercase(Locale.US)
        return "#private" in lower || "#nosync" in lower || "sync: false" in lower
    }

    private fun isoNow(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date())
    }

    private fun encodeDocPath(docId: String): String {
        // Preserve literal '/' separators because spark-memory's /v1 proxy forbids %2F.
        return docId.split("/").joinToString("/") { Uri.encode(it) }
    }

    private fun parseIsoMillis(raw: String?): Long {
        if (raw.isNullOrBlank()) return System.currentTimeMillis()
        val cleaned = raw.trim().replace(Regex("\\.\\d+"), "").replace("+00:00", "Z")
        return try {
            val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
            fmt.timeZone = TimeZone.getTimeZone("UTC")
            fmt.parse(cleaned)?.time ?: System.currentTimeMillis()
        } catch (_: Exception) {
            System.currentTimeMillis()
        }
    }

    private val marker = Regex("<!-- scribe-deleted-v1:([0-9a-f]{64}) -->")
    fun deletionBase(markdown: String) = marker.matchEntire(markdown)?.groupValues?.get(1)
    fun deletionMarker(hash: String): String {
        require(hash.matches(Regex("[0-9a-f]{64}")))
        return "<!-- scribe-deleted-v1:$hash -->"
    }

    // MCP may return a JSON-RPC error or tool-level failure even over HTTP 200.
    internal fun accepted(body: String): Boolean = runCatching {
        val data = body.lineSequence().filter { it.startsWith("data:") }
            .map { it.removePrefix("data:").trimStart() }.toList()
        val rpc = JSONObject(if (data.isEmpty()) body else data.joinToString("\n"))
        if (!rpc.isNull("error") || rpc.optString("id") != "1") return false
        val result = rpc.getJSONObject("result")
        fun failed(obj: JSONObject) = obj.optBoolean("isError") || !obj.isNull("error") ||
            !obj.optBoolean("success", true) || !obj.optBoolean("ok", true) ||
            obj.optString("status").lowercase() in setOf("error", "failed", "failure")
        if (failed(result)) return false
        val structured = result.optJSONObject("structuredContent")
        if (structured != null && failed(structured)) return false
        val content = result.optJSONArray("content")
        var valid = structured != null || result.optBoolean("success") || result.optBoolean("ok")
        for (i in 0 until (content?.length() ?: 0)) {
            val text = content!!.getJSONObject(i).optString("text").trim()
            if (text.startsWith("{") && failed(JSONObject(text))) return false
            if (Regex("(?i)^(error|failed|failure|exception)\\b").containsMatchIn(text)) return false
            if (text.isNotBlank()) valid = true
        }
        valid
    }.getOrDefault(false)

    /** Only an explicit 404 represents absence. An incomplete read never authorizes a write. */
    internal fun readMarkdown(docId: String, token: String): String? {
        require(docId.startsWith("$DEFAULT_FOLDER/") && docId.split('/').none { it == ".." || it == "." })
        val conn = URL("$DEFAULT_API_URL/v1/default/banks/$DEFAULT_BANK/documents/${encodeDocPath(docId)}")
            .openConnection() as HttpURLConnection
        try {
            conn.useCaches = false
            conn.connectTimeout = 15_000
            conn.readTimeout = 20_000
            conn.setRequestProperty("Authorization", "Bearer $token")
            conn.setRequestProperty("Accept", "application/json")
            if (conn.responseCode == 404) return null
            check(conn.responseCode == 200) { "HTTP ${conn.responseCode}" }
            return markdownOf(JSONObject(conn.inputStream.bufferedReader().use { it.readText() }))
        } finally { conn.disconnect() }
    }

    private fun markdownOf(obj: JSONObject): String =
        (obj.opt("original_text") as? String) ?: (obj.opt("content") as? String) ?: error("Missing document content")

    internal suspend fun syncNote(
        noteId: String,
        title: String,
        markdown: String,
        isVoice: Boolean,
        apiToken: String,
        apiUrl: String = DEFAULT_API_URL,
        bankId: String = DEFAULT_BANK,
        folder: String = DEFAULT_FOLDER,
        documentId: String? = null,
        deletion: Boolean = false
    ): SyncResult = withContext(Dispatchers.IO) {
        if (deletion != (deletionBase(markdown.trim()) != null) || (deletion && documentId.isNullOrBlank())) {
            return@withContext SyncResult(false, "", "Reserved deletion marker")
        }
        if (markdown.isBlank()) {
            return@withContext SyncResult(false, "", "Empty note")
        }
        if (isPrivate(markdown)) {
            return@withContext SyncResult(false, "", "Private note skipped")
        }
        if (apiToken.isBlank()) {
            return@withContext SyncResult(false, "", "Missing Hindsight token")
        }

        val cleanFolder = folder.trim().trim('/')
        val docId = documentId?.takeIf { it.isNotBlank() } ?: "$cleanFolder/$noteId.md"
        val relPath = docId.removePrefix("$cleanFolder/").trimStart('/')
        val parentRel = relPath.substringBeforeLast('/', missingDelimiterValue = "")
        val folderPath = if (parentRel.isNotBlank()) "$cleanFolder/$parentRel" else cleanFolder
        val tags = JSONArray().apply {
            put("source:scribe")
            put("folder:$cleanFolder")
            if (isVoice) put("type:voice_note")
        }
        val metadata = JSONObject().apply {
            put("title", title)
            put("doc_name", title)
            put("auteur", "thomas")
            put("type_de_source", if (isVoice) "scribe_voice_note" else "scribe_note")
            put("folder_path", folderPath)
            put("scribe_rel_path", relPath)
            put("content_hash", sha256(markdown))
        }
        val payload = JSONObject().apply {
            put("jsonrpc", "2.0")
            put("id", 1)
            put("method", "tools/call")
            put("params", JSONObject().apply {
                put("name", "sync_retain")
                put("arguments", JSONObject().apply {
                    put("content", markdown)
                    put("context", "Scribe note ($docId): $title")
                    put("timestamp", isoNow())
                    put("tags", tags)
                    put("document_id", docId)
                    put("metadata", metadata)
                })
            })
        }

        try {
            val endpoint = "${apiUrl.trimEnd('/')}/mcp/$bankId/"
            val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Accept", "application/json, text/event-stream")
                setRequestProperty("User-Agent", "Scribe-Android/1.0")
                setRequestProperty("Authorization", "Bearer $apiToken")
            }
            try {
                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(payload.toString()) }
                val code = conn.responseCode
                when {
                    code !in 200..299 -> SyncResult(false, docId, "HTTP $code")
                    !accepted(conn.inputStream.bufferedReader().use { it.readText() }) ->
                        SyncResult(false, docId, "MCP retain failed")
                    else -> SyncResult(true, docId)
                }
            } finally { conn.disconnect() }
        } catch (e: Exception) {
            SyncResult(false, docId, e.message ?: "Sync failed")
        }
    }

    // Outside scribe/ so older clients never import this as a note.
    suspend fun pullEmptyFolders(token: String): Set<String>? = runCatching {
        val paths = JSONArray(pullIndex(token, "folders") ?: return null)
        (0 until paths.length()).map { paths.getString(it) }.filter(NoteFolders::valid).toSet()
    }.getOrNull()

    suspend fun pullMoves(token: String): String? = pullIndex(token, "moves")

    private suspend fun pullIndex(token: String, kind: String): String? = withContext(Dispatchers.IO) {
        val url = "$DEFAULT_API_URL/v1/default/banks/$DEFAULT_BANK/documents/scribe-$kind-v1"
        val conn = URL(url).openConnection() as HttpURLConnection
        try {
            conn.connectTimeout = 5000
            conn.readTimeout = 5000
            conn.setRequestProperty("Authorization", "Bearer $token")
            if (conn.responseCode != 200) return@withContext null
            val obj = JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
            obj.optString("original_text").ifBlank { obj.getString("content") }
        } catch (_: Exception) {
            null // Keep the last known folders while offline.
        } finally {
            conn.disconnect()
        }
    }

    data class RemoteNote(
        val id: String,
        val docId: String,
        val relPath: String,
        val title: String,
        val markdown: String,
        val contentHash: String,
        val updatedAtMs: Long
    )

    /**
     * Pulls all notes stored under `scribe/` in the `thomas` Hindsight bank so desktop notes
     * are available on mobile (two-way pull sync with query filtering + pagination).
     */
    suspend fun pullNotes(
        apiToken: String,
        apiUrl: String = DEFAULT_API_URL,
        bankId: String = DEFAULT_BANK,
        folder: String = DEFAULT_FOLDER,
        pageSize: Int = 200
    ): List<RemoteNote> = withContext(Dispatchers.IO) {
        if (apiToken.isBlank()) return@withContext emptyList()
        val prefix = "${folder.trim().trim('/')}/"
        val qParam = URLEncoder.encode(prefix, "UTF-8")
        val out = mutableListOf<RemoteNote>()
        val seen = HashSet<String>()
        var offset = 0
        try {
            while (true) {
                val listUrl = "${apiUrl.trimEnd('/')}/v1/default/banks/$bankId/documents?q=$qParam&limit=$pageSize&offset=$offset"
                val conn = (URL(listUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 15_000
                    readTimeout = 20_000
                    setRequestProperty("Accept", "application/json")
                    setRequestProperty("User-Agent", "Scribe-Android/1.0")
                    setRequestProperty("Authorization", "Bearer $apiToken")
                }
                if (conn.responseCode !in 200..299) {
                    conn.disconnect()
                    error("Failed to list documents")
                }
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                conn.disconnect()
                val root = JSONObject(body)
                val items = root.optJSONArray("items") ?: root.getJSONArray("documents")
                if (items.length() == 0) break
                for (i in 0 until items.length()) {
                    val item = items.optJSONObject(i) ?: continue
                    val docId = item.optString("id").ifBlank { item.optString("document_id") }
                    if (!docId.startsWith(prefix) || !seen.add(docId)) continue
                    val relPath = docId.removePrefix(prefix).trimStart('/')
                    if (relPath.isBlank() || relPath.contains("..")) continue
                    val safeId = relPath.removeSuffix(".md").replace("/", "__")
                    val docUrl = "${apiUrl.trimEnd('/')}/v1/default/banks/$bankId/documents/${encodeDocPath(docId)}"
                    val dConn = (URL(docUrl).openConnection() as HttpURLConnection).apply {
                        requestMethod = "GET"
                        connectTimeout = 15_000
                        readTimeout = 20_000
                        setRequestProperty("Accept", "application/json")
                        setRequestProperty("User-Agent", "Scribe-Android/1.0")
                        setRequestProperty("Authorization", "Bearer $apiToken")
                    }
                    try {
                        if (dConn.responseCode == 404) continue
                        check(dConn.responseCode == 200)
                        val dBody = dConn.inputStream.bufferedReader().use { it.readText() }
                        val dObj = JSONObject(dBody)
                        val md = markdownOf(dObj)
                        val meta = dObj.optJSONObject("metadata")
                        val title = meta?.optString("title")?.takeIf { it.isNotBlank() }
                            ?: relPath.substringAfterLast('/').removeSuffix(".md")
                        val updatedMs = parseIsoMillis(
                            dObj.optString("updated_at").ifBlank {
                                dObj.optString("created_at").ifBlank { item.optString("updated_at") }
                            }
                        )
                        if (md.isNotBlank()) {
                            out.add(
                                RemoteNote(
                                    id = safeId,
                                    docId = docId,
                                    relPath = relPath,
                                    title = title,
                                    markdown = md,
                                    contentHash = sha256(md),
                                    updatedAtMs = updatedMs
                                )
                            )
                        }
                    } finally { dConn.disconnect() }
                }
                val total = root.optInt("total", -1)
                offset += items.length()
                if (items.length() < pageSize || (total >= 0 && offset >= total)) break
            }
        } catch (_: Exception) {
            error("Hindsight pull incomplete")
        }
        out
    }
}
