const { test, expect, chromium } = require("@playwright/test");
const http = require("node:http");
const fs = require("node:fs/promises");
const path = require("node:path");

const android = path.resolve(__dirname, "..");
let server, browser, url;

test.beforeAll(async () => {
    server = http.createServer(async (request, response) => {
        const relative = new URL(request.url, "http://localhost").pathname.slice(1);
        const root = relative.startsWith("codemirror/") ? path.join(android, "node_modules")
            : relative.startsWith("workbench") ? path.join(android, "app/src/main/assets")
            : path.join(android, "../ios/Alpine/TerminalAssets");
        try {
            const body = await fs.readFile(path.join(root, relative));
            response.setHeader("Content-Type", {
                ".js": "text/javascript", ".html": "text/html", ".css": "text/css"
            }[path.extname(relative)] || "application/octet-stream");
            response.end(body);
        } catch {
            response.writeHead(404).end();
        }
    });
    await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
    url = `http://127.0.0.1:${server.address().port}/workbench.html`;
    browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
});
test.afterAll(async () => {
    await browser?.close();
    await new Promise(resolve => server.close(resolve));
});

async function fixture() {
    const context = await browser.newContext({ viewport: { width: 1100, height: 750 } });
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    await page.addInitScript(() => {
        const files = JSON.parse(localStorage.getItem("fixtureDisk")) || {
            "Demo/a.js": "const a = 1;\r\nconst b = 2;\r\n",
            "Demo/b.js": "const b = 3;\n"
        };
        const journals = JSON.parse(localStorage.getItem("fixtureJournal")) || {};
        window.fixture = {
            files,
            journals,
            delay: 0,
            saves: [],
            picks: [],
            disk(path, text) {
                files[path] = text;
                localStorage.setItem("fixtureDisk", JSON.stringify(files));
            }
        };
        window.Native = {
            setDropProject() {},
            setChrome() {},
            dismissPreview() {},
            updatePreview() {},
            acknowledgeOutput() {},
            pick(...args) { fixture.picks.push(args); },
            request(id, method, json) {
                const [p, value, expected] = JSON.parse(json);
                setTimeout(() => {
                    let result = { ok: true };
                    try {
                        switch (method) {
                        case "connect": result.value = "Termux Projects"; break;
                        case "list":
                            result.value = p === "" ? [{ name: "Demo", folder: true }]
                                : Object.keys(files).filter(f => f.startsWith(p + "/"))
                                    .map(f => ({ name: f.slice(p.length + 1), folder: false }));
                            break;
                        case "read":
                            if (!(p in files)) throw Error("Missing file");
                            result.value = files[p];
                            break;
                        case "save":
                            if (files[p] !== expected) throw Error("File changed on disk. Your edits are retained.");
                            fixture.saves.push(value);
                            fixture.disk(p, value);
                            break;
                        case "journal": result.value = journals[p] || ""; break;
                        case "checkpoint":
                            if (value) journals[p] = value;
                            else delete journals[p];
                            localStorage.setItem("fixtureJournal", JSON.stringify(journals));
                            break;
                        default: throw Error("Unexpected operation " + method);
                        }
                    } catch (e) {
                        result = { ok: false, error: e.message };
                    }
                    window.receive("result", id, JSON.stringify(result));
                }, method === "save" ? fixture.delay : 0);
            }
        };
    });
    await page.goto(url);
    return { context, page, errors };
}

async function connect(page) {
    await page.locator("#connection").click();
    await page.getByLabel("Termux username (whoami)").fill("u0_test");
    await page.getByLabel("Termux SSH password").fill("password");
    await page.getByLabel("Termux SSH host public key").fill("ssh-ed25519 fixture");
    await page.getByRole("button", { name: "Connect", exact: true }).click();
    await expect(page.locator("#modal")).toBeHidden();
}
async function open(page, file) {
    await page.locator("#tree").getByRole("button", { name: file, exact: true }).click();
    await expect(page.locator("#tabs .active")).toContainText(file);
}

