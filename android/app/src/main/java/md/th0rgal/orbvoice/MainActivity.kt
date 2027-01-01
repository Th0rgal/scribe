package md.th0rgal.orbvoice

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Rect
import android.media.MediaPlayer
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.Coffee
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Translate
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.WbSunny
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

class MainActivity : ComponentActivity() {

    private var cutoutRect by mutableStateOf<Rect?>(null)
    private var screenBounds by mutableStateOf(Rect(0, 0, 1080, 2400))

    private fun refreshCutoutMetrics() {
        val metrics = windowManager.currentWindowMetrics
        screenBounds = metrics.bounds
        cutoutRect = metrics.windowInsets.displayCutout?.boundingRects?.firstOrNull()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ScribeLocalStreamServer.ensureStarted(applicationContext) { VoiceRecorderService.state.value }
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT)
        )
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
        refreshCutoutMetrics()
        // Pre-warm Hexagon V79 NPU speaker engine + local ASR model in background (16 GB RAM)
        // so tapping Record starts capture instantaneously (< 50ms)!
        ScribeEnginePool.prewarmAsync(this)
        val isDebuggable = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val testSecs = intent?.getIntExtra("debug_record_test_secs", 0) ?: 0
        if (isDebuggable && testSecs in 2..30) {
            VoiceRecorderService.startRecording(this)
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                VoiceRecorderService.stopRecording(this)
            }, testSecs * 1000L)
        }

        setContent {
            val prefs = remember { getSharedPreferences("orb_voice_prefs", Context.MODE_PRIVATE) }
            var themeOverride by remember { mutableStateOf(prefs.getString("theme_override", "system") ?: "system") }
            val sysDark = isSystemInDarkTheme()
            val useDark = when (themeOverride) {
                "dark" -> true
                "light" -> false
                else -> sysDark
            }
            SideEffect {
                enableEdgeToEdge(
                    statusBarStyle = if (useDark) SystemBarStyle.dark(Color.TRANSPARENT)
                        else SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT),
                    navigationBarStyle = if (useDark) SystemBarStyle.dark(Color.TRANSPARENT)
                        else SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                )
            }
            OrbVoiceTheme(darkTheme = useDark) {
                OrbVoiceApp(
                    cutoutRect = cutoutRect,
                    screenBounds = screenBounds,
                    isDarkTheme = useDark,
                    onToggleTheme = {
                        val next = if (useDark) "light" else "dark"
                        themeOverride = next
                        prefs.edit().putString("theme_override", next).apply()
                    }
                )
            }
        }
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        refreshCutoutMetrics()
    }
}

private enum class VoiceTab(val label: String) {
    LIVE("Record"),
    NOTES("Notes")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OrbVoiceApp(
    cutoutRect: Rect?,
    screenBounds: Rect,
    isDarkTheme: Boolean,
    onToggleTheme: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val recState by VoiceRecorderService.state.collectAsState()
    val npuStatus = remember { NpuTranscriptionEngine.probeHardware() }

    var notes by remember { mutableStateOf<List<VoiceNote>>(emptyList()) }
    var selectedNote by remember { mutableStateOf<VoiceNote?>(null) }
    var activeTab by remember { mutableStateOf(VoiceTab.NOTES) }
    var folder by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf("") }
    var searchQuery by remember { mutableStateOf("") }
    var editingNote by remember { mutableStateOf<VoiceNote?>(null) }
    var editingIsNew by remember { mutableStateOf(false) }
    var editTitle by remember { mutableStateOf("") }
    var editBody by remember { mutableStateOf("") }
    var editDirty by remember { mutableStateOf(false) }
    var showSettings by remember { mutableStateOf(false) }
    var islandExpanded by remember { mutableStateOf(false) }

    // Rename target: either a live speaker (note == null) or a saved note's speaker
    var renameTarget by remember { mutableStateOf<Pair<VoiceNote?, Int>?>(null) }
    var renameDraft by remember { mutableStateOf("") }
    var syncingNoteId by remember { mutableStateOf<String?>(null) }
    var isSyncingAll by remember { mutableStateOf(false) }
    var lastSyncAllMs by remember { mutableLongStateOf(0L) }
    var deepPolishingNoteId by remember { mutableStateOf<String?>(null) }
    var orbCfg by remember { mutableStateOf(OrbRouterConfig.load(context)) }
    var knownVoices by remember { mutableStateOf<List<VoiceprintProfile>>(emptyList()) }

    fun reloadKnownVoices() {
        scope.launch {
            knownVoices = withContext(Dispatchers.IO) { VoiceprintRegistry.loadAll(context) }
        }
    }

    val prefs = remember { context.getSharedPreferences("orb_voice_prefs", Context.MODE_PRIVATE) }
    var emptyFolders by remember { mutableStateOf(prefs.getStringSet("empty_folders", emptySet()).orEmpty()) }
    var sparkAsrUrl by remember {
        mutableStateOf(prefs.getString("spark_asr_url", NpuTranscriptionEngine.DEFAULT_SPARK_ASR_URL)
            ?: NpuTranscriptionEngine.DEFAULT_SPARK_ASR_URL)
    }
    var sparkMemUrl by remember {
        mutableStateOf(prefs.getString("spark_mem_url", NpuTranscriptionEngine.DEFAULT_SPARK_MEMORY_URL)
            ?: NpuTranscriptionEngine.DEFAULT_SPARK_MEMORY_URL)
    }
    var keepScreenOn by remember { mutableStateOf(prefs.getBoolean("keep_screen_on", false)) }

    // Keep screen awake only when recording AND toggled on; otherwise let screen sleep while foreground service records
    DisposableEffect(recState.isRecording, keepScreenOn) {
        val window = (context as? ComponentActivity)?.window
        if (recState.isRecording && keepScreenOn) {
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        onDispose {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    fun reloadNotes() {
        scope.launch {
            notes = withContext(Dispatchers.IO) { VoiceNoteStore.loadAllNotes(context) }
            selectedNote?.let { sel -> selectedNote = notes.firstOrNull { it.id == sel.id } }
        }
    }

    fun showNotice(msg: String) {
        scope.launch {
            snackbarHostState.currentSnackbarData?.dismiss()
            snackbarHostState.showSnackbar(msg)
        }
    }

    fun toggleKeepScreenOn() {
        keepScreenOn = !keepScreenOn
        prefs.edit().putBoolean("keep_screen_on", keepScreenOn).apply()
        showNotice(if (keepScreenOn) "Screen will stay awake while recording" else "Screen can sleep (recording continues)")
    }

    fun syncAllWithHindsight(manual: Boolean = false) {
        val token = orbCfg.hindsightToken.trim()
        if (token.isBlank()) {
            if (manual) showNotice("Configure Hindsight API token in Settings")
            return
        }
        if (isSyncingAll) return
        isSyncingAll = true
        scope.launch {
            var pulled = 0
            var pushed = 0
            try {
                HindsightSyncClient.pullEmptyFolders(token)?.let {
                    emptyFolders = it
                    prefs.edit().putStringSet("empty_folders", it).apply()
                }
                val remotes = HindsightSyncClient.pullNotes(apiToken = token)
                pulled = withContext(Dispatchers.IO) {
                    VoiceNoteStore.mergeRemoteNotes(context, remotes)
                }
                val currentLocal = withContext(Dispatchers.IO) {
                    VoiceNoteStore.loadAllNotes(context)
                }
                for (n in currentLocal) {
                    if (n.syncedToSpark) continue
                    val md = if (n.isTextNote) {
                        val (t, b) = VoiceNoteStore.loadTextNoteContent(n)
                        VoiceNoteStore.renderTextNoteMarkdown(n.copy(title = t.ifBlank { n.title }, body = b))
                    } else {
                        VoiceNoteStore.renderMarkdown(n)
                    }
                    if (md.isBlank() || HindsightSyncClient.isPrivate(md)) continue
                    val res = HindsightSyncClient.syncNote(
                        noteId = n.id,
                        title = n.title,
                        markdown = md,
                        isVoice = !n.isTextNote,
                        apiToken = token,
                        documentId = n.hindsightDocId.ifBlank { null }
                    )
                    if (res.ok) {
                        withContext(Dispatchers.IO) {
                            VoiceNoteStore.markSyncedIfCurrent(
                                n.copy(
                                    syncedToSpark = true,
                                    hindsightDocId = res.documentId,
                                    syncedContentHash = HindsightSyncClient.sha256(md)
                                )
                            )
                        }
                        pushed++
                    }
                }
                lastSyncAllMs = System.currentTimeMillis()
                reloadNotes()
                if (manual) {
                    showNotice(
                        when {
                            pulled == 0 && pushed == 0 -> "Hindsight up to date"
                            else -> "Synced · ↓$pulled pulled · ↑$pushed pushed"
                        }
                    )
                }
            } catch (e: Exception) {
                if (manual) showNotice("Sync failed: ${e.message ?: "error"}")
            } finally {
                isSyncingAll = false
            }
        }
    }

    LaunchedEffect(Unit) {
        reloadNotes()
        reloadKnownVoices()
    }
    LaunchedEffect(orbCfg.hindsightToken) {
        if (orbCfg.hindsightToken.isNotBlank()) {
            syncAllWithHindsight(manual = false)
        }
    }
    androidx.lifecycle.compose.LifecycleEventEffect(androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
        if (activeTab == VoiceTab.NOTES && editingNote == null &&
            orbCfg.hindsightToken.isNotBlank() && System.currentTimeMillis() - lastSyncAllMs > 30_000L) {
            syncAllWithHindsight()
        }
    }
    LaunchedEffect(activeTab) {
        if (activeTab == VoiceTab.NOTES) {
            reloadNotes()
            if (orbCfg.hindsightToken.isNotBlank() && System.currentTimeMillis() - lastSyncAllMs > 30_000L) {
                syncAllWithHindsight(manual = false)
            }
        }
    }
    LaunchedEffect(recState.isRecording) {
        if (recState.isRecording) {
            activeTab = VoiceTab.LIVE
        }
    }
    LaunchedEffect(recState.lastCompletedNoteId) {
        if (recState.lastCompletedNoteId != null) reloadNotes()
    }

    fun startActiveModeCapture() {
        VoiceRecorderService.startRecording(context = context, folder = folder)
    }

    val permLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { perms ->
        if (perms[Manifest.permission.RECORD_AUDIO] == true) {
            startActiveModeCapture()
        } else {
            showNotice("Microphone permission is required")
        }
    }

    fun toggleRecord() {
        if (recState.isRecording) {
            VoiceRecorderService.stopRecording(context)
            islandExpanded = false
            return
        }
        val hasMic = ContextCompat.checkSelfPermission(
            context, Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasMic) {
            val req = buildList {
                add(Manifest.permission.RECORD_AUDIO)
                if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
            }.toTypedArray()
            permLauncher.launch(req)
        } else {
            startActiveModeCapture()
        }
    }

    fun shareFile(path: String, mimeType: String, title: String) {
        val file = File(path)
        if (!file.exists()) {
            showNotice("File not found: ${file.name}")
            return
        }
        try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, title))
        } catch (e: Exception) {
            showNotice("Share failed: ${e.message}")
        }
    }

