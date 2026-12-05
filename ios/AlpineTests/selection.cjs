const fs = require('node:fs');
const path = require('node:path');
function run(script) {
    const listeners = {}, surfaceEvents = {}, layerEvents = {};
    const node = {};
    const selection = {isCollapsed:true, anchorNode:node, focusNode:node,
        removeAllRanges() { this.isCollapsed = true; listeners.selectionchange(); }};
    const layer = {textContent:'', style:{}, contains(n) {return n === node || n === this;},
        classList:{toggle(name, active) {layer.selecting = active;}},
        addEventListener(name, fn) {layerEvents[name] = fn;}};
    let lines = ['first line', 'second line', 'third line'];
    const screen = {getBoundingClientRect:()=>({left:0,top:0,width:300,height:60})};
    const surface = {addEventListener(name, fn) {surfaceEvents[name] = fn;},
        querySelector:()=>screen,getBoundingClientRect:()=>({left:0,top:0})};
    const toolbar = {appendChild() {}};
    const document = {
        getElementById(id) {return {'terminal':surface,'terminal-selection':layer,'terminal-keys':toolbar}[id];},
        getSelection:()=>selection, addEventListener(name,fn) {listeners[name]=fn;},
        createElement:()=>({setAttribute(){},addEventListener(){}})
    };
    class Terminal {
        constructor() {
            this.rows=3; this.options={fontSize:14,fontFamily:'monospace',fontWeight:'normal',letterSpacing:0};
            this.buffer={active:{type:'normal',viewportY:0,getLine(i){return {translateToString(){return lines[i] || '';}};}}};
            this.scrolls=[];
        }
        loadAddon(){} open(){} onRender(fn){this.render=fn;} onScroll(fn){this.scrolled=fn;}
        onResize(){} onData(fn){this.data=fn;} focus(){this.focused=true;}
        scrollLines(n){this.scrolls.push(n);}
    }
    let now=1000;
    const window={webkit:{messageHandlers:{alpine:{postMessage(){}}}}};
    const terminal=new Function('Terminal','FitAddon','document','ResizeObserver','window','Date',
        script+'\nreturn terminal;')(Terminal,{FitAddon:class{}},document,class{observe(){}},window,{now:()=>now});
    const equal=(actual,expected)=>{if(actual!==expected)throw Error(JSON.stringify({actual,expected}));};
    const event=y=>({target:layer,touches:[{identifier:0,clientX:0,clientY:y}],cancelable:true,
        preventDefault(){this.prevented=true;},stopPropagation(){}});
    terminal.render(); equal(layer.textContent,'first line\nsecond line\nthird line');
    surfaceEvents.touchstart(event(20));
    lines=['new first','new second','new third'];terminal.render();
    equal(layer.textContent,'first line\nsecond line\nthird line');
    now+=500;
    const hold=event(50);surfaceEvents.touchmove(hold);equal(hold.prevented,undefined);
    selection.isCollapsed=false;listeners.selectionchange();equal(layer.selecting,true);
    surfaceEvents.touchend(event(50));terminal.render();
    equal(layer.textContent,'first line\nsecond line\nthird line');
    const handle=event(0);surfaceEvents.touchstart(handle);surfaceEvents.touchmove(handle);
    equal(handle.prevented,undefined);equal(terminal.scrolls.length,0);
    selection.removeAllRanges();equal(layer.selecting,false);equal(layer.textContent,'new first\nnew second\nnew third');
    surfaceEvents.touchstart(event(40));now+=50;const swipe=event(0);
    surfaceEvents.touchmove(swipe);equal(swipe.prevented,true);equal(terminal.scrolls[0],2);
    surfaceEvents.touchend(swipe);
    surfaceEvents.touchstart(event(10));now+=50;surfaceEvents.touchend(event(10));layerEvents.click();
    equal(terminal.focused,true);
}
run(fs.readFileSync(path.join(__dirname, '../Alpine/TerminalAssets/terminal.js'), 'utf8'));
console.log('Terminal selection tests passed');
