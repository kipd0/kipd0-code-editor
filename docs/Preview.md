# Build 07 · Offline preview

Open an HTML, Markdown, JSON or SVG source file and tap the eye icon (**Open Preview**). Open a raster image or PDF directly from Explorer or Quick Open. On iPad, use **Fullscreen Preview** and **Split Preview** in the preview toolbar. Compact workspaces open fullscreen. **Close Preview** returns to the editor. The preview stays on the selected file while you change editor tabs.

The preview refreshes about 450 ms after typing pauses. While previewing a website, open and edit a linked CSS or JS file to see its unsaved changes. Saving, autosave, and recovery still belong to the editor. Use **Refresh Preview** after changing a file in Files or to restart the selected page. The page starts fresh on refresh, including local JavaScript state. The JavaScript Console shows up to 100 recent entries. Use **Clear** to clear the output.

Web preview works with project-relative paths, including parent directories inside the same project, root-relative paths, directory links ending in `/` with an `index.html`, classic scripts, CSS, images and fonts. The preview uses offline-only loading. Remote URLs, fetch/XHR, WebSockets, forms, popups, frames, workers and plugins are unavailable. ES module loading has not been verified on iPadOS. File previews are limited to 8 MiB per file. Markdown and JSON are limited to 2 MiB of UTF-8 text. Markdown renders headings, inline formatting, quotes, lists and code blocks. Links are shown as text. Inline image embeds and full table layout are outside this checkpoint. Raster images show the first frame and are downsampled to at most 4,096 pixels per side. SVG runs in passive image mode. PDF previews are paged and read-only, with passive page drawing and no link, annotation or form actions. Password-locked PDFs are unavailable.

## Physical iPad acceptance

