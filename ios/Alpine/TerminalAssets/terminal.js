const terminal = new Terminal({fontSize: 14, scrollback: 1500, screenReaderMode: true,
    theme: {background: '#111319', foreground: '#e0e5f0'}});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
const surface = document.getElementById('terminal');
terminal.open(surface);

// Native UIKit requests a snapshot after a stationary long press. The
// rendered terminal stays interactive until the user explicitly selects text.
window.selectTerminalTextAt = (x, y) => {
    const screen = surface.querySelector('.xterm-screen');
    if (!screen || !terminal.rows || !terminal.cols) return false;
    const rect = screen.getBoundingClientRect();
    if (!rect.width || !rect.height || x < rect.left || x >= rect.right ||
        y < rect.top || y >= rect.bottom) return false;
    const row = Math.min(terminal.rows - 1, Math.floor((y - rect.top) / (rect.height / terminal.rows)));
    const col = Math.min(terminal.cols - 1, Math.floor((x - rect.left) / (rect.width / terminal.cols)));
    const buffer = terminal.buffer.active;
    const lines = [];
    let offset = 0;
    for (let i = 0; i < terminal.rows; i++) {
        const line = buffer.getLine(buffer.viewportY + i);
        const text = line ? line.translateToString(true) : '';
        if (i < row) offset += text.length + 1;
        if (i === row && line) {
            // Buffer columns are not UTF-16 indices (wide/combined glyphs).
            let prefix = '';
            for (let c = 0; c < col; c++) {
                const cell = line.getCell(c);
                if (cell && cell.getWidth() !== 0) prefix += cell.getChars() || ' ';
            }
            offset += Math.min(prefix.length, Math.max(0, text.length - 1));
        }
        lines.push(text);
    }
    const text = lines.join('\n');
    if (!text.trim()) return false;
    send({selectTerminal:{text, offset, x, y, left:rect.left, top:rect.top,
        width:rect.width, height:rect.height, fontSize:terminal.options.fontSize,
        lineHeight:rect.height / terminal.rows}});
    return true;
};

