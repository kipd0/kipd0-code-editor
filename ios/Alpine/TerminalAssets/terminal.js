const terminal = new Terminal({fontSize: 14, scrollback: 1500, screenReaderMode: true,
    theme: {background: '#111319', foreground: '#e0e5f0'}});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
const surface = document.getElementById('terminal');
terminal.open(surface);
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
