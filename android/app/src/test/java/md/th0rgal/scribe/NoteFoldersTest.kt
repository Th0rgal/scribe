package md.th0rgal.scribe

import org.junit.Assert.*
import org.junit.Test

class NoteFoldersTest {
    @Test fun directChildrenOnly() {
        val folders = listOf("Ideas/Drafts", "Ideas", "Ideas/Drafts/2026", "Ideas 2", "Docs", "phone", "")
        assertEquals(listOf("Docs", "Ideas", "Ideas 2", "phone"), NoteFolders.children(folders, ""))
        assertEquals(listOf("Drafts"), NoteFolders.children(folders, "Ideas"))
        assertEquals("Ideas", NoteFolders.parent("Ideas/Drafts"))
    }

    @Test fun documentPaths() {
        assertEquals("scribe/id.md", NoteFolders.document("", "id"))
        assertEquals("scribe/Docs/α β/id.md", NoteFolders.document("Docs/α β", "id"))
        assertNotEquals(NoteFolders.document("a/b", "id"), NoteFolders.document("a__b", "id"))
        assertTrue(NoteFolders.valid("a..b/note.md"))
        listOf(".hidden", "../x", "/tmp", "a//b", "a/.cache", "a.tmp").forEach {
            assertFalse(NoteFolders.valid(it))
        }
    }

    @Test fun moveKeepsSyncIdentity() {
        val note = VoiceNote("id", "Todo", 0, 0, "", "", "", "text", 0,
            hindsightDocId = "scribe/Notes/id.md")
        assertEquals("Notes", note.folder)
        assertEquals("", note.copy(displayPath = "Todo.md").folder)
        val moved = note.copy(displayPath = "Ideas/Drafts/id.md")
        assertEquals("Ideas/Drafts", moved.folder)
        assertEquals(note.hindsightDocId, moved.hindsightDocId)
    }
}
