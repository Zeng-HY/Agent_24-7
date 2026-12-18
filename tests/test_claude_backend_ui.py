"""Exercise the real UI handlers with an in-memory DOM and HTTP fixtures."""
import subprocess
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
DOM = r"""
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const noop=()=>{},ids=new Map(),storage=new Map(),calls=[];
class Element {
  constructor(tag,text=''){this.tag=tag;this.textContent=text;this.parentElement={};this.rows=4;this.children=[];this.parts=new Map();
    this.attrs={};this.style={};this.dataset={};this.classList={toggle:noop,add:noop,remove:noop};}
  set id(key){this.key=key;ids.set(key,this);}
  get id(){return this.key;}
  setAttribute(k,v){this.attrs[k]=v;}
  append(...nodes){this.children.push(...nodes);}
  replaceChildren(...nodes){this.children=nodes;}
  prepend(n){this.children.unshift(n);}
  before(){} after(){} addEventListener(){} remove(){}
  matches(){return false;}
  contains(){return false;}
  removeAttribute(k){delete this.attrs[k];}
  insertBefore(n){this.prepend(n);}
  querySelector(key){if(!this.parts.has(key))this.parts.set(key,new Element(key));return this.parts.get(key);}
  querySelectorAll(tag){return this.children.filter(n=>n.tag===tag);}
}
global.window=global;
global.requestAnimationFrame=fn=>fn();
global.MutationObserver=class {observe(){} disconnect(){}};
global.addEventListener=noop;
global.el=(tag,cls,text)=>new Element(tag,text);
global.$=id=>{if(!ids.has(id))new Element('div').id=id;return ids.get(id);};
global.document=new Element('document');document.documentElement=el('html');document.body=el('body');document.head=el('head');
global.localStorage={getItem:k=>storage.get(k)||null,setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k)};
Object.assign(global,{cur:null,Icons:{svg:()=>''},icon:()=>'',esc:x=>String(x??''),overlays:[],openSheet:noop,closeSheet:noop,
  convTimer:0,setInterval:noop,workspaceUI:{canPoll:()=>true,saveScene:noop},EFFORT:{},modelLabel:s=>s,
  readDraft:()=>'',toast:noop,Agents:{ids:()=>['claude'],list:()=>[{id:'claude'}],name:x=>x,icon:()=>'',
  can:()=>true,canNow:()=>true,modelDefault:()=>({}),cardLayout:id=>id==='claude'?'claude.v1':'',isLegacy:()=>true,settings:()=>['model']}});
for(const name of ['updateSendButton','saveDraft','dismissOverlays','hideNote','renderRuntime',
  'updateConnection','autoGrow','renderMsgs','fitView','syncInert','pushUIState','replaceUIState'])global[name]=noop;
function load(name){vm.runInThisContext(fs.readFileSync('static/'+name+'-ui.js','utf8'));}
const tick=()=>new Promise(resolve=>setImmediate(resolve));
"""


def run(script):
    subprocess.run(["node", "-"], input=DOM + "\n(async()=>{\n" + script +
                   "\n})().catch(e=>{console.error(e);process.exitCode=1;});",
                   cwd=ROOT, text=True, encoding="utf-8", check=True)


@pytest.mark.parametrize("name", ["claude-ui", "new-chat-ui"])
def test_syntax(name):
    subprocess.run(["node", "--check", f"static/{name}.js"], cwd=ROOT, check=True)