    Scaffold(
        containerColor = OrbBg,
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        snackbarHost = {
            SnackbarHost(
                hostState = snackbarHostState,
                modifier = Modifier
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp, vertical = 72.dp)
            ) { data ->
                Snackbar(
                    shape = RoundedCornerShape(10.dp),
                    containerColor = OrbSurfaceHover,
                    contentColor = OrbFgStrong,
                    modifier = Modifier.border(1.dp, OrbBorder, RoundedCornerShape(10.dp))
                ) {
                    Text(data.visuals.message, style = MaterialTheme.typography.bodySmall, color = OrbFgStrong)
                }
            }
        }
    ) { _ ->
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .background(OrbBg)
        ) {
            val layoutDirection = LocalLayoutDirection.current
            val cutoutPad = WindowInsets.displayCutout.asPaddingValues()
            val cutoutBottom = cutoutPad.calculateBottomPadding()
            val cutoutEnd = cutoutPad.calculateEndPadding(layoutDirection)

            val isWideScreen = maxWidth >= 640.dp
            // Motorola Razr 60 Ultra full-bleed cover screen: 480dp x 565dp with twin bottom-right cameras
            val isCoverScreen = !isWideScreen &&
                (maxHeight < 620.dp || maxWidth < 380.dp || cutoutBottom > 0.dp)
            val cameraSafeEndPadding = max(230.dp, cutoutEnd + 14.dp)

            if (isWideScreen) {
                WideTwoPaneLayout(
                    recState = recState,
                    npuStatus = npuStatus,
                    notes = notes,
                    selectedNote = selectedNote,
                    keepScreenOn = keepScreenOn,
                    isDarkTheme = isDarkTheme,
                    onToggleTheme = onToggleTheme,
                    onToggleKeepScreenOn = ::toggleKeepScreenOn,
                    onToggleRecord = ::toggleRecord,
                    onSelectNote = { selectedNote = it },
                    onRenameLiveSpeaker = { idx, cur ->
                        renameDraft = cur
                        renameTarget = null to idx
                    },
                    onOpenSettings = { showSettings = true }
                )
            } else if (activeTab == VoiceTab.NOTES) {
                val curEdit = editingNote
                if (curEdit != null) {
                    fun buildUpdatedNote(base: VoiceNote, titleStr: String, bodyStr: String): VoiceNote {
                        val cleanTitle = titleStr.trim()
                        return base.copy(
                            title = cleanTitle.ifBlank { "Untitled Note" },
                            body = bodyStr,
                            syncedToSpark = false,
                            summary = VoiceNoteStore.extractSummary(bodyStr),
                            updatedAtMs = System.currentTimeMillis()
                        )
                    }

                    fun flushAndCloseEditor() {
                        val base = editingNote
                        val t = editTitle
                        val b = editBody
                        val wasNew = editingIsNew
                        val dirty = editDirty
                        editingNote = null
                        editingIsNew = false
                        editDirty = false
                        if (base != null) {
                            if (wasNew && t.isBlank() && b.isBlank()) {
                                reloadNotes()
                            } else if (dirty || !base.syncedToSpark || !File(base.jsonPath).exists()) {
                                // Closing cancels the editor's delayed push, even if the disk save finished.
                                val updated = if (dirty) buildUpdatedNote(base, t, b) else base
                                scope.launch {
                                    if (dirty || !File(base.jsonPath).exists()) {
                                        withContext(Dispatchers.IO) {
                                            VoiceNoteStore.saveNote(context, updated)
                                        }
                                    }
                                    reloadNotes()
                                    val md = VoiceNoteStore.renderTextNoteMarkdown(updated)
                                    if (md.isNotBlank() && orbCfg.hindsightToken.isNotBlank()) {
                                        val res = HindsightSyncClient.syncNote(
                                            noteId = updated.id,
                                            title = updated.title,
                                            markdown = md,
                                            isVoice = false,
                                            apiToken = orbCfg.hindsightToken,
                                            documentId = updated.hindsightDocId.ifBlank { null }
                                        )
                                        if (res.ok) {
                                            withContext(Dispatchers.IO) {
                                                VoiceNoteStore.markSyncedIfCurrent(
                                                    updated.copy(
                                                        syncedToSpark = true,
                                                        hindsightDocId = res.documentId,
                                                        syncedContentHash = HindsightSyncClient.sha256(md)
                                                    )
                                                )
                                            }
                                            reloadNotes()
                                        }
                                    }
                                }
                            } else {
                                reloadNotes()
                            }
                        }
                    }

                    BackHandler {
                        flushAndCloseEditor()
                    }

                    // Debounced auto-save to disk (250ms) and Hindsight sync (2.5s) — never races per keystroke
                    LaunchedEffect(curEdit.id, editTitle, editBody) {
                        if (!editDirty) return@LaunchedEffect
                        if (editingIsNew && editTitle.isBlank() && editBody.isBlank()) return@LaunchedEffect
                        delay(250)
                        val updated = buildUpdatedNote(curEdit, editTitle, editBody)
                        withContext(Dispatchers.IO) {
                            VoiceNoteStore.saveNote(context, updated)
                        }
                        editingNote = updated
                        editingIsNew = false
                        editDirty = false

                        val md = VoiceNoteStore.renderTextNoteMarkdown(updated)
                        if (md.isNotBlank() && orbCfg.hindsightToken.isNotBlank()) {
                            delay(2200)
                            val res = HindsightSyncClient.syncNote(
                                noteId = updated.id,
                                title = updated.title,
                                markdown = md,
                                isVoice = false,
                                apiToken = orbCfg.hindsightToken,
                                documentId = updated.hindsightDocId.ifBlank { null }
                            )
                            if (res.ok) {
                                val synced = updated.copy(
                                    syncedToSpark = true,
                                    hindsightDocId = res.documentId,
                                    syncedContentHash = HindsightSyncClient.sha256(md)
                                )
                                withContext(Dispatchers.IO) {
                                    VoiceNoteStore.markSyncedIfCurrent(synced)
                                }
                                if (editingNote?.id == synced.id) {
                                    editingNote = synced
                                }
                            }
                        }
                    }

                    ScribeNoteEditorScreen(
                        noteId = curEdit.id,
                        title = editTitle,
                        body = editBody,
                        isNewNote = editingIsNew,
                        isSynced = curEdit.syncedToSpark,
                        isSaved = !editDirty,
                        onTitleChange = { t ->
                            editTitle = t
                            editDirty = true
                        },
                        onBodyChange = { b ->
                            editBody = b
                            editDirty = true
                        },
                        onBack = { flushAndCloseEditor() },
                        onShare = {
                            val text = VoiceNoteStore.renderTextNoteMarkdown(curEdit.copy(title = editTitle, body = editBody))
                            val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                                .putExtra(Intent.EXTRA_TEXT, text)
                            context.startActivity(Intent.createChooser(send, "Share Markdown"))
                        },
                        onDelete = {
                            val toDelete = curEdit
                            editingNote = null
                            editingIsNew = false
                            editDirty = false
                            scope.launch {
                                withContext(Dispatchers.IO) { VoiceNoteStore.deleteNote(toDelete) }
                                reloadNotes()
                                showNotice("Deleted ${toDelete.title}")
                            }
                        }
                    )
                } else {
                    BackHandler(folder.isNotEmpty() || searchQuery.isNotEmpty()) {
                        if (searchQuery.isNotEmpty()) searchQuery = "" else folder = NoteFolders.parent(folder)
                    }
                    val filtered = remember(notes, searchQuery, folder) {
                        val q = searchQuery.trim().lowercase()
                        if (q.isEmpty()) notes.filter { it.folder == folder }
                        else notes.filter {
                            it.folder.lowercase().contains(q) || it.title.lowercase().contains(q) ||
                                it.summary.lowercase().contains(q) ||
                                it.body.lowercase().contains(q)
                        }
                    }
                    ScribeNotesListScreen(
                        notes = filtered,
                        folder = folder,
                        children = NoteFolders.children(notes.map { it.folder } + emptyFolders, folder),
                        onFolder = { folder = it; searchQuery = "" },
                        searchQuery = searchQuery,
                        onSearchChange = { searchQuery = it },
                        onSelectNote = { note ->
                            if (note.audioPath.isNotBlank()) {
                                selectedNote = note
                            } else {
                                val (cleanTitle, cleanBody) = VoiceNoteStore.loadTextNoteContent(note)
                                editingNote = note.copy(title = cleanTitle.ifBlank { note.title }, body = cleanBody)
                                editingIsNew = false
                                editTitle = if (cleanTitle == "Untitled Note") "" else cleanTitle
                                editBody = cleanBody
                                editDirty = false
                            }
                        },
                        onNewTextNote = {
                            val id = VoiceNoteStore.newNoteId()
                            val dir = VoiceNoteStore.notesDir(context)
                            val now = System.currentTimeMillis()
                            val fresh = VoiceNote(
                                hindsightDocId = NoteFolders.document(folder, id),
                                id = id,
                                title = "",
                                createdAtMs = now,
                                durationMs = 0L,
                                audioPath = "",
                                markdownPath = File(dir, "$id.md").absolutePath,
                                jsonPath = File(dir, "$id.json").absolutePath,
                                engineUsed = "text",
                                speakerCount = 0,
                                syncedToSpark = false,
                                body = "",
                                updatedAtMs = now
                            )
                            editingNote = fresh
                            editingIsNew = true
                            editTitle = ""
                            editBody = ""
                            editDirty = false
                        },
                        onStartVoiceNote = {
                            activeTab = VoiceTab.LIVE
                            toggleRecord()
                        },
                        onOpenSettings = { showSettings = true },
                        onToggleTheme = onToggleTheme,
                        onSyncNow = { syncAllWithHindsight(manual = true) },
                        isSyncing = isSyncingAll,
                        isDark = isDarkTheme,
                        isCoverScreen = isCoverScreen,
                        cameraSafeEndPadding = cameraSafeEndPadding
                    )
                }
            } else {
                PhoneAndCoverBody(
                    recState = recState,
                    npuStatus = npuStatus,
                    notes = notes,
                    activeTab = activeTab,
                    isCoverScreen = isCoverScreen,
                    keepScreenOn = keepScreenOn,
                    isDarkTheme = isDarkTheme,
                    onToggleTheme = onToggleTheme,
                    onToggleKeepScreenOn = ::toggleKeepScreenOn,
                    onSelectTab = { activeTab = it },
                    onToggleRecord = ::toggleRecord,
                    onSelectNote = { selectedNote = it },
                    onRenameLiveSpeaker = { idx, cur ->
                        renameDraft = cur
                        renameTarget = null to idx
                    },
                    onOpenSettings = { showSettings = true }
                )
            }

            // Dynamic Island Camera-Hugging Live Recording / Processing Pill:
            // When Monolith Launcher is installed, Scribe publishes to Monolith's unified
            // system-wide Dynamic Island API so there is only ONE consistent camera pill.
            val useSystemIsland = remember { MonolithIslandBridge.isMonolithInstalled(context) }
            AnimatedVisibility(
                visible = !useSystemIsland && !isCoverScreen && (recState.isRecording || recState.isProcessing),
                enter = fadeIn(animationSpec = tween(180)) + scaleIn(
                    initialScale = 0.72f,
                    transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0.5f, 0f),
                    animationSpec = spring(
                        dampingRatio = Spring.DampingRatioMediumBouncy,
                        stiffness = Spring.StiffnessMedium
                    )
                ),
                exit = fadeOut(animationSpec = tween(160)) + scaleOut(
                    targetScale = 0.76f,
                    transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0.5f, 0f),
                    animationSpec = tween(160)
                ),
                modifier = Modifier.align(Alignment.TopCenter)
            ) {
                DynamicIslandRecordingPill(
                    cutoutRect = cutoutRect,
                    screenBounds = screenBounds,
                    recState = recState,
                    expanded = islandExpanded,
                    onToggleExpand = { islandExpanded = !islandExpanded },
                    onStop = ::toggleRecord,
                    onShowStream = { activeTab = VoiceTab.LIVE; islandExpanded = false }
                )
            }

            // Razr 60 Ultra Cover-Screen Live Recording Dock (unified pill style, left of twin cameras)
            if (isCoverScreen && activeTab == VoiceTab.LIVE) {
                CoverScreenVoiceDock(
                    recState = recState,
                    onToggleRecord = ::toggleRecord,
                    onShowNotes = { activeTab = VoiceTab.NOTES },
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .navigationBarsPadding()
                        .padding(start = 12.dp, end = cameraSafeEndPadding, bottom = 10.dp)
                )
            }
        }
    }

    // Note Detail Sheet (Michelangelus serif prose + color-coded speaker rename + Deep Audio Quorum Polish)
    selectedNote?.let { note ->
        NoteDetailSheet(
            note = note,
            isSyncing = syncingNoteId == note.id,
            isDeepPolishing = deepPolishingNoteId == note.id,
            deepModelLabel = orbCfg.deepAudioModel,
            onDismiss = { selectedNote = null },
            onRenameSpeaker = { speakerIdx, currentName ->
                renameDraft = currentName
                renameTarget = note to speakerIdx
            },
            onShareTranscript = { shareFile(note.markdownPath, "text/markdown", "Share Transcript") },
            onShareAudio = {
                val mime = when {
                    note.audioPath.endsWith(".mp3", true) -> "audio/mpeg"
                    note.audioPath.endsWith(".wav", true) -> "audio/wav"
                    else -> "audio/mp4"
                }
                shareFile(note.audioPath, mime, "Share Audio Recording")
            },
            hasElevenLabs = orbCfg.elevenLabsApiKey.isNotBlank(),
            onReDiarizeElevenLabs = {
                deepPolishingNoteId = note.id
                scope.launch {
                    val audioFile = File(note.audioPath)
                    if (!audioFile.isFile) {
                        deepPolishingNoteId = null
                        showNotice("Audio file not found for this note")
                        return@launch
                    }
                    val existingNames = note.segments.associate { it.speakerIndex to it.speakerName }
                    val diarized = withContext(Dispatchers.IO) {
                        ElevenLabsScribeClient.diarizeBatch(
                            apiKey = orbCfg.elevenLabsApiKey,
                            audioFile = audioFile,
                            speakerNames = existingNames,
                            languageCode = orbCfg.sttLanguage
                        )
                    }
                    deepPolishingNoteId = null
                    if (diarized.isNullOrEmpty()) {
                        showNotice("ElevenLabs Scribe v2 re-transcription failed")
                    } else {
                        val spkCount = diarized.map { it.speakerIndex }.distinct().size.coerceAtLeast(1)
                        val updated = note.copy(
                            segments = diarized,
                            speakerCount = spkCount,
                            engineUsed = "ElevenLabs Scribe v2 (diarized)"
                        )
                        withContext(Dispatchers.IO) { VoiceNoteStore.saveNote(context, updated) }
                        reloadNotes()
                        selectedNote = updated
                        showNotice("Re-transcribed with ElevenLabs Scribe v2 ($spkCount speakers)")
                    }
                }
            },
            onDeepAudioPolish = {
                deepPolishingNoteId = note.id
                scope.launch {
                    val localReady = withContext(Dispatchers.IO) { LocalQwen3ServerClient.isHealthy() }
                    if (localReady) {
                        val localRes = withContext(Dispatchers.IO) {
                            LocalQwen3ServerClient.deepPolishNoteLocally(note)
                        }
                        deepPolishingNoteId = null
                        localRes.fold(
                            onSuccess = { updated ->
                                withContext(Dispatchers.IO) { VoiceNoteStore.saveNote(context, updated) }
                                reloadNotes()
                                showNotice("Local Deep Polish complete (Qwen3-1.7B IQ4_XS · 4.4% WER)")
                            },
                            onFailure = { err -> showNotice("Local polish failed: ${err.message}") }
                        )
                        return@launch
                    }
                    if (!orbCfg.isConfigured) {
                        deepPolishingNoteId = null
                        showSettings = true
                        showNotice("Start local Qwen3-1.7B or set Orb Router API key in Settings")
                        return@launch
                    }
                    val res = withContext(Dispatchers.IO) {
                        OrbRouterClient.deepAudioRetranscribe(orbCfg, note)
                    }
                    deepPolishingNoteId = null
                    res.fold(
                        onSuccess = { polished ->
                            val spkCount = polished.segments.map { it.speakerIndex }.distinct().size.coerceAtLeast(1)
                            val updated = note.copy(
                                title = polished.title,
                                summary = polished.summary,
                                segments = polished.segments,
                                speakerCount = spkCount,
                                engineUsed = "Deep Audio · ${orbCfg.deepAudioModel}"
                            )
                            withContext(Dispatchers.IO) { VoiceNoteStore.saveNote(context, updated) }
                            reloadNotes()
                            showNotice("Deep audio polish complete (${orbCfg.deepAudioModel})")
                        },
                        onFailure = { err -> showNotice("Deep polish failed: ${err.message}") }
                    )
                }
            },
            onSyncSpark = {
                syncingNoteId = note.id
                scope.launch {
                    val token = orbCfg.hindsightToken.trim()
                    if (token.isNotBlank()) {
                        val md = if (note.isTextNote) {
                            VoiceNoteStore.renderTextNoteMarkdown(note)
                        } else {
                            VoiceNoteStore.renderMarkdown(note)
                        }
                        val res = HindsightSyncClient.syncNote(
                            noteId = note.id,
                            title = note.title,
                            markdown = md,
                            isVoice = !note.isTextNote,
                            apiToken = token,
                            documentId = note.hindsightDocId.ifBlank { null }
                        )
                        syncingNoteId = null
                        if (res.ok) {
                            val updated = note.copy(
                                syncedToSpark = true,
                                hindsightDocId = res.documentId,
                                syncedContentHash = HindsightSyncClient.sha256(md)
                            )
                            withContext(Dispatchers.IO) { VoiceNoteStore.saveNote(context, updated) }
                            reloadNotes()
                            showNotice("Synced to Hindsight (${res.documentId})")
                        } else {
                            showNotice("Hindsight sync failed: ${res.error ?: "error"}")
                        }
                    } else {
                        val res = withContext(Dispatchers.IO) {
                            NpuTranscriptionEngine.syncToSparkMemory(note, sparkMemUrl)
                        }
                        syncingNoteId = null
                        res.fold(
                            onSuccess = {
                                val updated = note.copy(syncedToSpark = true)
                                withContext(Dispatchers.IO) { VoiceNoteStore.saveNote(context, updated) }
                                reloadNotes()
                                showNotice("Synced to DGX Spark Memory")
                            },
                            onFailure = { err -> showNotice("Spark sync failed: ${err.message}") }
                        )
                    }
                }
            },
            onDelete = {
                scope.launch {
                    withContext(Dispatchers.IO) { VoiceNoteStore.deleteNote(note) }
                    selectedNote = null
                    reloadNotes()
                    showNotice("Deleted ${note.title}")
                }
            }
        )
    }

    // Orb Hairline Settings Sheet
    if (showSettings) {
        SettingsModalSheet(
            npuStatus = npuStatus,
            sparkAsrUrl = sparkAsrUrl,
            sparkMemUrl = sparkMemUrl,
            orbCfg = orbCfg,
            knownVoices = knownVoices,
            onDeleteVoice = { voiceName ->
                scope.launch {
                    withContext(Dispatchers.IO) { VoiceprintRegistry.delete(context, voiceName) }
                    reloadKnownVoices()
                    showNotice("Removed voiceprint: $voiceName")
                }
            },
            onSave = { asr, mem, newOrbCfg ->
                sparkAsrUrl = asr.trim()
                sparkMemUrl = mem.trim()
                prefs.edit()
                    .putString("spark_asr_url", sparkAsrUrl)
                    .putString("spark_mem_url", sparkMemUrl)
                    .apply()
                OrbRouterConfig.save(context, newOrbCfg)
                orbCfg = OrbRouterConfig.load(context)
                ScribeEnginePool.prewarmAsync(context)
                showSettings = false
                showNotice("Saved Scribe settings")
            },
            onDismiss = { showSettings = false }
        )
    }

    // Rename Speaker Dialog (works BOTH live during recording AND on saved notes!)
    renameTarget?.let { (note, speakerIdx) ->
        val speakerColors = LocalOrbPalette.current.speakerColors
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            containerColor = OrbSurface,
            titleContentColor = OrbFgStrong,
            textContentColor = OrbFgMuted,
            title = {
                Text("Label Speaker ${speakerIdx + 1}", style = MaterialTheme.typography.titleMedium)
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = renameDraft,
                        onValueChange = { renameDraft = it },
                        singleLine = true,
                        placeholder = { Text("e.g. Thomas, Teacher, Nini") }
                    )
                    if (knownVoices.isNotEmpty()) {
                        Text(
                            text = "KNOWN VOICES (TAP TO ASSIGN)",
                            fontSize = 10.sp,
                            letterSpacing = 0.7.sp,
                            color = OrbFgSubtle
                        )
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            knownVoices.take(4).forEachIndexed { idx, vp ->
                                val c = speakerColors[idx % speakerColors.size]
                                Box(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(6.dp))
                                        .background(c.copy(alpha = 0.16f))
                                        .clickable { renameDraft = vp.name }
                                        .padding(horizontal = 8.dp, vertical = 4.dp)
                                ) {
                                    Text(vp.name, style = MaterialTheme.typography.labelSmall, color = c)
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val newName = renameDraft.trim()
                    if (newName.isNotEmpty()) {
                        if (note == null) {
                            VoiceRecorderService.renameLiveSpeaker(speakerIdx, newName)
                            scope.launch {
                                kotlinx.coroutines.delay(250)
                                reloadKnownVoices()
                            }
                        } else {
                            scope.launch {
                                withContext(Dispatchers.IO) {
                                    VoiceNoteStore.renameSpeaker(context, note, speakerIdx, newName)
                                }
                                reloadNotes()
                            }
                        }
                    }
                    renameTarget = null
                }) {
                    Text("Save", color = OrbBlue)
                }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) {
                    Text("Cancel", color = OrbFgMuted)
                }
            }
        )
    }
}

