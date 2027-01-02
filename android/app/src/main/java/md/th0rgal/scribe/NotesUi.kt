package md.th0rgal.scribe

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Article
import androidx.compose.material.icons.rounded.CheckBox
import androidx.compose.material.icons.rounded.CheckBoxOutlineBlank
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.WbSunny
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Unified Apple Notes-inspired, Orb-styled note list for Scribe mobile (both main screen & Razr cover screen).
 */
@Composable
fun ScribeNotesListScreen(
    notes: List<VoiceNote>,
    folder: String,
    children: List<String>,
    onFolder: (String) -> Unit,
    searchQuery: String,
    onSearchChange: (String) -> Unit,
    onSelectNote: (VoiceNote) -> Unit,
    onNewTextNote: () -> Unit,
    onStartVoiceNote: () -> Unit,
    onOpenSettings: () -> Unit,
    onToggleTheme: () -> Unit,
    onSyncNow: () -> Unit = {},
    isSyncing: Boolean = false,
    isDark: Boolean,
    isCoverScreen: Boolean = false,
    cameraSafeEndPadding: Dp = 20.dp
) {
    val dateFmt = remember { SimpleDateFormat("MMM d, HH:mm", Locale.US) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbBg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // Unified Top Header (main screen + Razr cover screen)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(
                    horizontal = if (isCoverScreen) 14.dp else 20.dp,
                    vertical = if (isCoverScreen) 8.dp else 14.dp
                ),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (folder.isNotEmpty()) {
                IconButton(onClick = { onFolder(NoteFolders.parent(folder)) }) {
                    Icon(Icons.Rounded.ArrowBack, "Parent folder", tint = OrbFgStrong)
                }
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = folder.substringAfterLast('/').ifEmpty { "Scribe" },
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    color = OrbFgStrong,
                    fontFamily = OrbSansFont,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = if (isCoverScreen) 20.sp else 28.sp,
                    letterSpacing = (-0.6).sp
                )
                Text(
                    text = when {
                        searchQuery.isNotBlank() -> "${notes.size} results · All folders"
                        folder.isEmpty() -> "${children.size} folders · ${notes.size} notes"
                        else -> folder
                    },
                    color = OrbFgMuted,
                    fontFamily = OrbSansFont,
                    fontSize = if (isCoverScreen) 11.sp else 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            IconButton(
                onClick = onSyncNow,
                enabled = !isSyncing,
                modifier = Modifier.size(if (isCoverScreen) 34.dp else 40.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Sync,
                    contentDescription = "Sync Hindsight",
                    tint = if (isSyncing) OrbGreen else OrbFgMuted,
                    modifier = Modifier.size(if (isCoverScreen) 18.dp else 20.dp)
                )
            }
            IconButton(
                onClick = onToggleTheme,
                modifier = Modifier.size(if (isCoverScreen) 34.dp else 40.dp)
            ) {
                Icon(
                    imageVector = if (isDark) Icons.Rounded.WbSunny else Icons.Rounded.DarkMode,
                    contentDescription = "Toggle Theme",
                    tint = OrbFgMuted,
                    modifier = Modifier.size(if (isCoverScreen) 18.dp else 20.dp)
                )
            }
            IconButton(
                onClick = onOpenSettings,
                modifier = Modifier.size(if (isCoverScreen) 34.dp else 40.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Tune,
                    contentDescription = "Settings",
                    tint = OrbFgMuted,
                    modifier = Modifier.size(if (isCoverScreen) 18.dp else 20.dp)
                )
            }
        }

        // Search pill (compact on cover screen)
        if (!isCoverScreen) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 4.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(OrbSurface)
                    .border(1.dp, OrbBorder, RoundedCornerShape(12.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Rounded.Search,
                    contentDescription = null,
                    tint = OrbFgSubtle,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                BasicTextField(
                    value = searchQuery,
                    onValueChange = onSearchChange,
                    singleLine = true,
                    textStyle = TextStyle(
                        color = OrbFgStrong,
                        fontFamily = OrbSansFont,
                        fontSize = 14.sp
                    ),
                    cursorBrush = SolidColor(OrbBlue),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        if (searchQuery.isEmpty()) {
                            Text("Search notes...", color = OrbFgSubtle, fontSize = 14.sp)
                        }
                        inner()
                    }
                )
            }
            Spacer(Modifier.height(8.dp))
        }

        // Grouped Apple Notes list
        LazyColumn(
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(
                horizontal = if (isCoverScreen) 12.dp else 16.dp,
                vertical = if (isCoverScreen) 4.dp else 6.dp
            ),
            verticalArrangement = Arrangement.spacedBy(if (isCoverScreen) 6.dp else 8.dp)
        ) {
            if (searchQuery.isBlank()) {
                items(children) { name ->
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                            .clickable { onFolder(if (folder.isEmpty()) name else "$folder/$name") }
                            .padding(horizontal = 16.dp, vertical = 13.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Rounded.FolderOpen, null, tint = OrbFgMuted, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(12.dp))
                        Text(name, color = OrbFgStrong, fontSize = 16.sp)
                    }
                }
            }
            items(notes, key = { it.id }) { note ->
                val displayTitle = note.title
                    .lineSequence()
                    .firstOrNull { it.isNotBlank() }
                    ?.trim()
                    ?.removePrefix("# ")
                    ?.trim()
                    .orEmpty()
                    .ifBlank { "Untitled Note" }
                val preview = note.summary.ifBlank {
                    VoiceNoteStore.extractSummary(note.body).ifBlank {
                        note.segments.firstOrNull()?.text ?: "Tap to edit..."
                    }
                }
                val displayTime = maxOf(note.createdAtMs, note.updatedAtMs)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(OrbSurface)
                        .border(1.dp, OrbBorder, RoundedCornerShape(14.dp))
                        .clickable { onSelectNote(note) }
                        .padding(horizontal = 16.dp, vertical = 13.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = displayTitle,
                            color = OrbFgStrong,
                            fontFamily = OrbSansFont,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 15.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        if (note.audioPath.isNotBlank()) {
                            Icon(
                                imageVector = Icons.Rounded.Mic,
                                contentDescription = "Voice Note",
                                tint = OrbBlue,
                                modifier = Modifier.size(15.dp)
                            )
                            Spacer(Modifier.width(6.dp))
                        }
                        if (note.syncedToSpark) {
                            Icon(
                                imageVector = Icons.Rounded.CloudDone,
                                contentDescription = "Synced",
                                tint = OrbGreen,
                                modifier = Modifier.size(15.dp)
                            )
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    Text(
                        text = preview,
                        color = OrbFgMuted,
                        fontFamily = OrbSansFont,
                        fontSize = 13.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(6.dp))
                    Text(
                        text = listOfNotNull(note.folder.takeIf { searchQuery.isNotBlank() && it.isNotEmpty() },
                            dateFmt.format(Date(displayTime))).joinToString(" · "),
                        color = OrbFgSubtle,
                        fontFamily = OrbMonoFont,
                        fontSize = 11.sp
                    )
                }
            }
        }

        // Unified bottom toolbar (camera-safe on Razr cover screen!)
        HorizontalDivider(color = OrbBorder)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(OrbBg)
                .padding(
                    start = if (isCoverScreen) 12.dp else 20.dp,
                    end = if (isCoverScreen) cameraSafeEndPadding else 20.dp,
                    top = if (isCoverScreen) 8.dp else 12.dp,
                    bottom = if (isCoverScreen) 8.dp else 12.dp
                ),
            horizontalArrangement = if (isCoverScreen) Arrangement.spacedBy(8.dp) else Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(OrbSurface)
                    .border(1.dp, OrbBorder, CircleShape)
                    .clickable { onStartVoiceNote() }
                    .padding(
                        horizontal = if (isCoverScreen) 12.dp else 16.dp,
                        vertical = if (isCoverScreen) 8.dp else 10.dp
                    ),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Rounded.Mic, contentDescription = "Record", tint = OrbBlue, modifier = Modifier.size(17.dp))
                Spacer(Modifier.width(6.dp))
                Text(
                    if (isCoverScreen) "Record" else "Voice Note",
                    color = OrbFgStrong,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium
                )
            }

            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(OrbBlue)
                    .clickable { onNewTextNote() }
                    .padding(
                        horizontal = if (isCoverScreen) 12.dp else 18.dp,
                        vertical = if (isCoverScreen) 8.dp else 10.dp
                    ),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Rounded.Add, contentDescription = "New Note", tint = OrbBg, modifier = Modifier.size(17.dp))
                Spacer(Modifier.width(4.dp))
                Text(
                    if (isCoverScreen) "Note" else "New Note",
                    color = OrbBg,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold
                )
            }
        }
    }
}

