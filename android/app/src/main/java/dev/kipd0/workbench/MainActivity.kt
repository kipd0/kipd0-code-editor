package dev.kipd0.workbench

import android.app.Activity
import android.app.Dialog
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
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var web: WebView
    private lateinit var rootLayout: android.widget.LinearLayout
    private var previewPane: android.widget.LinearLayout? = null
    private var previewView: WebView? = null
    private var previewSplit = false
    @Volatile private var previewBuffers: Map<String,String> = emptyMap()
    private val backend = TermuxBackend()
    private val shells = ConcurrentHashMap<String, ChannelShell>()
    private val lock = Any()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.statusBarColor = Color.rgb(32,35,43)
        window.navigationBarColor = Color.rgb(32,35,43)
        web = WebView(this)
        web.setBackgroundColor(Color.rgb(21,23,28))
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = true
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
        }
        web.webViewClient = object : WebViewClient() {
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
        web.loadUrl("file:///android_asset/workbench.html")
    }

    private fun emit(event: String, id: String, data: String) {
        runOnUiThread {
            if (!isDestroyed) web.evaluateJavascript("window.receive(" + JSONObject.quote(event) + "," + JSONObject.quote(id) + "," + JSONObject.quote(data) + ")", null)
        }
    }
    private fun result(block: () -> Any?): String = try {
        JSONObject().put("ok",true).put("value",block() ?: JSONObject.NULL).toString()
    } catch (e: Exception) { JSONObject().put("ok",false).put("error",e.message ?: e.javaClass.simpleName).toString() }

    inner class Bridge {
        @JavascriptInterface fun connect(user: String, password: String, hostKey: String): String = result {
            synchronized(lock) { shells.values.forEach { it.disconnect() }; shells.clear(); backend.connect(user,password,hostKey) }
        }
        @JavascriptInterface fun list(path: String): String = result { synchronized(lock) { backend.list(path) } }
        @JavascriptInterface fun read(path: String): String = result { synchronized(lock) { backend.read(path) } }
        @JavascriptInterface fun save(path: String, content: String, expected: String): String = result { synchronized(lock) { backend.save(path,content,expected) } }
        @JavascriptInterface fun create(path: String, directory: Boolean): String = result { synchronized(lock) { backend.create(path,directory) } }
        @JavascriptInterface fun rename(from: String,to: String): String = result { synchronized(lock) { backend.rename(from,to) } }
        @JavascriptInterface fun copy(from: String,to: String): String = result { synchronized(lock) { backend.copy(from,to) } }
        @JavascriptInterface fun deleteTrash(path: String): String = result { synchronized(lock) { backend.deleteTrash(path) } }
        @JavascriptInterface fun shell(id: String, path: String, cols: Int, rows: Int): String = result {
            val (channel, workingDir) = synchronized(lock) { backend.shell(cols,rows) to backend.quotePath(path) }
            try {
                val input = channel.inputStream
                val output = channel.outputStream
                channel.connect(10000)
                val old = shells.put(id,channel); old?.disconnect()
                output.write(("cd -- " + workingDir + "\n").toByteArray()); output.flush()
                thread(name="termux-pty-$id",isDaemon=true) {
                    try {
                        val bytes = ByteArray(8192)
                        while (!channel.isClosed) {
                            val n = input.read(bytes)
                            if (n < 0) break
                            if (n > 0) emit("data",id,Base64.encodeToString(bytes,0,n,Base64.NO_WRAP))
                        }
                    } catch (_: Exception) {} finally {
                        channel.disconnect()
                        if (shells.remove(id,channel)) emit("exit",id,"")
                    }
                }
                true
            } catch (e: Exception) { channel.disconnect(); throw e }
        }
        @JavascriptInterface fun send(id: String, data: String): String = result {
            val channel = shells[id] ?: error("Terminal disconnected")
            synchronized(channel) { val out = channel.outputStream; out.write(data.toByteArray(Charsets.UTF_8)); out.flush() }; true
        }
        @JavascriptInterface fun resize(id: String, cols: Int, rows: Int) {
            shells[id]?.setPtySize(cols.coerceIn(2,500),rows.coerceIn(2,300),0,0)
        }
        @JavascriptInterface fun closeShell(id: String) { shells.remove(id)?.disconnect() }
        @JavascriptInterface fun preview(path: String,buffers: String): String = result {
            synchronized(lock) { backend.read(path) }
            previewBuffers = decodeBuffers(buffers)
            runOnUiThread { if (!isDestroyed) showPreview(path) }; true
        }
        @JavascriptInterface fun updatePreview(buffers:String) { try { previewBuffers=decodeBuffers(buffers) } catch (_:Exception) {} }
        @JavascriptInterface fun copyText(text:String) { runOnUiThread {
            (getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager).setPrimaryClip(android.content.ClipData.newPlainText("kipd0",text))
        } }
        @JavascriptInterface fun pasteTerminal(id:String) { runOnUiThread {
            val clip=(getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager).primaryClip
            val text=if(clip!=null && clip.itemCount>0) clip.getItemAt(0).coerceToText(this@MainActivity).toString() else ""
            emit("paste",id,text)
        } }
    }

    private fun decodeBuffers(json:String):Map<String,String> {
        require(json.length<=12*1024*1024)
        val obj=JSONObject(json)
        return obj.keys().asSequence().associateWith { obj.getString(it) }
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
        val actions=android.widget.LinearLayout(this)
        val console=android.widget.TextView(this).apply { setTextIsSelectable(true); setPadding(12,8,12,8) }
        val scroll=android.widget.ScrollView(this).apply { addView(console); visibility=android.view.View.GONE }
        val logs=ArrayDeque<String>()
        preview.settings.javaScriptEnabled = true
        preview.settings.allowFileAccess = false
        preview.settings.allowContentAccess = false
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
                req.url.scheme != "https" || req.url.host != "preview.invalid"
            override fun shouldInterceptRequest(view: WebView, req: WebResourceRequest): WebResourceResponse {
                val url = req.url
                try {
                    require(url.scheme == "https" && url.host == "preview.invalid")
                    val target = url.pathSegments.joinToString("/")
                    require(target.substringBefore("/") == project)
                    require(url.pathSegments.all { it.isNotEmpty() && it!="." && it!=".." && !it.contains('/') })
                    val bytes = previewBuffers[target]?.toByteArray(Charsets.UTF_8) ?: synchronized(lock) { backend.bytes(target,8*1024*1024) }
                    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(target.substringAfterLast('.').lowercase()) ?: "application/octet-stream"
                    return WebResourceResponse(mime,if (mime.startsWith("text/") || mime.contains("javascript") || mime.contains("json")) "UTF-8" else null,ByteArrayInputStream(bytes))
                } catch (_: Exception) {
                    return WebResourceResponse("text/plain","UTF-8",404,"Not found",emptyMap(),ByteArrayInputStream("Not found".toByteArray()))
                }
            }
        }
        fun action(title:String,fn:()->Unit)=android.widget.Button(this).apply { text=title;setOnClickListener { fn() } }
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
    override fun onConfigurationChanged(newConfig:android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        layoutPreview()
    }
    @Deprecated("Legacy back button handling")
    override fun onBackPressed() {
        if(previewPane!=null)closePreview() else super.onBackPressed()
    }

    override fun onDestroy() {
        closePreview()
        shells.values.forEach { it.disconnect() }; shells.clear()
        backend.close()
        web.removeJavascriptInterface("Native"); web.destroy()
        super.onDestroy()
    }
}

