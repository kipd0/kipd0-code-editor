package dev.kipd0.workbench

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.util.AtomicFile
import android.os.Bundle
import android.graphics.Color
import android.util.Base64
import android.webkit.*
import com.jcraft.jsch.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var web: WebView
    private lateinit var rootLayout: android.widget.LinearLayout
    private var previewPane: android.widget.LinearLayout? = null
    private var previewView: WebView? = null
    private var previewSplit = false
    private var chrome = Color.rgb(32, 35, 43)
    private var primary = Color.rgb(224, 229, 240)
    @Volatile private var activityClosing = false
    @Volatile private var previewBuffers: Map<String,String> = emptyMap()
    private val backend = TermuxBackend()
    private val shells = ConcurrentHashMap<String, ChannelShell>()
    private val lock = Any()
    private val fileWorker = Executors.newSingleThreadExecutor()
    private val terminalWorker = Executors.newSingleThreadExecutor()
    private val journalWorker = Executors.newSingleThreadExecutor()
    private val outputWindows = ConcurrentHashMap<String, Semaphore>()
    private var transfer: Pair<String, String>? = null

    private fun journal(key: String): AtomicFile {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(key.toByteArray()).joinToString("") { "%02x".format(it) }
        return AtomicFile(java.io.File(filesDir, "journal/$digest.json"))
    }

    private fun checkpoint(key: String, value: String): Boolean {
        require(value.length <= 26 * 1024 * 1024) { "Recovery record exceeds size limit." }
        val file = journal(key)
        if (value.isEmpty()) file.delete()
        else {
            val output = file.startWrite()
            try {
                output.write(value.toByteArray())
                file.finishWrite(output)
            } catch (e: Exception) {
                file.failWrite(output)
                throw e
            }
        }
        return true
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.statusBarColor = Color.rgb(32,35,43)
        window.navigationBarColor = Color.rgb(32,35,43)
        web = WebView(this)
        web.setBackgroundColor(Color.rgb(21,23,28))
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
        }
        web.webViewClient = object : WebViewClient() {
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                rootLayout.removeView(view)
                recreate()
                return true
            }
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (request.url.scheme == "file" && request.url.path?.startsWith("/android_asset/") == true) return null
                return WebResourceResponse("text/plain","UTF-8",ByteArrayInputStream(ByteArray(0)))
            }
        }
        web.webChromeClient = WebChromeClient()
        web.addJavascriptInterface(Bridge(), "Native")
        rootLayout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            addView(web,android.widget.LinearLayout.LayoutParams(-1,-1))
        }
        setContentView(rootLayout)
        transfer = state?.getString("operation")?.let { it to state.getString("transferPath").orEmpty() }
        web.setOnDragListener { _, event ->
            if (event.action == android.view.DragEvent.ACTION_DRAG_STARTED) {
                return@setOnDragListener event.clipDescription?.hasMimeType("text/uri-list") == true
            }
            if (event.action == android.view.DragEvent.ACTION_DROP) {
                val data = event.clipData ?: return@setOnDragListener false
                val uris = (0 until data.itemCount).mapNotNull { data.getItemAt(it).uri }
                    .filter { it.scheme == "content" }
                if (uris.isEmpty()) return@setOnDragListener false
                val permissions = requestDragAndDropPermissions(event)
                fileWorker.execute {
                    try { runTransfer("importFile", dropProject, uris) }
                    finally { permissions?.release() }
                }
            }
            true
        }
        web.loadUrl("file:///android_asset/workbench.html")
    }

    @Volatile private var dropProject = ""

    override fun onSaveInstanceState(outState: Bundle) {
        transfer?.let { (operation, path) ->
            outState.putString("operation", operation)
            outState.putString("transferPath", path)
        }
        super.onSaveInstanceState(outState)
    }

    @Deprecated("SAF activity result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 40) return
        val (operation, path) = transfer ?: return
        transfer = null
        if (resultCode != RESULT_OK || data == null) return
        val clip = data.clipData
        val uris = if (clip == null) listOfNotNull(data.data)
            else (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        fileWorker.execute { runTransfer(operation, path, uris) }
    }

    private fun runTransfer(operation: String, path: String, uris: List<Uri>) {
        try {
            require(uris.isNotEmpty() && uris.all { it.scheme == "content" }) { "Choose documents from Android Storage." }
            val store = DocumentTransfer(contentResolver, backend)
            synchronized(lock) {
                when (operation) {
                    "importFolder" -> store.importTree(uris.single(), path)
                    "importFile" -> {
                        require(path.isNotEmpty()) { "Open a project before importing files." }
                        uris.forEach { store.importFile(it, path) }
                    }
                    "export" -> store.export(path, uris.single())
                }
            }
            emit("transferDone", "", if (operation == "export") "Export complete" else "Import complete")
        } catch (e: Exception) {
            emit("transferError", "", e.message ?: "Storage transfer failed.")
        }
    }

    private fun emit(event: String, id: String, data: String) {
        runOnUiThread {
            if (!isDestroyed) web.evaluateJavascript("window.receive?.(" + JSONObject.quote(event) + "," + JSONObject.quote(id) + "," + JSONObject.quote(data) + ")", null)
        }
    }
    private fun result(block: () -> Any?): String = try {
        JSONObject().put("ok",true).put("value",block() ?: JSONObject.NULL).toString()
    } catch (e: Exception) { JSONObject().put("ok",false).put("error",e.message ?: e.javaClass.simpleName).toString() }

    inner class Bridge {
        @JavascriptInterface fun request(id: String, method: String, json: String) {
            val worker = when (method) {
                "send", "resize", "closeShell" -> terminalWorker
                "checkpoint", "journal" -> journalWorker
                else -> fileWorker
            }
            if (activityClosing) return
            worker.execute {
                if (activityClosing && method != "checkpoint") return@execute
                val response = try {
                    val a = JSONArray(json)
                    fun str(i: Int) = a.getString(i)
                    when (method) {
                        "connect" -> connect(str(0), str(1), str(2))
                        "list" -> list(str(0))
                        "read" -> read(str(0))
                        "save" -> save(str(0), str(1), str(2))
                        "create" -> create(str(0), a.getBoolean(1))
                        "rename" -> rename(str(0), str(1))
                        "copy" -> copy(str(0), str(1))
                        "trash" -> result { synchronized(lock) { backend.trash(str(0)) } }
                        "trashItems" -> result { synchronized(lock) { backend.trashItems() } }
                        "restoreTrash" -> result { synchronized(lock) { backend.restoreTrash(str(0)) } }
                        "deleteTrash" -> deleteTrash(str(0))
                        "shell" -> shell(str(0), str(1), a.getInt(2), a.getInt(3))
                        "send" -> send(str(0), str(1))
                        "resize" -> result { resize(str(0), a.getInt(1), a.getInt(2)) }
                        "closeShell" -> result { closeShell(str(0)) }
                        "preview" -> preview(str(0), str(1))
                        "checkpoint" -> result { checkpoint(str(0), str(1)) }
                        "journal" -> result {
                            try { journal(str(0)).readFully().toString(Charsets.UTF_8) }
                            catch (_: java.io.FileNotFoundException) { "" }
                        }
                        else -> error("Unknown workbench operation")
                    }
                } catch (e: Exception) { result { throw e } }
                emit("result", id, response)
            }
        }

        @JavascriptInterface fun setChrome(background: String, foreground: String, light: Boolean) = runOnUiThread {
            chrome = Color.parseColor(background)
            primary = Color.parseColor(foreground)
            window.statusBarColor = chrome
            window.navigationBarColor = chrome
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility =
                if (light) android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0
        }

        @JavascriptInterface fun setDropProject(path: String) { dropProject = path }

        @JavascriptInterface fun acknowledgeOutput(id: String) {
            outputWindows[id]?.release()
        }

        @JavascriptInterface fun pick(operation: String, path: String) = runOnUiThread {
            if (transfer != null || isDestroyed) return@runOnUiThread
            val picker = when (operation) {
                "importFile" -> Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
                    .addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                "importFolder", "export" -> Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                else -> return@runOnUiThread
            }
            transfer = operation to path
            try { startActivityForResult(picker, 40) }
            catch (e: Exception) { transfer = null; emit("transferError", "", e.message.orEmpty()) }
        }

        private fun connect(user: String, password: String, hostKey: String): String = result {
            synchronized(lock) { shells.values.forEach { it.disconnect() }; shells.clear(); backend.connect(user,password,hostKey) }
        }
        private fun list(path: String): String = result { synchronized(lock) { backend.list(path) } }
        private fun read(path: String): String = result { synchronized(lock) { backend.read(path) } }
        private fun save(path: String, content: String, expected: String): String = result { synchronized(lock) { backend.save(path,content,expected) } }
        private fun create(path: String, directory: Boolean): String = result { synchronized(lock) { backend.create(path,directory) } }
        private fun rename(from: String,to: String): String = result { synchronized(lock) { backend.rename(from,to) } }
        private fun copy(from: String,to: String): String = result { synchronized(lock) { backend.copy(from,to) } }
        private fun deleteTrash(path: String): String = result { synchronized(lock) { backend.deleteTrash(path) } }
        private fun shell(id: String, path: String, cols: Int, rows: Int): String = result {
            val (channel, workingDir) = synchronized(lock) { backend.shell(cols,rows) to backend.quotePath(path) }
            try {
                val input = channel.inputStream
                val output = channel.outputStream
                channel.connect(10000)
                val old = shells.put(id,channel); old?.disconnect()
                output.write(("cd -- " + workingDir + "\n").toByteArray()); output.flush()
                val window = Semaphore(8)
                outputWindows[id] = window
                thread(name="termux-pty-$id",isDaemon=true) {
                    try {
                        val bytes = ByteArray(8192)
                        while (shells[id] === channel) {
                            if (!window.tryAcquire(1, TimeUnit.SECONDS)) continue
                            val n = input.read(bytes)
                            if (n < 0) break
                            emit("data",id,Base64.encodeToString(bytes,0,n,Base64.NO_WRAP))
                        }
                    } catch (_: Exception) {} finally {
                        outputWindows.remove(id, window)
                        channel.disconnect()
                        if (shells.remove(id,channel)) emit("exit",id,"")
                    }
                }
                true
            } catch (e: Exception) { channel.disconnect(); throw e }
        }
        private fun send(id: String, data: String): String = result {
            val channel = shells[id] ?: error("Terminal disconnected")
            synchronized(channel) { val out = channel.outputStream; out.write(data.toByteArray(Charsets.UTF_8)); out.flush() }; true
        }
        private fun resize(id: String, cols: Int, rows: Int) {
            shells[id]?.setPtySize(cols.coerceIn(2,500),rows.coerceIn(2,300),0,0)
        }
        private fun closeShell(id: String) { shells.remove(id)?.disconnect() }
        private fun preview(path: String,buffers: String): String = result {
            synchronized(lock) { backend.checkPreview(path) }
            previewBuffers = decodeBuffers(buffers)
            runOnUiThread { if (!isDestroyed) showPreview(path) }; true
        }
        @JavascriptInterface fun updatePreview(buffers: String) {
            try {
                val updated = decodeBuffers(buffers)
                if (previewBuffers == updated) return
                previewBuffers = updated
                runOnUiThread { previewView?.reload() }
            } catch (_: Exception) {}
        }
        @JavascriptInterface fun dismissPreview() = runOnUiThread { closePreview() }
        @JavascriptInterface fun copyText(text:String) { runOnUiThread {
            (getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager).setPrimaryClip(android.content.ClipData.newPlainText("kipd0",text))
        } }
        @JavascriptInterface fun pasteTerminal(id:String) { runOnUiThread {
            val clip=(getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager).primaryClip
            val text=if(clip!=null && clip.itemCount>0) clip.getItemAt(0).text?.toString().orEmpty() else ""
            emit("paste",id,text)
        } }
    }

    private fun decodeBuffers(json:String):Map<String,String> {
        require(json.length<=12*1024*1024)
        val obj=JSONObject(json)
        return obj.keys().asSequence().associateWith { obj.getString(it) }
    }
    private fun previewPath(url: Uri, project: String): String? {
        if (url.scheme != "https" || url.host != "preview.invalid" || url.port != -1 || url.userInfo != null) return null
        val segments = url.pathSegments
        if (segments.firstOrNull() != project || segments.any { !isProjectComponent(it) || it.startsWith('.') }) return null
        return (if (url.encodedPath?.endsWith("/") == true) segments + "index.html" else segments)
            .takeIf { it.size > 1 }?.joinToString("/")
    }

    private fun closePreview() {
        val pane=previewPane ?: return
        rootLayout.removeView(pane)
        previewView?.stopLoading();previewView?.destroy()
        previewView=null;previewPane=null;previewBuffers=emptyMap()
        web.visibility=android.view.View.VISIBLE
        rootLayout.orientation=android.widget.LinearLayout.VERTICAL
        web.layoutParams=android.widget.LinearLayout.LayoutParams(-1,-1)
    }
    private fun layoutPreview() {
        val pane=previewPane ?: return
        val wide=resources.configuration.screenWidthDp>=700
        rootLayout.orientation=if(previewSplit&&wide)android.widget.LinearLayout.HORIZONTAL else android.widget.LinearLayout.VERTICAL
        web.visibility=if(previewSplit)android.view.View.VISIBLE else android.view.View.GONE
        if(previewSplit&&wide) {
            web.layoutParams=android.widget.LinearLayout.LayoutParams(0,-1,1f)
            pane.layoutParams=android.widget.LinearLayout.LayoutParams(0,-1,1f)
        } else {
            web.layoutParams=android.widget.LinearLayout.LayoutParams(-1,0,1f)
            pane.layoutParams=android.widget.LinearLayout.LayoutParams(-1,0,if(previewSplit)1f else 2f)
        }
    }
    private fun showPreview(path: String) {
        val snapshot=previewBuffers
        closePreview()
        previewBuffers=snapshot
        val project = path.substringBefore("/")
        val preview = WebView(this)
        val pane=android.widget.LinearLayout(this).apply { orientation=android.widget.LinearLayout.VERTICAL }
        val toolbar=android.widget.HorizontalScrollView(this)
        val actions=android.widget.LinearLayout(this).apply {
            setBackgroundColor(chrome)
            gravity = android.view.Gravity.CENTER_VERTICAL
        }
        val console=android.widget.TextView(this).apply {
            setTextIsSelectable(true)
            setBackgroundColor(chrome)
            setTextColor(primary)
            typeface = android.graphics.Typeface.MONOSPACE
            setPadding(12,8,12,8)
        }
        val scroll=android.widget.ScrollView(this).apply { addView(console); visibility=android.view.View.GONE }
        val logs=ArrayDeque<String>()
        preview.settings.javaScriptEnabled = true
        preview.settings.allowFileAccess = false
        preview.settings.allowContentAccess = false
        preview.settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        preview.settings.javaScriptCanOpenWindowsAutomatically = false
        preview.settings.setSupportMultipleWindows(false)
        preview.settings.domStorageEnabled = false
        CookieManager.getInstance().setAcceptThirdPartyCookies(preview, false)
        preview.webChromeClient=object:WebChromeClient() {
            override fun onConsoleMessage(message:ConsoleMessage):Boolean {
                logs.addLast(message.messageLevel().name+": "+message.message().take(2000)+" ("+message.lineNumber()+")")
                while(logs.size>200)logs.removeFirst()
                console.text=logs.joinToString("\n")
                scroll.post { scroll.fullScroll(android.view.View.FOCUS_DOWN) }
                return true
            }
        }
        preview.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, req: WebResourceRequest): Boolean =
                previewPath(req.url, project) == null
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                closePreview()
                return true
            }
            override fun shouldInterceptRequest(view: WebView, req: WebResourceRequest): WebResourceResponse {
                val url = req.url
                try {
                    require(req.method == "GET")
                    val target = previewPath(url, project) ?: error("Invalid preview resource")
                    val bytes = previewBuffers[target]?.toByteArray(Charsets.UTF_8) ?: synchronized(lock) { backend.bytes(target,8*1024*1024) }
                    val extension = target.substringAfterLast('.', "").lowercase()
                    val mime = when (extension) {
                        "js", "mjs" -> "text/javascript"
                        "svg" -> "image/svg+xml"
                        "wasm" -> "application/wasm"
                        else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"
                    }
                    val headers = mapOf(
                        "Cache-Control" to "no-store",
                        "X-Content-Type-Options" to "nosniff",
                        "Content-Security-Policy" to
                            "default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' blob:; " +
                            "style-src 'self' 'unsafe-inline'; worker-src 'none'; form-action 'none'; " +
                            "object-src 'none'; base-uri 'self'"
                    )
                    return WebResourceResponse(mime,
                        if (mime.startsWith("text/") || mime.contains("javascript") || mime.contains("json")) "UTF-8" else null,
                        200, "OK", headers, ByteArrayInputStream(bytes))
                } catch (_: Exception) {
                    return WebResourceResponse("text/plain","UTF-8",404,"Not found",emptyMap(),ByteArrayInputStream("Not found".toByteArray()))
                }
            }
        }
        fun action(title: String, fn: () -> Unit) = android.widget.TextView(this).apply {
            text = title
            setTextColor(primary)
            textSize = 14f
            minHeight = (44 * resources.displayMetrics.density).toInt()
            val padding = (12 * resources.displayMetrics.density).toInt()
            setPadding(padding, 0, padding, 0)
            gravity = android.view.Gravity.CENTER
            isFocusable = true
            setOnClickListener { fn() }
            accessibilityDelegate = object : android.view.View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(view: android.view.View, info: android.view.accessibility.AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(view, info)
                    info.className = android.widget.Button::class.java.name
                }
            }
        }
        actions.addView(action("Close") { closePreview() })
        actions.addView(action("Refresh") { preview.reload() })
        actions.addView(action("Split / Fullscreen") { previewSplit=!previewSplit;layoutPreview() })
        actions.addView(action("Console") { scroll.visibility=if(scroll.visibility==android.view.View.GONE)android.view.View.VISIBLE else android.view.View.GONE })
        actions.addView(action("Clear logs") { logs.clear();console.text="" })
        toolbar.addView(actions);pane.addView(toolbar)
        pane.addView(preview,android.widget.LinearLayout.LayoutParams(-1,0,1f))
        pane.addView(scroll,android.widget.LinearLayout.LayoutParams(-1,180))
        previewView=preview;previewPane=pane;previewSplit=resources.configuration.screenWidthDp>=700
        rootLayout.addView(pane);layoutPreview()
        preview.loadUrl("https://preview.invalid/" + path.split("/").joinToString("/") { android.net.Uri.encode(it) })
    }
    override fun onPause() {
        emit("pause", "", "")
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (::web.isInitialized) emit("resume", "", "")
    }

    override fun onConfigurationChanged(newConfig:android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        layoutPreview()
    }
    @Deprecated("Legacy back button handling")
    override fun onBackPressed() {
        if(previewPane!=null)closePreview() else super.onBackPressed()
    }

    override fun onDestroy() {
        activityClosing = true
        closePreview()
        terminalWorker.shutdownNow()
        fileWorker.execute {
            shells.values.forEach { it.disconnect() }
            shells.clear()
            synchronized(lock) { backend.close() }
        }
        fileWorker.shutdown()
        journalWorker.shutdown()
        web.removeJavascriptInterface("Native"); web.destroy()
        super.onDestroy()
    }
}

