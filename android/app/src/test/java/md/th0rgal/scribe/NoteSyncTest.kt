package md.th0rgal.scribe

import java.io.File
import kotlinx.coroutines.runBlocking
import md.th0rgal.scribe.HindsightSyncClient.deletionMarker
import md.th0rgal.scribe.HindsightSyncClient.sha256
import md.th0rgal.scribe.NoteSync.Outcome
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class NoteSyncTest {
    @get:Rule val folder = TemporaryFolder()
    private val dir get() = folder.root
    private val original = "---\r\ntitle: Notebook\r\n---\r\n# Notebook\r\n\r\nText  \r\n"
    private val marker = deletionMarker(sha256(original))
    private fun merge(md: String) = VoiceNoteStore.mergeRemoteNotes(dir, listOf(
        HindsightSyncClient.RemoteNote("a", "scribe/sub/a.md", "sub/a.md", "Notebook", md, sha256(md), 1)
    ))
    private fun disk() = VoiceNoteStore.loadRecords(dir).single()
    private fun edit(note: VoiceNote, body: String) = VoiceNoteStore.saveEdit(null, note, note.copy(body = body))!!

    @Test fun identicalMoveIsOneNoteButDifferentContentSurvives() {
        val a = HindsightSyncClient.RemoteNote("a", "scribe/a.md", "a.md", "Test", "x", sha256("x"), 1)
        val b = a.copy(id = "Ideas__a", docId = "scribe/Ideas/a.md", relPath = "Ideas/a.md")
        val moves = mapOf(a.docId to b.relPath)
        assertEquals(listOf(a), NoteSync.canonicalNotes(listOf(b, a), moves))
        assertEquals(listOf(b), NoteSync.canonicalNotes(listOf(b), moves))
        assertEquals(2, NoteSync.canonicalNotes(listOf(a, b.copy(markdown = "y", contentHash = sha256("y"))), moves).size)
    }

    @Test fun onlyCleanImportedCopiesAreHidden() {
        val a = VoiceNote("a", "Test", 1, 0, "", "", "", "text", 0,
            body = "x", syncedToSpark = true, hindsightDocId = "scribe/a.md")
        val note = a.copy(syncedContentHash = sha256(a.markdown()))
        val copy = note.copy(hindsightDocId = "scribe/Ideas/a.md")
        val moves = mapOf(note.documentId() to "Ideas/a.md")
        assertEquals(listOf(note), NoteSync.visibleNotes(listOf(note, copy), moves))
        assertEquals(2, NoteSync.visibleNotes(listOf(note, copy.copy(body = "y")), moves).size)
    }

    @Test fun earlierRootDraftCannotClaimRecoveredPhoneRevision() {
        val note = VoiceNote("a", "To do:", 1, 0, "", File(dir,"a.md").path,
            File(dir,"a.json").path, "text", 0, body = "first\n\nsecond")
        VoiceNoteStore.saveEdit(null, note, note, true)
        val full = note.markdown()
        val old = "# Draft\n\nfirst"
        val remotes = listOf(
            HindsightSyncClient.RemoteNote("a", "scribe/a.md", "a.md", "Draft", old, sha256(old), 1),
            HindsightSyncClient.RemoteNote("phone__a", "scribe/phone/a.md", "phone/a.md", "To do:", full, sha256(full), 2)
        )
        VoiceNoteStore.mergeRemoteNotes(dir, remotes)
        VoiceNoteStore.mergeRemoteNotes(dir, remotes.reversed())
        assertEquals("scribe/phone/a.md", disk().documentId())
        assertEquals(full, disk().markdown())
        assertTrue(disk().isClean())
    }

    @Test fun exactMarkerPreservesRecoveryFiles() {
        assertEquals(0, merge(marker))
        merge(original)
        val note = disk()
        assertTrue(note.isClean())
        val file = File(note.markdownPath)
        val before = file.readText()
        assertEquals(0, merge(deletionMarker(sha256(note.markdown()))))
        assertEquals(1, merge(marker))
        assertEquals(0, merge(original))
        assertTrue(disk().hidden)
        assertFalse(disk().pendingDelete)
        assertEquals(before, file.readText())
        assertNull(VoiceNoteStore.saveEdit(null, note, note.copy(body = "late")))
    }

    @Test fun offlineDeleteGuardsDivergenceAndRetriesSameId() = runBlocking {
        merge(original)
        edit(disk(), "not uploaded")
        assertTrue(VoiceNoteStore.deleteNote(disk()))
        merge(original)
        assertTrue(disk().pendingDelete)
        assertEquals("scribe/sub/a.md", disk().documentId())
        assertEquals(Outcome.CONFLICT, NoteSync.reconcile(disk(), { "new remote" }) { error("diverged") })
        assertEquals(Outcome.FAILED, NoteSync.reconcile(disk(), { original }) { assertEquals(marker, it); false })
        assertTrue(disk().pendingDelete)
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { original }) { assertEquals(marker, it); true })
        assertFalse(disk().pendingDelete)
        assertTrue(disk().hidden)
    }

    @Test fun concurrentEditSurvivesAcknowledgementAndCanSyncAgain() = runBlocking {
        merge(original)
        edit(disk(), "first")
        assertFalse(disk().syncedToSpark)
        assertEquals(0, merge(marker))
        assertEquals(0, merge("other device"))
        assertEquals(Outcome.CONFLICT, NoteSync.reconcile(disk(), { marker }) { error("resurrection") })
        val first = disk().markdown()
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { original }) {
            edit(disk(), "second")
            true
        })
        assertEquals("second", disk().body)
        assertFalse(disk().isClean())
        assertEquals(sha256(first), disk().syncedContentHash)
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { first }) { it.endsWith("second") })
        assertTrue(disk().isClean())
    }

    @Test fun deleteDuringFirstUploadCannotResurrect() = runBlocking {
        val new = VoiceNote("a", "New", 1, 0, "", File(dir,"a.md").path, File(dir,"a.json").path, "text", 0)
        VoiceNoteStore.saveEdit(null, new, new, true)
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { null }) { VoiceNoteStore.deleteNote(disk()) })
        assertTrue(disk().hidden && disk().pendingDelete)
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { new.markdown() }) { it == deletionMarker(sha256(new.markdown())) })
        assertTrue(disk().hidden && !disk().pendingDelete)
    }

    @Test fun privateAndReservedNotesNeverUpload() = runBlocking {
        merge(original)
        for (body in listOf(marker, "#private secret")) {
            edit(disk(), body)
            assertEquals(Outcome.SKIPPED, NoteSync.reconcile(disk(), { error("unexpected read") }) { error("upload") })
        }
    }

    @Test fun remoteVoiceDeletionKeepsAudioAndTranscript() = runBlocking {
        val audio = folder.newFile("a.wav").apply { writeText("recording") }
        val voice = VoiceNote("a", "Meeting", 1, 1000, audio.path, File(dir, "a.md").path,
            File(dir, "a.json").path, "voice", 1, hindsightDocId = "scribe/sub/a.md")
        VoiceNoteStore.saveEdit(null, voice, voice, true)
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { null }) { true })
        assertEquals(1, merge(deletionMarker(sha256(voice.markdown()))))
        assertTrue(disk().hidden)
        assertEquals("recording", audio.readText())
        assertEquals(voice.markdown(), File(voice.markdownPath).readText())
    }

    @Test fun lostResponseAndLaterEditRecoverFromExactRemote() = runBlocking {
        merge(original)
        edit(disk(), "first")
        val uploaded = disk().markdown()
        assertEquals(Outcome.FAILED, NoteSync.reconcile(disk(), { original }) { false })
        edit(disk(), "next")
        assertEquals(Outcome.SAVED, NoteSync.reconcile(disk(), { uploaded }) { it.endsWith("next") })
        assertTrue(disk().isClean())
    }

    @Test fun mcpResponsesFailClosed() {
        val ok = """{"id":1,"result":{"content":[{"type":"text","text":"ok"}]}}"""
        assertTrue(HindsightSyncClient.accepted(ok))
        assertTrue(HindsightSyncClient.accepted("event: message\r\ndata: $ok\r\n\r\n"))
        for (bad in listOf("", "not json", "{}", """{"id":1,"error":{"code":1}}""",
            """{"id":1,"result":{"isError":true,"content":[{"text":"ok"}]}}""",
            """{"id":1,"result":{"content":[{"text":"{\"success\":false}"}]}}""")) {
            assertFalse(HindsightSyncClient.accepted(bad))
        }
    }
}
