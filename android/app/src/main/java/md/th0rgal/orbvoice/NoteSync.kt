package md.th0rgal.orbvoice

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import md.th0rgal.orbvoice.HindsightSyncClient.deletionBase
import md.th0rgal.orbvoice.HindsightSyncClient.deletionMarker
import md.th0rgal.orbvoice.HindsightSyncClient.sha256

internal fun VoiceNote.documentId() = hindsightDocId.ifBlank { "scribe/$id.md" }
internal fun VoiceNote.markdown() = if (isTextNote) VoiceNoteStore.renderTextNoteMarkdown(this)
    else VoiceNoteStore.renderMarkdown(this)
internal fun VoiceNote.isClean() = syncedToSpark && syncedContentHash.isNotBlank() &&
    sha256(markdown()) == syncedLocalHash.ifBlank { syncedContentHash }

/** Serialize network operations, not user edits. Re-read the record on both sides of each request. */
internal object NoteSync {
    private val network = Mutex()
    enum class Outcome { SAVED, SKIPPED, CONFLICT, FAILED }

    suspend fun pull(dir: File, token: String, editing: () -> String?) = withContext(Dispatchers.IO) {
        network.withLock {
            val remote = HindsightSyncClient.pullNotes(token)
            VoiceNoteStore.mergeRemoteNotes(dir, remote, editing())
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