internal class TermuxBackend {
    private var session: Session? = null
    private var sftp: ChannelSftp? = null
    private var root = ""
    fun close() { sftp?.disconnect(); session?.disconnect(); sftp=null; session=null }
    fun connect(user: String,password: String,hostKey: String): String {
        close()
        require(user.matches(Regex("[A-Za-z0-9_]+"))) { "Enter the result of whoami in Termux." }
        val parts = hostKey.trim().split(Regex("\\s+"))
        require(parts.size >= 2 && parts[0] in setOf("ecdsa-sha2-nistp256", "ssh-ed25519")) { "Paste the Termux ECDSA or Ed25519 host public key." }
        val jsch = JSch()
        jsch.setKnownHosts(ByteArrayInputStream(("[127.0.0.1]:8022 " + parts[0] + " " + parts[1] + "\n").toByteArray()))
        val connection = jsch.getSession(user,"127.0.0.1",8022)
        connection.setConfig("StrictHostKeyChecking","yes")
        connection.setConfig("server_host_key",parts[0])
        connection.setConfig("PreferredAuthentications","password,keyboard-interactive")
        connection.setPassword(password)
        connection.serverAliveInterval = 15000
        connection.serverAliveCountMax = 3
        connection.timeout = 30000
        try {
            connection.connect(10000)
            session=connection
            val channel = connection.openChannel("sftp") as ChannelSftp
            channel.connect(10000)
            sftp=channel
            root=channel.home.trimEnd('/') + "/Projects"
            try { channel.mkdir(root) } catch (e: SftpException) { if (!channel.lstat(root).isDir) throw e }
            require(!channel.lstat(root).isLink) { "Projects must not be a symbolic link." }
            return root
        } catch(e: Exception) { close(); connection.disconnect(); throw e }
    }
    private fun channel() = sftp?.takeIf { it.isConnected } ?: error("Connect to Termux first.")
    private fun absolute(path: String, missingLeaf: Boolean = false): String {
        val c = channel()
        require(c.lstat(root).let { it.isDir && !it.isLink }) { "Projects root is unavailable." }
        if (path.isEmpty()) return root
        val parts = path.split('/')
        require(parts.all(::isProjectComponent)) { "Invalid path" }
        var result = root
        for ((index,part) in parts.withIndex()) {
            result += "/" + part
            try { require(!c.lstat(result).isLink) { "Symbolic links cannot be opened." } }
            catch(e: SftpException) { if (!(missingLeaf && index == parts.lastIndex && e.id == ChannelSftp.SSH_FX_NO_SUCH_FILE)) throw e }
        }
        return result
    }
    fun list(path: String): JSONArray {
        val items=channel().ls(absolute(path)).filterIsInstance<ChannelSftp.LsEntry>()
        return JSONArray().apply { items.filter { isProjectComponent(it.filename) && (it.attrs.isDir || it.attrs.isReg) }.sortedWith(compareBy<ChannelSftp.LsEntry>({ !it.attrs.isDir },{ it.filename.lowercase() })).forEach {
            put(JSONObject().put("name",it.filename).put("folder",it.attrs.isDir))
        } }
    }
    fun bytes(path: String, limit: Int): ByteArray {
        val location=absolute(path); val c=channel()
        val attributes = c.lstat(location)
        require(attributes.isReg) { "Only regular files can be read." }
        require(attributes.size <= limit) { "File exceeds size limit." }
        return c.get(location).use { input ->
            val output=ByteArrayOutputStream()
            val buffer=ByteArray(8192)
            while (true) { val n=input.read(buffer); if(n<0) break; require(output.size()+n<=limit) { "File exceeds size limit." }; output.write(buffer,0,n) }
            output.toByteArray()
        }
    }
    fun checkPreview(path: String) {
        val attributes = channel().lstat(absolute(path))
        require(attributes.isReg && attributes.size <= 8 * 1024 * 1024) { "Preview requires a regular file of up to 8 MiB." }
    }

