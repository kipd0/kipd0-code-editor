"use strict";
const $=id=>document.getElementById(id), el=(tag,text,cls)=>{const x=document.createElement(tag);if(text!=null)x.textContent=text;if(cls)x.className=cls;return x;};
const btn=(text,fn,cls)=>{const b=el("button",text,cls);b.type="button";b.onclick=fn;return b;};
const stored=(k,d)=>{try{return JSON.parse(localStorage.getItem(k))??d}catch{return d}}, put=(k,v)=>{try{localStorage.setItem(k,JSON.stringify(v))}catch(e){status("Local storage full; recovery not updated.")}};
let cfg={theme:"Graphite",editorTheme:"Match Appearance",font:15,autosave:true,delay:2,keys:"{ ( [ : =",nav:208,dock:30,side:false,vertical:false,split:50,bottomSplit:50,sideDock:36,...stored("settings",{})};
let project="",connected=false,active="",other="",focusPane=0,expanded=new Set(),docs=new Map(),terminalMap=new Map(),termId="",termCounter=0,clipboard=null,recent=stored("recent",[]);
let profile="", workspaceEpoch=0, treeRequest=0, openRequest=0, projectChanging=false, holdWorkspace=false, draggedPath="";
const pending=new Map(), loading=new Map();
let requestId=0;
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
 for(const k of ["editor","primary","gutter","comment","string","keyword","literal","accent","selection"])$("editors").style.setProperty("--"+k,"#"+ed[keys.indexOf(k)]);
 document.documentElement.style.setProperty("--split",cfg.split+"%");
 document.documentElement.style.setProperty("--bottom-split",cfg.bottomSplit+"%");
 document.documentElement.style.setProperty("--side-dock",cfg.sideDock+"%");
 document.documentElement.style.colorScheme=base[0]==="FFFFFF"?"light":"dark";
 Native.setChrome("#"+base[1],"#"+base[7],base[0]==="FFFFFF");
 document.documentElement.style.setProperty("--font",cfg.font+"px");document.documentElement.style.setProperty("--nav",cfg.nav+"px");document.documentElement.style.setProperty("--dock",cfg.dock+"%");
 $("workspace").classList.toggle("side",cfg.side);$("editors").classList.toggle("vertical",cfg.vertical);
 $("codingKeys").replaceChildren(...["Tab",...cfg.keys.split(/\s+/).filter(Boolean)].map(k=>btn(k,()=>{const cm=focused();if(!currentPath())return;if(k==="Tab")cm.execCommand("insertSoftTab");else cm.replaceSelections(cm.listSelections().map(()=>k));cm.focus()})));
 for(const t of terminalMap.values())t.term.options.theme={background:"#"+base[4],foreground:"#"+base[7],cursor:"#"+base[9],selectionBackground:"#"+base[10]};
 put("settings",cfg);resize();persistWorkspace();
}
function status(msg){$("message").textContent=msg}
function api(method,...args){
 const id=String(++requestId);
 return new Promise((resolve,reject)=>{
  pending.set(id,{resolve,reject});
  try{Native.request(id,method,JSON.stringify(args))}catch(e){pending.delete(id);reject(e)}
 });
}
async function safe(fn){try{return await fn()}catch(e){status(e.message);alert(e.message)}}
function journalKey(p){return JSON.stringify([profile,p])}
function persistWorkspace(){
 if(holdWorkspace||!connected)return;
 put("workspace/"+profile,{project,tabs:[...docs.keys()],active,other,focusPane,expanded:[...expanded],
  navigator:!$("navigator").hidden,dock:!$("dock").hidden,zen:document.body.classList.contains("zen")});
}
async function restoreWorkspace(){
 const state=stored("workspace/"+profile,{});
 if(!state.project || !(await list("")).some(x=>x.folder&&x.name===state.project))return;
 await openProject(state.project);
 expanded=new Set([project,...(state.expanded||[]).filter(p=>p.startsWith(project+"/"))]);
 for(const p of (state.tabs||[]).slice(0,20)){
  if(!p.startsWith(project+"/"))continue;
  try{await loadFile(p,workspaceEpoch)}catch(e){status(name(p)+": "+e.message)}
 }
 active=docs.has(state.active)?state.active:docs.keys().next().value||"";
 other=state.other!==active&&docs.has(state.other)?state.other:"";
 focusPane=other&&state.focusPane===1?1:0;
 $("navigator").hidden=state.navigator===false;
 document.body.classList.toggle("zen",!!state.zen);
 renderEditors();await renderTree();
 if(state.dock)await openDock();
}
function name(path){return path.split("/").pop()}
function parent(path){return path.split("/").slice(0,-1).join("/")}
function join(p,n){return p?p+"/"+n:n}
function valid(n){return n&&n.trim()&&n!=="."&&n!==".."&&!n.startsWith(".kipd0-")&&!/[\/\\*?\[\]\x00]/.test(n)}
function requestName(label,initial=""){const n=prompt(label,initial);if(n===null)return null;if(!valid(n))throw Error("Invalid name");return n}
function choose(title,items){show(title,items.map(([label,fn])=>btn(label,()=>{closeModal();safe(fn)},"choice")),[["Cancel",closeModal]])}
function show(title,children,actions){$("dialogTitle").textContent=title;$("dialogBody").replaceChildren(...children);$("dialogActions").replaceChildren(...actions.map(([label,fn])=>btn(label,()=>safe(fn))));if(!$("modal").open)$("modal").showModal()}
function closeModal(){if($("modal").open)$("modal").close()}
function field(label,type,value){const l=el("label",label),i=el("input");i.type=type;i.value=value??"";l.append(i);return [l,i]}
function connection(){
 const [u,ui]=field("Termux username (whoami)","text",stored("username",""));
 const [p,pi]=field("Termux SSH password","password","");
 const [k,ki]=field("Termux SSH host public key","text",stored("hostKey",""));
 show("Connect to Termux",[el("p","In official Termux, run:"),el("pre","pkg install openssh\npasswd\nsshd -o ListenAddress=127.0.0.1\nwhoami\ncat $PREFIX/etc/ssh/ssh_host_ecdsa_key.pub"),el("p","Paste the username and complete ECDSA public key. The password is not stored. Use the same device; no remote server is used."),u,p,k],[["Cancel",closeModal],["Connect",async()=>{
  if(projectChanging||!await leaving([...docs.keys()]))return;
  projectChanging=true;
  const password=pi.value, user=ui.value.trim(), key=ki.value.trim();
  pi.value="";
  try{
   persistWorkspace();
   for(const p of docs.keys())await discardDraft(p);
   holdWorkspace=true;Native.dismissPreview();
   await closeAllTerminals();
   workspaceEpoch++;connected=false;Native.setDropProject("");
   clearDocuments();project="";expanded.clear();renderEditors();void renderTree();
   const root=await api("connect",user,password,key);
   profile=user+"/"+key.split(/\s+/).slice(0,2).join(" ");
   put("username",user);put("hostKey",key);
   connected=true;closeModal();status(root);await restoreWorkspace();await renderTree();
  }finally{holdWorkspace=false;projectChanging=false;persistWorkspace()}
 }]]);
}
function clearDocuments(){
 for(const d of docs.values()){clearTimeout(d.timer);clearTimeout(d.journalTimer)}
 docs.clear();active=other="";focusPane=0;
}
async function switchProject(p){
 Native.dismissPreview();
 for(const path of docs.keys())await discardDraft(path);
 await closeAllTerminals();
 workspaceEpoch++;clearDocuments();expanded.clear();project=p;Native.setDropProject(p);
 if(p){
  recent=[p,...recent.filter(x=>x!==p)].slice(0,15);put("recent",recent);expanded.add(p);
 }
 $("navigator").hidden=!!p&&innerWidth<620;
 renderEditors();await renderTree();persistWorkspace();
}
async function projectList(){
 if(!connected)return connection();
 if(projectChanging)return;
 projectChanging=true;
 try{if(await leaving([...docs.keys()]))await switchProject("")}
 finally{projectChanging=false}
}
async function openProject(p){
 if(project===p)return;
 if(holdWorkspace)return switchProject(p);
 if(projectChanging)return;
 projectChanging=true;
 try{if(await leaving([...docs.keys()]))await switchProject(p)}
 finally{projectChanging=false}
}
async function list(path){return (await api("list",path)).filter(x=>!x.name.startsWith(".kipd0-"))}
async function renderTree(){
 const id=++treeRequest, current=project, root=$("tree"), signature=[];
 $("projectLabel").textContent=current?" / "+current:"";$("navTitle").textContent=current?"EXPLORER":"PROJECTS";
 document.body.classList.toggle("has-project",!!current);
 $("navGrip").hidden=$("navigator").hidden;
 if(!connected){delete root.dataset.signature;root.replaceChildren(btn("Connect to Termux",connection));return}
 const fragment=document.createDocumentFragment();
 async function visit(at,depth){
  let entries=await list(at);
  if(id!==treeRequest)return;
  if(!current){
   entries=entries.filter(x=>x.folder).sort((a,b)=>(recent.indexOf(a.name)+1||999)-(recent.indexOf(b.name)+1||999));
   if(!entries.length)fragment.append(el("p","No projects"));
  }
  for(const item of entries){
   const path=join(at,item.name);
   signature.push([path,item.folder,expanded.has(path),path===active]);
   addEntry(fragment,item,path,depth,!current);
   if(current&&item.folder&&expanded.has(path)&&depth<30)await visit(path,depth+1);
   if(id!==treeRequest)return;
  }
 }
 try{await visit(current,0)}catch(e){signature.push(e.message);fragment.append(el("p",e.message))}
 if(id===treeRequest){
  const key=JSON.stringify([current,signature]);
  if(root.dataset.signature!==key){root.replaceChildren(fragment);root.dataset.signature=key}
 }
}
function addEntry(root,item,path,depth,projectRow){
 const row=el("div",null,"entry"+(path===active?" active":""));
 row.style.paddingLeft=(7+depth*15)+"px";
 row.append(el("span",item.folder?(expanded.has(path)?"⌄":"▸"):"·","icon"));
 row.append(btn(item.name,()=>safe(async()=>{
  if(projectRow)return openProject(path);
  if(!item.folder)return canPreview(path)&&!/\.(?:html?|svg)$/i.test(path)?preview(path):openFile(path);
  expanded.has(path)?expanded.delete(path):expanded.add(path);
  persistWorkspace();await renderTree();
 }),"name"),btn("⋯",()=>entryMenu(path,item.folder),"menu"));
 row.oncontextmenu=e=>{e.preventDefault();entryMenu(path,item.folder)};
 if(!projectRow){
  row.draggable=true;
  row.ondragstart=e=>{draggedPath=path;e.dataTransfer.setData("text/plain",path);e.dataTransfer.effectAllowed="copyMove"};
  row.ondragend=()=>{draggedPath=""};
 }
 if(item.folder)dropTarget(row,path);
 root.append(row);
}
function dropTarget(node,at){
 node.ondragover=e=>{if(!draggedPath)return;e.preventDefault();e.dataTransfer.dropEffect=e.ctrlKey?"copy":"move";node.classList.add("drop")};
 node.ondragleave=()=>node.classList.remove("drop");
 node.ondrop=e=>{
  node.classList.remove("drop");
  if(!draggedPath)return;
  e.preventDefault();e.stopPropagation();
  const from=draggedPath,to=join(at,name(from));draggedPath="";
  void safe(()=>e.ctrlKey?copy(from,to):move(from,to));
 };
}
function transferMenu(){
 if(!connected)return connection();
 choose("Import / Export",[
  ...(project?[["Import Files",()=>Native.pick("importFile",project)],
   ["Export Project",async()=>{if(await flush(affected(project)))Native.pick("export",project)}]]:[]),
  ["Import Folder",()=>Native.pick("importFolder",project)]
 ]);
}
async function makeFile(folder,at=project){
 if(!connected)return connection();
 if(!at&&!folder)throw Error("Create a project first.");
 const n=requestName(folder?(at?"New folder":"New project"):"New file");
 if(n===null)return;
 const p=join(at,n);await api("create",p,folder);expanded.add(at);
 if(!folder)await openFile(p);else await renderTree();
}
async function flush(paths=[...docs.keys()]){
 for(const p of paths){
  const d=docs.get(p);
  if(d?.dirty)await saveFile(p);
  if(d?.dirty)return false;
 }
 return true;
}
async function leaving(paths){
 const buffers=paths.map(p=>docs.get(p)).filter(Boolean);
 for(const d of buffers)clearTimeout(d.timer);
 await Promise.allSettled(buffers.map(d=>d.saving).filter(Boolean));
 const dirty=buffers.filter(d=>d.dirty);
 if(!dirty.length)return true;
 const allowed=await new Promise(resolve=>{
  const modal=$("modal");
  function cancelled(){resolve(false)}
  function decide(fn){
   modal.removeEventListener("cancel",cancelled);closeModal();
   safe(fn).then(value=>resolve(value===true));
  }
  show("Unsaved changes",[el("p",dirty.map(d=>name(d.path)).join(", "))],[
   ["Cancel",()=>decide(()=>false)],
   ["Discard Changes",()=>decide(()=>true)],
   ["Save",()=>decide(()=>flush(paths))]
  ]);
  modal.addEventListener("cancel",cancelled,{once:true});
 });
 if(!allowed)buffers.forEach(scheduleSave);
 return allowed;
}
function entryMenu(p,folder){
 const actions=[];
 if(folder)actions.push(["New File",()=>makeFile(false,p)],["New Folder",()=>makeFile(true,p)],
  ["Import Files",()=>Native.pick("importFile",p)],["Import Folder",()=>Native.pick("importFolder",p)]);
 actions.push(["Rename",async()=>{const n=requestName("Rename",name(p));if(n)await move(p,join(parent(p),n))}],
  ["Cut",()=>{clipboard={p,cut:true};status("Cut "+p)}],
  ["Copy",()=>{clipboard={p,cut:false};status("Copied "+p)}]);
 if(folder&&clipboard)actions.push(["Paste into Folder",()=>paste(p)]);
 actions.push(["Duplicate",async()=>{const n=requestName("Duplicate as",name(p)+".copy");if(n)await copy(p,join(parent(p),n))}],
  ["Export",async()=>{if(await flush(affected(p)))Native.pick("export",p)}],["Move to Trash",()=>remove(p)]);
 choose(name(p),actions)
}
function affected(p){return [...docs.keys()].filter(x=>x===p||x.startsWith(p+"/"))}
async function move(p,to){
 if(to===p||to.startsWith(p+"/"))throw Error("Invalid destination");
 const paths=affected(p);
 if(!await flush(paths))return false;
 await api("rename",p,to);
 const remap=x=>x===p||x.startsWith(p+"/")?to+x.slice(p.length):x;
 const entries=[...docs];docs.clear();
 for(const [old,d] of entries){
  const next=remap(old);
  docs.set(next,d);d.path=next;
  if(next!==old){
   rememberSelection(next,d.doc);
   if(d.versions.length)await api("checkpoint",journalKey("history/"+next),JSON.stringify(d.versions));
  }
 }
 active=remap(active);other=remap(other);
 if(project===p){await closeAllTerminals();project=to;Native.setDropProject(project)}
 recent=recent.map(remap);put("recent",recent);
 expanded=new Set([...expanded].map(remap));
 renderEditors();await renderTree();return true;
}
async function copy(p,to){
 if(to===p||to.startsWith(p+"/"))throw Error("Invalid destination");
 if(!await flush(affected(p)))return;
 await api("copy",p,to);await renderTree();
}
async function paste(at){
 if(!clipboard)return;
 const {p,cut}=clipboard,to=join(at,name(p));
 if(cut){if(await move(p,to))clipboard=null}else await copy(p,to);
}
async function remove(p){
 if(!confirm("Move "+p+" to Trash?"))return;
 const paths=affected(p);
 if(!await leaving(paths))return;
 try{await api("trash",p)}catch(e){for(const x of paths)if(docs.has(x))scheduleSave(docs.get(x));throw e}
 for(const x of paths)await closeFile(x,true);
 if(project===p)await switchProject("");
 else await renderTree();
}
async function trashView(){
 if(!connected)return connection();
 const items=await api("trashItems");
 // Keep entries trashed by builds that stored metadata in localStorage accessible.
 const legacy=stored("trash",[]);
 const trash=[...items,...legacy.map(t=>({path:t.p,dest:t.dest,legacy:t}))];
 if(!trash.length){show("Trash",[el("p","Trash is empty")],[["Close",closeModal]]);return}
 choose("Trash",trash.flatMap(t=>[
  ["Restore "+t.path,async()=>{
   if(t.legacy)await api("rename",t.dest,t.path);else await api("restoreTrash",t.dest);
   if(t.legacy)put("trash",legacy.filter(x=>x!==t.legacy));
   await renderTree();
  }],
  ["Delete permanently: "+t.path,async()=>{
   if(!confirm("Permanently delete "+t.path+"?"))return;
   await api("deleteTrash",t.dest);
   if(t.legacy)put("trash",legacy.filter(x=>x!==t.legacy));
  }]
 ]));
}
function mode(p){const ext=p.split(".").pop().toLowerCase();return ({js:"javascript",mjs:"javascript",ts:"text/typescript",json:"application/json",html:"htmlmixed",htm:"htmlmixed",xml:"xml",css:"css",py:"python",rs:"rust",sh:"shell",bash:"shell",md:"markdown",yml:"yaml",yaml:"yaml",toml:"toml",sql:"text/x-sql",swift:"swift",c:"text/x-csrc",h:"text/x-csrc",cpp:"text/x-c++src",java:"text/x-java",kt:"text/x-kotlin"})[ext]||null}
const options={lineNumbers:true,lineWrapping:true,indentUnit:4,tabSize:4,indentWithTabs:false,matchBrackets:true,autoCloseBrackets:true,foldGutter:true,gutters:["CodeMirror-linenumbers","CodeMirror-foldgutter"],viewportMargin:10,extraKeys:{"Tab":cm=>cm.execCommand(cm.somethingSelected()?"indentMore":"insertSoftTab"),"Shift-Tab":"indentLess","Enter":"newlineAndIndent","Ctrl-S":()=>safe(()=>saveFile(currentPath())),"Cmd-S":()=>safe(()=>saveFile(currentPath())),"Ctrl-Space":"autocomplete","Ctrl-/":"toggleComment","Cmd-/":"toggleComment","Ctrl-F":"findPersistent","Ctrl-H":"replace","Ctrl-L":"jumpToLine","Alt-Shift-Down":cm=>{const c=cm.getCursor();cm.addSelection({line:Math.min(c.line+1,cm.lastLine()),ch:c.ch})}}};
const cms=[CodeMirror($("primary"),options),CodeMirror($("secondary"),options)];
const blank=()=>new CodeMirror.Doc("");
function focused(){return cms[focusPane]}
function currentPath(){return focusPane===1&&other?other:active}
function rememberSelection(p,doc){put("selection/"+journalKey(p),doc.listSelections())}
async function loadFile(p,epoch){
 if(docs.has(p))return;
 const key=journalKey(p);
 if(loading.has(key))return loading.get(key);
 if(docs.size+loading.size>=20)throw Error("Close a tab first (20-tab limit).");
 const load=(async()=>{
  const [base,journal,versions]=await Promise.all([
   api("read",p),api("journal",key),api("journal",journalKey("history/"+p))
  ]);
  if(epoch!==workspaceEpoch)return;
  const legacy=stored("drafts",{});
  const draft=journal?JSON.parse(journal):Object.hasOwn(legacy,p)?legacy[p]:null;
  const content=draft?.text===draft?.base?base:draft?.text??base;
  const baseline=content===base?base:draft?.base??base;
  const separator=/\r\n/.test(content)?"\r\n":null;
  const doc=new CodeMirror.Doc(content,content.length>150000?null:mode(p),0,separator);
  const selections=stored("selection/"+key,[]);
  if(selections.length)doc.setSelections(selections);
  const d={path:p,doc,base:baseline,dirty:content!==baseline&&content!==base,timer:null,
   revision:0,saving:null,conflict:content!==base&&baseline!==base,
   versions:versions?JSON.parse(versions):(stored("history",{})[p]||[])};
  if(content===base)d.base=base;
  docs.set(p,d);doc.on("change",()=>changed(d));
  if(d.dirty){
   await checkpoint(d);
   status(d.conflict?"Recovered edits conflict with disk: "+name(p):"Recovered unsaved edits: "+name(p));
  }
  if(Object.hasOwn(legacy,p)){delete legacy[p];put("drafts",legacy)}
 })();
 loading.set(key,load);
 try{await load}finally{loading.delete(key)}
}
async function openFile(p){
 const epoch=workspaceEpoch, request=++openRequest;
 await loadFile(p,epoch);
 if(epoch!==workspaceEpoch||request!==openRequest||!docs.has(p))return;
 if(p===other){focusPane=1;cms[1].focus()}else{active=p;focusPane=0}
 renderEditors();
 if(innerWidth<620)$("navigator").hidden=true;
 persistWorkspace();await renderTree();
}
function scheduleSave(d){
 clearTimeout(d.timer);
 if(cfg.autosave&&d.dirty&&!d.conflict)d.timer=setTimeout(()=>{
  saveFile(d.path,false).catch(e=>status(e.message));
 },cfg.delay*1000);
}
function checkpoint(d){
 clearTimeout(d.journalTimer);
 const value=d.dirty?JSON.stringify({text:d.doc.getValue(),base:d.base}):"";
 return api("checkpoint",journalKey(d.path),value);
}
async function discardDraft(p){
 const d=docs.get(p);
 if(!d)return;
 clearTimeout(d.timer);clearTimeout(d.journalTimer);
 if(d.saving)try{await d.saving}catch{}
 clearTimeout(d.timer);clearTimeout(d.journalTimer);
 await api("checkpoint",journalKey(p),"");
}
function changed(d){
 if(docs.get(d.path)!==d)return;
 d.revision++;
 d.dirty=d.doc.getValue()!==d.base;
 clearTimeout(d.journalTimer);
 d.journalTimer=setTimeout(()=>checkpoint(d).catch(e=>status(e.message)),250);
 scheduleSave(d);schedulePreview();renderTabs();
}
let previewTimer;
function schedulePreview(){
 clearTimeout(previewTimer);
 previewTimer=setTimeout(()=>Native.updatePreview(previewSnapshot()),250);
}
async function saveFile(p,interactive=true){
 const d=docs.get(p);
 if(!d||!d.dirty)return;
 if(d.saving){await d.saving;if(!d.dirty)return;return saveFile(p,interactive)}
 clearTimeout(d.timer);
 if(d.conflict&& !interactive)return;
 const value=d.doc.getValue(), before=d.base;
 d.saving=(async()=>{
  await checkpoint(d);
  let expected=before;
  try{await api("save",p,value,expected)}
  catch(e){
   if(!e.message.includes("changed on disk"))throw e;
   d.conflict=true;
   if(!interactive)throw e;
   expected=await api("read",p);
   if(!confirm(name(p)+" changed on disk. Overwrite that version with your edits? Cancel to keep your edits open."))return;
   await api("save",p,value,expected);
  }
  d.base=value;d.dirty=d.doc.getValue()!==value;d.conflict=false;
  d.versions=[{at:new Date().toISOString(),text:expected},...d.versions].slice(0,5);
  await checkpoint(d);
  await api("checkpoint",journalKey("history/"+p),JSON.stringify(d.versions));
  schedulePreview();renderTabs();status("Saved "+name(p));
 })();
 try{await d.saving}finally{d.saving=null;if(d.dirty&&d.doc.getValue()!==value)scheduleSave(d)}
}
async function closeFile(p,force=false){
 const d=docs.get(p);
 if(!d)return;
 if(!force&&!await leaving([p]))return;
 await discardDraft(p);
 rememberSelection(p,d.doc);docs.delete(p);
 if(active===p)active=[...docs.keys()].find(x=>x!==other)||"";
 if(other===p)other="";
 if(!active&&other){active=other;other=""}
 focusPane=0;renderEditors();await renderTree();
}
function renderTabs(){const root=$("tabs");root.replaceChildren();root.hidden=!docs.size;$("fileBar").hidden=!currentPath()&&!document.body.classList.contains("zen");$("breadcrumb").textContent=currentPath().split("/").slice(1).join(" › ");$("preview").hidden=!canPreview(currentPath());for(const [p,d] of docs){const t=el("div",null,"tab"+(p===currentPath()?" active":""));t.append(btn((d.dirty?"● ":"")+name(p),()=>safe(()=>openFile(p)),d.dirty?"dirty":""),btn("×",()=>safe(()=>closeFile(p))));root.append(t)}}
function renderEditors(){
 $("welcome").hidden=!!active;$("secondary").hidden=!other;$("splitGrip").hidden=!other;
 const desired=[docs.get(active)?.doc,docs.get(other)?.doc];for(let i=0;i<2;i++)if(cms[i].getDoc()!==desired[i])cms[i].swapDoc(blank());for(let i=0;i<2;i++){if(desired[i]&&cms[i].getDoc()!==desired[i])cms[i].swapDoc(desired[i]);cms[i].refresh()}
 renderTabs();resize();persistWorkspace();
}
cms.forEach((cm,i)=>{
 let selectionTimer;
 cm.on("focus",()=>{focusPane=i;renderTabs();persistWorkspace()});
 cm.on("cursorActivity",()=>{
  const p=i===1?other:active,d=docs.get(p);
  if(d&&cm.getDoc()===d.doc){
   clearTimeout(selectionTimer);
   selectionTimer=setTimeout(()=>rememberSelection(p,d.doc),200);
  }
  if(i===focusPane){const c=cm.getCursor();$("cursor").textContent="Ln "+(c.line+1)+", Col "+(c.ch+1)}
 });
});
function split(){
 choose("Split and Preview",[
  ...(canPreview(currentPath())?[["Open Preview",()=>preview()]]:[]),
  ...[...docs.keys()].filter(p=>p!==active&&p!==other).map(p=>["Split with "+name(p),()=>{other=p;renderEditors()}]),
  ...(other?[["Close Split",()=>{other="";focusPane=0;renderEditors()}]]:[]),
  ["Change Split Placement",()=>{cfg.vertical=!cfg.vertical;applySettings()}]
 ]);
}
async function walk(p,files,limit=1000,depth=0){
 if(depth>32)return;
 for(const x of await list(p)){
  if(files.length>=limit)return;
  const q=join(p,x.name);
  if(x.folder){
   if(!x.name.startsWith(".")&&!["node_modules","target","build"].includes(x.name))await walk(q,files,limit,depth+1);
  }else files.push(q);
 }
}
async function searchProject(content){
 if(!project)return projectList();
 const [l,i]=field(content?"Search project contents":"Quick Open","search","");
 const hits=el("div","Indexing project…"), paths=[];
 let searchId=0;
 async function update(){
  const id=++searchId, q=i.value.toLowerCase();
  hits.replaceChildren();
  if(content&&!q)return;
  for(const p of paths){
   if(id!==searchId||!hits.isConnected||hits.childElementCount>=100)break;
   if(content){
    let text;try{text=docs.get(p)?.doc.getValue()??await api("read",p)}catch{continue}
    if(id!==searchId)break;
    const lines=text.split("\n");
    for(let n=0;n<lines.length&&hits.childElementCount<100;n++){
     if(lines[n].toLowerCase().includes(q))hits.append(btn(p+":"+(n+1)+" "+lines[n].trim(),()=>{
      closeModal();void safe(async()=>{await openFile(p);if(currentPath()===p)focused().setCursor(n,0)});
     },"choice"));
    }
   }else if(p.toLowerCase().includes(q)){
    hits.append(btn(p,()=>{closeModal();void safe(()=>openFile(p))},"choice"));
   }
  }
  if(id===searchId&&!hits.childElementCount)hits.textContent="No matching files";
 }
 i.oninput=()=>{if(!content)void update();else searchId++};
 show(content?"Project Search":"Quick Open",[l,hits],[["Close",closeModal],["Search",update]]);
 i.onkeydown=e=>{if(e.key==="Enter"&&content){e.preventDefault();void update()}else resultKeys(e,hits)};
 hits.onkeydown=e=>resultKeys(e,hits);
 i.focus();await walk(project,paths);
 if(!hits.isConnected)return;
 if(!content||i.value)await update();else hits.textContent="";
}
function restoreVersion(){
 const p=currentPath(), d=docs.get(p);
 if(!d)return;
 if(!d.versions.length){show("Earlier versions",[el("p","No earlier saved versions")],[["Close",closeModal]]);return}
 choose("Earlier versions",d.versions.map(h=>[h.at,()=>{
  if(confirm("Restore into current editor?"))d.doc.setValue(h.text);
 }]));
}
async function reload(){
 const p=currentPath(),d=docs.get(p);
 if(!d||d.dirty&&!confirm("Discard unsaved edits and reload?"))return;
 const revision=d.revision;
 if(d.saving)await d.saving;
 const t=await api("read",p);
 if(docs.get(p)!==d||d.revision!==revision)throw Error("Newer edits are open. Reload cancelled.");
 replaceFromDisk(d,t);await checkpoint(d);
 status("Reloaded "+name(p));
}
function replaceFromDisk(d,text){
 const selection=d.doc.listSelections();
 clearTimeout(d.timer);clearTimeout(d.journalTimer);
 d.doc=new CodeMirror.Doc(text,text.length>150000?null:mode(d.path),0,text.includes("\r\n")?"\r\n":null);
 d.doc.setSelections(selection);d.doc.on("change",()=>changed(d));
 d.base=text;d.conflict=false;d.dirty=false;d.revision++;
 renderEditors();schedulePreview();
}
let refreshing=false;
async function refreshFromDisk(){
 if(!connected||document.hidden||refreshing||projectChanging)return;
 refreshing=true;
 const epoch=workspaceEpoch;
 try{
  if(!$("navigator").hidden)await renderTree();
  for(const [p,d] of [...docs]){
   if(epoch!==workspaceEpoch)break;
   if(d.dirty||d.saving)continue;
   const revision=d.revision;
   try{
    const t=await api("read",p);
    if(docs.get(p)!==d||revision!==d.revision||d.dirty||d.saving||d.base===t)continue;
    replaceFromDisk(d,t);
    status("Reloaded "+name(p)+" after an external change");
   }catch(e){if(epoch===workspaceEpoch)status(name(p)+": "+e.message)}
  }
 }finally{refreshing=false}
}
function findReplace(){
 const p=currentPath(),d=docs.get(p);
 if(!d)return;
 const [query,input]=field("Search","search",focused().getSelection());
 const [replacement,value]=field("Replace with","text","");
 const message=el("p","");
 const encoder=new TextEncoder();
 function apply(replace,all){
  const needle=input.value, text=value.value;
  if(!needle){message.textContent="Enter text to find.";return}
  if(text.includes("\x00")){message.textContent="Replacement contains a null character.";return}
  const doc=d.doc, source=doc.getValue(), revision=d.revision;
  const start=all?0:doc.indexFromPos(doc.getCursor("to"));
  let at=source.indexOf(needle,start);
  if(at===-1&&!all)at=source.indexOf(needle);
  if(at===-1){message.textContent="No matches";return}
  if(all){
   const width=encoder.encode(source).length;
   const increment=encoder.encode(text).length-encoder.encode(needle).length;
   let count=0;
   while(at!==-1){
    count++;
    if(increment>0&&width+count*increment>2*1024*1024){message.textContent="Replacement exceeds the 2 MiB editor limit.";return}
    at=source.indexOf(needle,at+needle.length);
   }
   if(!confirm("Replace "+count+" matches in "+name(p)+"?"))return;
   if(docs.get(p)!==d||d.revision!==revision)throw Error("Source changed. Review the replacement again.");
   doc.replaceRange(source.replaceAll(needle,()=>text),{line:0,ch:0},doc.posFromIndex(source.length),"replaceAll");
  }else{
   const from=doc.posFromIndex(at), to=doc.posFromIndex(at+needle.length);
   if(replace){
    if(encoder.encode(source).length-encoder.encode(needle).length+encoder.encode(text).length>2*1024*1024){
     message.textContent="Replacement exceeds the 2 MiB editor limit.";return;
    }
    doc.replaceRange(text,from,to,"replace");
   }
   doc.setSelection(from,replace?doc.posFromIndex(at+text.length):to);
  }
  closeModal();focused().focus();
 }
 show("Find / Replace",[query,replacement,message],[
  ["Close",closeModal],["Find Next",()=>apply(false,false)],["Replace Next",()=>apply(true,false)],
  ["Replace All…",()=>apply(true,true)]
 ]);
 input.onkeydown=e=>{if(e.key==="Enter"){e.preventDefault();apply(false,false)}};
 input.select();
}
function resultKeys(e,root){
 const choices=[...root.querySelectorAll(".choice")];
 if(!choices.length||!["ArrowDown","ArrowUp","Enter"].includes(e.key))return;
 const current=choices.indexOf(document.activeElement);
 e.preventDefault();
 if(e.key==="Enter"){(choices[current]||choices[0]).click();return}
 choices[Math.max(0,Math.min(choices.length-1,current+(e.key==="ArrowDown"?1:-1)))].focus();
}
function commands(){const cm=focused();const list=[["Quick Open",()=>searchProject(false)],["Project Search",()=>searchProject(true)],["Save",()=>saveFile(currentPath())],["Find / Replace",findReplace],["Go to Line",()=>cm.execCommand("jumpToLine")],["Undo",()=>cm.undo()],["Redo",()=>cm.redo()],["Toggle Comment",()=>cm.toggleComment()],["Fold / Unfold",()=>cm.foldCode(cm.getCursor())],["Matching Delimiter",()=>{const m=cm.findMatchingBracket(cm.getCursor());if(m?.to)cm.setCursor(m.to)}],["Add Cursor",()=>{const c=cm.getCursor();cm.addSelection({line:Math.min(c.line+1,cm.lastLine()),ch:c.ch})}],["Clear Extra Cursors",()=>cm.setSelection(cm.getCursor())],["Format JSON",()=>cm.setValue(JSON.stringify(JSON.parse(cm.getValue()),null,2))],["Autocomplete",()=>cm.showHint({hint:CodeMirror.hint.anyword})],["Restore Earlier Version",restoreVersion],["Reload from Disk",reload],["Open Preview",()=>preview()],["Split Editor",split],["Toggle Zen Mode",()=>{document.body.classList.toggle("zen");renderTabs();persistWorkspace();resize()}],["Settings",settings]];
 const [l,i]=field("Filter commands","search","");
 const root=el("div");
 let pins=stored("commandPins",[]);
 function update(){
  const matches=list.filter(([label])=>label.toLowerCase().includes(i.value.toLowerCase()));
  matches.sort(([a],[b])=>(pins.indexOf(a)+1||999)-(pins.indexOf(b)+1||999));
  root.replaceChildren(...matches.map(([label,fn])=>{
   const row=el("div",null,"command-row");
   const pinned=pins.includes(label);
   const pin=btn(pinned?"★":"☆",()=>{
    pins=pinned?pins.filter(x=>x!==label):[...pins,label];put("commandPins",pins);update();
   });
   pin.setAttribute("aria-label",(pinned?"Unpin ":"Pin ")+label);
   pin.setAttribute("aria-pressed",pinned);
   row.append(btn(label,()=>{closeModal();void safe(fn)},"choice"),pin);
   return row;
  }));
 }
 i.oninput=update;
 i.onkeydown=e=>resultKeys(e,root);root.onkeydown=e=>{if(e.target.classList.contains("choice"))resultKeys(e,root)};
 update();show("Command Palette",[l,root],[["Close",closeModal]]);i.focus();
}
function previewSnapshot(){return JSON.stringify(Object.fromEntries([...docs].filter(([p,d])=>p.startsWith(project+"/")&&d.dirty).map(([p,d])=>[p,d.doc.getValue()])))}
function canPreview(p){return /\.(?:html?|svg|png|jpe?g|gif|webp|avif|bmp|ico)$/i.test(p)}
function preview(p=currentPath()){
 if(!canPreview(p))throw Error("Select an HTML or image file for preview.");
 return api("preview",p,previewSnapshot());
}
function settings(){const controls=[];function select(label,key,values){const l=el("label",label),s=el("select");for(const v of values){const o=el("option",v);o.value=v;s.append(o)}s.value=cfg[key];s.onchange=()=>{cfg[key]=s.value;applySettings()};l.append(s);controls.push(l)}
 const themes=["Graphite","Midnight OLED","Xcode Light","Nord","System"];select("Appearance","theme",themes);select("Editor theme","editorTheme",["Match Appearance",...themes]);
 for(const [label,key,type,min,max] of [["Font size","font","number",10,30],["Autosave delay (seconds)","delay","number",1,30],["Coding keyboard keys","keys","text",0,0]]){const [l,i]=field(label,type,cfg[key]);if(type==="number"){i.min=min;i.max=max}i.onchange=()=>{cfg[key]=type==="number"?Math.max(min,Math.min(max,Number(i.value)||min)):i.value;if(key==="delay")docs.forEach(scheduleSave);applySettings()};controls.push(l)}
 const l=el("label","Autosave"),c=el("input");c.type="checkbox";c.checked=cfg.autosave;c.onchange=()=>{cfg.autosave=c.checked;docs.forEach(scheduleSave);applySettings()};l.append(c);controls.push(l,el("p","Termux files remain on your device. No analytics. SSH password is held in memory only."));show("Settings",controls,[["Done",closeModal]])}