@Composable
private fun DynamicIslandRecordingPill(
    cutoutRect: Rect?,
    screenBounds: Rect,
    recState: RecorderState,
    expanded: Boolean,
    onToggleExpand: () -> Unit,
    onStop: () -> Unit,
    onShowStream: () -> Unit,
    modifier: Modifier = Modifier
) {
    val density = LocalDensity.current
    val speakerColors = LocalOrbPalette.current.speakerColors
    val activeIdx = recState.activeSpeakerIndex
    val activeColor = when {
        recState.isProcessing -> OrbAmber
        recState.isPaused -> OrbFgMuted
        else -> activeIdx?.let { speakerColors[it % speakerColors.size] } ?: OrbRed
    }
    val activeLabel = when {
        recState.isProcessing -> "Saving"
        recState.isPaused -> "Paused"
        else -> activeIdx?.let { recState.speakerNames[it] ?: "S${it + 1}" } ?: "REC"
    }

    // Razr 60 Ultra screen is 408dp wide; status-bar icons occupy ~0..105dp (left) and ~305..408dp (right).
    // Keeping total island width at ~186dp (62 + 42 + 62 + 20 pad) centers it cleanly between the
    // left/right system status icons while wrapping the physical punch-hole camera dead-center.
    val cutoutWdp = with(density) { (cutoutRect?.width() ?: 116).toDp() }
    val cutoutHdp = with(density) { (cutoutRect?.height() ?: 120).toDp() }
    val cameraDeadZone = (cutoutWdp + 4.dp).coerceIn(38.dp, 46.dp)
    val topRowHeight = (cutoutHdp - 6.dp).coerceIn(32.dp, 38.dp)
    val wingWidth = 62.dp
    val islandContentWidth = wingWidth * 2 + cameraDeadZone

    Box(modifier = modifier.padding(top = 4.dp)) {
        Surface(
            shape = RoundedCornerShape(22.dp),
            color = androidx.compose.ui.graphics.Color(0xFF000000),
            border = BorderStroke(1.dp, androidx.compose.ui.graphics.Color.White.copy(alpha = 0.16f)),
            modifier = Modifier.animateContentSize(
                animationSpec = spring(
                    dampingRatio = Spring.DampingRatioNoBouncy,
                    stiffness = Spring.StiffnessMediumLow
                )
            )
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier
                    .clickable(onClick = onToggleExpand)
                    .padding(horizontal = 10.dp)
            ) {
                // Row 1: Symmetric camera-hugging header (Speaker dot+label | #000000 Camera | Timer+chevron)
                Row(
                    modifier = Modifier.height(topRowHeight),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(
                        modifier = Modifier.width(wingWidth),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(activeColor)
                        )
                        Text(
                            text = activeLabel,
                            style = MaterialTheme.typography.labelSmall,
                            color = androidx.compose.ui.graphics.Color.White.copy(alpha = 0.88f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    // Pure #000000 dead-zone centered over the physical punch-hole camera
                    Spacer(modifier = Modifier.width(cameraDeadZone))

                    Row(
                        modifier = Modifier.width(wingWidth),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.End
                    ) {
                        Text(
                            text = VoiceNoteStore.formatTimestamp(recState.elapsedMs),
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFeatureSettings = "tnum"
                            ),
                            color = androidx.compose.ui.graphics.Color.White
                        )
                        Spacer(modifier = Modifier.width(4.dp))
                        Icon(
                            imageVector = Icons.Rounded.ExpandMore,
                            contentDescription = if (expanded) "Collapse" else "Expand",
                            tint = androidx.compose.ui.graphics.Color.White.copy(alpha = 0.68f),
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }

                // Row 2: Extended-notification Murmure fluid 120 FPS waveform ONLY while actively recording
                // (never shown when saving or paused)
                if (!recState.isProcessing && !recState.isPaused) {
                    MurmureFluidWaveform(
                        barCount = 28,
                        isProcessing = false,
                        isPaused = false,
                        accentColor = activeColor,
                        modifier = Modifier
                            .width(islandContentWidth)
                            .height(22.dp)
                            .padding(bottom = 7.dp)
                    )
                }

                // Row 3 (Expanded): Quick actions below the waveform
                if (expanded) {
                    HorizontalDivider(
                        color = androidx.compose.ui.graphics.Color.White.copy(alpha = 0.10f),
                        thickness = 1.dp,
                        modifier = Modifier.width(islandContentWidth)
                    )
                    Row(
                        modifier = Modifier
                            .width(islandContentWidth)
                            .padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "Live Stream",
                            style = MaterialTheme.typography.labelMedium,
                            color = OrbBlue,
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .clickable(onClick = onShowStream)
                                .padding(horizontal = 8.dp, vertical = 4.dp)
                        )
                        Text(
                            text = "Stop & Save",
                            style = MaterialTheme.typography.labelMedium,
                            color = OrbRed,
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .clickable(onClick = onStop)
                                .padding(horizontal = 8.dp, vertical = 4.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun CoverScreenVoiceDock(
    recState: RecorderState,
    onToggleRecord: () -> Unit,
    onShowNotes: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        color = OrbSurface,
        shape = CircleShape,
        border = BorderStroke(1.dp, if (recState.isRecording) OrbRed.copy(alpha = 0.6f) else OrbBorder),
        modifier = modifier
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(if (recState.isRecording) OrbRed else OrbBlue)
                    .clickable(enabled = !recState.isProcessing, onClick = onToggleRecord)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                contentAlignment = Alignment.Center
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(
                        imageVector = if (recState.isRecording) Icons.Rounded.Stop else Icons.Rounded.Mic,
                        contentDescription = null,
                        tint = if (recState.isRecording) OrbFgStrong else OrbBg,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = if (recState.isRecording) VoiceNoteStore.formatTimestamp(recState.elapsedMs) else "Record",
                        style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                        color = if (recState.isRecording) OrbFgStrong else OrbBg
                    )
                }
            }
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(OrbBg)
                    .border(1.dp, OrbBorder, CircleShape)
                    .clickable(onClick = onShowNotes)
                    .padding(horizontal = 11.dp, vertical = 7.dp)
            ) {
                Text(
                    text = "Notes",
                    style = MaterialTheme.typography.labelMedium,
                    color = OrbFgStrong
                )
            }
        }
    }
}

@Composable
private fun PhoneAndCoverBody(
    recState: RecorderState,
    npuStatus: NpuHardwareStatus,
    notes: List<VoiceNote>,
    activeTab: VoiceTab,
    isCoverScreen: Boolean,
    keepScreenOn: Boolean,
    isDarkTheme: Boolean,
    onToggleTheme: () -> Unit,
    onToggleKeepScreenOn: () -> Unit,
    onSelectTab: (VoiceTab) -> Unit,
    onToggleRecord: () -> Unit,
    onSelectNote: (VoiceNote) -> Unit,
    onRenameLiveSpeaker: (Int, String) -> Unit,
    onOpenSettings: () -> Unit
) {
    val context = LocalContext.current
    val useSystemIsland = remember { MonolithIslandBridge.isMonolithInstalled(context) }
    val topExtraPad by animateDpAsState(
        targetValue = when {
            isCoverScreen -> 8.dp
            !useSystemIsland && (recState.isRecording || recState.isProcessing) -> 38.dp
            else -> 14.dp
        },
        label = "islandClearance"
    )
    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = if (isCoverScreen) 14.dp else 20.dp)
            .padding(top = topExtraPad)
    ) {
        TopOrbBar(
            recState = recState,
            npuStatus = npuStatus,
            compact = isCoverScreen,
            keepScreenOn = keepScreenOn,
            isDarkTheme = isDarkTheme,
            onToggleTheme = onToggleTheme,
            onToggleKeepScreenOn = onToggleKeepScreenOn,
            onOpenSettings = onOpenSettings
        )

        Spacer(modifier = Modifier.height(if (isCoverScreen) 8.dp else 16.dp))

        if (!isCoverScreen) {
            HeroRecorderCard(recState = recState, onToggleRecord = onToggleRecord)
            Spacer(modifier = Modifier.height(14.dp))
            SegmentedTabBar(activeTab = activeTab, notesCount = notes.size, onSelect = onSelectTab)
            Spacer(modifier = Modifier.height(10.dp))
        }

        if (activeTab == VoiceTab.LIVE) {
            LiveTranscriptStream(
                recState = recState,
                bottomPadding = if (isCoverScreen) 78.dp else 16.dp,
                onRenameSpeaker = onRenameLiveSpeaker,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
        } else {
            NotesListPane(
                notes = notes,
                bottomPadding = if (isCoverScreen) 78.dp else 16.dp,
                onSelectNote = onSelectNote,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
        }
    }
}

@Composable
private fun WideTwoPaneLayout(
    recState: RecorderState,
    npuStatus: NpuHardwareStatus,
    notes: List<VoiceNote>,
    selectedNote: VoiceNote?,
    keepScreenOn: Boolean,
    isDarkTheme: Boolean,
    onToggleTheme: () -> Unit,
    onToggleKeepScreenOn: () -> Unit,
    onToggleRecord: () -> Unit,
    onSelectNote: (VoiceNote) -> Unit,
    onRenameLiveSpeaker: (Int, String) -> Unit,
    onOpenSettings: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 28.dp, vertical = 16.dp)
    ) {
        TopOrbBar(
            recState = recState,
            npuStatus = npuStatus,
            compact = false,
            keepScreenOn = keepScreenOn,
            isDarkTheme = isDarkTheme,
            onToggleTheme = onToggleTheme,
            onToggleKeepScreenOn = onToggleKeepScreenOn,
            onOpenSettings = onOpenSettings
        )
        Spacer(modifier = Modifier.height(16.dp))
        Row(
            modifier = Modifier.fillMaxWidth().weight(1f),
            horizontalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            Column(modifier = Modifier.weight(0.95f).fillMaxHeight()) {
                HeroRecorderCard(recState = recState, onToggleRecord = onToggleRecord)
                Spacer(modifier = Modifier.height(14.dp))
                NotesListPane(
                    notes = notes,
                    bottomPadding = 16.dp,
                    onSelectNote = onSelectNote,
                    modifier = Modifier.fillMaxWidth().weight(1f)
                )
            }
            Surface(
                color = OrbSurface,
                shape = RoundedCornerShape(14.dp),
                border = BorderStroke(1.dp, OrbBorder),
                modifier = Modifier.weight(1.05f).fillMaxHeight()
            ) {
                Column(modifier = Modifier.fillMaxSize().padding(18.dp)) {
                    Text(
                        text = if (recState.isRecording) "LIVE MULTI-SPEAKER STREAM" else "LIVE STREAM (TAP SPEAKER TO LABEL)",
                        fontSize = 11.sp,
                        letterSpacing = 0.8.sp,
                        color = OrbFgSubtle
                    )
                    Spacer(modifier = Modifier.height(10.dp))
                    LiveTranscriptStream(
                        recState = recState,
                        bottomPadding = 12.dp,
                        onRenameSpeaker = onRenameLiveSpeaker,
                        modifier = Modifier.fillMaxWidth().weight(1f)
                    )
                }
            }
        }
    }
}

@Composable
private fun TopOrbBar(
    recState: RecorderState,
    npuStatus: NpuHardwareStatus,
    compact: Boolean,
    keepScreenOn: Boolean,
    isDarkTheme: Boolean,
    onToggleTheme: () -> Unit,
    onToggleKeepScreenOn: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val dotColor = when {
        recState.isRecording -> OrbRed
        recState.isProcessing -> OrbAmber
        else -> OrbGreen
    }
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text("Scribe", style = MaterialTheme.typography.titleMedium, color = OrbFgStrong)
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (!compact) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(OrbSurface)
                        .border(1.dp, OrbBorder, RoundedCornerShape(8.dp))
                        .padding(horizontal = 8.dp, vertical = 4.dp)
                ) {
                    Icon(Icons.Rounded.FolderOpen, null, tint = OrbFgMuted, modifier = Modifier.size(13.dp))
                    Text("Documents/OrbVoice", style = MaterialTheme.typography.labelSmall, color = OrbFgMuted)
                }
            }
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(OrbSurfaceHover)
                    .clickable(onClick = onToggleTheme),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = if (isDarkTheme) Icons.Rounded.WbSunny else Icons.Rounded.DarkMode,
                    contentDescription = if (isDarkTheme) "Switch to Light Theme" else "Switch to Dark Theme",
                    tint = OrbFgMuted,
                    modifier = Modifier.size(16.dp)
                )
            }
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(OrbSurfaceHover)
                    .clickable(onClick = onOpenSettings),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.Tune, "Settings", tint = OrbFgMuted, modifier = Modifier.size(17.dp))
            }
        }
    }
}

