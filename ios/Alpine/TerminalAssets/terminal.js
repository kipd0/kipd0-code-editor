const terminal = new Terminal({fontSize: 14, scrollback: 1500, screenReaderMode: true,
    theme: {background: '#111319', foreground: '#e0e5f0'}});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
const surface = document.getElementById('terminal');
terminal.open(surface);

// xterm disables DOM text selection on its rendered rows. A selectable
// sibling mirrors the visible buffer on touch devices, so WebKit supplies
// native long-press selection, draggable handles, and its standard Copy menu.
const selectionLayer = document.getElementById('terminal-selection');
let selectionTouchHeld = false;
function nativeSelection() {
    if (!selectionLayer) return null;
    const selection = document.getSelection();
    return selection && !selection.isCollapsed &&
        selectionLayer.contains(selection.anchorNode) &&
        selectionLayer.contains(selection.focusNode) ? selection : null;
}
function syncSelectionLayer() {
    if (!selectionLayer || selectionTouchHeld || nativeSelection()) return;
    const screen = surface.querySelector('.xterm-screen');
    if (!screen || !terminal.rows) return;
    const rect = screen.getBoundingClientRect();
    const parent = surface.getBoundingClientRect();
    if (!rect.height || !rect.width) return;
    const buffer = terminal.buffer.active;
    const lines = [];
    for (let row = 0; row < terminal.rows; row++) {
        const line = buffer.getLine(buffer.viewportY + row);
        lines.push(line ? line.translateToString(true) : '');
    }
    const snapshot = lines.join('\n');
    // Replacing a text node unnecessarily would discard WebKit's selection.
    if (selectionLayer.textContent !== snapshot) selectionLayer.textContent = snapshot;
    Object.assign(selectionLayer.style, {
        left: rect.left - parent.left + 'px',
        top: rect.top - parent.top + 'px',
        width: rect.width + 'px',
        height: rect.height + 'px',
        fontFamily: terminal.options.fontFamily,
        fontSize: terminal.options.fontSize + 'px',
        fontWeight: terminal.options.fontWeight,
        lineHeight: rect.height / terminal.rows + 'px',
        letterSpacing: terminal.options.letterSpacing + 'px'
    });
}
if (selectionLayer) {
    terminal.onRender(syncSelectionLayer);
    terminal.onScroll(syncSelectionLayer);
    terminal.onResize(syncSelectionLayer);
    document.addEventListener('selectionchange', () => {
        const selected = !!nativeSelection();
        selectionLayer.classList.toggle('selecting', selected);
        if (!selected) syncSelectionLayer();
    });
    // A quick tap still opens the keyboard; long-press and Copy are native.
    selectionLayer.addEventListener('click', () => {
        if (!nativeSelection() && Date.now() - lastTouchStart < 450) terminal.focus();
    });
}
let lastTouchStart = 0;

// xterm uses a virtual viewport. Translate finger movement over its text
// into scrollback lines instead of requiring its narrow scrollbar.
let gesture = null;
const touchOptions = {capture:true, passive:false};
surface.addEventListener('touchstart', event => {
    gesture = null;
    selectionTouchHeld = false;
    if (nativeSelection()) return; // Let WebKit move its selection handles.
    if (event.touches.length !== 1) return;
    lastTouchStart = Date.now();
    syncSelectionLayer();
    selectionTouchHeld = !!selectionLayer && selectionLayer.contains(event.target);
    if (terminal.buffer.active.type !== 'normal') return;
    const touch = event.touches[0];
    gesture = {id:touch.identifier, x:touch.clientX, y:touch.clientY,
        lastY:touch.clientY, remainder:0, scrolling:false};
}, touchOptions);
surface.addEventListener('touchmove', event => {
    if (!gesture || nativeSelection()) return;
    if (event.touches.length !== 1 || terminal.buffer.active.type !== 'normal') {
        gesture = null;
        selectionTouchHeld = false;
        return;
    }
    const touch = event.touches[0];
    if (touch.identifier !== gesture.id) { gesture = null; return; }
    if (!gesture.scrolling) {
        const dx = Math.abs(touch.clientX - gesture.x);
        const dy = Math.abs(touch.clientY - gesture.y);
        if (dx > 8 && dx > dy) { gesture = null; selectionTouchHeld = false; return; }
        if (dy < 8 || dy < dx) return;
        // A stationary hold belongs to native selection, not scrollback.
        if (selectionTouchHeld && Date.now() - lastTouchStart >= 450) return;
        gesture.scrolling = true;
        selectionTouchHeld = false;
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
    selectionTouchHeld = false;
    if (Date.now() - lastTouchStart < 450) syncSelectionLayer();
}, touchOptions);
surface.addEventListener('touchcancel', () => {
    gesture = null;
    selectionTouchHeld = false;
    syncSelectionLayer();
}, touchOptions);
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
    const selected = nativeSelection();
    if (selected) selected.removeAllRanges();
    // Do not rewrite multi-character paste or existing escape sequences.
    if (modifiers.ctrl || modifiers.alt) {
        const active = takeModifiers();
        if (input.length === 1) input = modifiedText(input, active);
    }
    send({input});
});
terminal.onResize(({rows, cols}) => send({rows, cols}));
new ResizeObserver(() => {
    if (surface.clientWidth && surface.clientHeight) {
        fit.fit();
        syncSelectionLayer();
    }
}).observe(surface);
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => send({drained:true}));
send({ready:true});
