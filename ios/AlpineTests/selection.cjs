const fs = require('node:fs');
const path = require('node:path');
function run(script) {
    const handlers={}, messages=[], scrolls=[];
    const values=['older','hello world','日本 abc','third'];
    const makeLine=(text)=>({
        translateToString:()=>text,
        getCell(c){
            const cells = text.startsWith('日本') ? ['日',null,'本',null,' ','a','b','c'] : [...text];
            return {getWidth:()=>cells[c]===null?0:1,getChars:()=>cells[c]||''};
        }
    });
    class Terminal {
        constructor(){
            this.rows=3;this.cols=20;this.options={fontSize:14};
            this.buffer={active:{type:'normal',viewportY:1,getLine:i=>makeLine(values[i]||'')}};
        }
        loadAddon(){} open(){} onData(){} onResize(){} scrollLines(n){scrolls.push(n);}
    }
    const surface={addEventListener:(name,fn)=>handlers[name]=fn,querySelector:()=>({
        getBoundingClientRect:()=>({left:10,top:20,right:210,bottom:80,width:200,height:60})
    })};
    const document={getElementById:id=>id==='terminal'?surface:{appendChild(){}},
        createElement:()=>({addEventListener(){},setAttribute(){}})};
    const window={webkit:{messageHandlers:{alpine:{postMessage:m=>messages.push(m)}}}};
    new Function('Terminal','FitAddon','document','ResizeObserver','window',script)(
        Terminal,{FitAddon:class{}},document,class{observe(){}},window);
    const equal=(a,b)=>{if(a!==b)throw Error(JSON.stringify({a,b}));};
    equal(window.selectTerminalTextAt(45,25),true);
    let selection=messages.pop().selectTerminal;
    equal(selection.text,'hello world\n日本 abc\nthird');
    equal(selection.offset,3);
    equal(window.selectTerminalTextAt(65,45),true);
    selection=messages.pop().selectTerminal;
    equal(selection.offset,'hello world\n日本 '.length);
    equal(window.selectTerminalTextAt(20,90),false);
    const event=y=>({touches:[{identifier:0,clientX:20,clientY:y}],cancelable:true,
        preventDefault(){this.prevented=true;},stopPropagation(){}});
    handlers.touchstart(event(50)); const swipe=event(10); handlers.touchmove(swipe);
    equal(swipe.prevented,true);equal(scrolls[0],2);
    handlers.touchcancel();
}
run(fs.readFileSync(path.join(__dirname,'../Alpine/TerminalAssets/terminal.js'),'utf8'));
console.log('Terminal native selection bridge tests passed');
