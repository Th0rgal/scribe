package md.th0rgal.scribe

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class TranscriptSegment(
    val speakerIndex: Int,
    val speakerName: String,
    val startMs: Long,
    val endMs: Long,
    val text: String,
    val translatedText: String = ""
)

data class VoiceNote(
    val id: String,
    val title: String,
    val createdAtMs: Long,
    val durationMs: Long,
    val audioPath: String,
    val markdownPath: String,
    val jsonPath: String,
    val engineUsed: String,
    val speakerCount: Int,
    val syncedToSpark: Boolean = false,
    val summary: String = "",
    val segments: List<TranscriptSegment> = emptyList(),
    val body: String = "",
    val updatedAtMs: Long = createdAtMs,
    val hindsightDocId: String = "",
    val syncedContentHash: String = "",
    // Remote bytes may contain frontmatter/CRLF that the local renderer does not reproduce.
    val syncedLocalHash: String = "",
    val hidden: Boolean = false,
    val pendingDelete: Boolean = false,
    val attemptedHash: String = "",
    val displayPath: String? = null
) {
    val folder: String
        get() = NoteFolders.parent(displayPath ?: hindsightDocId.removePrefix("scribe/"))

    val isTextNote: Boolean
        get() = engineUsed == "text" || (audioPath.isBlank() && segments.isEmpty() && durationMs == 0L)
}

object VoiceNoteStore {
    const val PUBLIC_SUBDIR = "Documents/Scribe"
    const val PREFS_NAME = "scribe_prefs"
    private val ioLock = Any()

    fun notesDir(context: Context): File {
        // Prefer public /sdcard/Documents/Scribe (accessible from Android Files, Google Drive,
        // and NixOS Flea at /mnt/android/Documents/Scribe). Fall back to legacy Documents/OrbVoice
        // if present and unmigrated, or to app external files.
        val docsRoot = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
        val publicDir = File(docsRoot, "Scribe")
        val legacyDir = File(docsRoot, "OrbVoice")
        if (!publicDir.exists() && legacyDir.isDirectory) {
            if (!legacyDir.renameTo(publicDir)) {
                val probe = File(legacyDir, ".writable")
                try {
                    probe.writeText("ok")
                    probe.delete()
                    return legacyDir
                } catch (_: Exception) {
                    // Fall through to creating Documents/Scribe or app-private storage
                }
            }
        }
        if (publicDir.exists() || publicDir.mkdirs()) {
            val probe = File(publicDir, ".writable")
            try {
                probe.writeText("ok")
                probe.delete()
                return publicDir
            } catch (_: Exception) {
                // Scoped storage restriction — fall through to app-owned dir + MediaStore export
            }
        }
        val appDir = File(context.getExternalFilesDir(null) ?: context.filesDir, "Scribe")
        appDir.mkdirs()
        return appDir
    }

    fun modelsDir(context: Context): File {
        val dir = File(context.getExternalFilesDir(null) ?: context.filesDir, "models")
        dir.mkdirs()
        return dir
    }

    fun newNoteId(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd_HH-mm-ss", Locale.US)
        return fmt.format(Date()) + "_" + java.util.UUID.randomUUID().toString().take(8)
    }

    fun formatTimestamp(ms: Long): String {
        val totalSec = (ms / 1000L).coerceAtLeast(0L)
        val mins = totalSec / 60L
        val secs = totalSec % 60L
        return String.format(Locale.US, "%02d:%02d", mins, secs)
    }

