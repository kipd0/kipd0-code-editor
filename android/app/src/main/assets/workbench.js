"use strict";
const $=id=>document.getElementById(id), el=(tag,text,cls)=>{const x=document.createElement(tag);if(text!=null)x.textContent=text;if(cls)x.className=cls;return x;};
const btn=(text,fn,cls)=>{const b=el("button",text,cls);b.type="button";b.onclick=fn;return b;};
const stored=(k,d)=>{try{return JSON.parse(localStorage.getItem(k))??d}catch{return d}}, put=(k,v)=>{try{localStorage.setItem(k,JSON.stringify(v))}catch(e){status("Local storage full; recovery not updated.")}};
let cfg=stored("settings",{theme:"Graphite",editorTheme:"Match Appearance",font:15,autosave:true,delay:2,keys:"{ ( [ : =",nav:208,dock:30,side:false,vertical:false});
let project="",connected=false,active="",other="",focusPane=0,expanded=new Set(),docs=new Map(),terminalMap=new Map(),termId="",termCounter=0,clipboard=null,trash=stored("trash",[]),history=stored("history",{}),recent=stored("recent",[]),drafts=stored("drafts",{});
const keys=["editor","toolbar","activity","explorer","terminal","separator","status","primary","secondary","accent","selection","gutter","comment","string","keyword","literal"];
const palettes={
"Graphite":["15171C","20232B","1B1E25","1C1F26","111319","333740","252F41","E0E5F0","A4ADBF","6BA1FF","2C3B54","858FA4","819A86","A4D49B","C49AFA","82C9E9"],
"Midnight OLED":["000000","111216","090A0D","0C0D11","030304","32343B","131A27","F1F2F6","B3B9C8","81ADFF","22395C","838C9D","89A694","BAE494","C8AEFF","8BD9F4"],
"Xcode Light":["FFFFFF","E8ECF2","E0E6EF","F0F2F7","F5F7FB","C3CBD8","DCE6F3","202632","4C5870","164EA5","CCDCF7","67738A","566748","A1302E","8C2171","184F91"],
"Nord":["2E3440","3B4252","303745","353D4C","292E39","4C566A","3F4B60","ECEFF4","C8D1DF","9DD8E4","425972","9BAAC0","A4B3C8","A3BE8C","D4B7D3","8FBCBB"],
"System Dark":["161618","2C2C2E","202022","232326","101012","444447","2C2C2E","F2F2F7","BBBBC3","79B6FF","284565","9898A6","8FA995","ACD69A","D5AAFF","80D0EB"],
"System Light":["FFFFFF","F2F2F7","E5E5EA","F2F2F7","F7F7F9","C6C6C8","E5E5EA","1C1C1E","494950","0056B3","D5E7FD","62626F","52645C","9B3434","743796","1A6081"]};
function theme(name){return palettes[name==="System"?(matchMedia("(prefers-color-scheme: dark)").matches?"System Dark":"System Light"):name]||palettes.Graphite}
function applySettings(){
 const base=theme(cfg.theme),ed=theme(cfg.editorTheme==="Match Appearance"?cfg.theme:cfg.editorTheme);
 keys.forEach((k,i)=>document.documentElement.style.setProperty("--"+k,"#"+base[i]));
 for(const k of ["editor","primary","gutter","comment","string","keyword","literal"])$("editors").style.setProperty("--"+k,"#"+ed[keys.indexOf(k)]);
 document.documentElement.style.colorScheme=base[0]==="FFFFFF"?"light":"dark";
 document.documentElement.style.setProperty("--font",cfg.font+"px");document.documentElement.style.setProperty("--nav",cfg.nav+"px");document.documentElement.style.setProperty("--dock",cfg.dock+"%");
 $("workspace").classList.toggle("side",cfg.side);$("editors").classList.toggle("vertical",cfg.vertical);
 $("codingKeys").replaceChildren(...["Tab",...cfg.keys.split(/\s+/).filter(Boolean)].map(k=>btn(k,()=>{const cm=focused();cm.replaceSelection(k==="Tab"?"    ":k);cm.focus()})));
 for(const t of terminalMap.values())t.term.options.theme={background:"#"+base[4],foreground:"#"+base[7],cursor:"#"+base[9],selectionBackground:"#"+base[10]};
 put("settings",cfg);resize();
}
function status(msg){$("message").textContent=msg}
function api(method,...args){const r=JSON.parse(Native[method](...args));if(!r.ok)throw Error(r.error);return r.value}
function safe(fn){try{return fn()}catch(e){status(e.message);alert(e.message)}}
function name(path){return path.split("/").pop()}
function parent(path){return path.split("/").slice(0,-1).join("/")}
function join(p,n){return p?p+"/"+n:n}
function valid(n){return n&&n!=="."&&n!==".."&&!/[\/\\*?\[\]\x00]/.test(n)}
function requestName(label,initial=""){const n=prompt(label,initial);if(n===null)return null;if(!valid(n))throw Error("Invalid name");return n}
function choose(title,items){show(title,items.map(([label,fn])=>btn(label,()=>{closeModal();safe(fn)},"choice")),[["Cancel",closeModal]])}
function show(title,children,actions){$("dialogTitle").textContent=title;$("dialogBody").replaceChildren(...children);$("dialogActions").replaceChildren(...actions.map(([label,fn])=>btn(label,()=>safe(fn))));if(!$("modal").open)$("modal").showModal()}
function closeModal(){if($("modal").open)$("modal").close()}
function field(label,type,value){const l=el("label",label),i=el("input");i.type=type;i.value=value??"";l.append(i);return [l,i]}
function connection(){
 const [u,ui]=field("Termux username (whoami)","text",stored("username",""));
 const [p,pi]=field("Termux SSH password","password","");
 const [k,ki]=field("Termux SSH host public key","text",stored("hostKey",""));
 show("Connect to Termux",[el("p","In official Termux, run:"),el("pre","pkg install openssh\npasswd\nsshd -o ListenAddress=127.0.0.1\nwhoami\ncat $PREFIX/etc/ssh/ssh_host_ecdsa_key.pub"),el("p","Paste the username and complete ECDSA public key. The password is not stored. Use the same device; no remote server is used."),u,p,k],[["Cancel",closeModal],["Connect",()=>{
  if([...docs.values()].some(d=>d.dirty)&&!confirm("Reconnect? Unsaved drafts remain in recovery storage."))return;
  const password=pi.value;pi.value="";const root=api("connect",ui.value.trim(),password,ki.value.trim());put("username",ui.value.trim());put("hostKey",ki.value.trim());
  connected=true;for(const t of terminalMap.values()){t.term.dispose();t.node.remove()}terminalMap.clear();termId="";project="";docs.clear();active="";other="";expanded.clear();renderTabs();renderEditors();renderTerminalTabs();closeModal();status(root);renderTree();
 }]]);
}
function projectList(){if(!connected)return connection();if(!flush())return;project="";expanded.clear();closeAllTerminals();docs.clear();active="";other="";renderTabs();renderEditors();$("navigator").hidden=false;renderTree()}
function openProject(p){if(project!==p){if(!flush())return;closeAllTerminals();docs.clear();active="";other="";expanded.clear()}project=p;recent=[p,...recent.filter(x=>x!==p)].slice(0,15);put("recent",recent);expanded.add(p);renderTree();renderTabs();renderEditors();if(innerWidth<=680)$("navigator").hidden=true}
function list(path){return api("list",path).filter(x=>x.name!==".kipd0-trash")}
function renderTree(){
 $("projectLabel").textContent=project?" / "+project:"";$("navTitle").textContent=project?"EXPLORER":"PROJECTS";const root=$("tree");root.replaceChildren();
 if(!connected){root.append(btn("Connect to Termux",connection));return}
 try{
 if(!project){const all=list("").filter(x=>x.folder);if(!all.length)root.append(el("p","No projects"));const ordered=[...all].sort((a,b)=>{let i=recent.indexOf(a.name),j=recent.indexOf(b.name);return (i<0?999:i)-(j<0?999:j)});for(const item of ordered)addEntry(root,item,item.name,0,true)}
 else for(const item of list(project))addEntry(root,item,join(project,item.name),0,false);
 }catch(e){root.append(el("p",e.message))}
}
function addEntry(root,item,path,depth,projectRow){
 const row=el("div",null,"entry"+(path===active?" active":""));row.style.paddingLeft=(7+depth*15)+"px";row.append(el("span",item.folder?(expanded.has(path)?"⌄":"▸"):"·","icon"));
 row.append(btn(item.name,()=>safe(()=>{if(projectRow)return openProject(path);if(item.folder){expanded.has(path)?expanded.delete(path):expanded.add(path);renderTree()}else openFile(path)}),"name"),btn("⋯",()=>entryMenu(path,item.folder),"menu"));row.oncontextmenu=e=>{e.preventDefault();entryMenu(path,item.folder)};root.append(row);
 if(!projectRow&&item.folder&&expanded.has(path)&&depth<30)for(const child of list(path))addEntry(root,child,join(path,child.name),depth+1,false);
}
function makeFile(folder,at=project){if(!connected)return connection();if(!at&&!folder)throw Error("Create a project first.");const n=requestName(folder?(at?"New folder":"New project"):"New file");if(n===null)return;const p=join(at,n);api("create",p,folder);expanded.add(at);renderTree();if(!folder)openFile(p)}
function flush(paths=[...docs.keys()]){try{for(const p of paths){const d=docs.get(p);if(d?.dirty)saveFile(p)}return true}catch(e){alert(e.message);return false}}
function entryMenu(p,folder){
 const actions=[];
 if(folder){actions.push(["New File",()=>makeFile(false,p)],["New Folder",()=>makeFile(true,p)])}
 actions.push(["Rename",()=>{const n=requestName("Rename",name(p));if(!n)return;move(p,join(parent(p),n))}],["Cut",()=>{clipboard={p,cut:true,folder};status("Cut "+p)}],["Copy",()=>{clipboard={p,cut:false,folder};status("Copied "+p)}]);
 if(folder&&clipboard)actions.push(["Paste into Folder",()=>paste(p)]);
 if(!folder)actions.push(["Duplicate",()=>{const n=requestName("Duplicate as",name(p)+".copy");if(n)copy(p,join(parent(p),n),false)}]);
 actions.push(["Move to Trash",()=>remove(p)]);choose(name(p),actions)
}
function affected(p){return [...docs.keys()].filter(x=>x===p||x.startsWith(p+"/"))}
function move(p,to){if(to===p||to.startsWith(p+"/"))throw Error("Invalid destination");if(!flush(affected(p)))return;api("rename",p,to);for(const old of affected(p))closeFile(old,true);if(project===p)project=to;expanded.clear();if(project)expanded.add(project);renderTree()}
function copy(p,to,folder){if(to===p||to.startsWith(p+"/"))throw Error("Invalid destination");if(!flush(affected(p)))return;api("copy",p,to);renderTree()}
function paste(at){if(!clipboard)return;const to=join(at,name(clipboard.p));clipboard.cut?move(clipboard.p,to):copy(clipboard.p,to,clipboard.folder);if(clipboard.cut)clipboard=null}
function remove(p){if(!confirm("Move "+p+" to Trash?"))return;if(!flush(affected(p)))return;try{api("create",".kipd0-trash",true)}catch(e){if(!e.message.includes("exists"))throw e}const dest=".kipd0-trash/"+Date.now()+"-"+name(p);api("rename",p,dest);trash.push({p,dest});put("trash",trash);for(const x of affected(p))closeFile(x,true);if(project===p){project="";closeAllTerminals()}renderTree()}
function trashView(){choose("Trash",trash.length?trash.flatMap(t=>[["Restore "+t.p,()=>{api("rename",t.dest,t.p);trash=trash.filter(x=>x!==t);put("trash",trash);renderTree()}],["Delete permanently: "+t.p,()=>{if(!confirm("Permanently delete "+t.p+"?"))return;api("deleteTrash",t.dest);trash=trash.filter(x=>x!==t);put("trash",trash);renderTree()}]]):[["Trash is empty",()=>{}]])}
function mode(p){const ext=p.split(".").pop().toLowerCase();return ({js:"javascript",mjs:"javascript",ts:"text/typescript",json:"application/json",html:"htmlmixed",htm:"htmlmixed",xml:"xml",css:"css",py:"python",rs:"rust",sh:"shell",bash:"shell",md:"markdown",yml:"yaml",yaml:"yaml",toml:"toml",sql:"text/x-sql",swift:"swift",c:"text/x-csrc",h:"text/x-csrc",cpp:"text/x-c++src",java:"text/x-java",kt:"text/x-kotlin"})[ext]||null}
const options={lineNumbers:true,lineWrapping:true,indentUnit:4,tabSize:4,indentWithTabs:false,matchBrackets:true,autoCloseBrackets:true,foldGutter:true,gutters:["CodeMirror-linenumbers","CodeMirror-foldgutter"],viewportMargin:10,extraKeys:{"Tab":cm=>cm.replaceSelection("    "),"Ctrl-S":()=>safe(()=>saveFile(currentPath())),"Cmd-S":()=>safe(()=>saveFile(currentPath())),"Ctrl-Space":"autocomplete","Ctrl-/":"toggleComment","Cmd-/":"toggleComment","Ctrl-F":"findPersistent","Ctrl-H":"replace","Ctrl-L":"jumpToLine","Alt-Shift-Down":cm=>{const c=cm.getCursor();cm.addSelection({line:Math.min(c.line+1,cm.lastLine()),ch:c.ch})}}};
const cms=[CodeMirror($("primary"),options),CodeMirror($("secondary"),options)];
const blank=()=>new CodeMirror.Doc("");
function focused(){return cms[focusPane]}
function currentPath(){return focusPane===1&&other?other:active}
function openFile(p){
 if(!docs.has(p)){if(docs.size>=20)throw Error("Close a tab first (20-tab limit).");const base=api("read",p);let content=base;const draft=drafts[p];let baseline=base;if(draft&&draft.text!==base){if(confirm((draft.base!==base?"File changed since the recovery draft was created. Recover draft without overwriting disk? ":"Recover unsaved draft? ")+name(p))){content=draft.text;baseline=draft.base}else{delete drafts[p];put("drafts",drafts)}}const doc=new CodeMirror.Doc(content,mode(p));const d={doc,base:baseline,dirty:content!==baseline,timer:null};docs.set(p,d);doc.on("change",()=>changed(p))}
 if(p===other){focusPane=1;cms[1].focus()}else{active=p;focusPane=0}renderEditors();renderTabs();renderTree();if(innerWidth<=680)$("navigator").hidden=true;
}
function changed(p){const d=docs.get(p);if(!d)return;d.dirty=d.doc.getValue()!==d.base;if(d.dirty)drafts[p]={text:d.doc.getValue(),base:d.base};else delete drafts[p];put("drafts",drafts);try{Native.updatePreview(previewSnapshot())}catch{}clearTimeout(d.timer);if(cfg.autosave&&d.dirty)d.timer=setTimeout(()=>{try{saveFile(p)}catch(e){status(e.message)}},cfg.delay*1000);renderTabs()}
function saveFile(p){const d=docs.get(p);if(!d||!d.dirty)return;const value=d.doc.getValue();api("save",p,value,d.base);const h=history[p]||[];h.unshift({at:new Date().toISOString(),text:d.base});history[p]=h.slice(0,5);put("history",history);d.base=value;d.dirty=false;try{Native.updatePreview(previewSnapshot())}catch{}clearTimeout(d.timer);delete drafts[p];put("drafts",drafts);renderTabs();status("Saved "+name(p))}
function closeFile(p,force=false){const d=docs.get(p);if(!d)return;if(d.dirty&&!force){if(confirm("Save changes to "+name(p)+"?"))saveFile(p);else if(!confirm("Discard unsaved changes?"))return}clearTimeout(d.timer);docs.delete(p);delete drafts[p];put("drafts",drafts);if(active===p)active=[...docs.keys()].find(x=>x!==other)||"";if(other===p)other="";if(!active&&other){active=other;other=""}focusPane=0;renderEditors();renderTabs()}
function renderTabs(){const root=$("tabs");root.replaceChildren();for(const [p,d] of docs){const t=el("div",null,"tab"+(p===currentPath()?" active":""));t.append(btn((d.dirty?"● ":"")+name(p),()=>safe(()=>openFile(p)),d.dirty?"dirty":""),btn("×",()=>safe(()=>closeFile(p))));root.append(t)}}
function renderEditors(){
 $("welcome").hidden=!!active;$("secondary").hidden=!other;
 const desired=[docs.get(active)?.doc,docs.get(other)?.doc];for(let i=0;i<2;i++)if(cms[i].getDoc()!==desired[i])cms[i].swapDoc(blank());for(let i=0;i<2;i++){if(desired[i]&&cms[i].getDoc()!==desired[i])cms[i].swapDoc(desired[i]);cms[i].refresh()}
 renderTabs();resize();
}
cms.forEach((cm,i)=>{cm.on("focus",()=>{focusPane=i;renderTabs()});cm.on("cursorActivity",()=>{if(i===focusPane){const c=cm.getCursor();$("cursor").textContent="Ln "+(c.line+1)+", Col "+(c.ch+1)}})});
function split(){if(other){other="";focusPane=0;renderEditors();return}const paths=[...docs.keys()].filter(x=>x!==active);choose("Split editor",[...paths.map(p=>[name(p),()=>{other=p;renderEditors()}]),["Toggle split placement",()=>{cfg.vertical=!cfg.vertical;applySettings()}]])}
function walk(p,files,limit=1000){if(files.length>=limit)return;for(const x of list(p)){if(files.length>=limit)return;const q=join(p,x.name);if(x.folder){if(!x.name.startsWith(".")&&!["node_modules","target","build"].includes(x.name))walk(q,files,limit)}else files.push(q)}}
function searchProject(content){if(!project)return projectList();const [l,i]=field(content?"Search project contents":"Quick Open","search","");const hits=el("div");let paths=[];walk(project,paths);function update(){hits.replaceChildren();const q=i.value.toLowerCase();if(content&&!q)return;for(const p of paths){if(hits.childElementCount>=100)break;if(content){let text;try{text=docs.get(p)?.doc.getValue()??api("read",p)}catch{continue}const lines=text.split("\n");for(let n=0;n<lines.length&&hits.childElementCount<100;n++)if(lines[n].toLowerCase().includes(q))hits.append(btn(p+":"+(n+1)+" "+lines[n].trim(),()=>{closeModal();safe(()=>{openFile(p);focused().setCursor(n,0)})},"choice"))}else if(p.toLowerCase().includes(q))hits.append(btn(p,()=>{closeModal();safe(()=>openFile(p))},"choice"))}}
 i.oninput=()=>{if(!content)update()};show(content?"Project Search":"Quick Open",[l,hits],[["Close",closeModal],["Search",update]]);if(!content)update();i.focus()}