@Composable
private fun HeroRecorderCard(recState: RecorderState, onToggleRecord: () -> Unit) {
    Surface(
        color = OrbSurface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, if (recState.isRecording) OrbRed.copy(alpha = 0.45f) else OrbBorder),
        modifier = Modifier
            .fillMaxWidth()
            .animateContentSize()
    ) {
        if (recState.isRecording) {
            // Compact single-row live bar while recording -> frees +100dp for full bilingual dialogue!
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = recState.statusMessage,
                        style = MaterialTheme.typography.labelMedium,
                        color = OrbFgStrong,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = "Live · ${VoiceNoteStore.formatTimestamp(recState.elapsedMs)}",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = OrbFgMuted
                    )
                }
                val ctx = LocalContext.current
                androidx.compose.material3.OutlinedButton(
                    onClick = {
                        val action = if (recState.isPaused) VoiceRecorderService.ACTION_RESUME else VoiceRecorderService.ACTION_PAUSE
                        ctx.startService(android.content.Intent(ctx, VoiceRecorderService::class.java).apply { this.action = action })
                    },
                    enabled = !recState.isProcessing,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, if (recState.isPaused) OrbGreen else OrbBorder),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp),
                    modifier = Modifier.height(36.dp)
                ) {
                    Text(
                        text = if (recState.isPaused) "Resume" else "Pause",
                        style = MaterialTheme.typography.labelMedium,
                        color = if (recState.isPaused) OrbGreen else OrbFgStrong
                    )
                }
                Button(
                    onClick = onToggleRecord,
                    enabled = !recState.isProcessing,
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = OrbRed,
                        contentColor = OrbFgStrong
                    ),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 0.dp),
                    modifier = Modifier.height(36.dp)
                ) {
                    Icon(Icons.Rounded.Stop, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(modifier = Modifier.width(5.dp))
                    Text("Stop", style = MaterialTheme.typography.labelMedium)
                }
            }
        } else {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = if (recState.isProcessing) "Saving & indexing…" else "Audio Notes",
                            style = MaterialTheme.typography.headlineSmall,
                            color = OrbFgStrong
                        )
                        Text(
                            text = recState.statusMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = OrbFgMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (recState.isProcessing) {
                        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp, color = OrbAmber)
                    }
                }

                Button(
                    onClick = onToggleRecord,
                    enabled = !recState.isProcessing,
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = OrbFgStrong,
                        contentColor = OrbBg
                    ),
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    modifier = Modifier.fillMaxWidth().height(48.dp)
                ) {
                    Icon(Icons.Rounded.Mic, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("Record Audio Note", style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }
}

@Composable
private fun SegmentedTabBar(activeTab: VoiceTab, notesCount: Int, onSelect: (VoiceTab) -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(OrbSurface)
            .border(1.dp, OrbBorder, RoundedCornerShape(10.dp))
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        VoiceTab.entries.forEach { tab ->
            val selected = tab == activeTab
            val label = if (tab == VoiceTab.NOTES) "Notes ($notesCount)" else tab.label
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(32.dp)
                    .clip(RoundedCornerShape(7.dp))
                    .background(if (selected) OrbSurfaceHover else androidx.compose.ui.graphics.Color.Transparent)
                    .then(if (selected) Modifier.border(1.dp, OrbBorder, RoundedCornerShape(7.dp)) else Modifier)
                    .clickable { onSelect(tab) },
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (selected) OrbFgStrong else OrbFgMuted
                )
            }
        }
    }
}

