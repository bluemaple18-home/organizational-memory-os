"use strict";

// 核准視窗顯示 v1 後，即使背景改稿刷新成 v2，也只能送 v1 並被拒絕。
const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict"), path = require("node:path");
const source = fs.readFileSync(path.resolve(__dirname, "../../../product/company-knowledge/preview/console-integration.js"), "utf8");
const initial = {id:"draft-1",title:"原標題",body:"尚未改稿",proposer:"示範同仁",revision:1,state:"PROPOSAL",source_refs:[{ref:"DEMO-1"}]};
let snapshot = {pending:[initial],approved:[],review_log:[]};
let listener, resolveEdit, shown;
const requests = [], notices = [];
const fields = {"#live-edit-title":{value:"新標題"},"#draft-content":{value:"未在核准窗確認的新正文"},"#live-note":{value:"保留理由"}};
const context = {
  crypto:{randomUUID:()=>"uuid"},records:[],history:[],state:{selected:"draft-1",view:"review",detailTab:"content",note:"",resolution:""},
  render(){},classificationLabel(){},storageLocation(){},classificationSummary(){},classificationFields(){return '';},escapeHtml:s=>String(s),toast:value=>notices.push(value),
  workspace:{querySelector:()=>null,querySelectorAll:()=>[]},dialog:{open:false,close(){this.open=false;}},
  document:{querySelector:selector=>fields[selector]||null,addEventListener:(_name,callback)=>listener=callback},
  openDialog(title,body,footer){shown={title,body,footer};context.dialog.open=true;},
  async fetch(url,options){
    const payload=options.body?JSON.parse(options.body):null;
    requests.push({url,payload});
    if(url==="/api/hub/revise") return new Promise(resolve=>{resolveEdit=()=>{
      snapshot={...snapshot,pending:[{...initial,title:"新標題",body:"未在核准窗確認的新正文",revision:2}]};
      resolve({ok:true,json:async()=>({id:"draft-1",revision:2})});
    };});
    if(url==="/api/hub/review") return {ok:payload.revision===2,status:409,json:async()=>({})};
    return {ok:true,json:async()=>snapshot};
  },
};
const button=(attributes,dataset={})=>({dataset,disabled:false,isConnected:true,hasAttribute:name=>attributes.includes(name)});
const click=value=>listener({target:{closest:()=>value},stopImmediatePropagation(){}});
const flush=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{
  vm.createContext(context);vm.runInContext(source,context);await flush();
  await click(button(["data-edit"]));
  const save=button(["data-live-save-draft"]), saving=click(save);await flush();
  save.isConnected=false;context.dialog.close();
  await click(button([],{action:"approve"}));
  assert(shown.body.includes("v1"));
  const approvedModal=shown;
  const dataset=Object.fromEntries([...shown.footer.matchAll(/data-([a-z-]+)="([^"]*)"/g)].map(match=>[
    match[1].replace(/-([a-z])/g,(_all,letter)=>letter.toUpperCase()),match[2]]));
  resolveEdit();await saving;
  assert.equal(shown,approvedModal);
  assert.equal(context.records.find(row=>row.id==="draft-1").revision,2);
  await click(button(["data-live-decision"],dataset));
  const request=requests.find(row=>row.url==="/api/hub/review");
  assert.equal(request.payload.id,"draft-1");
  assert.equal(request.payload.revision,1,"送出的版本必須固定於開窗時，不能偷換成 v2");
  assert.equal(context.dialog.open,true,"過期版本拒絕後保留視窗及理由");
  assert.equal(fields["#live-note"].value,"保留理由");
  assert(notices.some(message=>message.includes("HTTP 409")));
  console.log("PASS 核准視窗固定 v1，背景更新 v2 後仍送 v1／409 並保留理由");
})().catch(error=>{console.error(error);process.exitCode=1;});
