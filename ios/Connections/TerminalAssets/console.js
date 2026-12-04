'use strict';
const terminal = new Terminal({
    scrollback: 1500,
    fontSize: 14,
    fontFamily: 'ui-monospace, Menlo, monospace',
    minimumContrastRatio: 4.5,
    theme: {background: '#111319', foreground: '#e0e5f0'},
});
const fit = new FitAddon.FitAddon();
const bridge = window.webkit.messageHandlers.terminal;
const surface = document.getElementById('terminal');
terminal.loadAddon(fit);
terminal.open(surface);
window.applyTerminalPalette = colors => {
    for (const key of ['terminal', 'chrome', 'separator', 'primary', 'accent', 'selection']) {
        if (!/^#[0-9a-f]{6}$/i.test(colors[key])) return;
    }
    for (const key of ['terminal', 'chrome', 'separator', 'primary', 'accent', 'selection']) {
        document.documentElement.style.setProperty('--' + key, colors[key]);
    }
    terminal.options.theme = {
        background: colors.terminal,
        foreground: colors.primary,
        cursor: colors.accent,
        cursorAccent: colors.terminal,
        selectionBackground: colors.selection,
    };
};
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
    for (const button of modifiers.values()) {
        if (button.getAttribute('aria-pressed') === 'true') button.setAttribute('aria-pressed', 'false');
    }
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
        else if (key in cursorKeys) terminal.input((terminal.modes.applicationCursorKeysMode ? '\x1bO' : '\x1b[') + cursorKeys[key]);
        else terminal.input(key === 'ESC' ? '\x1b' : '\t');
        terminal.focus();
    };
    bar.appendChild(button);
}
terminal.onData(send);
terminal.onResize(({cols, rows}) => bridge.postMessage({cols, rows}));
function resize() {
    // Detaching or collapsing the dock should not replace the last useful PTY size.
    if (surface.clientWidth > 0 && surface.clientHeight > 0) fit.fit();
}
new ResizeObserver(resize).observe(surface);
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => bridge.postMessage({drained:true}));
resize();
bridge.postMessage({ready:true});