private data class SpeakerTurnGroup(
    val speakerIndex: Int,
    val speakerName: String,
    val startMs: Long,
    val endMs: Long,
    val paragraphs: List<String>,
    val translations: List<String> = emptyList(),
    val isTranslating: Boolean = false,
    val livePartial: String? = null,
    val livePartialTranslation: String? = null
)

private fun groupConsecutiveSegments(
    segments: List<TranscriptSegment>,
    activeSpeakerIndex: Int? = null,
    activeSpeakerName: String? = null,
    partialText: String = "",
    partialTranslation: String = "",
    elapsedMs: Long = 0L
): List<SpeakerTurnGroup> {
    val groups = mutableListOf<SpeakerTurnGroup>()
    for (seg in segments) {
        val last = groups.lastOrNull()
        val rawTr = seg.translatedText.trim()
        val pendingTx = rawTr == "\u200B" || rawTr == "Translating…"
        val tr = if (pendingTx) "" else rawTr
        if (last != null && last.speakerIndex == seg.speakerIndex) {
            groups[groups.lastIndex] = last.copy(
                speakerName = seg.speakerName,
                endMs = maxOf(last.endMs, seg.endMs),
                paragraphs = last.paragraphs + seg.text,
                translations = if (tr.isNotEmpty()) last.translations + tr else last.translations,
                isTranslating = last.isTranslating || pendingTx
            )
        } else {
            groups.add(
                SpeakerTurnGroup(
                    speakerIndex = seg.speakerIndex,
                    speakerName = seg.speakerName,
                    startMs = seg.startMs,
                    endMs = seg.endMs,
                    paragraphs = listOf(seg.text),
                    translations = if (tr.isNotEmpty()) listOf(tr) else emptyList(),
                    isTranslating = pendingTx
                )
            )
        }
    }
    if (partialText.isNotBlank()) {
        val liveTx = partialTranslation.ifBlank { null }
        // Always keep the in-progress utterance in its own separate translucent pending bubble
        // until the turn commits and speaker diarization assigns it to a speaker.
        groups.add(
            SpeakerTurnGroup(
                speakerIndex = -1,
                speakerName = "Listening…",
                startMs = elapsedMs,
                endMs = elapsedMs,
                paragraphs = emptyList(),
                livePartial = partialText,
                livePartialTranslation = liveTx
            )
        )
    }
    return groups
}