def test_backend_controls_and_adopt():
    run(r"""
let busy=true,message='';global.toast=text=>{message=text;};
const state={backend_managed:true,on_screen:false,model:'opus',effort:'high',mode_label:'Manual'};
const catalog={effort:[{name:'High',value:'high',selected:true},{name:'Two',value:2}],
  fast:{available:true,selected:false,state:'off'},mode:[{name:'Manual',value:'default',selected:true}]};
global.api=async(path,body)=>{
  calls.push([path,body]);
  if(path.startsWith('/api/claude/state?'))return state;
  if(path==='/api/claude/catalog')return catalog;
  if(path==='/api/claude/setting')return {catalog,state};
  if(path==='/api/claude/adopt'&&busy)throw Object.assign(Error(),{code:'busy'});
  if(path==='/api/claude/adopt')return {ok:true,id:'local_x',adopted:true};
  throw Error(path);
};
global.openConv=c=>{cur=c;};
load('claude');
for(const key of ['onOpen','refresh','lastControl','pressNext','pressTask','markTask','turnAnchor',
  'onSheetClose','onClose','renderQueue','runtimeFor'])assert.equal(typeof claudeUI[key],'function');
cur={app:'claude',id:'sdk_x'};claudeUI.onOpen(cur);await tick();
const [model,mode]=$('claudeComposerTools').children;
assert.equal(mode.hidden,false);assert.match(model.textContent,/opus.*high/);
model.onclick();await tick();
const body=$('claudeSettingSheet').querySelector('.sh-body');
assert(!body.children.some(n=>n.textContent.includes('别的对话')));
function efforts(){return body.children.find(n=>n.attrs['aria-label']==='推理强度').children;}
assert.equal(efforts()[0].attrs['aria-checked'],'true');
for(const [idx,value] of [[0,'high'],[1,2]]){
  await efforts()[idx].onclick();assert.deepEqual(calls.at(-1),['/api/claude/setting',
    {id:cur.id,kind:'effort',name:efforts()[idx].textContent,value,expected_model:'opus'}]);
}
const fast=body.children.find(n=>n.attrs.role==='switch');assert.match(fast.textContent,/Off/);
await fast.onclick();assert.deepEqual(calls.at(-1)[1],{id:cur.id,kind:'fast',name:'fast',value:true,expected_model:'opus'});
await mode.onclick();const row=body.children[0];assert.equal(row.textContent,'Manual');await row.onclick();
assert.deepEqual(calls.at(-1)[1],{id:cur.id,kind:'mode',name:'Manual',value:'default'});
const adopt=$('claudeAdoptBtn');assert.equal(adopt.hidden,false);await adopt.onclick();
assert.match(message,/稍后/);assert.equal(cur.id,'sdk_x');busy=false;await adopt.onclick();
assert.deepEqual(calls.at(-1),['/api/claude/adopt',{id:'sdk_x'}]);assert.equal(cur.id,'local_x');
state.canonical_id='local_y';await claudeUI.refresh(cur,true);assert.equal(cur.id,'local_y');
cur={app:'codex',id:'other'};claudeUI.onOpen(cur);assert.equal(adopt.hidden,true);
""")


@pytest.mark.parametrize("explicit_model", [True, False])
def test_new_chat_submission(explicit_model):
    run("const explicit=" + str(explicit_model).lower() + ";" + r"""
storage.set('lbr_new_chat_v1',JSON.stringify({app:'claude',projectless:true,text:'hello',request_id:'request',
  permission:{value:'default'}}));
global.api=async(path,body)=>{
  calls.push([path,body]);
  if(path==='/api/chat/new/options?app=claude')return {models:[{id:'opus',label:'Opus',description:'Details',
    supports_fast:true,efforts:[{id:'xhigh',label:'Extra high'}]}],fast:{supported:true}};
  if(path==='/api/chat/new')return {state:'failed'};
  throw Error(path);
};
load('new-chat');await $('newModelChoice').onclick();
if(explicit){$('newModelRows').children[1].onclick();$('newEffortRows').children[0].onclick();}
assert.equal($('newFastRow').hidden,false);assert.equal($('newFast').checked,false);
$('newFast').checked=true;$('newFast').onchange();await $('newBtn').onclick();
const [path,body]=calls.at(-1);assert.equal(path,'/api/chat/new');assert.equal(body.fast,true);
assert.equal(body.permission,'default');assert.equal(body.permission_confirmed,false);
if(explicit)assert.deepEqual(body.settings,{model:'opus',effort:'xhigh'});else assert(!('settings' in body));
""")
