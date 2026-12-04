(() => {
    // These APIs can create connections outside ordinary page resource loading.
    for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "WebTransport"]) {
        Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false });
    }

    const handler = window.webkit?.messageHandlers?.previewConsole;
    if (!handler) return;

    const send = handler.postMessage.bind(handler);
    const now = Date.now.bind(Date);
    let start = now();
    let count = 0;
    function emit(level, text) {
        const time = now();
        if (time - start >= 1000) {
            start = time;
            count = 0;
        }
        if (count++ < 40) send([level, text.slice(0, 1024)]);
        else if (count === 41) send(["warn", "Console output throttled."]);
    }

    function describe(value) {
        if (value instanceof Error) return String(value.stack ?? value.message).slice(0, 512);
        if (typeof value !== "object" || value === null) return String(value).slice(0, 512);
        try {
            // A bounded summary also handles circular object graphs.
            const keys = Object.keys(value).slice(0, 8);
            return (Array.isArray(value) ? "Array" : "Object") + " { " + keys.map(key => {
                const item = Object.getOwnPropertyDescriptor(value, key);
                const primitive = item && "value" in item && (item.value === null || typeof item.value !== "object");
                return key.slice(0, 40) + ": " + (primitive ? String(item.value).slice(0, 80) : "…");
            }).join(", ") + " }";
        } catch {
            return "[object]";
        }
    }

    for (const level of ["log", "info", "warn", "error", "debug"]) {
        const original = console[level].bind(console);
        console[level] = (...args) => {
            try { emit(level, args.slice(0, 8).map(describe).join(" ")); } catch {}
            original(...args);
        };
    }
    window.addEventListener("error", event => {
        if (event instanceof ErrorEvent) {
            emit("error", event.message + (event.lineno ? " (line " + event.lineno + ":" + event.colno + ")" : ""));
        } else {
            const asset = event.target?.src || event.target?.href;
            if (asset) emit("warn", "Could not load " + asset);
        }
    }, true);
    window.addEventListener("unhandledrejection", event => {
        try { emit("error", "Unhandled rejection: " + describe(event.reason)); } catch {}
    });

    document.addEventListener("DOMContentLoaded", () => {
        if (!document.querySelector('meta[name="viewport" i]')) {
            const viewport = document.createElement("meta");
            viewport.name = "viewport";
            viewport.content = "width=device-width, initial-scale=1";
            document.head.append(viewport);
        }
    }, { once: true });
})();