async function openDock(){
 if(!project)throw Error("Open a project first");
 $("dock").hidden=$("dockGrip").hidden=false;persistWorkspace();resize();
 if(!terminalMap.size)await newTerminal();
}
function closeDock(){
 $("dock").hidden=$("dockGrip").hidden=true;
 $("workspace").classList.remove("terminal-fullscreen");persistWorkspace();resize();
}
let ctrl=false,alt=false, refreshTimer;
function terminalModifiers(){
 $("terminalKeys").querySelectorAll("[aria-pressed]").forEach(button=>{
  button.setAttribute("aria-pressed",String(button.textContent==="Ctrl"?ctrl:alt));
 });
}
function applyModifiers(data){
 if(ctrl&&data.length===1){
  const code=data.toUpperCase().charCodeAt(0);
  if(code>=64&&code<=95)data=String.fromCharCode(code&31);
  else if(data===" "||data==="2")data="\x00";
  else if(data==="?")data="\x7f";
 }
 if(alt)data="\x1b"+data;
 ctrl=alt=false;terminalModifiers();
 return data;
}
function specialTerminalKey(key,term){
 const arrow=({"←":"D","↑":"A","↓":"B","→":"C",Home:"H",End:"F"})[key];
 const modifier=1+(alt?2:0)+(ctrl?4:0);
 const system=({PgUp:5,PgDn:6,Delete:3,Insert:2})[key];
 if(!arrow&&!system)return applyModifiers(({Esc:"\x1b",Tab:"\t",Enter:"\r","^C":"\x03"})[key]||key);
 ctrl=alt=false;terminalModifiers();
 if(system)return "\x1b["+system+(modifier===1?"":";"+modifier)+"~";
 if(modifier!==1)return "\x1b[1;"+modifier+arrow;
 return "\x1b"+(term.modes.applicationCursorKeysMode?"O":"[")+arrow;
}
function terminalTouch(node,term){
 let gesture;
 const options={capture:true,passive:false};
 const screen=()=>node.querySelector(".xterm-screen")?.getBoundingClientRect();
 function cell(t,r){
  const row=Math.max(0,Math.min(term.rows-1,Math.floor((t.clientY-r.top)*term.rows/r.height)));
  const col=Math.max(0,Math.min(term.cols-1,Math.floor((t.clientX-r.left)*term.cols/r.width)));
  return (row+term.buffer.active.viewportY)*term.cols+col;
 }
 function select(start,end){
  const first=Math.min(start,end);
  term.select(first%term.cols,Math.floor(first/term.cols),Math.abs(start-end)+1);
 }
 function reset(){clearTimeout(gesture?.timer);gesture=null}
 node.addEventListener("touchstart",e=>{
  reset();
  const r=screen(), t=e.touches[0];
  if(e.touches.length!==1||!r?.width||t.clientX<r.left||t.clientX>=r.right||t.clientY<r.top||t.clientY>=r.bottom)return;
  gesture={id:t.identifier,x:t.clientX,y:t.clientY,lastY:t.clientY,remainder:0,scrolling:false,anchor:null};
  gesture.timer=setTimeout(()=>{
   gesture.anchor=cell(t,r);select(gesture.anchor,gesture.anchor);
  },450);
 },options);
 node.addEventListener("touchmove",e=>{
  const t=e.touches[0],r=screen();
  if(!gesture||e.touches.length!==1||t.identifier!==gesture.id||!r?.height){reset();return}
  if(gesture.anchor!==null)select(gesture.anchor,cell(t,r));
  else{
   if(Math.hypot(t.clientX-gesture.x,t.clientY-gesture.y)<8&&!gesture.scrolling)return;
   clearTimeout(gesture.timer);
   if(term.buffer.active.type!=="normal")return;
   gesture.scrolling=true;
   gesture.remainder+=gesture.lastY-t.clientY;gesture.lastY=t.clientY;
   const lineHeight=r.height/term.rows, lines=Math.trunc(gesture.remainder/lineHeight);
   if(lines){term.scrollLines(lines);gesture.remainder-=lines*lineHeight}
  }
  if(e.cancelable)e.preventDefault();
  e.stopPropagation();
 },options);
 node.addEventListener("touchend",e=>{
  if(gesture&&(gesture.anchor!==null||gesture.scrolling)){
   if(e.cancelable)e.preventDefault();
   e.stopPropagation();
  }
  reset();
 },options);
 node.addEventListener("touchcancel",reset,options);
 node.addEventListener("contextmenu",e=>e.preventDefault());
}
async function terminalInput(id,data){
 await api("send",id,data);
 if(data.includes("\r")||data.includes("\n")){
  clearTimeout(refreshTimer);refreshTimer=setTimeout(()=>void refreshFromDisk(),750);
 }
}
async function newTerminal(){
 if(!project)throw Error("Open a project first");
 if(terminalMap.size>=8)throw Error("Close a terminal first (8-session limit).");
 $("dock").hidden=$("dockGrip").hidden=false;
 const id=String(++termCounter), node=el("div"), base=theme(cfg.theme);
 $("terminals").append(node);
 const term=new Terminal({fontSize:13,fontFamily:"monospace",cursorBlink:true,scrollback:5000,
  theme:{background:"#"+base[4],foreground:"#"+base[7],selectionBackground:"#"+base[10]}});
 const fit=new FitAddon.FitAddon();
 term.loadAddon(fit);term.open(node);terminalTouch(node,term);
 const entry={id,node,term,fit,ready:false,start:null};
 terminalMap.set(id,entry);selectTerminal(id);fit.fit();
 entry.start=api("shell",id,project,term.cols,term.rows);
 term.onData(data=>{
  if(entry.ready)void terminalInput(id,applyModifiers(data)).catch(e=>status(e.message));
 });
 term.onResize(({cols,rows})=>{
  if(entry.ready)void api("resize",id,cols,rows).catch(e=>status(e.message));
 });
 term.attachCustomKeyEventHandler(e=>{
  if(e.type!=="keydown"||!(e.metaKey||e.ctrlKey))return true;
  const key=e.key.toLowerCase();
  if(key==="c"&&term.hasSelection()){Native.copyText(term.getSelection());return false}
  if(key==="v"&&(e.shiftKey||e.metaKey)){Native.pasteTerminal(id);return false}
  return true;
 });
 try{await entry.start;entry.ready=true;resize()}
 catch(e){if(terminalMap.has(id)){term.writeln(e.message);status(e.message)}}
 persistWorkspace();
}
function selectTerminal(id){
 termId=id;ctrl=alt=false;terminalModifiers();
 for(const t of terminalMap.values())t.node.hidden=t.id!==id;
 renderTerminalTabs();resize();
}
function renderTerminalTabs(){
 const root=$("terminalTabs");root.replaceChildren();
 for(const [id] of terminalMap){
  const tab=el("div",null,"tab"+(id===termId?" active":""));
  tab.append(btn("Terminal "+id,()=>selectTerminal(id)),btn("×",()=>safe(()=>closeTerminal(id))));
  root.append(tab);
 }
}
async function closeTerminal(id){
 const t=terminalMap.get(id);
 if(!t)return;
 terminalMap.delete(id);t.term.dispose();t.node.remove();
 if(termId===id){termId=terminalMap.keys().next().value||"";if(termId)selectTerminal(termId)}
 renderTerminalTabs();
 try{await t.start}catch{}
 await api("closeShell",id);
}
async function closeAllTerminals(){
 await Promise.all([...terminalMap.keys()].map(closeTerminal));closeDock();
}
window.receive=(event,id,data)=>{
 if(event==="result"){
  const waiter=pending.get(id);
  if(!waiter)return;
  pending.delete(id);
  const result=JSON.parse(data);
  if(result.ok)waiter.resolve(result.value);else waiter.reject(Error(result.error));
  return;
 }
 if(event==="transferDone"||event==="transferError"){
  status(data);void renderTree();
  if(event==="transferError")alert(data);
  return;
 }
 if(event==="resume"){void refreshFromDisk();return}
 if(event==="pause"){
  for(const d of docs.values())if(d.dirty)void checkpoint(d).catch(e=>status(e.message));
  persistWorkspace();
  return;
 }
 const t=terminalMap.get(id);
 if(event==="data"){
  if(t)t.term.write(Uint8Array.from(atob(data),c=>c.charCodeAt(0)),()=>Native.acknowledgeOutput(id));
  else Native.acknowledgeOutput(id);
 }else if(t&&event==="paste"){
  if(data&&t.ready)t.term.paste(data);
 }else if(t&&event==="exit"){
  t.ready=false;t.term.writeln("\r\n[Shell exited. Use Restart to reconnect the terminal.]");void refreshFromDisk();
 }
};
let resizeFrame;
function resize(){
 if(resizeFrame)return;
 resizeFrame=requestAnimationFrame(()=>{
  resizeFrame=0;cms.forEach(cm=>cm.refresh());const t=terminalMap.get(termId);
  if(t&&!$("dock").hidden)try{t.fit.fit()}catch{}
 });
}
const terminalKeys=["Esc","Tab","Ctrl","Alt","←","↑","↓","→","Home","End","PgUp","PgDn","Enter","/","-","|","^C","Copy","Paste","Restart"];
$("terminalKeys").replaceChildren(...terminalKeys.map(k=>btn(k,()=>safe(async()=>{
 const t=terminalMap.get(termId);
 if(!t)return;
 if(k==="Restart"){await closeTerminal(t.id);await newTerminal();return}
 if(k==="Copy"){if(t.term.hasSelection())Native.copyText(t.term.getSelection());return}
 if(k==="Paste"){Native.pasteTerminal(t.id);return}
 if(k==="Ctrl"){ctrl=!ctrl;terminalModifiers();t.term.focus();return}
 if(k==="Alt"){alt=!alt;terminalModifiers();t.term.focus();return}
 if(!t.ready)return;
 await terminalInput(t.id,specialTerminalKey(k,t.term));t.term.focus();
}))));
for(const button of $("terminalKeys").querySelectorAll("button")){
 if(["Ctrl","Alt"].includes(button.textContent))button.setAttribute("aria-pressed","false");
}