Download the successful independent workflow artifact named `kipd0-device-test-<commit SHA>` for the handed-off commit. Unzip, sign and install it for your device. Record the workflow SHA, iPad model, iPadOS version, installation method and a PASS, FAIL or NOT TESTED for each group. Use a disposable folder in Files and turn on airplane mode for the local checks. [IPA workflow](https://github.com/kipd0/kipd0-code-editor/actions/workflows/ipa-only.yml?query=branch%3Amilestone-7-preview) · [Signing and installation](Signing.md)

Create this project under **On My iPad → kipd0 → Projects**, or open an already downloaded folder through **Open External Folder**.

```text
PreviewFixture/
  index.html
  styles/site.css
  scripts/main.js
  images/badge.svg
  chapter/index.html
  README.md
  sample.json
  screenshot.png
  sample.pdf
```

Use a real image and a two-page PDF. Any screenshot and a two-page Files or Pages export will do. Enter the following source files.

**index.html**

```html
<!doctype html>
<title>Offline preview fixture</title>
<link rel="stylesheet" href="styles/site.css">
<h1>Offline preview</h1>
<p id="state">Waiting for JavaScript</p>
<button id="run">Run again</button>
<img src="images/badge.svg" width="90" height="40" alt="Green badge">
<p><a href="chapter/">Local chapter</a></p>
<p><a href="https://example.invalid/">External page</a></p>
<script src="scripts/main.js"></script>
```

**styles/site.css**

```css
body { margin: 1rem; font: 16px system-ui; }
h1 { color: rebeccapurple; }
@media (min-width: 600px) { h1 { color: darkgreen; } }
```

**scripts/main.js**

```javascript
let runs = 0;
function run() {
  document.querySelector("#state").textContent = "Offline JavaScript " + (++runs);
  console.log("relative JavaScript loaded", runs);
  console.warn("fixture warning");
}
document.querySelector("#run").onclick = run;
run();
setTimeout(() => { throw new Error("fixture exception"); }, 10);
Promise.reject("fixture rejection");
```

**images/badge.svg**

```xml
<svg xmlns="http://www.w3.org/2000/svg" width="90" height="40">
  <rect width="90" height="40" rx="8" fill="seagreen"/>
</svg>
```

**chapter/index.html**

```html
<h1>Local chapter</h1>
<link rel="stylesheet" href="../styles/site.css">
<img src="../images/badge.svg" alt="Green badge">
<a href="../index.html">Back to the fixture</a>
```

**README.md**

```markdown
# Preview fixture

This is **bold** and *italic*. Use `print(42)`.

1. First item
2. Second item

> A block quote
```

**sample.json**

```json
{"name":"日本語","values":[1,2,3],"enabled":true}
```

1. **Offline site.** Open `index.html` and tap the eye. Check for a colored heading, green badge and **Offline JavaScript 1**. Tap **Run again** and check for 2. Follow **Local chapter**, verify its style and badge, then follow its back link. Confirm the external link leaves the preview on the current page.
2. **Layout and refresh.** Open the console, switch between split and fullscreen, rotate, and try narrow iPad Split View. Check that the viewport responds and that the editor is usable in split. Close the preview and confirm editor text, tabs and undo still work. Reopen the preview, disable autosave temporarily, edit the HTML, and verify the preview updates while the saved copy in Files stays unchanged. Use **Toggle explorer** to open and edit the linked CSS and JS with the HTML preview pinned. Save and reopen the project to verify the actual files. Re-enable autosave if it was previously enabled.
3. **Console.** Confirm the load log, warning, uncaught exception and rejection appear. Temporarily rename the SVG dependency, tap **Refresh Preview**, and check for a missing image and a failed-load console warning. Restore the original name, refresh and verify recovery. Check **Clear**.
4. **Isolation.** Append the probe below to the disposable `scripts/main.js`. In the preview console verify that only the preview console is present, the two reads are denied and the popup is unavailable. For the network test, replace the probe URL with a controlled HTTPS endpoint with request logs. With Wi-Fi enabled, confirm the console reports the request blocked and the endpoint receives no request. Repeat with a disposable external folder if provider-backed projects are important to your workflow. Separately verify an existing saved SSH profile or terminal still works over your usual LAN/VPN.
5. **Secondary formats.** Preview `README.md` and verify headings, emphasis, list and quote. Preview `sample.json` and confirm indentation and Unicode. Temporarily make the JSON invalid, check the error, correct it and verify recovery. Preview the SVG through its eye icon and check that its source stays editable. Open the PNG and PDF from both Explorer and Quick Open. Page through the PDF and confirm Close Preview returns to the editor. Try a corrupt PDF or empty PNG and check for a readable error.
6. **Regressions.** With preview closed, check the existing two-editor split, file creation, explicit save, autosave, Files visibility, reopen and local Git status. In an external project confirm a conflicting Files edit still preserves the dirty editor buffer. Check typing and scrolling on a 1 MiB file with the preview closed and while previewing the disposable site. Record visible stalls, white screens, layout issues or reproducible save differences.

**Isolation probe** (targets disposable files or an endpoint you control)

```javascript
console.log("console bridge", typeof window.webkit?.messageHandlers?.previewConsole?.postMessage);
console.log("editor and terminal bridges",
  typeof window.webkit?.messageHandlers?.editor,
  typeof window.webkit?.messageHandlers?.terminal);
console.log("RTC interface", typeof window.RTCPeerConnection);
fetch("file:///private/preview-test.json")
  .then(() => console.error("Unexpected file access"))
  .catch(() => console.log("File URL blocked"));
fetch("https://example.invalid/preview-test")
  .then(() => console.error("Unexpected network access"))
  .catch(() => console.log("External request blocked"));
console.log("popup blocked", window.open("about:blank") === null);
```

The preview’s WebKit store is nonpersistent. Its native handler accepts short console messages and returns no data. File reads use a temporary origin and resolve only supported resources under the active project. Hidden paths, symlinks, hard links and out-of-project paths are rejected. Local project files are available according to their allowed asset types, so keep credentials out of the project itself.
