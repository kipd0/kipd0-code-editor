'use strict';
const terminal = new Terminal({scrollback: 1500, fontSize: 14});
const fit = new FitAddon.FitAddon();
const bridge = window.webkit.messageHandlers.terminal;
terminal.loadAddon(fit);
terminal.open(document.getElementById('terminal'));
const bar = document.querySelector('nav');
const modifiers = new Map();
function send(input) {
    if (modifiers.get('CTRL').getAttribute('aria-pressed') === 'true' && input.length === 1) {
        const code = input.toUpperCase().charCodeAt(0);
        if (code >= 64 && code <= 95) input = String.fromCharCode(code - 64);
        else if (input === ' ') input = '\x00';
        else if (input === '?') input = '\x7f';
    }
    if (modifiers.get('ALT').getAttribute('aria-pressed') === 'true') input = '\x1b' + input;
    for (const button of modifiers.values()) button.setAttribute('aria-pressed', 'false');
    bridge.postMessage({input});
}
const cursorKeys = {'↑':'A', '↓':'B', '→':'C', '←':'D', HOME:'H', END:'F'};
for (const key of ['ESC', 'TAB', 'CTRL', 'ALT', '←', '↓', '↑', '→', 'HOME', 'END']) {
    const button = document.createElement('button');
    button.textContent = key;
    if (key === 'CTRL' || key === 'ALT') {
        modifiers.set(key, button);
        button.setAttribute('aria-pressed', 'false');
    }
    button.onpointerdown = event => event.preventDefault();
    button.onclick = () => {
        if (modifiers.has(key)) button.setAttribute('aria-pressed', String(button.getAttribute('aria-pressed') !== 'true'));
        else if (key in cursorKeys) send((terminal.modes.applicationCursorKeysMode ? '\x1bO' : '\x1b[') + cursorKeys[key]);
        else send(key === 'ESC' ? '\x1b' : '\t');
        terminal.focus();
    };
    bar.appendChild(button);
}
terminal.onData(send);
terminal.onResize(({cols, rows}) => bridge.postMessage({cols, rows}));
new ResizeObserver(() => fit.fit()).observe(document.getElementById('terminal'));
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => bridge.postMessage({drained:true}));
fit.fit();
bridge.postMessage({ready:true});