function drag(handle,fn){
 $(handle).onpointerdown=e=>{
  const h=$(handle);h.setPointerCapture(e.pointerId);
  h.onpointermove=ev=>{fn(ev);resize()};
  h.onpointerup=h.onpointercancel=()=>{h.onpointermove=null;put("settings",cfg)};
 };
}
drag("navGrip",e=>{cfg.nav=Math.min(340,Math.max(160,e.clientX-44));document.documentElement.style.setProperty("--nav",cfg.nav+"px")});
drag("dockGrip",e=>{
 const r=$("workspace").getBoundingClientRect(),side=cfg.side&&innerWidth>=620;
 const key=side?"sideDock":"dock", css=side?"--side-dock":"--dock";
 const percent=side?(r.right-e.clientX)/r.width:(r.bottom-e.clientY)/r.height;
 cfg[key]=Math.min(70,Math.max(20,percent*100));document.documentElement.style.setProperty(css,cfg[key]+"%");
});
drag("splitGrip",e=>{
 const r=$("editors").getBoundingClientRect(), vertical=cfg.vertical||innerWidth<620;
 const key=vertical?"bottomSplit":"split";
 cfg[key]=Math.min(80,Math.max(20,100*(vertical?(e.clientY-r.top)/r.height:(e.clientX-r.left)/r.width)));
 document.documentElement.style.setProperty(vertical?"--bottom-split":"--split",cfg[key]+"%");
 document.documentElement.style.setProperty("--bottom-split",cfg.bottomSplit+"%");
});
function toggleExplorer(){
 document.body.classList.remove("zen");renderTabs();$("navigator").hidden=!$("navigator").hidden;
 $("navGrip").hidden=$("navigator").hidden;persistWorkspace();resize();
 if(!$("navigator").hidden)void renderTree();
}
function workspaceMenu(){choose("Workspace",[
 ["Save",()=>saveFile(currentPath())],["Project Search",()=>searchProject(true)],["Import / Export",transferMenu],["Settings",settings],
 ...(project?[["Rename Project",async()=>{const n=requestName("Rename project",project);if(n&&n!==project)await move(project,n)}]]:[]),
 [document.body.classList.contains("zen")?"Exit Zen Mode":"Enter Zen Mode",()=>{
  document.body.classList.toggle("zen");renderTabs();persistWorkspace();resize();
 }]
])}
const actions={projects:projectList,quick:()=>searchProject(false),save:()=>saveFile(currentPath()),
 preview:()=>preview(),undo:()=>focused().undo(),redo:()=>focused().redo(),
 comment:()=>focused().toggleComment(),fileTools:()=>choose("File options",[
  ["Find / Replace",findReplace],["Go to Line",()=>focused().execCommand("jumpToLine")],
  ["Restore Earlier Version",restoreVersion],["Reload from Disk",reload],["Close Tab",()=>closeFile(currentPath())]
 ]),exitZen:()=>{document.body.classList.remove("zen");renderTabs();persistWorkspace();resize()},split,tools:commands,workspaceTools:workspaceMenu,toolbarExplorer:toggleExplorer,toolbarTerminal:()=>actions.dev(),
 explorer:toggleExplorer,search:()=>searchProject(true),dev:()=>$("dock").hidden?openDock():closeDock(),
 settings,toolbarSettings:settings,newFile:()=>makeFile(false),newFolder:()=>makeFile(true),
 refresh:refreshFromDisk,trash:trashView,connection,connectWelcome:connection,transfer:transferMenu,
 newTerminal,closeDock,dockPlacement:()=>{cfg.side=!cfg.side;applySettings()},
 fullscreenTerminal:()=>{$("workspace").classList.toggle("terminal-fullscreen");resize()}};