test("restores the project, split, selection, pins and unsaved draft after reconnect", async () => {
    const { context, page, errors } = await fixture();
    await connect(page);
    await page.locator("#tree").getByRole("button", { name: "Demo", exact: true }).click();
    await open(page, "a.js");
    await open(page, "b.js");
    await page.evaluate(() => {
        cfg.autosave = false;
        applySettings();
        focused().setValue("unsaved text");
        focused().setSelection({ line: 0, ch: 1 }, { line: 0, ch: 5 });
    });
    await page.locator("#split").click();
    await page.getByRole("button", { name: "Split with a.js" }).click();
    await page.locator("#tools").click();
    await page.getByRole("button", { name: "Pin Quick Open", exact: true }).click();
    await page.getByRole("button", { name: "Close", exact: true }).click();
    await expect.poll(() => page.evaluate(() => Object.keys(fixture.journals).length)).toBe(1);
    await page.reload();
    await connect(page);
    await expect(page.locator("#secondary")).toBeVisible();
    await expect(page.locator("#tabs .active")).toContainText("b.js");
    await expect.poll(() => page.evaluate(() => focused().getSelection())).toBe("nsav");
    await expect.poll(() => page.evaluate(() => focused().getValue())).toBe("unsaved text");
    await page.locator("#tools").click();
    await expect(page.getByRole("button", { name: "Unpin Quick Open" })).toBeVisible();
    expect(errors).toEqual([]);
    await context.close();
});

test("preserves CRLF, queues newer edits, and refuses to autosave over a disk conflict", async () => {
    const { context, page, errors } = await fixture();
    await connect(page);
    await page.locator("#tree").getByRole("button", { name: "Demo", exact: true }).click();
    await open(page, "a.js");
    await page.evaluate(() => {
        cfg.delay = 0.05;
        fixture.delay = 180;
        focused().replaceRange("9", { line: 0, ch: 10 }, { line: 0, ch: 11 });
        setTimeout(() => focused().replaceRange("7", { line: 1, ch: 10 }, { line: 1, ch: 11 }), 100);
    });
    await expect.poll(() => page.evaluate(() => fixture.files["Demo/a.js"])).toBe("const a = 9;\r\nconst b = 7;\r\n");
    await page.evaluate(() => {
        fixture.disk("Demo/a.js", "terminal version\r\n");
        focused().replaceRange("// draft", { line: 2, ch: 0 });
    });
    await expect(page.locator("#message")).toContainText("File changed on disk");
    await expect(page.locator("#tabs .dirty")).toContainText("a.js");
    expect(await page.evaluate(() => fixture.files["Demo/a.js"])).toBe("terminal version\r\n");
    expect(errors).toEqual([]);
    await context.close();
});

test("cancel keeps edits, discard clears draft, and folder import uses the project target", async () => {
    const { context, page, errors } = await fixture();
    await connect(page);
    await page.locator("#tree").getByRole("button", { name: "Demo", exact: true }).click();
    await open(page, "a.js");
    await page.evaluate(() => { cfg.autosave = false; focused().setValue("draft"); });
    await expect.poll(() => page.evaluate(() => Object.keys(fixture.journals).length)).toBe(1);
    await page.locator("#tabs .tab button").last().click();
    await page.getByRole("button", { name: "Cancel", exact: true }).click();
    await expect(page.locator("#tabs .dirty")).toBeVisible();
    await page.locator("#tabs .tab button").last().click();
    await page.getByRole("button", { name: "Discard Changes", exact: true }).click();
    await expect(page.locator("#tabs .tab")).toHaveCount(0);
    await expect.poll(() => page.evaluate(() => Object.keys(fixture.journals).length)).toBe(0);
    await page.locator("#transfer").click();
    await page.getByRole("button", { name: "Import Folder", exact: true }).click();
    expect(await page.evaluate(() => fixture.picks)).toEqual([["importFolder", "Demo"]]);
    expect(errors).toEqual([]);
    await context.close();
});

test("refreshes clean files and confirms literal replacements without expanding dollar sequences", async () => {
    const { context, page, errors } = await fixture();
    await connect(page);
    await page.locator("#tree").getByRole("button", { name: "Demo", exact: true }).click();
    await open(page, "a.js");
    await page.evaluate(() => {
        cfg.autosave = false;
        fixture.disk("Demo/a.js", "cat cat\nnext\n");
    });
    await page.locator("#refresh").click();
    await expect.poll(() => page.evaluate(() => focused().lineCount())).toBe(3);
    await expect.poll(() => page.evaluate(() => focused().getValue())).toBe("cat cat\nnext\n");
    await page.keyboard.press("Control+f");
    await page.getByLabel("Search", { exact: true }).fill("cat");
    await page.getByLabel("Replace with").fill("$&");
    page.once("dialog", async dialog => {
        expect(dialog.message()).toBe("Replace 2 matches in a.js?");
        await dialog.accept();
    });
    await page.getByRole("button", { name: "Replace All…" }).click();
    await expect.poll(() => page.evaluate(() => focused().getValue())).toBe("$& $&\nnext\n");
    expect(errors).toEqual([]);
    await context.close();
});