@Composable
private fun LiveTranscriptStream(
    recState: RecorderState,
    bottomPadding: Dp,
    onRenameSpeaker: (Int, String) -> Unit,
    modifier: Modifier = Modifier
) {
    val speakerColors = LocalOrbPalette.current.speakerColors
    val listState = rememberLazyListState()
    val activeIdx = recState.activeSpeakerIndex ?: 0
    val activeName = recState.speakerNames[activeIdx] ?: "Speaker ${activeIdx + 1}"
    val groups = remember(recState.liveSegments, recState.partialText, recState.partialTranslation, recState.activeSpeakerIndex, recState.speakerNames) {
        groupConsecutiveSegments(
            segments = recState.liveSegments,
            activeSpeakerIndex = activeIdx,
            activeSpeakerName = activeName,
            partialText = recState.partialText,
            partialTranslation = recState.partialTranslation,
            elapsedMs = recState.elapsedMs
        )
    }

    val lastChars = (groups.lastOrNull()?.paragraphs?.sumOf { it.length } ?: 0) +
        (groups.lastOrNull()?.translations?.sumOf { it.length } ?: 0) +
        recState.partialText.length +
        recState.partialTranslation.length
    LaunchedEffect(groups.size, recState.liveSegments.size, lastChars) {
        if (groups.isNotEmpty()) {
            listState.animateScrollToItem(groups.size)
        }
    }

    if (groups.isEmpty()) {
        Box(modifier = modifier, contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(Icons.Rounded.GraphicEq, null, tint = OrbFgSubtle, modifier = Modifier.size(26.dp))
                Spacer(modifier = Modifier.height(6.dp))
                Text(
                    text = if (recState.isRecording) "Listening — speak to see live colored voices…" else "Tap Rec to stream multi-speaker text live",
                    style = MaterialTheme.typography.bodySmall,
                    color = OrbFgSubtle
                )
            }
        }
        return
    }

    LazyColumn(
        state = listState,
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(10.dp),
        contentPadding = PaddingValues(top = 6.dp, bottom = bottomPadding)
    ) {
        items(groups) { grp ->
            val isPending = grp.speakerIndex < 0
            val sColor = if (isPending) OrbFgSubtle else speakerColors[grp.speakerIndex % speakerColors.size]
            val ts = if (grp.endMs > grp.startMs + 2000L) {
                "${VoiceNoteStore.formatTimestamp(grp.startMs)} – ${VoiceNoteStore.formatTimestamp(grp.endMs)}"
            } else {
                VoiceNoteStore.formatTimestamp(grp.startMs)
            }
            Box(modifier = Modifier.alpha(if (isPending) 0.65f else 1f)) {
                SpeakerGroupCard(
                    speakerName = grp.speakerName,
                    timestamp = ts,
                    paragraphs = grp.paragraphs,
                    translations = grp.translations,
                    isTranslating = grp.isTranslating,
                    livePartial = grp.livePartial,
                    livePartialTranslation = grp.livePartialTranslation,
                    color = sColor,
                    useSerif = false,
                    onClickSpeaker = { if (!isPending) onRenameSpeaker(grp.speakerIndex, grp.speakerName) }
                )
            }
        }
        item(key = "bottom_anchor") {
            Spacer(modifier = Modifier.height(1.dp))
        }
    }
}

@Composable
private fun SpeakerGroupCard(
    speakerName: String,
    timestamp: String,
    paragraphs: List<String>,
    translations: List<String> = emptyList(),
    isTranslating: Boolean = false,
    livePartial: String? = null,
    livePartialTranslation: String? = null,
    color: androidx.compose.ui.graphics.Color,
    useSerif: Boolean,
    onClickSpeaker: () -> Unit
) {
    val bodyStyle = if (useSerif) {
        MaterialTheme.typography.bodyMedium.copy(fontFamily = OrbSerifFont, fontSize = 15.sp, lineHeight = 22.sp)
    } else {
        MaterialTheme.typography.bodyMedium.copy(lineHeight = 20.sp)
    }
    Surface(
        color = OrbSurface,
        shape = RoundedCornerShape(11.dp),
        border = BorderStroke(1.dp, color.copy(alpha = if (livePartial != null) 0.45f else 0.22f)),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 10.dp, end = 12.dp, top = 10.dp, bottom = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Subtle colored vertical speaker rail
            Box(
                modifier = Modifier
                    .width(3.dp)
                    .height(((paragraphs.size + if (livePartial != null) 1 else 0) * 22 + 24).coerceIn(36, 220).dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(color.copy(alpha = 0.78f))
            )
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .background(color.copy(alpha = 0.16f))
                            .clickable(onClick = onClickSpeaker)
                            .padding(horizontal = 8.dp, vertical = 3.dp)
                    ) {
                        Box(modifier = Modifier.size(6.dp).clip(CircleShape).background(color))
                        Text(
                            text = if (livePartial != null) "$speakerName · live" else speakerName,
                            style = MaterialTheme.typography.labelMedium,
                            color = color
                        )
                    }
                    Text(text = timestamp, style = MaterialTheme.typography.labelSmall, color = OrbFgSubtle)
                    if (isTranslating) {
                        Text(
                            text = "· translating",
                            style = MaterialTheme.typography.labelSmall,
                            color = OrbBlue
                        )
                    }
                }
                val hasAnyTranslation = translations.isNotEmpty() || !livePartialTranslation.isNullOrBlank()
                if (paragraphs.isNotEmpty() || !livePartial.isNullOrBlank()) {
                    val originalLine = buildString {
                        if (paragraphs.isNotEmpty()) append(paragraphs.joinToString(" "))
                        if (!livePartial.isNullOrBlank()) {
                            if (isNotEmpty()) append(' ')
                            append(livePartial)
                            append('▍')
                        }
                    }
                    Text(
                        text = originalLine,
                        style = if (hasAnyTranslation) MaterialTheme.typography.bodySmall else bodyStyle,
                        color = if (hasAnyTranslation) OrbFgMuted else OrbFgStrong
                    )
                }
                if (hasAnyTranslation) {
                    HorizontalDivider(
                        color = OrbBorder.copy(alpha = 0.65f),
                        thickness = 1.dp,
                        modifier = Modifier.padding(vertical = 2.dp)
                    )
                    val translatedLine = buildString {
                        if (translations.isNotEmpty()) append(translations.joinToString(" "))
                        if (!livePartialTranslation.isNullOrBlank()) {
                            if (isNotEmpty()) append(' ')
                            append(livePartialTranslation)
                            append('▍')
                        }
                    }
                    Text(
                        text = translatedLine,
                        style = bodyStyle,
                        color = if (translations.isEmpty()) OrbBlue else OrbFgStrong
                    )
                }
            }
        }
    }
}

@Composable
private fun NotesListPane(
    notes: List<VoiceNote>,
    bottomPadding: Dp,
    onSelectNote: (VoiceNote) -> Unit,
    modifier: Modifier = Modifier
) {
    if (notes.isEmpty()) {
        Box(modifier = modifier, contentAlignment = Alignment.Center) {
            Text("No saved audio notes yet", style = MaterialTheme.typography.bodySmall, color = OrbFgSubtle)
        }
        return
    }
    LazyColumn(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(8.dp),
        contentPadding = PaddingValues(bottom = bottomPadding)
    ) {
        items(notes, key = { it.id }) { note ->
            NoteCard(note = note, onClick = { onSelectNote(note) })
        }
    }
}

@Composable
private fun StatusChip(text: String, tint: androidx.compose.ui.graphics.Color) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(OrbSurface)
            .border(1.dp, OrbBorder, RoundedCornerShape(6.dp))
            .padding(horizontal = 7.dp, vertical = 2.dp)
    ) {
        Text(text = text, style = MaterialTheme.typography.labelSmall, color = tint)
    }
}

/**
 * Murmure-inspired pure-black fluid 60-120 FPS voice waveform capsule.
 * Reads directly from VoiceRecorderService.copyWaveform() inside Compose's vsync
 * frame callback (withFrameNanos) with smooth per-bar interpolation and ZERO
 * screen-level recompositions.
 */
@Composable
private fun MurmureFluidWaveform(
    barCount: Int = 36,
    isProcessing: Boolean = false,
    isPaused: Boolean = false,
    accentColor: androidx.compose.ui.graphics.Color = androidx.compose.ui.graphics.Color.White,
    modifier: Modifier = Modifier
) {
    val targetLevels = remember(barCount) { FloatArray(barCount) }
    val displayLevels = remember(barCount) { FloatArray(barCount) }
    var frameNanos by remember { mutableLongStateOf(0L) }

    LaunchedEffect(barCount, isProcessing, isPaused) {
        while (true) {
            withFrameNanos { now ->
                if (!isProcessing && !isPaused) {
                    VoiceRecorderService.copyWaveform(targetLevels)
                    for (i in 0 until barCount) {
                        // Fast attack, smooth organic decay for snappy speech-to-text responsiveness
                        val diff = targetLevels[i] - displayLevels[i]
                        val factor = if (diff > 0f) 0.42f else 0.22f
                        displayLevels[i] += diff * factor
                    }
                } else if (isPaused) {
                    for (i in 0 until barCount) {
                        displayLevels[i] *= 0.85f
                    }
                }
                frameNanos = now
            }
        }
    }

    Canvas(modifier = modifier) {
        val t = frameNanos * 1e-9
        val dotPx = 2.2.dp.toPx()
        val gap = ((size.width - dotPx * barCount) / (barCount - 1).coerceAtLeast(1)).coerceAtLeast(1.5.dp.toPx())
        val totalW = barCount * dotPx + (barCount - 1) * gap
        val startX = ((size.width - totalW) / 2f).coerceAtLeast(0f)
        val midY = size.height / 2f
        val maxBarH = (size.height - 2.dp.toPx()).coerceAtLeast(dotPx)

        for (i in 0 until barCount) {
            val x = startX + i * (dotPx + gap)
            val normPos = if (barCount > 1) (i.toFloat() / (barCount - 1)) * 2f - 1f else 0f
            // Gentle bell-curve envelope so bars taper gracefully toward the Dynamic Island edges
            val envelope = (1f - 0.42f * normPos * normPos).coerceIn(0.45f, 1f)

            when {
                isProcessing -> {
                    // Travelling sine-wave pulse while finalizing / transcribing
                    val wave = ((kotlin.math.sin(t * 7.5 - i * 0.38) + 1.0) * 0.5).toFloat()
                    val h = dotPx + wave * (maxBarH * 0.45f) * envelope
                    val alpha = 0.28f + 0.72f * wave
                    drawRoundRect(
                        color = androidx.compose.ui.graphics.Color.White.copy(alpha = alpha),
                        topLeft = Offset(x, midY - h / 2f),
                        size = Size(dotPx, h),
                        cornerRadius = CornerRadius(dotPx / 2f, dotPx / 2f)
                    )
                }
                isPaused -> {
                    val breathe = ((kotlin.math.sin(t * 2.2 + i * 0.18) + 1.0) * 0.5).toFloat()
                    val alpha = 0.18f + 0.18f * breathe
                    drawRoundRect(
                        color = androidx.compose.ui.graphics.Color.White.copy(alpha = alpha),
                        topLeft = Offset(x, midY - dotPx / 2f),
                        size = Size(dotPx, dotPx),
                        cornerRadius = CornerRadius(dotPx / 2f, dotPx / 2f)
                    )
                }
                else -> {
                    val raw = displayLevels[i].coerceIn(0f, 1f)
                    // Subtle idle shimmer + live audio amplitude shaped by bell envelope
                    val idle = ((kotlin.math.sin(t * 3.4 + i * 0.42) + 1.0) * 0.5).toFloat() * 0.06f
                    val lvl = (raw * envelope + idle).coerceIn(0f, 1f)
                    val h = (dotPx + lvl * (maxBarH - dotPx)).coerceIn(dotPx, maxBarH)
                    val alpha = (0.36f + 0.64f * lvl).coerceIn(0.36f, 1f)
                    val barColor = if (raw > 0.35f) {
                        androidx.compose.ui.graphics.lerp(
                            androidx.compose.ui.graphics.Color.White,
                            accentColor,
                            ((raw - 0.35f) * 0.55f).coerceIn(0f, 0.38f)
                        )
                    } else {
                        androidx.compose.ui.graphics.Color.White
                    }
                    drawRoundRect(
                        color = barColor.copy(alpha = alpha),
                        topLeft = Offset(x, midY - h / 2f),
                        size = Size(dotPx, h),
                        cornerRadius = CornerRadius(dotPx / 2f, dotPx / 2f)
                    )
                }
            }
        }
    }
}