function restoreVersion(){const p=currentPath();if(!p)return;choose("Earlier versions",(history[p]||[]).map(h=>[h.at,()=>{if(confirm("Restore into current editor?"))focused().setValue(h.text)}]))}
function reload(){const p=currentPath(),d=docs.get(p);if(!d)return;if(d.dirty&&!confirm("Discard unsaved edits and reload?"))return;const t=api("read",p);d.base=t;d.doc.setValue(t);status("Reloaded "+name(p))}
function commands(){const cm=focused();const list=[["Quick Open",()=>searchProject(false)],["Project Search",()=>searchProject(true)],["Save",()=>saveFile(currentPath())],["Find in File",()=>cm.execCommand("findPersistent")],["Replace",()=>cm.execCommand("replace")],["Replace All",()=>cm.execCommand("replaceAll")],["Go to Line",()=>cm.execCommand("jumpToLine")],["Undo",()=>cm.undo()],["Redo",()=>cm.redo()],["Toggle Comment",()=>cm.toggleComment()],["Fold / Unfold",()=>cm.foldCode(cm.getCursor())],["Matching Delimiter",()=>{const m=cm.findMatchingBracket(cm.getCursor());if(m?.to)cm.setCursor(m.to)}],["Add Cursor",()=>{const c=cm.getCursor();cm.addSelection({line:Math.min(c.line+1,cm.lastLine()),ch:c.ch})}],["Clear Extra Cursors",()=>cm.setSelection(cm.getCursor())],["Format JSON",()=>cm.setValue(JSON.stringify(JSON.parse(cm.getValue()),null,2))],["Autocomplete",()=>cm.showHint({hint:CodeMirror.hint.anyword})],["Restore Earlier Version",restoreVersion],["Reload from Disk",reload],["Open Preview",preview],["Split Editor",split],["Toggle Zen Mode",()=>{document.body.classList.toggle("zen");resize()}],["Settings",settings]];
 const [l,i]=field("Filter commands","search","");const root=el("div");const update=()=>root.replaceChildren(...list.filter(x=>x[0].toLowerCase().includes(i.value.toLowerCase())).map(([label,fn])=>btn(label,()=>{closeModal();safe(fn)},"choice")));i.oninput=update;update();show("Command Palette",[l,root],[["Close",closeModal]]);i.focus()
}
function previewSnapshot(){return JSON.stringify(Object.fromEntries([...docs].filter(([p,d])=>p.startsWith(project+"/")&&d.dirty).map(([p,d])=>[p,d.doc.getValue()])))}
function preview(){const p=currentPath();if(!p)throw Error("Open an HTML file first");if(!/\.html?$/i.test(p))throw Error("Open an HTML file for preview");api("preview",p,previewSnapshot())}
function settings(){const controls=[];function select(label,key,values){const l=el("label",label),s=el("select");for(const v of values){const o=el("option",v);o.value=v;s.append(o)}s.value=cfg[key];s.onchange=()=>{cfg[key]=s.value;applySettings()};l.append(s);controls.push(l)}
 const themes=["Graphite","Midnight OLED","Xcode Light","Nord","System"];select("Appearance","theme",themes);select("Editor theme","editorTheme",["Match Appearance",...themes]);
 for(const [label,key,type,min,max] of [["Font size","font","number",10,30],["Autosave delay (seconds)","delay","number",1,30],["Coding keyboard keys","keys","text",0,0]]){const [l,i]=field(label,type,cfg[key]);if(type==="number"){i.min=min;i.max=max}i.onchange=()=>{cfg[key]=type==="number"?Math.max(min,Math.min(max,Number(i.value)||min)):i.value;applySettings()};controls.push(l)}
 const l=el("label","Autosave"),c=el("input");c.type="checkbox";c.checked=cfg.autosave;c.onchange=()=>{cfg.autosave=c.checked;for(const [p,d] of docs){clearTimeout(d.timer);if(cfg.autosave&&d.dirty)d.timer=setTimeout(()=>safe(()=>saveFile(p)),cfg.delay*1000)}applySettings()};l.append(c);controls.push(l,el("p","Termux files remain on your device. No analytics. SSH password is held in memory only."));show("Settings",controls,[["Done",closeModal]])}