    fun read(path: String): String {
        val bytes=bytes(path,2*1024*1024)
        require(!bytes.contains(0.toByte())) { "Binary files cannot be edited." }
        return Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    }
    fun save(path: String, content: String, expected: String): Boolean {
        val data=content.toByteArray()
        require(data.size<=2*1024*1024) { "File exceeds size limit." }
        require(read(path)==expected) { "File changed on disk. Your edits are retained." }
        val c=channel(); val target=absolute(path)
        val temporary=target.substringBeforeLast('/')+"/.kipd0-"+java.util.UUID.randomUUID()
        try {
            c.put(ByteArrayInputStream(data),temporary)
            require(read(path)==expected) { "File changed on disk. Your edits are retained." }
            c.chmod(c.stat(target).permissions and 511,temporary)
            c.rename(temporary,target)
        } finally { try { c.rm(temporary) } catch (_: Exception) {} }
        return true
    }
    fun create(path: String, directory: Boolean): Boolean {
        require(path.isNotEmpty())
        val target=absolute(path,true); val c=channel()
        try { c.lstat(target); error("Already exists.") } catch(e:SftpException) { if(e.id!=ChannelSftp.SSH_FX_NO_SUCH_FILE) throw e }
        if(directory) c.mkdir(target) else c.put(ByteArrayInputStream(ByteArray(0)),target)
        return true
    }
    fun rename(from: String,to: String): Boolean {
        require(from.isNotEmpty() && to.isNotEmpty())
        val c=channel(); val destination=absolute(to,true)
        try { c.lstat(destination); error("Destination exists.") } catch(e:SftpException) { if(e.id!=ChannelSftp.SSH_FX_NO_SUCH_FILE) throw e }
        c.rename(absolute(from),destination); return true
    }
    fun copy(from: String,to: String): Boolean {
        require(from.isNotEmpty() && to.isNotEmpty() && from != to && !to.startsWith(from+"/"))
        val c=channel()
        val source=absolute(from); val dest=absolute(to,true)
        val temporary = dest.substringBeforeLast('/') + "/.kipd0-import-" + java.util.UUID.randomUUID()
        try { c.lstat(dest); error("Destination exists.") } catch(e:SftpException) { if(e.id!=ChannelSftp.SSH_FX_NO_SUCH_FILE) throw e }
        fun copyEntry(a:String,b:String) {
            val attrs=c.lstat(a)
            require(attrs.isDir || attrs.isReg) { "Only regular files and directories can be copied." }
            if(attrs.isDir) {
                c.mkdir(b)
                for(item in c.ls(a).filterIsInstance<ChannelSftp.LsEntry>()) {
                    if(item.filename=="." || item.filename=="..") continue
                    require(item.filename.none { ch -> ch in "\\*?[]" || ch == '\u0000' }) { "Unsupported filename." }
                    copyEntry(a+"/"+item.filename,b+"/"+item.filename)
                }
            } else {
                // Use a separate channel for reading, since JSch SFTP is not reentrant.
                val reader=session!!.openChannel("sftp") as ChannelSftp
                try { reader.connect(10000); reader.get(a).use { c.put(it,b) } } finally { reader.disconnect() }
            }
            c.chmod(attrs.permissions and 511,b)
        }
        try {
            copyEntry(source, temporary)
            rename(temporary.removePrefix("$root/"), to)
        } finally {
            cleanupTransfer(temporary.removePrefix("$root/"))
        }
        return true
    }
    fun upload(path: String, input: java.io.InputStream) {
        channel().put(input, absolute(path, true))
    }

