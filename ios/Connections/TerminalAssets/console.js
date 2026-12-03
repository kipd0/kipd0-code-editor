'use strict';
const terminal = new Terminal({scrollback: 1500, fontSize: 14});
const fit = new FitAddon.FitAddon();
const bridge = window.webkit.messageHandlers.terminal;
terminal.loadAddon(fit);
terminal.open(document.getElementById('terminal'));
terminal.onData(input => bridge.postMessage({input}));
terminal.onResize(({cols, rows}) => bridge.postMessage({cols, rows}));
new ResizeObserver(() => fit.fit()).observe(document.body);
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => bridge.postMessage({drained:true}));
fit.fit();
bridge.postMessage({ready:true});
