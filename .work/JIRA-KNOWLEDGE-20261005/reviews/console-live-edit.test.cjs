"use strict";

// 用可延遲的 API 回應重現跨筆改稿；此為離線 VM 回歸，不是瀏覽器證據。
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const crypto = require("node:crypto");

const source = fs.readFileSync(path.resolve(__dirname, "../../../product/company-knowledge/preview/console-integration.js"), "utf8");
const turn = () => new Promise(resolve => setImmediate(resolve));
const response = (ok, payload, status = 200) => ({ok, status, json: async () => payload});

function fixture(fault, edge = false) {
  let listener, saveButton, readCount = 0, failRefresh = false;
  const posts = [], notices = [], fields = {};
  const button = attribute => ({
    disabled: false, isConnected: true, dataset: {},
    hasAttribute: name => name === attribute,
  });
  const snapshot = {
    pending: ["A", "B"].map(id => ({id, title: id + "標題", body: id + "原稿", proposer: edge ? '<img src=x>' : "合成同仁",
      state: "PROPOSAL", revision: 1, source_refs: [{ref: edge ? '<svg onload=x>' : "DEMO-" + id}]})),
    approved: edge ? [{id:'C',title:'核准衝突',body:'已核對',state:'APPROVED',revision:5,proposer:'同仁',source_refs:[{ref:'DEMO-C'}],
      review_context:{conflict:{resolution:'A',resolved_revision:4,reason:'已裁決'}}}] : [], review_log: [],
  };
  const dialog = {open: false, closes: 0, close() { this.open = false; this.closes++; }};
  const context = {
    crypto, console, records: [], history: [], state: {selected: "A", view: "review", note: ""}, dialog,
    classificationLabel: () => "", storageLocation: () => "", classificationSummary: () => "", render() {},
    escapeHtml: value => String(value).replace(/[&<>"']/g, character => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"}[character])),
    workspace: {querySelector: () => null, querySelectorAll: () => []},
    document: {querySelector: selector => fields[selector] || null,
      addEventListener: (_name, callback) => { listener = callback; }},
    toast: value => notices.push(value),
    openDialog(title) {
      if (saveButton) saveButton.isConnected = false;
      saveButton = button(title === "提交知識到本機待審" ? "data-live-submit" : "data-live-save-draft");
      dialog.open = true;
    },
    async fetch(_url, options) {
      if (options.method === "POST") {
        return new Promise(resolve => posts.push({payload: JSON.parse(options.body), resolve}));
      }
      readCount++;
      if (failRefresh && readCount === 2) throw new Error("合成刷新失敗");
      return response(true, snapshot);
    },
  };
  vm.createContext(context);
  vm.runInContext(source, context);
  return {
    context, posts, notices, fields, dialog,
    submitNew: async () => {
      await listener({target: {closest: () => button("data-live-new")}, stopImmediatePropagation() {}});
      fields["#live-title"] = {value: "合成提交"}; fields["#live-body"] = {value: "合成正文"};
    },
    edit: async id => {
      context.state.selected = id;
      await listener({target: {closest: () => button("data-edit")}, stopImmediatePropagation() {}});
      fields["#live-edit-title"] = {value: id + "修改標題"};
      fields["#draft-content"] = {value: id + "尚未儲存的內容"};
    },
    save: () => listener({target: {closest: () => saveButton}, stopImmediatePropagation() {}}),
    finishA() {
      failRefresh = fault === "refresh";
      posts[0].resolve(response(fault !== "post", {id: "A", state: "PROPOSAL", revision: 2}, fault === "post" ? 409 : 200));
    },
    get saveButton() { return saveButton; },
  };
}

async function deferredCase(fault) {
  const test = fixture(fault);
  await turn();
  await test.edit("A");
  const savingA = test.save();
  assert.equal(test.posts.length, 1);
  test.dialog.close();
  await test.edit("B");
  const bButton = test.saveButton;
  test.finishA();
  await savingA;
  assert.equal(test.dialog.open, true, "A 晚到回應不可關閉 B 視窗");
  assert.equal(test.fields["#draft-content"].value, "B尚未儲存的內容");
  assert.equal(test.context.state.selected, "B");
  assert.equal(test.saveButton, bButton);
  assert.equal(bButton.disabled, false);
  assert.equal(test.notices.length, 0, "A 晚到回應不可對 B 顯示成功或失敗");
  const savingB = test.save();
  assert.equal(test.posts[1].payload.id, "B", "B 編輯交易不能被 A 清除");
  assert.equal(test.posts[1].payload.revision, 1);
  assert.notEqual(test.posts[0].payload.edit_id, test.posts[1].payload.edit_id);
  test.posts[1].resolve(response(true, {id: "B", state: "PROPOSAL", revision: 2}));
  await savingB;
  assert.equal(test.dialog.open, false, "B 自己成功後仍應正常關閉");
  assert.equal(test.context.state.selected, "B");
  assert.equal(test.notices.length, 1);
  console.log("PASS 延遲 " + fault + " 回應保留 B 未存稿與編輯交易");
}

(async () => {
  const edge = fixture('success', true); await turn();
  assert.equal(edge.context.records.find(row => row.id === 'A').author, '&lt;img src=x&gt;');
  assert.equal(edge.context.records.find(row => row.id === 'A').source, '&lt;svg onload=x&gt;');
  assert.equal(edge.context.records.find(row => row.id === 'C').staleResolution, false, '核准升版不得誤報裁決過期');
  console.log('PASS 提交人與來源投影不產生HTML標籤');
  for (const fault of ["success", "post", "refresh"]) await deferredCase(fault);
  for (const fault of ["success", "post", "refresh"]) {
    const test = fixture(fault); await turn(); await test.submitNew();
    const saving = test.save(); test.dialog.close(); await test.edit("B");
    const current = test.saveButton; test.finishA(); await saving;
    assert.equal(test.dialog.open, true); assert.equal(test.context.state.selected, "B");
    assert.equal(test.fields["#draft-content"].value, "B尚未儲存的內容");
    assert.equal(test.saveButton, current); assert.equal(current.disabled, false);
    assert.equal(test.notices.length, 0);
    console.log("PASS 延遲提交 " + fault + " 保留 B 視窗");
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