    fun download(path: String, output: java.io.OutputStream) {
        val location = absolute(path)
        val channel = channel()
        require(channel.lstat(location).isReg) { "Only regular files can be exported." }
        channel.get(location, output)
    }

    fun cleanupTransfer(path: String) {
        require(path.substringAfterLast('/').startsWith(".kipd0-import-"))
        try { removeEntry(absolute(path)) } catch (_: SftpException) {}
    }

    private fun trashFolder() {
        try { create(".kipd0-trash", true) }
        catch (e: IllegalStateException) { require(channel().lstat(absolute(".kipd0-trash")).isDir) }
    }

    fun trash(path: String): Boolean {
        require(!path.startsWith(".kipd0-trash") && path.isNotEmpty())
        trashFolder()
        val entry = ".kipd0-trash/" + java.util.UUID.randomUUID()
        create(entry, true)
        val metadata = JSONObject().put("path", path).put("at", System.currentTimeMillis())
        try {
            channel().put(ByteArrayInputStream(metadata.toString().toByteArray()), absolute("$entry/metadata.json", true))
            rename(path, "$entry/item")
        } catch (e: Exception) {
            try { deleteTrash(entry) } catch (_: Exception) {}
            throw e
        }
        return true
    }

    fun trashItems(): JSONArray {
        trashFolder()
        val entries = list(".kipd0-trash")
        return JSONArray().apply {
            for (i in 0 until entries.length()) {
                val entry = ".kipd0-trash/" + entries.getJSONObject(i).getString("name")
                try {
                    absolute("$entry/item")
                    put(JSONObject(read("$entry/metadata.json")).put("dest", entry))
                } catch (_: SftpException) {
                    // Interrupted moves and legacy trash entries have no complete record.
                } catch (_: org.json.JSONException) {}
            }
        }
    }

