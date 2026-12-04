const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

let time = 0;
const messages = [];
const callbacks = new Map();
const context = vm.createContext({
    now: () => time,
    send: entry => messages.push(Array.from(entry)),
    on: (name, callback) => callbacks.set(name, callback)
});
vm.runInContext(`
    Date.now = now;
    window = { webkit: { messageHandlers: { previewConsole: { postMessage: send } } },
               RTCPeerConnection() {}, addEventListener: on };
    document = { addEventListener: on };
    ErrorEvent = class extends Error {};
    console = { log() {}, info() {}, warn() {}, debug() {}, error() {} };
`, context);
const source = fs.readFileSync(require("node:path").join(__dirname, "../Preview/PreviewConsole.js"), "utf8");
vm.runInContext(source, context);
vm.runInContext(`
    if (window.RTCPeerConnection !== undefined) throw new Error("RTC was not disabled");
    const cycle = {};
    cycle.self = cycle;
    console.log("offline", 42, cycle);
    console.info("info");
    console.warn("warning");
    console.debug("debug");
    console.error("console error");
`, context);
const error = vm.runInContext('Object.assign(new ErrorEvent("uncaught"), { lineno: 7, colno: 3 })', context);
callbacks.get("error")(error);
callbacks.get("error")({ target: { src: "kipd-preview://test/missing.png" } });
callbacks.get("unhandledrejection")({ reason: "rejected" });
assert.deepEqual(messages, [
    ["log", "offline 42 Object { self: … }"], ["info", "info"],
    ["warn", "warning"], ["debug", "debug"], ["error", "console error"],
    ["error", "uncaught (line 7:3)"], ["warn", "Could not load kipd-preview://test/missing.png"],
    ["error", "Unhandled rejection: rejected"]
]);
vm.runInContext('for (let n = 0; n < 100; n++) console.log("x".repeat(2000), "y".repeat(2000), "z")', context);
assert.equal(messages.length, 41);
assert.equal(messages[39][1].length, 1024);
assert.deepEqual(messages[40], ["warn", "Console output throttled."]);
time += 1001;
vm.runInContext('console.log("after throttle")', context);
assert.deepEqual(messages.at(-1), ["log", "after throttle"]);
vm.runInContext(`
    document.querySelector = () => null;
    document.createElement = () => ({});
    document.head = { append: viewport => send([viewport.name, viewport.content]) };
`, context);
callbacks.get("DOMContentLoaded")();
assert.deepEqual(messages.at(-1), ["viewport", "width=device-width, initial-scale=1"]);
console.log("Preview console levels, exceptions, throttling and viewport passed.");
