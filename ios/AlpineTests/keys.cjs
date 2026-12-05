const fs = require('node:fs');
const path = require('node:path');
function run(script) {
    const messages = [], buttons = [];
    class Terminal {
        constructor() { this.modes = {applicationCursorKeysMode:false}; }
        loadAddon() {}
        open() {}
        onData(fn) { this.data = fn; }
        onResize() {}
        focus() { this.focused = true; }
        input(value) { this.data(value); }
    }
    const surface = {addEventListener() {}};
    const toolbar = {appendChild(button) { buttons.push(button); }};
    const document = {
        getElementById(id) { return id === 'terminal' ? surface : id === 'terminal-keys' ? toolbar : null; },
        createElement() {
            return {attributes:{}, handlers:{},
                setAttribute(key, value) { this.attributes[key] = value; },
                addEventListener(key, fn) { this.handlers[key] = fn; }};
        }
    };
    const window = {webkit:{messageHandlers:{alpine:{postMessage(value) {
        if ('input' in value) messages.push(value.input);
    }}}}};
    const terminal = new Function('Terminal','FitAddon','document','ResizeObserver','window',
        script + '\nreturn terminal;')(Terminal, {FitAddon:class {}}, document,
        class {observe() {}}, window);
    const button = label => buttons.find(item => item.textContent === label);
    const tap = label => button(label).handlers.click();
    const equal = (actual, expected) => {
        if (actual !== expected) throw Error(JSON.stringify({actual, expected}));
    };
    const expect = value => equal(messages.shift(), value);
    tap('Ctrl'); equal(button('Ctrl').attributes['aria-pressed'], 'true');
    terminal.input('c'); expect('\x03');
    equal(button('Ctrl').attributes['aria-pressed'], 'false');
    terminal.input('c'); expect('c');
    tap('Ctrl'); terminal.input('d'); expect('\x04');
    tap('Alt'); terminal.input('b'); expect('\x1bb');
    tap('Ctrl'); tap('Alt'); terminal.input('a'); expect('\x1b\x01');
    tap('↑'); expect('\x1b[A');
    terminal.modes.applicationCursorKeysMode = true;
    tap('←'); expect('\x1bOD');
    tap('Ctrl'); tap('→'); expect('\x1b[1;5C');
    tap('Alt'); tap('↓'); expect('\x1b[1;3B');
    tap('Esc'); expect('\x1b');
    tap('Tab'); expect('\t');
    tap('PgDn'); expect('\x1b[6~');
    tap('Del'); expect('\x1b[3~');
    tap('|'); expect('|');
    tap('Ctrl'); tap('['); expect('\x1b');
    tap('Ctrl'); tap('Ctrl'); terminal.input('x'); expect('x');
    tap('Alt'); terminal.input('pasted text'); expect('pasted text');
    terminal.input('z'); expect('z');
    equal(terminal.focused, true);
    equal(messages.length, 0);
    return buttons.length;
}
run(fs.readFileSync(path.join(__dirname, '../Alpine/TerminalAssets/terminal.js'), 'utf8'));
console.log('Terminal extra key tests passed');