/**
 * Apple Notes-inspired plain-text & Markdown note editor/viewer for Scribe mobile.
 * Supports toggling cleanly between Rendered Markdown View and Raw Code View,
 * single-line Title -> Enter jumps straight to Body, and full IME keyboard insets.
 */
@Composable
fun ScribeNoteEditorScreen(
    noteId: String,
    title: String,
    body: String,
    isNewNote: Boolean,
    isSynced: Boolean,
    isSaved: Boolean,
    onTitleChange: (String) -> Unit,
    onBodyChange: (String) -> Unit,
    onBack: () -> Unit,
    onShare: () -> Unit,
    onDelete: (() -> Unit)? = null
) {
    // Open new/empty notes in Code (edit) mode; open existing notes in rendered Markdown view
    var codeMode by remember(noteId) { mutableStateOf(isNewNote || body.isBlank()) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    val titleFocusRequester = remember { FocusRequester() }
    val bodyFocusRequester = remember { FocusRequester() }
    val scrollState = rememberScrollState()

    var bodyFieldValue by remember(noteId) {
        mutableStateOf(TextFieldValue(text = body, selection = TextRange(body.length)))
    }
    // Keep TextFieldValue in sync when body changes externally (e.g. checkbox toggle in Markdown view)
    LaunchedEffect(body) {
        if (bodyFieldValue.text != body) {
            bodyFieldValue = TextFieldValue(
                text = body,
                selection = TextRange(body.length.coerceAtMost(body.length))
            )
        }
    }

    LaunchedEffect(noteId, isNewNote) {
        if (isNewNote && title.isEmpty()) {
            try { titleFocusRequester.requestFocus() } catch (_: Exception) {}
        }
    }

    fun insertSnippet(prefix: String, suffix: String = "", lineStart: Boolean = false) {
        val text = bodyFieldValue.text
        val sel = bodyFieldValue.selection
        val start = sel.start.coerceIn(0, text.length)
        val end = sel.end.coerceIn(0, text.length)
        val newText: String
        val newCursor: Int
        if (lineStart) {
            val lineBegin = text.lastIndexOf('\n', (start - 1).coerceAtLeast(0))
                .let { if (it == -1) 0 else it + 1 }
            val before = text.substring(0, lineBegin)
            val after = text.substring(lineBegin)
            if (after.startsWith(prefix)) {
                // Toggle off prefix cleanly
                newText = before + after.removePrefix(prefix)
                newCursor = (start - prefix.length).coerceAtLeast(lineBegin)
            } else {
                newText = before + prefix + after
                newCursor = start + prefix.length
            }
        } else {
            val selected = text.substring(start, end)
            newText = text.substring(0, start) + prefix + selected + suffix + text.substring(end)
            newCursor = if (selected.isEmpty()) start + prefix.length else end + prefix.length + suffix.length
        }
        bodyFieldValue = TextFieldValue(text = newText, selection = TextRange(newCursor))
        onBodyChange(newText)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(OrbSurface)
            .statusBarsPadding()
            .navigationBarsPadding()
            .imePadding()
    ) {
        // Pinned Top Bar
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(OrbBg)
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.Rounded.ArrowBack, contentDescription = "Back", tint = OrbBlue)
            }
            Text(
                text = when {
                    !isSaved -> "○ Saving..."
                    isSynced -> "● Synced"
                    else -> "● Saved"
                },
                color = if (isSynced) OrbGreen else OrbFgMuted,
                fontFamily = OrbMonoFont,
                fontSize = 11.sp,
                modifier = Modifier.weight(1f)
            )

            // Compact Orb hairline toggle: Markdown View <-> Code View
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(OrbSurface)
                    .border(1.dp, OrbBorder, RoundedCornerShape(10.dp))
                    .padding(2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(if (!codeMode) OrbSurfaceHover else Color.Transparent)
                        .clickable { codeMode = false }
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Article,
                        contentDescription = "Markdown View",
                        tint = if (!codeMode) OrbBlue else OrbFgMuted,
                        modifier = Modifier.size(18.dp)
                    )
                }
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(if (codeMode) OrbSurfaceHover else Color.Transparent)
                        .clickable { codeMode = true }
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Code,
                        contentDescription = "Code View",
                        tint = if (codeMode) OrbBlue else OrbFgMuted,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }

            IconButton(onClick = onShare, enabled = title.isNotBlank() || body.isNotBlank(),
                modifier = Modifier.size(36.dp)) {
                Icon(Icons.Rounded.Share, "Share Markdown", tint = OrbFgMuted, modifier = Modifier.size(18.dp))
            }
            if (onDelete != null) {
                Spacer(Modifier.width(4.dp))
                IconButton(
                    onClick = { showDeleteConfirm = true },
                    modifier = Modifier.size(36.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.DeleteOutline,
                        contentDescription = "Delete Note",
                        tint = OrbFgMuted,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }
        }
        HorizontalDivider(color = OrbBorder)

        // Scrollable Note Canvas (shrinks cleanly above keyboard via weight(1f) + parent imePadding())
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scrollState)
                .padding(horizontal = 20.dp, vertical = 18.dp)
        ) {
            if (!codeMode) {
                // Rendered Markdown View (Apple Notes clean editorial reading + clickable checkboxes)
                Text(
                    text = title.ifBlank { "Untitled Note" },
                    color = OrbFgStrong,
                    fontFamily = OrbSansFont,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 24.sp,
                    lineHeight = 30.sp,
                    letterSpacing = (-0.4).sp
                )
                Spacer(Modifier.height(14.dp))
                if (body.isBlank()) {
                    Text(
                        text = "Tap the </> icon above to start writing...",
                        color = OrbFgSubtle,
                        fontFamily = OrbSansFont,
                        fontSize = 15.sp,
                        modifier = Modifier.clickable { codeMode = true }
                    )
                } else {
                    ScribeMarkdownView(
                        markdown = body,
                        onToggleCheckbox = { lineIndex ->
                            val lines = body.lines().toMutableList()
                            if (lineIndex in lines.indices) {
                                val line = lines[lineIndex]
                                lines[lineIndex] = when {
                                    line.trimStart().startsWith("- [ ] ") -> line.replaceFirst("- [ ] ", "- [x] ")
                                    line.trimStart().startsWith("- [x] ") -> line.replaceFirst("- [x] ", "- [ ] ")
                                    line.trimStart().startsWith("- [X] ") -> line.replaceFirst("- [X] ", "- [ ] ")
                                    else -> line
                                }
                                onBodyChange(lines.joinToString("\n"))
                            }
                        }
                    )
                }
            } else {
                // Code / Edit View: Single-line Title (Enter -> jumps straight to Body) + Body editor
                BasicTextField(
                    value = title,
                    onValueChange = { raw ->
                        val incoming = raw.replace("\r\n", "\n").replace('\r', '\n')
                        if (incoming.contains('\n')) {
                            val idx = incoming.indexOf('\n')
                            val cleanTitle = incoming.substring(0, idx)
                            val overflow = incoming.substring(idx + 1)
                            onTitleChange(cleanTitle)
                            if (overflow.isNotEmpty()) {
                                val merged = if (body.isEmpty()) overflow else "$overflow\n$body"
                                bodyFieldValue = TextFieldValue(
                                    text = merged,
                                    selection = TextRange(overflow.length)
                                )
                                onBodyChange(merged)
                            }
                            try { bodyFocusRequester.requestFocus() } catch (_: Exception) {}
                        } else {
                            onTitleChange(incoming)
                        }
                    },
                    // A singleLine field asks many keyboards for Next/Done, not Return.
                    // Keep the title visually one line and intercept the newline above.
                    maxLines = 1,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        autoCorrectEnabled = true,
                        imeAction = ImeAction.Default
                    ),
                    keyboardActions = KeyboardActions(
                        onNext = { bodyFocusRequester.requestFocus() },
                        onDone = { bodyFocusRequester.requestFocus() }
                    ),
                    textStyle = TextStyle(
                        color = OrbFgStrong,
                        fontFamily = OrbSansFont,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 24.sp,
                        letterSpacing = (-0.4).sp
                    ),
                    cursorBrush = SolidColor(OrbBlue),
                    modifier = Modifier
                        .fillMaxWidth()
                        .onPreviewKeyEvent { event ->
                            if (event.key != Key.Enter && event.key != Key.NumPadEnter) false
                            else {
                                if (event.type == KeyEventType.KeyDown) bodyFocusRequester.requestFocus()
                                true
                            }
                        }
                        .focusRequester(titleFocusRequester),
                    decorationBox = { inner ->
                        if (title.isEmpty()) {
                            Text(
                                "Title",
                                color = OrbFgSubtle,
                                fontFamily = OrbSansFont,
                                fontSize = 24.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                        inner()
                    }
                )
                Spacer(Modifier.height(14.dp))
                BasicTextField(
                    value = bodyFieldValue,
                    onValueChange = { tfv ->
                        bodyFieldValue = tfv
                        if (tfv.text != body) {
                            onBodyChange(tfv.text)
                        }
                    },
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        autoCorrectEnabled = true
                    ),
                    textStyle = TextStyle(
                        color = OrbFgStrong,
                        fontFamily = OrbMonoFont,
                        fontSize = 15.sp,
                        lineHeight = 23.sp
                    ),
                    cursorBrush = SolidColor(OrbBlue),
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = 320.dp)
                        .focusRequester(bodyFocusRequester),
                    decorationBox = { inner ->
                        if (bodyFieldValue.text.isEmpty()) {
                            Text(
                                "Start writing...",
                                color = OrbFgSubtle,
                                fontFamily = OrbSansFont,
                                fontSize = 15.sp
                            )
                        }
                        inner()
                    }
                )
            }
            Spacer(Modifier.height(48.dp))
        }

        // Slim Markdown formatting strip pinned right above the keyboard in Code View
        if (codeMode) {
            HorizontalDivider(color = OrbBorder)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(OrbBg)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FormatChip("H") { insertSnippet("## ", lineStart = true) }
                FormatChip("B") { insertSnippet("**", "**") }
                FormatChip("I") { insertSnippet("*", "*") }
                FormatChip("•") { insertSnippet("- ", lineStart = true) }
                FormatChip("☐") { insertSnippet("- [ ] ", lineStart = true) }
                FormatChip(">") { insertSnippet("> ", lineStart = true) }
                FormatChip("`") { insertSnippet("`", "`") }
            }
        }
    }

    if (showDeleteConfirm && onDelete != null) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            containerColor = OrbSurface,
            titleContentColor = OrbFgStrong,
            textContentColor = OrbFgMuted,
            title = { Text("Delete note?") },
            text = { Text("This will permanently remove \"${title.ifBlank { "Untitled Note" }}\".") },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteConfirm = false
                    onDelete()
                }) {
                    Text("Delete", color = OrbRed)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Cancel", color = OrbFgMuted)
                }
            }
        )
    }
}