    fun extractSummary(body: String): String {
        val firstLine = body.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() && !it.startsWith("---") }
            .orEmpty()
        return firstLine
            .removePrefix("# ")
            .removePrefix("## ")
            .removePrefix("### ")
            .removePrefix("- [ ] ")
            .removePrefix("- [x] ")
            .removePrefix("- ")
            .removePrefix("* ")
            .removePrefix("> ")
            .trim()
            .take(140)
    }

    private fun writeTextAtomic(file: File, content: String) {
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, "${file.name}.tmp")
        try {
            tmp.writeText(content)
            check(tmp.renameTo(file)) { "Could not commit ${file.name}" }
        } finally {
            tmp.delete()
        }
    }

    fun renderTextNoteMarkdown(note: VoiceNote): String {
        val cleanTitle = note.title.trim()
        val cleanBody = note.body
        return when {
            cleanTitle.isNotBlank() && cleanBody.isNotBlank() -> "# $cleanTitle\n\n$cleanBody"
            cleanTitle.isNotBlank() -> "# $cleanTitle\n"
            else -> cleanBody
        }
    }

    /**
     * Loads clean (title, body) for a plain text note, transparently stripping any legacy
     * voice-note YAML frontmatter (`recorded_at:`, etc.) that older versions wrote by mistake.
     */
    fun loadTextNoteContent(note: VoiceNote): Pair<String, String> {
        var title = note.title
        var body = note.body

        if (body.isEmpty()) {
            val mdFile = File(note.markdownPath)
            if (mdFile.exists()) {
                val raw = try { mdFile.readText() } catch (_: Exception) { "" }
                body = stripLegacyVoiceFrontmatter(raw, title)
            }
        } else {
            body = stripLegacyVoiceFrontmatter(body, title)
        }

        // Recover notes where the user accidentally typed multiline content into the old multiline title field
        if (title.contains('\n')) {
            val lines = title.lines()
            val firstLine = lines.first().trim().removePrefix("# ").trim()
            val rest = lines.drop(1).joinToString("\n").trim()
            title = firstLine
            if (rest.isNotBlank()) {
                body = if (body.isBlank()) rest else "$rest\n\n$body"
            }
        } else {
            title = title.trim().removePrefix("# ").trim()
        }

        return title to body
    }

    private fun stripLegacyVoiceFrontmatter(raw: String, title: String): String {
        var text = raw.replace("\r\n", "\n")
        // Detect legacy corrupted voice-note frontmatter block
        if (text.startsWith("---\n") && text.contains("\nrecorded_at:")) {
            val endIdx = text.indexOf("\n---\n", startIndex = 4)
            if (endIdx != -1) {
                text = text.substring(endIdx + 5).trimStart('\n')
            }
            // Strip legacy generated "# <title>" + "> ..." + "*(No speech segments detected)*"
            text = text.replace("*(No speech segments detected)*", "").trim()
            val trimmedTitle = title.trim()
            if (trimmedTitle.isNotEmpty() && text.startsWith("# $trimmedTitle")) {
                text = text.removePrefix("# $trimmedTitle").trimStart('\n')
            }
            // If what remains is only a legacy `> ---` quoted frontmatter excerpt, discard it
            if (text.startsWith("> ---\n") && text.contains("id: \"")) {
                return ""
            }
            return text.trim()
        }

        // Clean plain-text markdown format: "# <title>\n\n<body>"
        val cleanTitle = title.trim().removePrefix("# ").trim()
        if (cleanTitle.isNotEmpty()) {
            val headingPrefix = "# $cleanTitle\n\n"
            val headingPrefixSingle = "# $cleanTitle\n"
            when {
                text.startsWith(headingPrefix) -> return text.removePrefix(headingPrefix)
                text.startsWith(headingPrefixSingle) -> return text.removePrefix(headingPrefixSingle)
                text.trim() == "# $cleanTitle" -> return ""
            }
        }
        return text
    }

    internal fun create(context: Context, note: VoiceNote) = synchronized(ioLock) {
        check(!File(note.jsonPath).exists())
        saveNote(context, note)
    }

    private fun saveNote(context: Context?, note: VoiceNote) {
        synchronized(ioLock) {
            val isText = note.isTextNote
            val mdContent = if (isText) renderTextNoteMarkdown(note) else renderMarkdown(note)
            writeTextAtomic(File(note.markdownPath), mdContent)

            val computedSummary = if (isText) {
                extractSummary(note.body).ifBlank { note.summary }
            } else {
                note.summary
            }

            val root = JSONObject().apply {
                put("id", note.id)
                put("title", note.title)
                put("created_at_ms", note.createdAtMs)
                put("updated_at_ms", note.updatedAtMs)
                put("duration_ms", note.durationMs)
                put("audio_path", note.audioPath)
                put("markdown_path", note.markdownPath)
                put("engine_used", note.engineUsed)
                put("speaker_count", note.speakerCount)
                putSyncState(note)
                put("summary", computedSummary)
                if (isText) {
                    put("body", note.body)
                }
                val segs = JSONArray()
                for (s in note.segments) {
                    segs.put(JSONObject().apply {
                        put("speaker_index", s.speakerIndex)
                        put("speaker_name", s.speakerName)
                        put("start_ms", s.startMs)
                        put("end_ms", s.endMs)
                        put("text", s.text)
                        if (s.translatedText.isNotBlank()) put("translated_text", s.translatedText)
                    })
                }
                put("segments", segs)
            }
            writeTextAtomic(File(note.jsonPath), root.toString(2))

            // Mirror transcript & audio to public MediaStore Documents/Scribe only for voice notes in app-private dir
            if (!isText && context != null) {
                val publicRoot = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS),
                    "Scribe"
                )
                if (!File(note.markdownPath).absolutePath.startsWith(publicRoot.absolutePath)) {
                    exportToMediaStore(context, File(note.markdownPath), "text/markdown")
                    val af = File(note.audioPath)
                    if (af.exists()) {
                        val mime = if (af.extension.equals("mp3", true)) "audio/mpeg" else "audio/mp4"
                        exportToMediaStore(context, af, mime)
                    }
                }
            }
        }
    }

    private fun exportToMediaStore(context: Context, file: File, mimeType: String) {
        try {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, PUBLIC_SUBDIR)
            }
            val uri = resolver.insert(MediaStore.Files.getContentUri("external"), values) ?: return
            resolver.openOutputStream(uri)?.use { out ->
                file.inputStream().use { inp -> inp.copyTo(out) }
            }
        } catch (_: Exception) {
            // Best-effort mirror
        }
    }

    fun renderMarkdown(note: VoiceNote): String {
        val dateStr = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date(note.createdAtMs))
        val sb = StringBuilder()
        sb.appendLine("---")
        sb.appendLine("id: \"${note.id}\"")
        sb.appendLine("title: \"${note.title.replace("\"", "'")}\"")
        sb.appendLine("recorded_at: \"$dateStr\"")
        sb.appendLine("duration: \"${formatTimestamp(note.durationMs)}\"")
        sb.appendLine("speakers: ${note.speakerCount}")
        sb.appendLine("engine: \"${note.engineUsed}\"")
        sb.appendLine("audio_file: \"${File(note.audioPath).name}\"")
        sb.appendLine("---")
        sb.appendLine()
        sb.appendLine("# ${note.title}")
        sb.appendLine()
        if (note.summary.isNotBlank()) {
            sb.appendLine("> ${note.summary}")
            sb.appendLine()
        }
        if (note.segments.isEmpty()) {
            sb.appendLine("*(No speech segments detected)*")
        } else {
            for (seg in note.segments) {
                val ts = formatTimestamp(seg.startMs)
                sb.appendLine("**[$ts] ${seg.speakerName}:** ${seg.text}")
                if (seg.translatedText.isNotBlank()) {
                    sb.appendLine("  *→ ${seg.translatedText}*")
                }
                sb.appendLine()
            }
        }
        return sb.toString()
    }

    fun loadAllNotes(context: Context) = loadRecords(notesDir(context)).filterNot { it.hidden }

    internal fun loadRecords(dir: File): List<VoiceNote> = synchronized(ioLock) {
        val jsonFiles = dir.listFiles { f -> f.isFile && f.extension == "json" }
            .orEmpty()

        jsonFiles.mapNotNull { readNote(it) }.sortedByDescending { maxOf(it.createdAtMs, it.updatedAtMs) }
    }

    private fun readNote(jf: File): VoiceNote? {
        if (!jf.isFile) return null
        val dir = jf.parentFile
        return try {
                val obj = JSONObject(jf.readText())
                val segArr = obj.optJSONArray("segments") ?: JSONArray()
                val segs = ArrayList<TranscriptSegment>(segArr.length())
                for (i in 0 until segArr.length()) {
                    val s = segArr.getJSONObject(i)
                    segs.add(
                        TranscriptSegment(
                            speakerIndex = s.optInt("speaker_index", 0),
                            speakerName = s.optString("speaker_name", "Speaker 1"),
                            startMs = s.optLong("start_ms", 0L),
                            endMs = s.optLong("end_ms", 0L),
                            text = s.optString("text", ""),
                            translatedText = if (s.isNull("translated_text")) "" else s.optString("translated_text", "")
                        )
                    )
                }
                val createdAt = obj.optLong("created_at_ms", jf.lastModified())
                val updatedAt = obj.optLong("updated_at_ms", createdAt)
                val rawTitle = obj.optString("title", jf.nameWithoutExtension)
                val rawBody = obj.optString("body", "")
                val rawSummary = obj.optString("summary", "")
                val engineUsed = obj.optString("engine_used", "NPU")
                val rawAudioPath = obj.optString("audio_path", "")
                val audioPath = if (rawAudioPath.isNotBlank() && !File(rawAudioPath).exists()) {
                    val sibling = File(dir, File(rawAudioPath).name)
                    if (sibling.exists()) sibling.absolutePath else rawAudioPath
                } else {
                    rawAudioPath
                }
                val rawMdPath = obj.optString("markdown_path", "")
                val mdPath = if (rawMdPath.isNotBlank() && File(rawMdPath).exists()) {
                    rawMdPath
                } else {
                    File(dir, "${jf.nameWithoutExtension}.md").absolutePath
                }

                val isText = engineUsed == "text" || (audioPath.isBlank() && segs.isEmpty() && obj.optLong("duration_ms", 0L) == 0L)
                val displaySummary = if (isText && rawSummary.startsWith("---\n")) {
                    extractSummary(rawBody)
                } else {
                    rawSummary
                }

                VoiceNote(
                    id = obj.optString("id", jf.nameWithoutExtension),
                    title = rawTitle,
                    createdAtMs = createdAt,
                    durationMs = obj.optLong("duration_ms", 0L),
                    audioPath = audioPath,
                    markdownPath = mdPath,
                    jsonPath = jf.absolutePath,
                    engineUsed = engineUsed,
                    speakerCount = obj.optInt("speaker_count", segs.map { it.speakerIndex }.distinct().size.coerceAtLeast(1)),
                    syncedToSpark = obj.optBoolean("synced_to_spark", false),
                    summary = displaySummary,
                    segments = segs,
                    body = rawBody,
                    updatedAtMs = updatedAt,
                    hindsightDocId = obj.optString("hindsight_doc_id", ""),
                    syncedContentHash = obj.optString("synced_content_hash", ""),
                    syncedLocalHash = obj.optString("synced_local_hash", ""),
                    hidden = obj.optBoolean("hidden"),
                    pendingDelete = obj.optBoolean("pending_delete"),
                    attemptedHash = obj.optString("attempted_hash", "")
                )
        } catch (_: Exception) {
            null
        }
    }

    private fun JSONObject.putSyncState(note: VoiceNote) {
        put("synced_to_spark", note.syncedToSpark)
        put("hindsight_doc_id", note.hindsightDocId)
        put("synced_content_hash", note.syncedContentHash)
        put("synced_local_hash", note.syncedLocalHash)
        put("hidden", note.hidden)
        put("pending_delete", note.pendingDelete)
        put("attempted_hash", note.attemptedHash)
    }

    // Only patch metadata on acknowledgement/deletion. Never write an old snapshot's files.
    private fun patch(note: VoiceNote) {
        val file = File(note.jsonPath)
        val root = JSONObject(file.readText())
        root.putSyncState(note)
        writeTextAtomic(file, root.toString(2))
    }

    internal fun current(note: VoiceNote) = synchronized(ioLock) { readNote(File(note.jsonPath)) }

    internal fun saveEdit(context: Context?, base: VoiceNote, edited: VoiceNote, new: Boolean = false): VoiceNote? =
        synchronized(ioLock) {
            val disk = current(base)
            if (new && !File(base.jsonPath).exists()) {
                saveNote(context, edited.copy(syncedToSpark = false))
                return@synchronized edited.copy(syncedToSpark = false)
            }
            if (disk == null || disk.hidden || disk.id != base.id || disk.updatedAtMs != base.updatedAtMs ||
                disk.markdown() != base.markdown()) {
                return@synchronized null
            }
            val dirty = edited.copy(
                updatedAtMs = maxOf(System.currentTimeMillis(), disk.updatedAtMs + 1),
                syncedToSpark = false, hindsightDocId = disk.hindsightDocId,
                syncedContentHash = disk.syncedContentHash, syncedLocalHash = disk.syncedLocalHash,
                attemptedHash = disk.attemptedHash
            )
            saveNote(context, dirty)
            dirty
        }

    internal fun beginUpload(snapshot: VoiceNote, hash: String): Boolean = synchronized(ioLock) {
        if (current(snapshot) != snapshot || snapshot.hidden) return false
        patch(snapshot.copy(attemptedHash = hash))
        true
    }

    internal fun acknowledge(snapshot: VoiceNote, hash: String) = synchronized(ioLock) {
        val disk = current(snapshot) ?: return@synchronized
        if (disk.documentId() != snapshot.documentId() || disk.attemptedHash != hash) return@synchronized
        // The server received this base even if the user typed or deleted during the POST.
        patch(disk.copy(
            syncedToSpark = !disk.hidden && disk.markdown() == snapshot.markdown(),
            hindsightDocId = snapshot.documentId(), syncedContentHash = hash,
            syncedLocalHash = hash, attemptedHash = "", pendingDelete = disk.hidden
        ))
    }

    internal fun finishDeletion(snapshot: VoiceNote) = synchronized(ioLock) {
        if (snapshot.hidden && current(snapshot) == snapshot) {
            patch(snapshot.copy(pendingDelete = false, attemptedHash = ""))
        }
    }

    fun renameSpeaker(context: Context, note: VoiceNote, speakerIndex: Int, newName: String): VoiceNote? {
        val updated = note.copy(
            segments = note.segments.map { seg ->
                if (seg.speakerIndex == speakerIndex) seg.copy(speakerName = newName.trim().ifBlank { seg.speakerName })
                else seg
            },
            updatedAtMs = System.currentTimeMillis()
        )
        return saveEdit(context, note, updated)
    }

    fun deleteNote(note: VoiceNote): Boolean = synchronized(ioLock) {
        val disk = current(note) ?: return false
        if (disk.hidden || disk.id != note.id || disk.updatedAtMs != note.updatedAtMs ||
            disk.markdown() != note.markdown()) return false
        patch(disk.copy(hidden = true, pendingDelete = disk.syncedContentHash.isNotBlank() || disk.attemptedHash.isNotBlank()))
        true
    }

    private fun parseRemoteMarkdown(rawMarkdown: String, fallbackTitle: String): Pair<String, String> {
        var text = rawMarkdown.replace("\r\n", "\n").trim()
        var title = fallbackTitle.trim()
        if (text.startsWith("---\n")) {
            val endIdx = text.indexOf("\n---\n", startIndex = 4)
            if (endIdx != -1) {
                val fm = text.substring(4, endIdx)
                for (line in fm.lines()) {
                    val trimmed = line.trim()
                    if (trimmed.startsWith("title:")) {
                        val v = trimmed.removePrefix("title:").trim().trim('"', '\'')
                        if (v.isNotBlank()) title = v
                    }
                }
                text = text.substring(endIdx + 5).trimStart('\n')
            }
        }
        val lines = text.lines()
        val firstNonEmpty = lines.indexOfFirst { it.trim().isNotEmpty() }
        if (firstNonEmpty >= 0 && lines[firstNonEmpty].trim().startsWith("# ")) {
            val heading = lines[firstNonEmpty].trim().removePrefix("# ").trim()
            if (heading.isNotBlank()) {
                title = heading
                val rest = lines.drop(firstNonEmpty + 1).joinToString("\n").trimStart('\n')
                return title to rest
            }
        }
        return title.ifBlank { "Untitled Note" } to text
    }

    /**
     * Merges remote notes pulled from Hindsight (`scribe/`) into the local store without
     * clobbering unsynced local edits or duplicating legacy `scribe/phone/<id>.md` notes.
     */
    internal fun mergeRemoteNotes(dir: File, remotes: List<HindsightSyncClient.RemoteNote>, editing: String? = null): Int = synchronized(ioLock) {
        if (remotes.isEmpty()) return 0
        val existing = loadRecords(dir)
        // Older Android builds could leave a newer edit unbound while the root
        // document held an earlier autosave. Match the exact revision in phone/
        // before considering the root by ID, regardless of inventory ordering.
        val byId = existing.associateBy { it.id }.toMutableMap()
        val remoteByDoc = remotes.associateBy { it.docId }
        for (note in existing) {
            if (note.hidden || note.id == editing || note.hindsightDocId.isNotBlank() ||
                note.syncedContentHash.isNotBlank() || note.attemptedHash.isNotBlank()) continue
            val phone = remoteByDoc["scribe/phone/${note.id}.md"] ?: continue
            if (phone.contentHash != HindsightSyncClient.sha256(note.markdown()) ||
                HindsightSyncClient.deletionBase(phone.markdown) != null || existing.any { it.hindsightDocId == phone.docId }) continue
            val matched = note.copy(hindsightDocId = phone.docId, syncedToSpark = true,
                syncedContentHash = phone.contentHash, syncedLocalHash = phone.contentHash)
            patch(matched)
            byId[note.id] = matched
        }
        val byDocId = byId.values.filter { it.hindsightDocId.isNotBlank() }.associateBy { it.hindsightDocId }
        var pulled = 0

        for (remote in remotes) {
            val phoneLegacyId = if (remote.relPath.startsWith("phone/")) {
                remote.relPath.removePrefix("phone/").removeSuffix(".md")
            } else {
                null
            }
            val local = byDocId[remote.docId]
                ?: byId[remote.id]?.takeIf { it.hindsightDocId.isBlank() }
                ?: phoneLegacyId?.let { byId[it] }?.takeIf { it.hindsightDocId.isBlank() }
            if (local?.hidden == true || (editing != null && local?.id == editing)) continue
            val deleted = HindsightSyncClient.deletionBase(remote.markdown)
            if (deleted != null) {
                if (local != null && local.isClean() && local.syncedContentHash == deleted) {
                    patch(local.copy(hidden = true))
                    pulled++
                }
                continue
            }

            if (local == null) {
                // Legacy root autosaves predate the recovered phone document.
                if (remote.relPath == "${remote.id}.md" &&
                    byId[remote.id]?.hindsightDocId == "scribe/phone/${remote.id}.md") continue
                var localId = remote.id
                while (localId.toByteArray().size > 200 || File(dir, "$localId.json").exists() ||
                    File(dir, "$localId.md").exists()) localId = newNoteId()
                val (parsedTitle, parsedBody) = parseRemoteMarkdown(remote.markdown, remote.title)
                val note = VoiceNote(
                    id = localId,
                    title = parsedTitle,
                    createdAtMs = remote.updatedAtMs,
                    durationMs = 0L,
                    audioPath = "",
                    markdownPath = File(dir, "$localId.md").absolutePath,
                    jsonPath = File(dir, "$localId.json").absolutePath,
                    engineUsed = "text",
                    speakerCount = 0,
                    syncedToSpark = true,
                    summary = extractSummary(parsedBody),
                    segments = emptyList(),
                    body = parsedBody,
                    updatedAtMs = remote.updatedAtMs,
                    hindsightDocId = remote.docId,
                    syncedContentHash = remote.contentHash
                )
                saveNote(null, note.copy(syncedLocalHash = HindsightSyncClient.sha256(note.markdown())))
                pulled++
                continue
            }

            val localHash = HindsightSyncClient.sha256(local.markdown())
            if (localHash == remote.contentHash) {
                val synced = local.copy(syncedToSpark = true, hindsightDocId = remote.docId,
                    syncedContentHash = remote.contentHash, syncedLocalHash = localHash, attemptedHash = "")
                if (synced != local) patch(synced)
                continue
            }
            if (local.syncedContentHash == remote.contentHash) {
                // Migrate old imports only if parsing the exact base reproduces this note.
                if (local.syncedToSpark && local.syncedLocalHash.isEmpty() && local.isTextNote &&
                    parseRemoteMarkdown(remote.markdown, remote.title) == (local.title to local.body)) {
                    patch(local.copy(syncedLocalHash = localHash))
                }
                continue
            }
            if (local.isTextNote && local.isClean()) {
                val (parsedTitle, parsedBody) = parseRemoteMarkdown(remote.markdown, remote.title)
                val updated = local.copy(
                    title = parsedTitle,
                    body = parsedBody,
                    summary = extractSummary(parsedBody),
                    updatedAtMs = maxOf(local.updatedAtMs, remote.updatedAtMs),
                    syncedToSpark = true,
                    hindsightDocId = remote.docId,
                    syncedContentHash = remote.contentHash
                )
                saveNote(null, updated.copy(syncedLocalHash = HindsightSyncClient.sha256(updated.markdown())))
                pulled++
            }
        }
        return pulled
    }
}
