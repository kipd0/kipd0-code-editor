const terminal = new Terminal({fontSize: 14, scrollback: 1500, screenReaderMode: true,
    theme: {background: '#111319', foreground: '#e0e5f0'}});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
const surface = document.getElementById('terminal');
terminal.open(surface);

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
terminal.onData(input => send({input}));
terminal.onResize(({rows, cols}) => send({rows, cols}));
new ResizeObserver(() => {
    if (surface.clientWidth && surface.clientHeight) fit.fit();
}).observe(surface);
window.receive = base64 => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)),
    () => send({drained:true}));
send({ready:true});