for(const [id,fn] of Object.entries(actions))$(id).onclick=()=>safe(fn);
$("tree").addEventListener("dragover",e=>{if(draggedPath&&project)e.preventDefault()});
$("tree").addEventListener("drop",e=>{
 if(!draggedPath||!project)return;
 const from=draggedPath,to=join(project,name(from));draggedPath="";
 e.preventDefault();void safe(()=>e.ctrlKey?copy(from,to):move(from,to));
});
window.addEventListener("resize",resize);
$("codingKeys").addEventListener("mousedown",e=>{if(e.target.closest("button"))e.preventDefault()});
$("terminalKeys").addEventListener("mousedown",e=>{if(e.target.closest("button"))e.preventDefault()});
document.addEventListener("visibilitychange",()=>window.receive(document.hidden?"pause":"resume","",""));
matchMedia("(prefers-color-scheme: dark)").addEventListener("change",applySettings);
document.addEventListener("keydown",e=>{
 if(!(e.ctrlKey||e.metaKey)||e.target.closest("#terminals")||$("modal").open)return;
 const k=e.key.toLowerCase();
 const shortcut=k==="s"?()=>saveFile(currentPath()):k==="p"?()=>e.shiftKey?commands():searchProject(false):
  k==="b"?toggleExplorer:k==="f"&&e.shiftKey?()=>searchProject(true):k==="w"?()=>closeFile(currentPath()):
  currentPath()?({"f":findReplace,"l":()=>focused().execCommand("jumpToLine"),
   "/":()=>focused().toggleComment()})[k]:null;
 if(shortcut){e.preventDefault();e.stopPropagation();void safe(shortcut)}
},true);
document.getElementById("dialogForm").addEventListener("submit",e=>e.preventDefault());
setInterval(()=>{if(!document.hidden)void refreshFromDisk()},5000);
applySettings();renderEditors();void renderTree();