// xterm uses a virtual viewport. Translate finger movement over its text
// into scrollback lines instead of requiring its narrow scrollbar.
let gesture = null;
const touchOptions = {capture:true, passive:false};
surface.addEventListener('touchstart', event => {
    gesture = null;
    if (event.touches.length !== 1 || terminal.buffer.active.type !== 'normal') return;
    const touch = event.touches[0];
    gesture = {id:touch.identifier, x:touch.clientX, y:touch.clientY,
        lastY:touch.clientY, remainder:0, scrolling:false};
}, touchOptions);
surface.addEventListener('touchmove', event => {
    if (!gesture) return;
    if (event.touches.length !== 1 || terminal.buffer.active.type !== 'normal') {
        gesture = null;
        return;
    }
    const touch = event.touches[0];
    if (touch.identifier !== gesture.id) { gesture = null; return; }
    if (!gesture.scrolling) {
        const dx = Math.abs(touch.clientX - gesture.x);
        const dy = Math.abs(touch.clientY - gesture.y);
        if (dx > 8 && dx > dy) { gesture = null; return; }
        if (dy < 8 || dy < dx) return;
        gesture.scrolling = true;
    }
    if (event.cancelable) event.preventDefault();
    event.stopPropagation();
    const screen = surface.querySelector('.xterm-screen');
    const lineHeight = screen ? screen.getBoundingClientRect().height / terminal.rows : 0;
    if (lineHeight > 0) {
        const delta = gesture.lastY - touch.clientY;
        // Discard fractional movement when the finger reverses direction.
        if (delta * gesture.remainder < 0) gesture.remainder = 0;
        gesture.remainder += delta;
        const lines = Math.trunc(gesture.remainder / lineHeight);
        if (lines) {
            terminal.scrollLines(lines);
            gesture.remainder -= lines * lineHeight;
        }
    }
    gesture.lastY = touch.clientY;
}, touchOptions);
surface.addEventListener('touchend', event => {
    if (gesture && gesture.scrolling) {
        if (event.cancelable) event.preventDefault();
        event.stopPropagation();
    }
    gesture = null;
}, touchOptions);
surface.addEventListener('touchcancel', () => { gesture = null; }, touchOptions);
const send = body => window.webkit.messageHandlers.alpine.postMessage(body);
surface.addEventListener('focusout', () => send({blur:true}));
// One-shot modifiers apply to the next typed character or toolbar key.
const keys = document.getElementById('terminal-keys');
const modifiers = {ctrl:false, alt:false};
const modifierButtons = {};
function setModifier(name, enabled) {
    modifiers[name] = enabled;
    modifierButtons[name].setAttribute('aria-pressed', String(enabled));
}
function takeModifiers() {
    const result = {...modifiers};
    setModifier('ctrl', false);
    setModifier('alt', false);
    return result;
}
function modifiedText(input, {ctrl, alt}) {
    if (ctrl && input.length === 1) {
        const code = input.toUpperCase().charCodeAt(0);
        if (code >= 64 && code <= 95) input = String.fromCharCode(code & 31);
        else if (input === ' ' || input === '2') input = '\x00';
        else if (input === '?') input = '\x7f';
    }
    return alt ? '\x1b' + input : input;
}
function specialKey(key, {ctrl, alt}, applicationCursor) {
    const final = {Up:'A', Down:'B', Right:'C', Left:'D', Home:'H', End:'F'}[key];
    const number = 1 + (alt ? 2 : 0) + (ctrl ? 4 : 0);
    if (final) {
        if (number !== 1) return '\x1b[1;' + number + final;
        return '\x1b' + (applicationCursor ? 'O' : '[') + final;
    }
    const tilde = {PgUp:5, PgDn:6, Insert:2, Delete:3}[key];
    if (tilde) return '\x1b[' + tilde + (number === 1 ? '' : ';' + number) + '~';
    return modifiedText({Esc:'\x1b', Tab:'\t', Enter:'\r', Backspace:'\x7f'}[key], {ctrl, alt});
}
function addKey(label, description, action) {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = label;
    button.setAttribute('aria-label', description);
    // Preserve textarea focus, while leaving horizontal touch scrolling available.
    button.addEventListener('mousedown', event => event.preventDefault());
    button.addEventListener('click', () => {
        terminal.focus();
        action();
    });
    keys.appendChild(button);
    return button;
}
for (const [name, label] of [['ctrl','Ctrl'], ['alt','Alt']]) {
    modifierButtons[name] = addKey(label, label + ' modifier', () => setModifier(name, !modifiers[name]));
    setModifier(name, false);
}
for (const [label, key] of [['Esc','Esc'], ['Tab','Tab'], ['←','Left'], ['↓','Down'], ['↑','Up'], ['→','Right'],
    ['Home','Home'], ['End','End'], ['PgUp','PgUp'], ['PgDn','PgDn'], ['Ins','Insert'], ['Del','Delete'],
    ['⌫','Backspace'], ['Enter','Enter']]) {
    addKey(label, key, () => terminal.input(specialKey(key, takeModifiers(), terminal.modes.applicationCursorKeysMode)));
}
for (const symbol of ['/', '-', '_', '|', '~', '.', ':', ';', '=', '+', '$', '&', '*', '!', '?',
    '{', '}', '(', ')', '[', ']', '<', '>', '"', "'", '\\', String.fromCharCode(96)]) {
    addKey(symbol, symbol, () => terminal.input(symbol));
}
terminal.onData(input => {
    // Do not rewrite multi-character paste or existing escape sequences.
    if (modifiers.ctrl || modifiers.alt) {
        const active = takeModifiers();
        if (input.length === 1) input = modifiedText(input, active);
    }
    send({input});
});
terminal.onResize(({rows, cols}) => send({rows, cols}));
new ResizeObserver(() => {
    if (surface.clientWidth && surface.clientHeight) fit.fit();
}).observe(surface);
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => send({drained:true}));
send({ready:true});