@Composable
private fun WaveformBarCanvas(
    @Suppress("UNUSED_PARAMETER") levels: List<Float>,
    modifier: Modifier = Modifier,
    isProcessing: Boolean = false
) {
    Surface(
        shape = RoundedCornerShape(50),
        color = androidx.compose.ui.graphics.Color(0xFF000000),
        border = BorderStroke(1.dp, androidx.compose.ui.graphics.Color.White.copy(alpha = 0.16f)),
        modifier = modifier
    ) {
        MurmureFluidWaveform(
            barCount = 36,
            isProcessing = isProcessing,
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 16.dp, vertical = 6.dp)
        )
    }
}

@Composable
private fun NoteCard(note: VoiceNote, onClick: () -> Unit) {
    val preview = note.segments.firstOrNull()?.let { "${it.speakerName}: ${it.text}" }
        ?: "Tap to inspect audio & transcript"
    Surface(
        color = OrbSurface,
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, OrbBorder),
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(onClick = onClick)
    ) {
        Column(modifier = Modifier.padding(13.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = note.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = OrbFgStrong,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(
                    text = VoiceNoteStore.formatTimestamp(note.durationMs),
                    style = MaterialTheme.typography.labelSmall,
                    color = OrbFgMuted
                )
            }
            Text(
                text = preview,
                style = MaterialTheme.typography.bodySmall,
                color = OrbFgMuted,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                StatusChip("${note.speakerCount} voice${if (note.speakerCount > 1) "s" else ""}", OrbBlue)
                StatusChip(File(note.audioPath).extension.uppercase(), OrbFgMuted)
                if (note.syncedToSpark) StatusChip("Spark", OrbGreen)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NoteDetailSheet(
    note: VoiceNote,
    isSyncing: Boolean,
    isDeepPolishing: Boolean,
    deepModelLabel: String,
    onDismiss: () -> Unit,
    onRenameSpeaker: (Int, String) -> Unit,
    onShareTranscript: () -> Unit,
    onShareAudio: () -> Unit,
    hasElevenLabs: Boolean = false,
    onReDiarizeElevenLabs: () -> Unit = {},
    onDeepAudioPolish: () -> Unit,
    onSyncSpark: () -> Unit,
    onDelete: () -> Unit
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val speakerColors = LocalOrbPalette.current.speakerColors
    var isPlaying by remember { mutableStateOf(false) }
    var player by remember { mutableStateOf<MediaPlayer?>(null) }

    DisposableEffect(note.id) {
        onDispose {
            try { player?.stop(); player?.release() } catch (_: Exception) {}
            player = null
        }
    }

    fun togglePlayback() {
        if (isPlaying) {
            try { player?.pause() } catch (_: Exception) {}
            isPlaying = false
            return
        }
        try {
            val mp = player ?: MediaPlayer().apply {
                setDataSource(note.audioPath)
                prepare()
                setOnCompletionListener { isPlaying = false }
            }.also { player = it }
            mp.start()
            isPlaying = true
        } catch (_: Exception) {
            isPlaying = false
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = OrbSurface,
        contentColor = OrbFgStrong
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(note.title, style = MaterialTheme.typography.titleMedium, color = OrbFgStrong)
                    Text(
                        "${VoiceNoteStore.formatTimestamp(note.durationMs)} · ${note.engineUsed}",
                        style = MaterialTheme.typography.labelSmall,
                        color = OrbFgMuted
                    )
                }
                Icon(
                    imageVector = Icons.Rounded.DeleteOutline,
                    contentDescription = "Delete",
                    tint = OrbRed,
                    modifier = Modifier.size(22.dp).clickable(onClick = onDelete)
                )
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ActionPill(
                    label = if (isPlaying) "Pause" else "Play",
                    icon = if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                    tint = OrbFgStrong,
                    onClick = ::togglePlayback,
                    modifier = Modifier.weight(1f)
                )
                ActionPill("Share .md", Icons.Rounded.Share, OrbBlue, onShareTranscript, Modifier.weight(1f))
                ActionPill("Share Audio", Icons.Rounded.Share, OrbFgMuted, onShareAudio, Modifier.weight(1f))
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (hasElevenLabs) {
                    ActionPill(
                        label = if (isDeepPolishing) "Working…" else "ElevenLabs v2",
                        icon = Icons.Rounded.GraphicEq,
                        tint = OrbGreen,
                        onClick = { if (!isDeepPolishing) onReDiarizeElevenLabs() },
                        modifier = Modifier.weight(1f)
                    )
                }
                ActionPill(
                    label = if (isDeepPolishing) "Polishing…" else "Deep Audio",
                    icon = Icons.Rounded.AutoAwesome,
                    tint = OrbAmber,
                    onClick = { if (!isDeepPolishing) onDeepAudioPolish() },
                    modifier = Modifier.weight(1f)
                )
                ActionPill(
                    label = if (isSyncing) "Syncing…" else if (note.syncedToSpark) "Synced" else "Spark",
                    icon = Icons.Rounded.CloudUpload,
                    tint = if (note.syncedToSpark) OrbGreen else OrbFgStrong,
                    onClick = { if (!isSyncing) onSyncSpark() },
                    modifier = Modifier.weight(0.8f)
                )
            }

            if (note.summary.isNotBlank()) {
                Surface(
                    color = OrbBg,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, OrbBorder),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = note.summary,
                        style = MaterialTheme.typography.bodySmall,
                        color = OrbFgMuted,
                        modifier = Modifier.padding(10.dp)
                    )
                }
            }

            HorizontalDivider(color = OrbBorder)

            Text(
                text = "TRANSCRIPT (TAP SPEAKER TO LABEL)",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )

            val groupedNoteTurns = remember(note.segments) { groupConsecutiveSegments(note.segments) }
            LazyColumn(
                modifier = Modifier.fillMaxWidth().height(300.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(groupedNoteTurns) { grp ->
                    val sColor = speakerColors[grp.speakerIndex % speakerColors.size]
                    SpeakerGroupCard(
                        speakerName = grp.speakerName,
                        timestamp = "${VoiceNoteStore.formatTimestamp(grp.startMs)} – ${VoiceNoteStore.formatTimestamp(grp.endMs)}",
                        paragraphs = grp.paragraphs,
                        translations = grp.translations,
                        color = sColor,
                        useSerif = true,
                        onClickSpeaker = { onRenameSpeaker(grp.speakerIndex, grp.speakerName) }
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsModalSheet(
    npuStatus: NpuHardwareStatus,
    sparkAsrUrl: String,
    sparkMemUrl: String,
    orbCfg: OrbRouterConfig,
    knownVoices: List<VoiceprintProfile>,
    onDeleteVoice: (String) -> Unit,
    onSave: (String, String, OrbRouterConfig) -> Unit,
    onDismiss: () -> Unit
) {
    val speakerColors = LocalOrbPalette.current.speakerColors
    var asrDraft by remember { mutableStateOf(sparkAsrUrl) }
    var memDraft by remember { mutableStateOf(sparkMemUrl) }
    var orbUrlDraft by remember { mutableStateOf(orbCfg.baseUrl) }
    var orbKeyDraft by remember { mutableStateOf(orbCfg.apiKey) }
    var fastModelDraft by remember { mutableStateOf(orbCfg.fastModel) }
    var deepModelDraft by remember { mutableStateOf(orbCfg.deepAudioModel) }
    var livePolishDraft by remember { mutableStateOf(orbCfg.livePolishEnabled) }
    var autoTranslateDraft by remember { mutableStateOf(orbCfg.autoTranslateTarget) }
    var localAsrDraft by remember { mutableStateOf(orbCfg.localAsrModel) }
    var elevenLabsKeyDraft by remember { mutableStateOf(orbCfg.elevenLabsApiKey) }
    var sttProviderDraft by remember { mutableStateOf(orbCfg.sttProvider) }
    var sttLangDraft by remember { mutableStateOf(orbCfg.sttLanguage) }
    var elTestStatus by remember { mutableStateOf<String?>(null) }
    var elTesting by remember { mutableStateOf(false) }
    var hindsightTokenDraft by remember { mutableStateOf(orbCfg.hindsightToken) }
    val sheetScope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = OrbSurface,
        contentColor = OrbFgStrong
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text("Scribe Settings", style = MaterialTheme.typography.titleMedium, color = OrbFgStrong)
            val willUseElevenLabs = sttProviderDraft != OrbRouterConfig.STT_LOCAL && elevenLabsKeyDraft.isNotBlank()
            Text(
                text = if (willUseElevenLabs) {
                    "Active STT: ElevenLabs Scribe v2 Realtime + Batch Diarize (auto-reconnect)"
                } else if (sttProviderDraft == OrbRouterConfig.STT_LOCAL) {
                    "Active STT: Local NPU Only (offline)"
                } else {
                    "Active STT: Local fallback (add ElevenLabs API key below)"
                },
                style = MaterialTheme.typography.labelSmall,
                color = if (willUseElevenLabs) OrbGreen else OrbAmber
            )
            Text(
                text = "TRANSCRIPTION ENGINE (STT)",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                val sttModes = listOf(
                    OrbRouterConfig.STT_AUTO to "Auto\nEL → Local",
                    OrbRouterConfig.STT_ELEVENLABS to "ElevenLabs\nScribe v2",
                    OrbRouterConfig.STT_LOCAL to "Local NPU\nOffline"
                )
                sttModes.forEach { (id, label) ->
                    val selected = sttProviderDraft == id
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (selected) OrbGreen.copy(alpha = 0.16f) else OrbBg)
                            .border(1.dp, if (selected) OrbGreen else OrbBorder, RoundedCornerShape(8.dp))
                            .clickable { sttProviderDraft = id }
                            .padding(vertical = 8.dp, horizontal = 4.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = label,
                            style = MaterialTheme.typography.labelSmall,
                            color = if (selected) OrbGreen else OrbFgMuted,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center
                        )
                    }
                }
            }
            Text(
                text = "SPEECH LANGUAGE (LIKE PALOMA)",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                OrbRouterConfig.STT_LANGUAGES.forEach { (code, shortLabel) ->
                    val selected = sttLangDraft.equals(code, ignoreCase = true)
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (selected) OrbBlue.copy(alpha = 0.22f) else OrbBg)
                            .border(1.dp, if (selected) OrbBlue else OrbBorder, RoundedCornerShape(8.dp))
                            .clickable { sttLangDraft = code }
                            .padding(vertical = 7.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = shortLabel,
                            style = MaterialTheme.typography.labelSmall,
                            color = if (selected) OrbBlue else OrbFgMuted
                        )
                    }
                }
            }
            OutlinedTextField(
                value = elevenLabsKeyDraft,
                onValueChange = {
                    elevenLabsKeyDraft = it
                    elTestStatus = null
                },
                label = { Text("ElevenLabs API Key (scribe_v2)") },
                visualTransformation = PasswordVisualTransformation(),
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = elTestStatus ?: if (elevenLabsKeyDraft.isNotBlank()) "Key set (${elevenLabsKeyDraft.trim().take(6)}…)" else "No ElevenLabs key",
                    style = MaterialTheme.typography.labelSmall,
                    color = when {
                        elTestStatus?.startsWith("Connected") == true -> OrbGreen
                        elTestStatus != null -> OrbRed
                        elevenLabsKeyDraft.isNotBlank() -> OrbFgMuted
                        else -> OrbFgSubtle
                    },
                    modifier = Modifier.weight(1f)
                )
                Surface(
                    color = OrbBg,
                    shape = RoundedCornerShape(8.dp),
                    border = BorderStroke(1.dp, OrbBorder),
                    modifier = Modifier.clickable(enabled = !elTesting && elevenLabsKeyDraft.isNotBlank()) {
                        elTesting = true
                        elTestStatus = "Testing…"
                        sheetScope.launch {
                            val res = withContext(Dispatchers.IO) {
                                ElevenLabsScribeClient.testConnection(elevenLabsKeyDraft)
                            }
                            elTesting = false
                            elTestStatus = res.fold(
                                onSuccess = { it },
                                onFailure = { "Error: ${it.message}" }
                            )
                        }
                    }
                ) {
                    Text(
                        text = if (elTesting) "Testing…" else "Test Key",
                        style = MaterialTheme.typography.labelSmall,
                        color = OrbFgStrong,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                    )
                }
            }
            HorizontalDivider(color = OrbBorder)
            Text(
                text = "Hardware: ${npuStatus.badgeLabel} (ShMem 12ms) · WeSpeaker ResNet293-LM · Warm Pool",
                style = MaterialTheme.typography.labelSmall,
                color = if (npuStatus.isReady) OrbGreen else OrbFgMuted
            )
            Text(
                text = "LOCAL FALLBACK ENGINE (OFFLINE / NPU)",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                val rows = listOf(
                    listOf(
                        LocalAsrEngine.AsrModel.PARAKEET_NPU.id to "Parakeet 0.6B NPU\n70ms · V79 NPU",
                        LocalAsrEngine.AsrModel.QWEN3_0_6B.id to "Qwen3 0.6B\n30+ Auto-Lang"
                    ),
                    listOf(
                        LocalAsrEngine.AsrModel.COHERE_2B.id to "Cohere 2B\nFast Live · Noisy",
                        LocalAsrEngine.AsrModel.QWEN3_1_7B_LORA.id to "Qwen3 1.7B Local\n4.4% WER · IQ4_XS"
                    )
                )
                rows.forEach { pair ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        pair.forEach { (id, label) ->
                            val selected = localAsrDraft == id
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (selected) OrbGreen.copy(alpha = 0.16f) else OrbBg)
                                    .border(1.dp, if (selected) OrbGreen else OrbBorder, RoundedCornerShape(8.dp))
                                    .clickable { localAsrDraft = id }
                                    .padding(vertical = 8.dp, horizontal = 4.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = label,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = if (selected) OrbGreen else OrbFgMuted,
                                    textAlign = androidx.compose.ui.text.style.TextAlign.Center
                                )
                            }
                        }
                    }
                }
            }
            HorizontalDivider(color = OrbBorder)

            Text(
                text = "KNOWN VOICES (${knownVoices.size} SAVED 256-D SIGNATURES)",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            if (knownVoices.isEmpty()) {
                Text(
                    text = "Tap any colored speaker pill while recording to save their voice signature.",
                    style = MaterialTheme.typography.bodySmall,
                    color = OrbFgMuted
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    knownVoices.forEachIndexed { idx, vp ->
                        val c = speakerColors[idx % speakerColors.size]
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .background(OrbBg)
                                .border(1.dp, OrbBorder, RoundedCornerShape(8.dp))
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Box(modifier = Modifier.size(8.dp).clip(CircleShape).background(c))
                                Text(vp.name, style = MaterialTheme.typography.labelLarge, color = OrbFgStrong)
                                Text(
                                    "${vp.embedding.size}D · w=${vp.sampleWeight.toInt()}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = OrbFgSubtle
                                )
                            }
                            Icon(
                                imageVector = Icons.Rounded.DeleteOutline,
                                contentDescription = "Delete voiceprint",
                                tint = OrbRed,
                                modifier = Modifier
                                    .size(18.dp)
                                    .clickable { onDeleteVoice(vp.name) }
                            )
                        }
                    }
                }
            }
            HorizontalDivider(color = OrbBorder)

            Text(
                text = "ORB ROUTER LLM POLISH & QUORUM",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            OutlinedTextField(
                value = orbUrlDraft,
                onValueChange = { orbUrlDraft = it },
                label = { Text("Orb Router Base URL") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = orbKeyDraft,
                onValueChange = { orbKeyDraft = it },
                label = { Text("Orb Router API Key") },
                visualTransformation = PasswordVisualTransformation(),
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = fastModelDraft,
                onValueChange = { fastModelDraft = it },
                label = { Text("Live & Summary Model (A + B)") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = deepModelDraft,
                onValueChange = { deepModelDraft = it },
                label = { Text("Deep Audio / Quorum Model (C)") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("Live rolling autocorrect while recording", style = MaterialTheme.typography.bodySmall, color = OrbFgStrong)
                Switch(checked = livePolishDraft, onCheckedChange = { livePolishDraft = it })
            }

            HorizontalDivider(color = OrbBorder)
            Text(
                text = "DGX SPARK LOCAL MESH",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            OutlinedTextField(
                value = asrDraft,
                onValueChange = { asrDraft = it },
                label = { Text("DGX Spark ASR Endpoint") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = memDraft,
                onValueChange = { memDraft = it },
                label = { Text("DGX Spark Memory Ingest URL") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            HorizontalDivider(color = OrbBorder)
            Text(
                text = "HINDSIGHT MEMORY SYNC",
                fontSize = 11.sp,
                letterSpacing = 0.8.sp,
                color = OrbFgSubtle
            )
            OutlinedTextField(
                value = hindsightTokenDraft,
                onValueChange = { hindsightTokenDraft = it },
                label = { Text("Hindsight API Token") },
                visualTransformation = PasswordVisualTransformation(),
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Button(
                onClick = {
                    onSave(
                        asrDraft,
                        memDraft,
                        OrbRouterConfig(
                            baseUrl = orbUrlDraft,
                            apiKey = orbKeyDraft,
                            fastModel = fastModelDraft,
                            deepAudioModel = deepModelDraft,
                            livePolishEnabled = livePolishDraft,
                            autoTranslateTarget = autoTranslateDraft,
                            translateLangA = orbCfg.translateLangA,
                            translateLangB = orbCfg.translateLangB,
                            localAsrModel = localAsrDraft,
                            hindsightToken = hindsightTokenDraft,
                            elevenLabsApiKey = elevenLabsKeyDraft,
                            sttProvider = sttProviderDraft,
                            sttLanguage = sttLangDraft
                        )
                    )
                },
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.buttonColors(containerColor = OrbFgStrong, contentColor = OrbBg),
                modifier = Modifier.fillMaxWidth().height(44.dp)
            ) {
                Text("Save Settings", style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

@Composable
private fun ActionPill(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    tint: androidx.compose.ui.graphics.Color,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        color = OrbBg,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(1.dp, OrbBorder),
        modifier = modifier.height(40.dp).clip(RoundedCornerShape(10.dp)).clickable(onClick = onClick)
    ) {
        Row(
            modifier = Modifier.fillMaxSize().padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center
        ) {
            Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(15.dp))
            Spacer(modifier = Modifier.width(5.dp))
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                color = OrbFgStrong,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