private class TermuxBackend {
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
        if (path.isEmpty()) return root
        val parts = path.split('/')
        require(parts.all { it.isNotEmpty() && it != "." && it != ".." && it.none { ch -> ch in "\\\\*?[]" || ch == '\u0000' } }) { "Invalid path" }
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
        return JSONArray().apply { items.filter { it.filename != "." && it.filename != ".." && !it.attrs.isLink }.sortedWith(compareBy<ChannelSftp.LsEntry>({ !it.attrs.isDir },{ it.filename.lowercase() })).forEach {
            put(JSONObject().put("name",it.filename).put("folder",it.attrs.isDir))
        } }
    }
    fun bytes(path: String, limit: Int): ByteArray {
        val location=absolute(path); val c=channel()
        require(c.stat(location).size <= limit) { "File exceeds size limit." }
        return c.get(location).use { input ->
            val output=ByteArrayOutputStream()
            val buffer=ByteArray(8192)
            while (true) { val n=input.read(buffer); if(n<0) break; require(output.size()+n<=limit) { "File exceeds size limit." }; output.write(buffer,0,n) }
            output.toByteArray()
        }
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
        try { c.lstat(dest); error("Destination exists.") } catch(e:SftpException) { if(e.id!=ChannelSftp.SSH_FX_NO_SUCH_FILE) throw e }
        fun copyEntry(a:String,b:String) {
            val attrs=c.lstat(a)
            require(!attrs.isLink) { "Symbolic links cannot be copied." }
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
        copyEntry(source,dest)
        return true
    }
    fun deleteTrash(path:String):Boolean {
        require(path.startsWith(".kipd0-trash/") && path.count { it=='/' }==1)
        val c=channel()
        fun removeEntry(p:String) {
            val attrs=c.lstat(p)
            if(attrs.isDir && !attrs.isLink) {
                for(item in c.ls(p).filterIsInstance<ChannelSftp.LsEntry>()) {
                    if(item.filename=="." || item.filename=="..")continue
                    require(item.filename.none { ch -> ch in "\\*?[]" || ch == '\u0000' }) { "Unsupported filename." }
                    removeEntry(p+"/"+item.filename)
                }
                c.rmdir(p)
            } else c.rm(p)
        }
        removeEntry(absolute(path));return true
    }
    fun quotePath(path: String): String = "'" + absolute(path).replace("'","'\\''") + "'"
    fun shell(cols:Int,rows:Int): ChannelShell {
        val s=session?.takeIf { it.isConnected } ?: error("Connect to Termux first.")
        return (s.openChannel("shell") as ChannelShell).apply { setPty(true); setPtyType("xterm-256color",cols.coerceIn(2,500),rows.coerceIn(2,300),0,0) }
    }
}
