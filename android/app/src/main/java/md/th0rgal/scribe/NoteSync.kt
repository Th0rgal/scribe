package md.th0rgal.scribe

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import md.th0rgal.scribe.HindsightSyncClient.deletionBase
import md.th0rgal.scribe.HindsightSyncClient.deletionMarker
import md.th0rgal.scribe.HindsightSyncClient.sha256

internal fun VoiceNote.documentId() = hindsightDocId.ifBlank { "scribe/$id.md" }
internal fun VoiceNote.markdown() = if (isTextNote) VoiceNoteStore.renderTextNoteMarkdown(this)
    else VoiceNoteStore.renderMarkdown(this)
internal fun VoiceNote.isClean() = syncedToSpark && syncedContentHash.isNotBlank() &&
    sha256(markdown()) == syncedLocalHash.ifBlank { syncedContentHash }

/** Serialize network operations, not user edits. Re-read the record on both sides of each request. */
internal object NoteSync {
    private val network = Mutex()
    enum class Outcome { SAVED, SKIPPED, CONFLICT, FAILED }

    // A legacy client can upload a second copy at a moved note's display path.
    // Only collapse byte-identical copies when the original is in this pull.
    fun canonicalNotes(notes: List<HindsightSyncClient.RemoteNote>, moves: Map<String, String>): List<HindsightSyncClient.RemoteNote> {
        val moved = notes.mapNotNull { n -> moves[n.docId]?.let { it to n.contentHash } }.toSet()
        return notes.filter { it.docId in moves || (it.relPath to it.contentHash) !in moved }
    }

    fun visibleNotes(notes: List<VoiceNote>, moves: Map<String, String>): List<VoiceNote> {
        val originals = notes.mapNotNull { n -> moves[n.documentId()]?.let { it to n.syncedContentHash } }.toSet()
        return notes.filter { n ->
            n.documentId() in moves || n.audioPath.isNotEmpty() ||
                (n.documentId().removePrefix("scribe/") to n.syncedContentHash) !in originals || !n.isClean()
        }
    }

    suspend fun pull(dir: File, token: String, moves: Map<String, String>, editing: () -> String?) = withContext(Dispatchers.IO) {
        network.withLock {
            val remote = HindsightSyncClient.pullNotes(token)
            VoiceNoteStore.mergeRemoteNotes(dir, canonicalNotes(remote, moves), editing())
        }
    }

    suspend fun push(note: VoiceNote, token: String): Outcome = withContext(Dispatchers.IO) {
        network.withLock {
            try {
                val current = VoiceNoteStore.current(note) ?: return@withLock Outcome.SKIPPED
                if (token.isBlank()) return@withLock Outcome.FAILED
                reconcile(current, { HindsightSyncClient.readMarkdown(current.documentId(), token) }) { md ->
                    HindsightSyncClient.syncNote(current.id, if (current.hidden) "Deleted" else current.title,
                        md, !current.isTextNote, token, documentId = current.documentId(), deletion = current.hidden).ok
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                Outcome.FAILED
            }
        }
    }

    internal suspend fun reconcile(note: VoiceNote, read: () -> String?, retain: suspend (String) -> Boolean): Outcome {
        if (note.hidden) {
            if (!note.pendingDelete) return Outcome.SKIPPED
            val remote = read() ?: return Outcome.CONFLICT
            val known = setOf(note.syncedContentHash, note.attemptedHash) - ""
            val marker = deletionBase(remote)
            if (marker == null) {
                val hash = sha256(remote)
                if (hash !in known || VoiceNoteStore.current(note) != note) return Outcome.CONFLICT
                if (!retain(deletionMarker(hash))) return Outcome.FAILED
            } else if (marker !in known) return Outcome.CONFLICT
            VoiceNoteStore.finishDeletion(note)
            return Outcome.SAVED
        }
        if (note.isClean()) return Outcome.SKIPPED
        val md = note.markdown()
        if (md.isBlank() || HindsightSyncClient.isPrivate(md) || deletionBase(md.trim()) != null ||
            deletionBase(note.body.trim()) != null) return Outcome.SKIPPED
        val remote = read()
        val hash = sha256(md)
        // Missing acknowledgement after a timeout/restart: the previous POST may have landed.
        if (remote != md && (remote == null && note.syncedContentHash.isNotBlank() ||
                remote != null && (deletionBase(remote) != null ||
                    sha256(remote) !in setOf(note.syncedContentHash, note.attemptedHash)))) return Outcome.CONFLICT
        if (!VoiceNoteStore.beginUpload(note, hash)) return Outcome.SKIPPED
        if (remote != md && !retain(md)) return Outcome.FAILED
        VoiceNoteStore.acknowledge(note, hash)
        return Outcome.SAVED
    }
}