function openDock(){if(!project)throw Error("Open a project first");$("dock").hidden=false;$("dockGrip").hidden=false;if(!terminalMap.size)newTerminal();resize()}
function closeDock(){$("dock").hidden=true;$("dockGrip").hidden=true;resize()}
function newTerminal(){if(!project)throw Error("Open a project first");$("dock").hidden=false;$("dockGrip").hidden=false;const id=String(++termCounter);const node=el("div");$("terminals").append(node);const base=theme(cfg.theme);const term=new Terminal({fontSize:13,fontFamily:"monospace",cursorBlink:true,scrollback:5000,theme:{background:"#"+base[4],foreground:"#"+base[7]}});const fit=new FitAddon.FitAddon();term.loadAddon(fit);term.open(node);const entry={id,node,term,fit};terminalMap.set(id,entry);selectTerminal(id);fit.fit();try{api("shell",id,project,term.cols,term.rows)}catch(e){term.writeln(e.message);status(e.message)}term.onData(data=>{try{if(ctrl&&data.length===1)data=String.fromCharCode(data.toUpperCase().charCodeAt(0)&31);if(alt)data="\x1b"+data;ctrl=alt=false;api("send",id,data)}catch(e){status(e.message)}});term.onResize(({cols,rows})=>Native.resize(id,cols,rows));renderTerminalTabs()}
function selectTerminal(id){termId=id;for(const t of terminalMap.values())t.node.hidden=t.id!==id;renderTerminalTabs();resize()}
function renderTerminalTabs(){const root=$("terminalTabs");root.replaceChildren();for(const [id,t] of terminalMap){const tab=el("div",null,"tab"+(id===termId?" active":""));tab.append(btn("Terminal "+id,()=>selectTerminal(id)),btn("×",()=>closeTerminal(id)));root.append(tab)}}
function closeTerminal(id){const t=terminalMap.get(id);if(!t)return;Native.closeShell(id);t.term.dispose();t.node.remove();terminalMap.delete(id);if(termId===id){termId=terminalMap.keys().next().value||"";if(termId)selectTerminal(termId)}renderTerminalTabs()}
function closeAllTerminals(){for(const id of [...terminalMap.keys()])closeTerminal(id);closeDock()}
window.receive=(event,id,data)=>{const t=terminalMap.get(id);if(!t)return;if(event==="data"){const raw=atob(data);t.term.write(Uint8Array.from(raw,c=>c.charCodeAt(0)))}else if(event==="paste"){if(data)api("send",id,data)}else t.term.writeln("\r\n[Shell exited. Open a new terminal.]")};
function resize(){requestAnimationFrame(()=>{cms.forEach(cm=>cm.refresh());const t=terminalMap.get(termId);if(t&&!$("dock").hidden)try{t.fit.fit()}catch{}})}
let ctrl=false,alt=false;
$("terminalKeys").replaceChildren(...["Esc","Tab","Ctrl","Alt","←","↑","↓","→","/","-","|","^C","Copy","Paste","Restart"].map(k=>btn(k,()=>safe(()=>{const t=terminalMap.get(termId);if(!t)return;if(k==="Restart"){closeTerminal(termId);newTerminal();return}if(k==="Copy"){if(t.term.hasSelection())Native.copyText(t.term.getSelection());return}if(k==="Paste"){Native.pasteTerminal(termId);return}if(k==="Ctrl"){ctrl=!ctrl;status(ctrl?"Ctrl armed":"Ctrl off");return}if(k==="Alt"){alt=!alt;status(alt?"Alt armed":"Alt off");return}let val=({Esc:"\x1b",Tab:"\t","←":"\x1b[D","↑":"\x1b[A","↓":"\x1b[B","→":"\x1b[C","^C":"\x03"})[k]||k;if(ctrl&&val.length===1)val=String.fromCharCode(val.toUpperCase().charCodeAt(0)&31);if(alt)val="\x1b"+val;ctrl=alt=false;api("send",termId,val);t.term.focus()}))));
function drag(handle,fn){$(handle).onpointerdown=e=>{const h=$(handle);h.setPointerCapture(e.pointerId);h.onpointermove=ev=>{fn(ev);resize()};h.onpointerup=h.onpointercancel=()=>{h.onpointermove=null;put("settings",cfg)}}}
drag("navGrip",e=>{cfg.nav=Math.min(340,Math.max(160,e.clientX-48));document.documentElement.style.setProperty("--nav",cfg.nav+"px")});
drag("dockGrip",e=>{if(cfg.side&&innerWidth>680)return;const r=$("workspace").getBoundingClientRect();cfg.dock=Math.min(65,Math.max(20,(r.bottom-e.clientY)/r.height*100));document.documentElement.style.setProperty("--dock",cfg.dock+"%")});
for(const [id,fn] of Object.entries({projects:projectList,quick:()=>searchProject(false),save:()=>saveFile(currentPath()),preview,split,tools:commands,explorer:()=>{$("navigator").hidden=!$("navigator").hidden;$("navGrip").hidden=$("navigator").hidden;resize()},search:()=>searchProject(true),dev:()=>{$("dock").hidden?openDock():closeDock()},settings,newFile:()=>makeFile(false),newFolder:()=>makeFile(true),refresh:renderTree,trash:trashView,connection,connectWelcome:connection,newTerminal,closeDock,dockPlacement:()=>{cfg.side=!cfg.side;applySettings()}}))$(id).onclick=()=>safe(fn);
window.addEventListener("resize",resize);
document.addEventListener("keydown",e=>{if(!(e.ctrlKey||e.metaKey))return;const k=e.key.toLowerCase();if(k==="s"){e.preventDefault();safe(()=>saveFile(currentPath()))}else if(k==="p"){e.preventDefault();safe(()=>e.shiftKey?commands():searchProject(false))}else if(k==="b"){e.preventDefault();$("explorer").click()}else if(k==="f"&&e.shiftKey){e.preventDefault();safe(()=>searchProject(true))}else if(k==="w"){e.preventDefault();safe(()=>closeFile(currentPath()))}});
if(innerWidth<=680)$("navigator").hidden=true;applySettings();renderEditors();