    fun restoreTrash(entry: String): Boolean {
        require(entry.startsWith(".kipd0-trash/") && entry.count { it == '/' } == 1)
        val path = JSONObject(read("$entry/metadata.json")).getString("path")
        require(path.isNotEmpty() && !path.startsWith(".kipd0-trash"))
        rename("$entry/item", path)
        deleteTrash(entry)
        return true
    }

    fun deleteTrash(path:String):Boolean {
        require(path.startsWith(".kipd0-trash/") && path.count { it=='/' }==1)
        removeEntry(absolute(path)); return true
    }

    private fun removeEntry(path: String) {
        val c = channel()
        val attrs = c.lstat(path)
        if (!attrs.isDir || attrs.isLink) {
            c.rm(path)
            return
        }
        for (item in c.ls(path).filterIsInstance<ChannelSftp.LsEntry>()) {
            if (item.filename == "." || item.filename == "..") continue
            require(isProjectComponent(item.filename)) { "Unsupported filename." }
            removeEntry("$path/${item.filename}")
        }
        c.rmdir(path)
    }
    fun quotePath(path: String): String = "'" + absolute(path).replace("'","'\\''") + "'"
    fun shell(cols:Int,rows:Int): ChannelShell {
        val s=session?.takeIf { it.isConnected } ?: error("Connect to Termux first.")
        return (s.openChannel("shell") as ChannelShell).apply { setPty(true); setPtyType("xterm-256color",cols.coerceIn(2,500),rows.coerceIn(2,300),0,0) }
    }
}