@Composable
private fun FormatChip(label: String, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(OrbSurface)
            .border(1.dp, OrbBorder, RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 11.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            color = OrbFgStrong,
            fontFamily = OrbMonoFont,
            fontWeight = FontWeight.Medium,
            fontSize = 13.sp
        )
    }
}

/**
 * Native Jetpack Compose Markdown renderer for Scribe mobile (zero WebView jank,
 * supports headings, bold/italic/strikethrough/inline code/math, lists, interactive checkboxes,
 * blockquotes, code blocks, and horizontal rules).
 */
@Composable
fun ScribeMarkdownView(
    markdown: String,
    onToggleCheckbox: (lineIndex: Int) -> Unit,
    modifier: Modifier = Modifier
) {
    val lines = remember(markdown) { markdown.replace("\r\n", "\n").lines() }
    val fgStrong = OrbFgStrong
    val fgMuted = OrbFgMuted
    val blue = OrbBlue
    val codeBg = OrbBg
    val border = OrbBorder

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        var i = 0
        while (i < lines.size) {
            val rawLine = lines[i]
            val trimmed = rawLine.trim()

            // Fenced code block
            if (trimmed.startsWith("```")) {
                val codeLines = mutableListOf<String>()
                i++
                while (i < lines.size && !lines[i].trim().startsWith("```")) {
                    codeLines.add(lines[i])
                    i++
                }
                i++ // skip closing ```
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(codeBg)
                        .border(1.dp, border, RoundedCornerShape(10.dp))
                        .horizontalScroll(rememberScrollState())
                        .padding(12.dp)
                ) {
                    Text(
                        text = codeLines.joinToString("\n"),
                        color = fgStrong,
                        fontFamily = OrbMonoFont,
                        fontSize = 13.sp,
                        lineHeight = 19.sp
                    )
                }
                continue
            }

            when {
                trimmed.isEmpty() -> {
                    Spacer(Modifier.height(4.dp))
                }
                trimmed == "---" || trimmed == "***" || trimmed == "___" -> {
                    HorizontalDivider(
                        color = border,
                        modifier = Modifier.padding(vertical = 6.dp)
                    )
                }
                trimmed.startsWith("### ") -> {
                    Text(
                        text = parseInlineMarkdown(trimmed.removePrefix("### "), fgStrong, blue, codeBg),
                        color = fgStrong,
                        fontFamily = OrbSansFont,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 17.sp,
                        lineHeight = 23.sp,
                        modifier = Modifier.padding(top = 6.dp)
                    )
                }
                trimmed.startsWith("## ") -> {
                    Text(
                        text = parseInlineMarkdown(trimmed.removePrefix("## "), fgStrong, blue, codeBg),
                        color = fgStrong,
                        fontFamily = OrbSansFont,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 19.sp,
                        lineHeight = 25.sp,
                        modifier = Modifier.padding(top = 8.dp)
                    )
                }
                trimmed.startsWith("# ") -> {
                    Text(
                        text = parseInlineMarkdown(trimmed.removePrefix("# "), fgStrong, blue, codeBg),
                        color = fgStrong,
                        fontFamily = OrbSansFont,
                        fontWeight = FontWeight.Bold,
                        fontSize = 22.sp,
                        lineHeight = 28.sp,
                        modifier = Modifier.padding(top = 8.dp)
                    )
                }
                trimmed.startsWith("- [ ] ") || trimmed.startsWith("- [x] ") || trimmed.startsWith("- [X] ") -> {
                    val lineIdx = i
                    val checked = !trimmed.startsWith("- [ ] ")
                    val content = trimmed.substring(6)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { onToggleCheckbox(lineIdx) }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        Icon(
                            imageVector = if (checked) Icons.Rounded.CheckBox else Icons.Rounded.CheckBoxOutlineBlank,
                            contentDescription = if (checked) "Checked" else "Unchecked",
                            tint = if (checked) OrbGreen else fgMuted,
                            modifier = Modifier
                                .padding(top = 2.dp)
                                .size(19.dp)
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = parseInlineMarkdown(content, if (checked) fgMuted else fgStrong, blue, codeBg),
                            color = if (checked) fgMuted else fgStrong,
                            fontFamily = OrbSansFont,
                            fontSize = 16.sp,
                            lineHeight = 24.sp,
                            textDecoration = if (checked) TextDecoration.LineThrough else TextDecoration.None,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("• ") -> {
                    val content = trimmed.substring(2)
                    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                        Text(
                            text = "•",
                            color = blue,
                            fontFamily = OrbSansFont,
                            fontWeight = FontWeight.Bold,
                            fontSize = 16.sp,
                            modifier = Modifier.padding(end = 8.dp)
                        )
                        Text(
                            text = parseInlineMarkdown(content, fgStrong, blue, codeBg),
                            color = fgStrong,
                            fontFamily = OrbSansFont,
                            fontSize = 16.sp,
                            lineHeight = 24.sp,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                trimmed.matches(Regex("^\\d+\\.\\s+.*")) -> {
                    val dotIdx = trimmed.indexOf('.')
                    val num = trimmed.substring(0, dotIdx + 1)
                    val content = trimmed.substring(dotIdx + 1).trimStart()
                    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                        Text(
                            text = num,
                            color = blue,
                            fontFamily = OrbMonoFont,
                            fontSize = 14.sp,
                            modifier = Modifier.padding(top = 2.dp, end = 8.dp)
                        )
                        Text(
                            text = parseInlineMarkdown(content, fgStrong, blue, codeBg),
                            color = fgStrong,
                            fontFamily = OrbSansFont,
                            fontSize = 16.sp,
                            lineHeight = 24.sp,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                trimmed.startsWith("> ") -> {
                    val content = trimmed.removePrefix("> ")
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(6.dp))
                            .background(codeBg.copy(alpha = 0.6f))
                            .padding(vertical = 6.dp, horizontal = 10.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .width(3.dp)
                                .height(20.dp)
                                .background(blue, RoundedCornerShape(2.dp))
                        )
                        Spacer(Modifier.width(10.dp))
                        Text(
                            text = parseInlineMarkdown(content, fgMuted, blue, codeBg),
                            color = fgMuted,
                            fontFamily = OrbSansFont,
                            fontStyle = FontStyle.Italic,
                            fontSize = 15.sp,
                            lineHeight = 23.sp,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
                else -> {
                    Text(
                        text = parseInlineMarkdown(rawLine, fgStrong, blue, codeBg),
                        color = fgStrong,
                        fontFamily = OrbSansFont,
                        fontSize = 16.sp,
                        lineHeight = 25.sp
                    )
                }
            }
            i++
        }
    }
}

private fun parseInlineMarkdown(
    text: String,
    fgColor: Color,
    accentColor: Color,
    codeBgColor: Color
): AnnotatedString = buildAnnotatedString {
    var i = 0
    val n = text.length
    while (i < n) {
        when {
            // Inline code: `...`
            text[i] == '`' -> {
                val end = text.indexOf('`', i + 1)
                if (end != -1) {
                    pushStyle(
                        SpanStyle(
                            fontFamily = OrbMonoFont,
                            fontSize = 14.sp,
                            background = codeBgColor,
                            color = accentColor
                        )
                    )
                    append(" ${text.substring(i + 1, end)} ")
                    pop()
                    i = end + 1
                } else {
                    append(text[i])
                    i++
                }
            }
            // Bold: **...**
            i + 1 < n && text[i] == '*' && text[i + 1] == '*' -> {
                val end = text.indexOf("**", i + 2)
                if (end != -1) {
                    pushStyle(SpanStyle(fontWeight = FontWeight.Bold, color = fgColor))
                    append(text.substring(i + 2, end))
                    pop()
                    i = end + 2
                } else {
                    append("**")
                    i += 2
                }
            }
            // Strikethrough: ~~...~~
            i + 1 < n && text[i] == '~' && text[i + 1] == '~' -> {
                val end = text.indexOf("~~", i + 2)
                if (end != -1) {
                    pushStyle(SpanStyle(textDecoration = TextDecoration.LineThrough))
                    append(text.substring(i + 2, end))
                    pop()
                    i = end + 2
                } else {
                    append("~~")
                    i += 2
                }
            }
            // Italic: *...*
            text[i] == '*' -> {
                val end = text.indexOf('*', i + 1)
                if (end != -1 && end > i + 1) {
                    pushStyle(SpanStyle(fontStyle = FontStyle.Italic))
                    append(text.substring(i + 1, end))
                    pop()
                    i = end + 1
                } else {
                    append(text[i])
                    i++
                }
            }
            // Inline LaTeX math: $...$
            text[i] == '$' -> {
                val end = text.indexOf('$', i + 1)
                if (end != -1 && end > i + 1) {
                    pushStyle(SpanStyle(fontFamily = OrbMonoFont, color = accentColor))
                    append(text.substring(i + 1, end))
                    pop()
                    i = end + 1
                } else {
                    append(text[i])
                    i++
                }
            }
            else -> {
                append(text[i])
                i++
            }
        }
    }
}
