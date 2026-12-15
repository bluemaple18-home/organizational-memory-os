'use strict';
// 合成 DOM 與受控 Promise；只從 repo 讀取候選 JS，不連網、不改來源。
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const sourcePath = require('node:path').resolve(__dirname, '../../../product/company-knowledge/preview/console-integration.js');
const source = fs.readFileSync(sourcePath, 'utf8');
console.log('SHA256', crypto.createHash('sha256').update(source).digest('hex'));
function setup() {
  let listener, nodes = [], ids = {}, requests = [], dialogs = [];
  const decode = s => s.replaceAll('&quot;', '"').replaceAll('&#39;', "'").replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&');
  function node(attrs = '') {
    const attributes = Object.fromEntries([...attrs.matchAll(/([\w-]+)(?:="([^"]*)")?/g)].map(m => [m[1], decode(m[2] || '')]));
    return {attributes, value:attributes.value || '', checked:'checked' in attributes, disabled:false, isConnected:true, textContent:'',
      dataset:Object.fromEntries(Object.entries(attributes).filter(([k]) => k.startsWith('data-')).map(([k,v]) => [k.slice(5).replace(/-([a-z])/g, (_,c) => c.toUpperCase()),v])),
      hasAttribute(k){return k in this.attributes}, closest(){return this}};
  }
  const dialog = {open:false, querySelectorAll(selector){return nodes.filter(n => n.hasAttribute('data-usage-used') && n.checked)}, close(){this.open=false}};
  const globals = {console, structuredClone, crypto:{randomUUID:crypto.randomUUID}, render(){}, classificationLabel(){}, storageLocation(){}, classificationSummary(){}, records:[], history:[], state:{group:'all',view:'knowledge'}, dialog, toast(){},
    escapeHtml:s => String(s ?? '').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;').replaceAll("'",'&#39;'),
    document:{addEventListener(type,callback){if(type === 'click')listener=callback},querySelector:s => ids[s.slice(1)] || null},
    openDialog(title,html,footer='') {
      nodes.forEach(n=>n.isConnected=false); nodes=[]; ids={};
      const markup=html+footer;
      for(const m of markup.matchAll(/<(input|textarea|select|button|p)\b([^>]*)>(?:([\s\S]*?)<\/\1>)?/g)){
        const n=node(m[2]);
        if(m[1]==='textarea')n.value=decode(m[3]||'');
        if(m[1]==='select'){
          const options=[...(m[3]||'').matchAll(/<option value="([^"]+)"([^>]*)>/g)];
          n.value=(options.find(o=>o[2].includes('selected'))||options[0]||[])[1]||'';
        }
        nodes.push(n);if(n.attributes.id)ids[n.attributes.id]=n;
      }
      dialog.open=true; dialogs.push({title,html,footer});
    },
    fetch(path,options){return new Promise((resolve,reject)=>requests.push({path,options,resolve:body=>resolve({ok:true,json:async()=>body}),reject}))}
  };
  const context = vm.createContext(globals);
  const startup='  refreshLive().catch(error => toast(`本機 DEMO 載入失敗（${error.message}）。`));';
  assert(source.includes(startup));
  const instrumented=source.replace(startup,'').replace(/\}\)\(\);\s*$/, 'globalThis.review = {openUsageList,openUsageQuery,openUsageDetail,usageListMarkup,setRows:rows=>usageRows=rows};\n})();');
  vm.runInContext(instrumented,context,{filename:sourcePath});
  return {context,api:context.review,requests,dialogs,dialog, get:id=>ids[id],
    button:attr=>nodes.find(n=>n.hasAttribute(attr)),
    click:button=>listener({target:button,stopImmediatePropagation(){}}),
    command:attr=>listener({target:node(attr),stopImmediatePropagation(){}})};
}
function row(id='q1') {
  const sections=[{aspect_id:null,start:0,end:2,context_start:0,context_end:2,title:'主文',source_refs:[{ref:'REF-A',digest:'a'.repeat(64)}]},
    {aspect_id:'facet',start:0,end:2,context_start:3,context_end:5,title:'面向',source_refs:[{ref:'REF-B',digest:'b'.repeat(64)}]}];
  return {query_id:id,reply_id:'reply-'+id,identity:'示範同仁',task_ref:'合成任務',group:'研發',query:'合成問題',status:'PENDING',revision:2,accepted_at:'2026-12-15T04:00:00Z',history:[],reply_metadata:{result_versions:[{id:'k1',revision:2,sections}]},latest:{outcome:'VERIFYING',notes:'舊註記',reason:'',used:[{id:'k1',revision:2,selected_sections:[sections[0]]}],unused:[{id:'k1',revision:2,selected_sections:[sections[1]]}],evidence:[{kind:'TEST_RECORD',refs:['REF-1','REF-2'],notes:'測試記錄'},{kind:'ARTIFACT',refs:['REF-3'],notes:'產物'}],used_at:'2026-12-15T11:00:00+08:00',verified_at:null}};
}
const checks=[];
async function check(name,fn){try{await fn();checks.push({name,passed:true})}catch(e){checks.push({name,passed:false,message:e.message})}}
(async()=>{
  await check('清單延遲成功與失敗均不覆寫其他 dialog',async()=>{
    for(const reject of [false,true]){const h=setup();const pending=h.api.openUsageList();h.context.openDialog('其他視窗','<p>合成</p>');reject?h.requests[0].reject(new Error('合成失敗')):h.requests[0].resolve({items:[row()]});await pending;assert.equal(h.dialogs.at(-1).title,'其他視窗')}
  });
  await check('較舊清單回應不覆寫新一輪清單',async()=>{
    const h=setup();const first=h.api.openUsageList();const second=h.api.openUsageList();h.requests[1].resolve({items:[row('new')]});await second;h.requests[0].resolve({items:[row('old')]});await first;assert(h.dialogs.at(-1).html.includes('new'));assert(!h.dialogs.at(-1).html.includes('data-usage-detail="old"'));
  });
  await check('查詢延遲成功與失敗均不覆寫其他 dialog',async()=>{
    for(const reject of [false,true]){const h=setup();h.api.openUsageQuery();h.get('usage-query').value='合成問題';const pending=h.click(h.button('data-usage-query-submit'));h.context.openDialog('其他視窗','<p>合成</p>');reject?h.requests[0].reject(new Error('合成失敗')):h.requests[0].resolve({});await pending;assert.equal(h.dialogs.at(-1).title,'其他視窗')}
  });
  await check('回報延遲成功與失敗均不覆寫別筆 detail',async()=>{
    for(const reject of [false,true]){const h=setup();h.api.openUsageDetail(row('first'));const pending=h.click(h.button('data-usage-report-submit'));h.api.openUsageDetail(row('second'));reject?h.requests[0].reject(new Error('合成失敗')):h.requests[0].resolve({});await pending;assert.equal(h.requests.length,1);assert(h.dialogs.at(-1).html.includes('合成問題'))}
  });
  await check('query retry payload 與 ID 穩定；修改問題才換 ID',async()=>{
    const h=setup();h.api.openUsageQuery();h.get('usage-query').value='問題甲';const b=h.button('data-usage-query-submit');let p=h.click(b);h.requests[0].reject(new Error('合成失敗'));await p;p=h.click(b);h.requests[1].reject(new Error('合成失敗'));await p;assert.equal(h.requests[0].options.body,h.requests[1].options.body);h.get('usage-query').value='問題乙';p=h.click(b);h.requests[2].reject(new Error('合成失敗'));await p;assert.notEqual(JSON.parse(h.requests[1].options.body).request_id,JSON.parse(h.requests[2].options.body).request_id);
  });
  await check('report retry payload 與 ID 穩定；修改註記才換 ID且保留 used_at',async()=>{
    const h=setup();const r=row();h.api.openUsageDetail(r);const b=h.button('data-usage-report-submit');let p=h.click(b);h.requests[0].reject(new Error('合成失敗'));await p;p=h.click(b);h.requests[1].reject(new Error('合成失敗'));await p;assert.equal(h.requests[0].options.body,h.requests[1].options.body);assert.equal(JSON.parse(h.requests[0].options.body).cases[0].used_at,r.latest.used_at);h.get('usage-notes').value='更新註記';p=h.click(b);h.requests[2].reject(new Error('合成失敗'));await p;assert.notEqual(JSON.parse(h.requests[1].options.body).report_id,JSON.parse(h.requests[2].options.body).report_id);
  });
  await check('group/status 篩選 count 與表格列數一致、重開回 PENDING',async()=>{
    const h=setup();h.api.setRows([row('p'),{...row('c'),status:'COMPLETE'},{...row('m'),group:'營運'}]);
    for(const group of ['all','RD','MD','PM'])for(const status of ['PENDING','COMPLETE','']){h.context.state.group=group;await h.command('data-usage-filter="'+status+'"');const html=h.dialogs.at(-1).html;assert.equal(Number(html.match(/<p>(\d+) 筆/)[1]),(html.match(/data-usage-detail=/g)||[]).length)}
    h.context.state.group='all';await h.command('data-usage-filter="COMPLETE"');const p=h.command('data-usage-list');h.requests[0].resolve({items:[row('pending'),{...row('complete'),status:'COMPLETE'}]});await p;assert(h.dialogs.at(-1).html.includes('<p>1 筆 · 待結果回報</p>'));assert(h.dialogs.at(-1).html.includes('data-usage-detail="pending"'));assert(!h.dialogs.at(-1).html.includes('data-usage-detail="complete"'));
  });
  await check('修改結果不應丟掉舊 evidence refs/kind',async()=>{
    const h=setup();const r=row();h.api.openUsageDetail(r);h.get('usage-outcome').value='SOLVED';const p=h.click(h.button('data-usage-report-submit'));const sent=JSON.parse(h.requests[0].options.body).cases[0];h.requests[0].reject(new Error('合成失敗'));await p;assert.deepEqual(sent.evidence,r.latest.evidence);
  });
  await check('修改結果不應擴大原先採用的 selected_sections',async()=>{
    const h=setup();const r=row();h.api.openUsageDetail(r);h.get('usage-outcome').value='SOLVED';const p=h.click(h.button('data-usage-report-submit'));const sent=JSON.parse(h.requests[0].options.body).cases[0];h.requests[0].reject(new Error('合成失敗'));await p;assert.deepEqual(sent.used,r.latest.used);
  });
  await check('Python codepoint 位置應正確顯示含非BMP字元的正文',async()=>{
    const h=setup();h.api.openUsageQuery();h.get('usage-query').value='合成問題';const p=h.click(h.button('data-usage-query-submit'));h.requests[0].resolve({reply:{context:'🧪測試正文',results:[{title:'合成標題',revision:2,sections:[{context_start:1,context_end:5,source_refs:[{ref:'REF'}]}]}]}});await p;assert(h.dialogs.at(-1).html.includes('>測試正文</p>'),JSON.stringify(h.dialogs.at(-1).html));
  });
  console.log(JSON.stringify(checks,null,2));
  process.exitCode=checks.some(c=>!c.passed)?1:0;
})();
