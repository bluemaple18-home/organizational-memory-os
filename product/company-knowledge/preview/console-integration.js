"use strict";

// 既有工作台維持原樣；只有本機 DEMO 提交與審核經 Python 暫存 Store。
(() => {
  const originalRender = render;
  const originalClassificationLabel = classificationLabel;
  const originalStorageLocation = storageLocation;
  const originalClassificationSummary = classificationSummary;
  let submissionId = crypto.randomUUID();
  let editing = null;
  let classifying = null;
  let extracting = null;
  let queryTransaction = null;
  let usageSession = null;
  let reportTransaction = null;
  let usageRows = [];
  let usageFilter = "PENDING";
  const outcomeLabels = {NOT_USED_YET:"尚未使用", VERIFYING:"驗證中", SOLVED:"已解決／同仁回報", PARTIAL:"部分解決／同仁回報",
    UNSOLVED:"未解決／同仁回報", NOT_ADOPTED:"確定未採用", NO_USABLE_KNOWLEDGE:"查無可用知識", CLOSED_UNVERIFIED:"收尾／未驗證"};

  classificationLabel = record => originalClassificationLabel(record);
  storageLocation = record => record?.live ? (record.storagePath || (record.changeKind === 'update' ? '原位置未記錄，待核對' : originalStorageLocation(record))) : originalStorageLocation(record);
  classificationSummary = (record, editable) => originalClassificationSummary(record, editable) +
    (record?.live && record.classificationFeedback ? '<p>分類回饋：' + escapeHtml(record.classificationFeedback.actor) + ' · ' + escapeHtml(record.classificationFeedback.at) + ' · 受審 v' + record.classificationFeedback.reviewed_revision + '</p>' : '') +
    (record?.staleResolution ? '<p role="alert">先前裁決仍保留；目前 v' + record.revision + ' 須重新核對。原理由：' + escapeHtml(record.reviewContext.conflict.reason) + '</p>' : '');

  function selectedLive() {
    return records.find(item => item.id === state.selected && item.live);
  }

  function project(row) {
    const approved = row.state === "APPROVED";
    const reviewContext = row.review_context || {};
    const needsSupplement = !!reviewContext.supplement && !reviewContext.supplement.response;
    const needsResolution = !!reviewContext.conflict && (!reviewContext.conflict.resolution || reviewContext.conflict.resolved_revision !== row.revision);
    const sides = needsResolution && !needsSupplement ? reviewContext.conflict.sides : null;
    return {
      id: row.id,
      title: escapeHtml(row.title),
      rawTitle: row.title,
      body: row.body,
      changeKind: row.supersedes ? "update" : "new",
      category: row.classification_suggestion?.category || "",
      kmPath: row.classification_suggestion?.path || "",
      storagePath: row.classification?.storage_path,
      classificationDisposition: row.classification?.feedback?.disposition,
      classificationFeedback: row.classification?.feedback,
      targetId: row.supersedes || "",
      supersedesRevision: row.supersedes_revision,
      supersedesCurrentRevision: row.supersedes_current_revision,
      supersedesCurrentState: row.supersedes_current_state,
      group: escapeHtml(row.submission_context?.group || "未記錄組別"),
      owner: escapeHtml(row.submission_context?.primary_owner || "未記錄主責"),
      author: escapeHtml(row.proposer),
      status: approved ? "approved" : needsSupplement ? "supplement" : needsResolution ? "conflict" : "pending",
      reviewContext,
      staleResolution: !approved && !!reviewContext.conflict?.resolution && reviewContext.conflict.resolved_revision !== row.revision,
      derivedFrom: row.derived_from,
      sourceRefs: row.source_refs,
      ...(sides ? {a: escapeHtml(sides.A.body), b: escapeHtml(sides.B.body),
        aTitle: escapeHtml(sides.A.title), bTitle: escapeHtml(sides.B.title),
        aRef: escapeHtml(sides.A.source_refs[0].ref), bRef: escapeHtml(sides.B.source_refs[0].ref)} : {}),
      wait: row.proposed_at ? Math.max(0, Math.floor((Date.now() - Date.parse(row.proposed_at)) / 86400000)) + " 天" : "日期未記錄",
      revision: row.revision,
      scope: "只供本機合成流程驗收。",
      source: escapeHtml(row.source_refs[0]?.ref || "DEMO"),
      rawSource: row.source_refs[0]?.ref || "DEMO",
      missing: needsSupplement,
      live: true,
      modelEvidence: row.model_evidence,
      previousVersions: (row.draft_versions || []).map(version => ({
        revision: version.revision,
        body: `標題：${version.title}\n\n${version.body}\n\n來源：${version.source_refs.map(source => source.ref).join('、')}` +
          (version.review_context?.supplement ? '\n\n當時補件要求：' + version.review_context.supplement.reason : '') +
          (version.review_context?.conflict ? Object.entries(version.review_context.conflict.sides).map(([key, side]) =>
            `\n\n當時說法 ${key}：${side.body}\n適用條件：${side.conditions}\n來源：${side.source_refs.map(ref => ref.ref).join('、')}`).join('') : ''),
        category: version.classification_suggestion?.category || "尚無建議",
        kmPath: version.classification?.storage_path || version.classification_suggestion?.path || "尚未記錄",
        classificationDisposition: version.classification?.feedback?.disposition || "unmatched",
        classificationFeedback: version.classification?.feedback,
      })),
      finalBody: approved ? row.body : undefined,
      decisionNote: row.review_note || "本機合成知識核准。",
      knowledgeApproval: approved ? {owner: row.approved_by || "未記錄核准人", revision: row.revision} : undefined,
    };
  }

  async function api(path, token, payload) {
    const response = await fetch(path, {
      method: payload ? "POST" : "GET",
      headers: {Authorization: `Bearer ${token}`, ...(payload ? {"Content-Type": "application/json"} : {})},
      ...(payload ? {body: JSON.stringify(payload)} : {}),
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return response.json();
  }

  async function refreshLive() {
    const snapshot = await api("/api/hub/state", "demo-owner");
    const actionLabels = {PROPOSED: "建立待審", PROPOSAL_REVISED: "修改草稿", APPROVED: "核准", REJECTED: "退回",
      SUPPLEMENT_REQUESTED: "要求補件", SUPPLEMENT_RESPONDED: "回覆補件", CONFLICT_RECORDED: "記錄衝突", CONFLICT_RESOLVED: "保存裁決",
      CONFIRMED_PART_EXTRACTED: "分出獨立內容", CONFIRMED_PART_DRAFTED: "建立獨立內容草稿", CLASSIFICATION_FEEDBACK: "回饋分類"};
    const liveHistory = snapshot.review_log.map(event => ({
      id: event.id,
      title: `${event.title} · ${actionLabels[event.action] || event.action}`,
      text: `${event.actor}${event.note ? '：' + event.note : ''}`,
      time: event.at,
      group: event.group || "未記錄組別",
      live: true,
    })).reverse().sort((a, b) => b.time.localeCompare(a.time));
    history.splice(0, history.length, ...liveHistory, ...history.filter(entry => !entry.live));
    records = records.filter(item => !item.live);
    records.push(...snapshot.pending.map(project), ...snapshot.approved.map(project));
    records.filter(item => item.live).forEach(record => {
      record.events = liveHistory.filter(entry => entry.id === record.id);
    });
    render();
  }

  function openLiveEvidence(record) {
    const proof = record.modelEvidence;
    if (!proof) {
      openDialog("原始提交 · 本機 DEMO", `<p>${escapeHtml(record.body)}</p><p>${escapeHtml(record.rawSource)}</p>`);
      return;
    }
    const info = proof.model_info;
    const warning = info.runtime_warning_count
      ? `<p><strong>模型執行警告 ${info.runtime_warning_count} 則</strong><br>${escapeHtml(info.runtime_warnings.map(item => item.category === 'UNKNOWN' ? '原因未確認' : item.category).join('、'))}</p>`
      : "";
    const claims = proof.claims.map((claim, index) =>
      `<section class="source"><div class="source-label">主張 ${index + 1} · ${escapeHtml(claim.kind)}</div><p>${escapeHtml(claim.text)}</p>` +
      claim.evidence.map(citation => `<p><strong>${escapeHtml(citation.ref)}</strong></p><blockquote>${escapeHtml(citation.quote)}</blockquote>` +
        `<details><summary>來源內容 SHA-256</summary><p style="overflow-wrap:anywhere">${escapeHtml(citation.source_entry_sha256)}</p></details>`).join("") + '</section>'
    ).join("");
    const unknowns = proof.unknowns.length
      ? '<p><strong>尚未確認</strong></p><ul>' + proof.unknowns.map(text => `<li>${escapeHtml(text)}</li>`).join('') + '</ul>'
      : '<p>本份草稿未另列待確認事項。</p>';
    openDialog("模型原稿與逐字佐證 · 固定合成來源",
      `<p><strong>${record.title}</strong></p><p>以下保留匯入時的模型原稿；目前內容以工作台 v${record.revision} 為準。</p><p>模型設定：${escapeHtml(info.model)}<br>` +
      `本批輸入 ${info.usage.input_tokens} tokens／輸出 ${info.usage.output_tokens} tokens。引文已逐字核對；知識內容仍依 Owner 決定。</p>` +
      warning + claims + unknowns);
  }

  render = function renderWithDemo() {
    originalRender();
    const footer = workspace.querySelector(".footer-note span");
    if (footer) footer.textContent = "原有範例只在頁內操作；DEMO 提交與審核寫入本機暫存，15 分鐘後清除。";
    const sample = document.querySelector(".sample-note");
    if (sample) sample.textContent = "既有工作台 · 本機合成資料\n模型草稿待 Owner 審核";
    if (["knowledge", "weekly"].includes(state.view)) {
      const heading = workspace.querySelector(".page-heading");
      if (heading) {
        heading.style.flexWrap = "wrap";
        const actions = document.createElement("div"); actions.className = "actions";
        actions.innerHTML = (state.view === "knowledge" ? '<button class="button primary" data-usage-query>查詢知識</button>' : '') +
          '<button class="button" data-usage-list>查詢後待回報</button>';
        heading.append(actions);
      }
    }
    if (state.view !== "review") return;
    const headingNode = workspace.querySelector(".page-heading");
    const help = headingNode?.querySelector("[data-help]");
    if (help) {
      const actions = document.createElement("div");
      actions.style.cssText = "display:flex;gap:8px;flex-wrap:wrap";
      headingNode.style.flexWrap = "wrap";
      const submit = document.createElement("button");
      submit.type = "button";
      submit.className = "button primary";
      submit.dataset.liveNew = "";
      submit.textContent = "提交知識";
      help.replaceWith(actions);
      actions.append(submit, help);
    }
    if (selectedLive()) {
      const current = selectedLive();
      if (current.status === "conflict") {
        const partial = document.createElement("button");
        partial.className = "tab"; partial.dataset.livePartial = "";
        partial.textContent = "分出可獨立確認內容";
        const tabs = workspace.querySelector(".detail-tabs");
        if (tabs) { tabs.style.flexWrap = "wrap"; tabs.append(partial); }
      }
      if (current.derivedFrom) {
        const notice = document.createElement("div"); notice.className = "notice";
        notice.textContent = "由待裁決提案分出的內容，原衝突仍待處理。";
        const parent = document.createElement("button"); parent.className = "link-button";
        parent.dataset.liveParent = current.derivedFrom.id; parent.textContent = "查看原待裁決提案";
        notice.append(parent); workspace.querySelector(".detail-body")?.prepend(notice);
      }
      if (current.status === "supplement" && state.detailTab === "content") {
        const notice = document.createElement("div");
        notice.className = "notice";
        const text = document.createElement("p");
        text.textContent = "補件要求：" + current.reviewContext.supplement.reason;
        notice.append(text);
        if (current.author === "示範同仁") {
          const respond = document.createElement("button");
          respond.className = "button";
          respond.dataset.liveRespond = "";
          respond.textContent = "示範提交人補件";
          notice.append(respond);
        }
        workspace.querySelector(".detail-body")?.prepend(notice);
      }
      const detailId = workspace.querySelector(".detail-panel .record-id");
      if (detailId) detailId.textContent = `DEMO-${current.id.slice(0, 8)} / 版本 ${current.revision}`;
      const batch = workspace.querySelector(".detail-panel .detail-meta span:last-child");
      if (batch) {
        batch.firstChild.textContent = "本機提交";
        batch.querySelector("b").textContent = "DEMO";
      }
    }
    for (const button of workspace.querySelectorAll("[data-record]")) {
      const record = records.find(item => item.id === button.dataset.record && item.live);
      if (record) button.querySelector(".record-id").textContent = `DEMO-${record.id.slice(0, 8)} · ${record.group}`;
    }
  };

  function usageVisibleRows() {
    const group = {"研發":"RD", "營運":"MD"};
    return usageRows.filter(row => (!usageFilter || row.status === usageFilter)
      && (state.group === "all" || !state.group || (group[row.group] || row.group) === state.group));
  }

  function usageListMarkup() {
    const rows = usageVisibleRows();
    return '<p>查詢與週回顧各自追蹤。未回報或驗證中仍待結果；沉默不視為完成。</p>' +
      '<div class="actions"><button class="button" data-usage-filter="PENDING">待結果回報</button><button class="button" data-usage-filter="COMPLETE">已完成回報</button><button class="button" data-usage-filter="">全部</button></div>' +
      `<p>${rows.length} 筆 · ${usageFilter === 'COMPLETE' ? '已完成回報' : usageFilter === 'PENDING' ? '待結果回報' : '全部狀態'}</p>` +
      '<div style="overflow:auto"><table style="min-width:720px;table-layout:fixed"><thead><tr><th style="width:140px">同仁／任務</th><th style="width:260px">查詢與知識版本</th><th style="width:170px">最新進度</th><th style="width:150px"></th></tr></thead><tbody>' +
      rows.map(row => '<tr><td>' + escapeHtml(row.identity) + '<br>' + escapeHtml(row.task_ref) + '<br>' + escapeHtml(row.group) + '</td><td>' +
        escapeHtml(row.query) + '<br>' + escapeHtml(row.reply_metadata.result_versions.map(item => `v${item.revision} · ${item.sections[0]?.title || item.id}`).join('、') || '無可用知識') +
        '<br>' + escapeHtml(new Date(row.accepted_at).toLocaleString('zh-TW',{timeZone:'Asia/Taipei',hour12:false})) + '（台北）</td><td>' + escapeHtml(row.latest ? outcomeLabels[row.latest.outcome] : '尚未回報') +
        (row.latest ? '<br>初步／結果已收到；證據未核對' : '') + '</td><td><button class="button" data-usage-detail="' + escapeHtml(row.query_id) + '">查看查用紀錄</button></td></tr>').join('') +
      '</tbody></table></div>' + (!rows.length ? '<p>此組別與狀態目前沒有紀錄。</p>' : '');
  }

  async function openUsageList() {
    const session = {}; usageSession = session;
    openDialog("查詢後待回報", '<p id="usage-loading">讀取查用紀錄中…</p>');
    const marker = document.querySelector('#usage-loading');
    try {
      const result = await api('/api/usage', 'demo-owner');
      if (usageSession !== session || !dialog.open || !marker.isConnected) return;
      usageRows = result.items;
      openDialog("查詢後待回報", usageListMarkup());
    } catch (error) {
      if (usageSession !== session || !dialog.open || !marker.isConnected) return;
      openDialog("查詢後待回報", '<p role="alert">讀取失敗，未更動回報狀態。</p>', '<button class="button" data-usage-list>重試</button><button class="button" data-close>關閉</button>');
    }
  }

  function openUsageQuery() {
    usageSession = null;
    queryTransaction = {requestId: crypto.randomUUID()};
    openDialog("查詢公司知識 · 本機示範", '<p>以示範同仁查詢合成知識；命中或查無結果都留下待回報紀錄。</p>' +
      '<label class="field-label" for="usage-task">相關任務</label><input id="usage-task" maxlength="256" value="本機查用驗收">' +
      '<label class="field-label" for="usage-query">要查的問題</label><input id="usage-query" maxlength="512" placeholder="例如：通知信">' +
      '<p id="usage-error" role="alert"></p>', '<button class="button" data-close>取消</button><button class="button primary" data-usage-query-submit>送出查詢</button>');
  }

  function openUsageDetail(row) {
    usageSession = null;
    const versions = row.reply_metadata.result_versions;
    const summary = '<p><strong>' + escapeHtml(row.query) + '</strong><br>' + escapeHtml(row.task_ref) + ' · ' + escapeHtml(row.identity) + '</p>' +
      '<p>' + escapeHtml(row.latest ? outcomeLabels[row.latest.outcome] : '尚未回報') + ' · ' + (row.status === 'PENDING' ? '仍待最終結果' : '本次結果回報已完成') + '</p>' +
      '<p>查用時版本：' + escapeHtml(versions.map(item => `v${item.revision} · ${item.sections[0]?.title || item.id}`).join('、') || '無可用知識') + '</p>' +
      '<button class="button" data-usage-references="' + escapeHtml(row.query_id) + '">依目前權限回讀當時引用</button><pre id="usage-reference-content" style="white-space:pre-wrap"></pre>' +
      '<details><summary>回報歷史與依據</summary>' + (row.history.map(event => '<p>' + escapeHtml(event.received_at) + ' · ' + escapeHtml(outcomeLabels[event.case.outcome]) +
        '<br>' + escapeHtml(event.case.notes) + '<br>' + escapeHtml(event.case.reason) + '</p>' +
        event.case.evidence.map(item => '<p>' + escapeHtml(item.kind) + ' · ' + escapeHtml(item.refs.join('、')) + '</p>').join('')).join('') || '<p>尚無回報。</p>') + '</details>';
    if (row.identity !== '示範同仁') { openDialog('查用紀錄', summary); return; }
    reportTransaction = {row, reportId:crypto.randomUUID()};
    openDialog('回傳使用結果 · 本機示範', summary + '<p>以下模擬個人端回傳；實際串接可直接收件，不需 Owner 逐筆確認。</p>' +
      '<label class="field-label" for="usage-outcome">目前結果</label><select id="usage-outcome">' + Object.entries(outcomeLabels).map(([value,label]) =>
        `<option value="${value}"${value === (row.latest?.outcome || 'VERIFYING') ? ' selected' : ''}>${label}</option>`).join('') + '</select>' +
      '<fieldset><legend>實際採用的知識</legend>' + (versions.map((item,index) => '<label class="choice"><input type="checkbox" data-usage-used="' + index + '"' +
        (row.latest?.used.some(used => used.id === item.id) ? ' checked' : '') + '> ' + escapeHtml(item.sections[0]?.title || item.id) + ` · v${item.revision}</label>`).join('') || '<p>本次沒有可採用知識，不需捏造引用。</p>') + '</fieldset>' +
      '<label class="field-label" for="usage-notes">實作、條件與結果註記</label><textarea id="usage-notes" maxlength="4096">' + escapeHtml(row.latest?.notes || '') + '</textarea>' +
      '<label class="field-label" for="usage-reason">未採用／查無結果原因</label><textarea id="usage-reason" maxlength="4096">' + escapeHtml(row.latest?.reason || '') + '</textarea>' +
      '<label class="field-label" for="usage-evidence">補充結果依據或明確收尾紀錄（選填）</label><input id="usage-evidence" maxlength="4096" value="' + escapeHtml(row.latest?.explicit_closeout?.evidence_ref || '') + '" placeholder="保留原有依據；可在此補充獲准提交的紀錄識別">' +
      '<label class="choice"><input type="checkbox" id="usage-closeout"' + (row.latest?.explicit_closeout ? ' checked' : '') + '> 使用者已明確要求本案收尾</label><p id="usage-error" role="alert"></p>',
      '<button class="button" data-usage-list>返回清單</button><button class="button primary" data-usage-report-submit>回傳本次結果</button>');
  }

  function openSubmission() {
    submissionId = crypto.randomUUID();
    openDialog("提交知識到本機待審", '<p>只接收合成示範內容；送出後由示範 Owner 審核。</p>' +
      '<label class="field-label" for="live-title">知識標題</label><input id="live-title" maxlength="120" placeholder="例如：通知信排查方式">' +
      '<label class="field-label" for="live-body">內容與適用情境</label><textarea id="live-body" maxlength="4096" style="min-height:150px" placeholder="說明適用情境與處理方式"></textarea>',
      '<button class="button" data-close>取消</button><button class="button primary" data-live-submit>送出待審</button>');
  }

  function openLiveDecision(record, action) {
    const approve = action === "approve";
    const supplement = action === "supplement";
    const resolve = approve && record.status === "conflict";
    if (resolve && !state.resolution) { toast("請先選擇衝突處理方式。"); return; }
    const decision = supplement ? "SUPPLEMENT" : resolve ? "RESOLVE" : approve ? "APPROVE" : "REJECT";
    openDialog(supplement ? "要求補件" : resolve ? "保存衝突裁決" : approve ? "核准本機知識" : "退回本機知識",
      '<p>此決定寫入暫存 DEMO Store；正式公司知識不受影響。</p><p><strong>' + record.title + '</strong> · v' + record.revision + '</p>' +
      (resolve ? '<p>裁決方式：' + escapeHtml({A:'保留說法 A',B:'採用說法 B',both:'依條件並存'}[state.resolution]) + '。保存成新草稿後，還須核對新版本並核准。</p>' : '') +
      (approve ? classificationFields(record) : '') +
      '<label class="field-label" for="live-note">' + (supplement ? "補件理由（必填）" : resolve ? "裁決理由（必填）" : approve ? "審核紀錄（選填）" : "退回理由（必填）") + '</label><textarea id="live-note" maxlength="1000">' + escapeHtml(state.note || "") + '</textarea>',
      '<button class="button" data-close>取消</button><button class="button primary" data-live-decision="' + decision +
      '" data-live-id="' + record.id + '" data-live-revision="' + record.revision +
      '" data-live-choice="' + escapeHtml(state.resolution || "") + '" data-live-operation="' + crypto.randomUUID() + '">' +
      (supplement ? "送出補件要求" : resolve ? "保存裁決" : approve ? "確認核准" : "確認退回") + '</button>');
  }

  function openLiveEdit(record) {
    editing = {id: record.id, revision: record.revision, edit_id: crypto.randomUUID()};
    const needsRebase = record.targetId && record.supersedesRevision !== record.supersedesCurrentRevision;
    const canRebase = needsRebase && record.supersedesCurrentState === 'APPROVED' && Number.isInteger(record.supersedesCurrentRevision);
    if (canRebase) editing.rebase_revision = record.supersedesCurrentRevision;
    openDialog("修改知識草稿",
      '<p>儲存後同一筆知識新增版本；舊稿與原始來源保留，核准時以新版本為準。</p>' +
      (needsRebase ? '<p role="alert">原知識的受審依據已過期或未記錄。' + (canRebase ? '現行版本為 v' + record.supersedesCurrentRevision + '；請先回讀核對，再明示接此版本。' : '目前無可核對的已核准原件，請重新載入並確認讀取權限。') + '</p>' : '') +
      (canRebase ? '<button class="button" data-live-read-target="' + escapeHtml(record.targetId) + '" data-live-target-revision="' + record.supersedesCurrentRevision + '">回讀原知識 v' + record.supersedesCurrentRevision + '</button><pre id="live-target-content" style="white-space:pre-wrap"></pre><label><input type="checkbox" id="live-rebase">已核對原知識 v' + record.supersedesCurrentRevision + '，此改稿接該版本</label>' : '') +
      '<label class="field-label" for="live-edit-title">標題</label><input id="live-edit-title" maxlength="120" value="' + escapeHtml(record.rawTitle) + '">' +
      '<label class="field-label" for="draft-content">草稿內容</label><textarea id="draft-content" maxlength="4096" style="min-height:180px">' + escapeHtml(record.body) + '</textarea>',
      '<button class="button" data-close>取消</button><button class="button primary" data-live-save-draft>儲存新版本</button>');
  }

  document.addEventListener("click", async event => {
    const button = event.target.closest("button");
    if (!button || button.disabled) return;
    if (button.hasAttribute("data-usage-query")) {
      event.stopImmediatePropagation(); openUsageQuery();
    } else if (button.hasAttribute("data-usage-list")) {
      event.stopImmediatePropagation(); usageFilter = 'PENDING'; await openUsageList();
    } else if (button.hasAttribute("data-usage-filter")) {
      event.stopImmediatePropagation(); usageFilter = button.dataset.usageFilter;
      openDialog("查詢後待回報", usageListMarkup());
    } else if (button.hasAttribute("data-usage-detail")) {
      event.stopImmediatePropagation();
      const row = usageRows.find(item => item.query_id === button.dataset.usageDetail);
      if (row) openUsageDetail(row);
    } else if (button.hasAttribute("data-usage-references")) {
      event.stopImmediatePropagation();
      const output = document.querySelector('#usage-reference-content');
      try {
        const result = await api('/api/usage-references?query_id=' + encodeURIComponent(button.dataset.usageReferences), 'demo-owner');
        if (output?.isConnected) output.textContent = '原回覆 ' + result.reply_id + '；依目前權限回讀核准引用。\n\n' + (result.results.map(row =>
          'v' + row.revision + '\n' + row.sections.map(section => section.title + '\n' + section.content + '\n來源：' + section.source_refs.map(ref => ref.ref).join('、')).join('\n\n')).join('\n\n') || '當時無可用知識。');
      } catch (error) {
        if (output?.isConnected) output.textContent = '原引用目前無法完整回讀（' + error.message + '），未使用先前快取正文。';
      }
    } else if (button.hasAttribute("data-usage-query-submit")) {
      event.stopImmediatePropagation();
      const transaction = queryTransaction;
      if (!transaction) return;
      const task = document.querySelector('#usage-task').value.trim();
      const query = document.querySelector('#usage-query').value.trim();
      const errorNode = document.querySelector('#usage-error');
      if (!task || !query) { errorNode.textContent = '請填相關任務與問題。'; return; }
      const body = JSON.stringify({task_ref:task, query});
      if (transaction.body && transaction.body !== body) transaction.requestId = crypto.randomUUID();
      transaction.body = body;
      button.disabled = true;
      const current = () => queryTransaction === transaction && dialog.open && button.isConnected;
      try {
        const result = await api('/api/query', 'demo-submitter', {request_id:transaction.requestId,scope:'DEMO',task_ref:task,query});
        if (!current()) return;
        const reply = result.reply;
        const contextPoints = reply ? Array.from(reply.context) : [];
        const content = reply ? reply.results.map(item => '<section class="source"><h3>' + escapeHtml(item.title) + ` · v${item.revision}</h3>` +
          item.sections.map(section => '<p style="white-space:pre-wrap">' + escapeHtml(contextPoints.slice(section.context_start,section.context_end).join('')) + '</p><p>' +
            escapeHtml(section.source_refs.map(ref => ref.ref).join('、')) + '</p>').join('') + '</section>').join('') : '';
        openDialog('公司知識查詢結果', '<p>' + escapeHtml(query) + '</p>' + (content || '<p>' +
          (reply ? '目前沒有可信匹配，這次查詢仍需回報使用結果。' : '原查詢已受理；重送或可見範圍變動時不重送先前正文。') + '</p>') +
          '<p>已保存本次查詢與公司回覆的關聯，尚待使用結果。</p>', '<button class="button" data-close>關閉</button><button class="button primary" data-usage-list>查看待回報</button>');
      } catch (error) {
        if (!current()) return;
        errorNode.textContent = `查詢未確認送達（${error.message}）。保留本次識別，可重試。`;
        button.disabled = false;
      }
    } else if (button.hasAttribute("data-usage-report-submit")) {
      event.stopImmediatePropagation();
      const transaction = reportTransaction;
      if (!transaction) return;
      const row = transaction.row;
      const notes = document.querySelector('#usage-notes').value.trim();
      const reason = document.querySelector('#usage-reason').value.trim();
      const outcome = document.querySelector('#usage-outcome').value;
      const evidenceRef = document.querySelector('#usage-evidence').value.trim();
      const errorNode = document.querySelector('#usage-error');
      const versions = row.reply_metadata.result_versions;
      const notUsed = ['NOT_ADOPTED','NO_USABLE_KNOWLEDGE','NOT_USED_YET'].includes(outcome);
      if (!notes || ((!versions.length || ['NOT_ADOPTED','NO_USABLE_KNOWLEDGE'].includes(outcome)) && !reason)) {
        errorNode.textContent = '請補結果註記；未採用或查無結果須有原因。'; return;
      }
      if (outcome === 'CLOSED_UNVERIFIED' && (!evidenceRef || !document.querySelector('#usage-closeout').checked)) {
        errorNode.textContent = '收尾／未驗證須有使用者明確收尾的紀錄與勾選註記。'; return;
      }
      const usedIndices = new Set(notUsed ? [] : [...dialog.querySelectorAll('[data-usage-used]:checked')].map(input => Number(input.dataset.usageUsed)));
      const selection = item => ({id:item.id, revision:item.revision, selected_sections:item.sections});
      const used = versions.filter((_item,index) => usedIndices.has(index)).map(item => {
        const previous = row.latest?.used.find(part => part.id === item.id && part.revision === item.revision);
        return previous ? structuredClone(previous) : selection(item);
      });
      const unused = versions.map(item => {
        const selected = used.find(part => part.id === item.id)?.selected_sections || [];
        const sections = item.sections.filter(section => !selected.some(part => part.aspect_id === section.aspect_id && part.start === section.start && part.end === section.end));
        return {id:item.id,revision:item.revision,selected_sections:sections};
      }).filter(item => item.selected_sections.length);
      const evidence = structuredClone(row.latest?.evidence || []);
      if (evidenceRef && !evidence.some(item => item.refs.includes(evidenceRef))) evidence.push({kind:'SELF_REPORTED',refs:[evidenceRef],notes});
      const caseRow = {query_id:row.query_id,reply_id:row.reply_id,expected_revision:row.revision,outcome,notes,reason,
        used,unused,evidence,
        used_at:row.latest?.used_at || null,verified_at:row.latest?.verified_at || null};
      for (const field of ['original_problem','personal_final_answer']) {
        if (row.latest?.[field]) caseRow[field] = structuredClone(row.latest[field]);
      }
      if (outcome === 'CLOSED_UNVERIFIED') caseRow.explicit_closeout = {query_id:row.query_id,reply_id:row.reply_id,evidence_ref:evidenceRef,notes};
      const body = JSON.stringify(caseRow);
      if (transaction.body && transaction.body !== body) transaction.reportId = crypto.randomUUID();
      transaction.body = body;
      button.disabled = true;
      const current = () => reportTransaction === transaction && dialog.open && button.isConnected;
      try {
        await api('/api/usage-report', 'demo-submitter', {report_id:transaction.reportId,cases:[caseRow]});
        if (!current()) return;
        await openUsageList();
        toast(['NOT_USED_YET','VERIFYING'].includes(outcome) ? '初步回報已收到；仍待最終結果。' : '本次結果已收到；保留歷史，證據尚未核對。');
      } catch (error) {
        if (!current()) return;
        errorNode.textContent = `回報未確認送達（${error.message}）。保留內容與識別，請重試或重載核對版本。`;
        button.disabled = false;
      }
    } else if (button.hasAttribute("data-target-knowledge") && selectedLive()) {
      event.stopImmediatePropagation();
      const record = selectedLive();
      const revision = record.supersedesRevision;
      openDialog('原知識受審依據', '<p id="target-read-loading">回讀指定原知識版本中…</p>');
      const marker = document.querySelector('#target-read-loading');
      try {
        if (!Number.isInteger(revision)) throw new Error('原提案未記錄受審版本，請在修改草稿中重新核對');
        const row = await api('/knowledge/' + encodeURIComponent(record.targetId) + '?revision=' + revision, 'demo-owner');
        if (!marker?.isConnected) return;
        openDialog('原知識受審依據 · v' + revision, '<p>' + escapeHtml(row.title) + '</p><p style="white-space:pre-wrap">' + escapeHtml(row.body) +
          '</p><p>來源：' + escapeHtml(row.source_refs.map(ref => ref.ref).join('、')) + '</p><p>現行版本 v' + row.current_revision + ' · ' + escapeHtml(row.current_state) + '</p>');
      } catch (error) {
        if (marker?.isConnected) openDialog('原知識暫不可回讀', '<p role="alert">' + escapeHtml(error.message) + '</p>');
      }
    } else if (button.hasAttribute("data-classification-edit") && selectedLive()) {
      event.stopImmediatePropagation();
      const record = selectedLive();
      classifying = {id: record.id, revision: record.revision, operation_id: crypto.randomUUID()};
      openDialog('分類建議回饋', '<p>分類回饋獨立保存，內容仍須另外核准。無合適分類可不填說明。</p>' + classificationFields(record),
        '<button class="button" data-close>取消</button><button class="button primary" data-live-classification-save>儲存分類回饋</button>');
    } else if (button.hasAttribute("data-live-classification-save")) {
      event.stopImmediatePropagation();
      const transaction = classifying;
      const feedback = {disposition: document.querySelector('#classification-choice').value, note: document.querySelector('#classification-reason').value.trim()};
      button.disabled = true;
      try {
        await api('/api/hub/classification-feedback', 'demo-owner', {...transaction, feedback});
        await refreshLive();
        if (classifying !== transaction || !dialog.open || !button.isConnected) return;
        dialog.close(); classifying = null; render(); toast('分類回饋已保存；原裁決理由保留，新版本須核對後再裁決／核准。');
      } catch (error) {
        if (classifying !== transaction || !dialog.open || !button.isConnected) return;
        toast('分類回饋未確認保存：' + error.message); button.disabled = false;
      }
    } else if (button.hasAttribute("data-live-new")) {
      event.stopImmediatePropagation();
      openSubmission();
    } else if (button.hasAttribute("data-help")) {
      event.stopImmediatePropagation();
      openDialog("目前可操作的範圍", '<p>待處理、公司知識、每週回報與處理紀錄沿用原工作台。原本六筆範例與每週回報仍是頁內示意，刷新會還原。</p><p>「提交知識」與本機合成模型草稿送進同一待審區；Owner 可查看逐字來源、核准內容或附理由退回。核准後進公司知識，審核決定在本次服務存續期間刷新仍保留。分類尚未整理不妨礙內容核准。</p><p>本機合成資料在 15 分鐘後清除，正式公司資料與公司登入尚未接入。</p>');
    } else if (button.hasAttribute("data-edit") && selectedLive()) {
      event.stopImmediatePropagation();
      openLiveEdit(selectedLive());
    } else if (button.hasAttribute("data-live-read-target")) {
      event.stopImmediatePropagation();
      const transaction = editing;
      const output = document.querySelector('#live-target-content');
      try {
        const row = await api('/knowledge/' + encodeURIComponent(button.dataset.liveReadTarget) + '?revision=' + button.dataset.liveTargetRevision, 'demo-owner');
        if (editing === transaction && output?.isConnected) output.textContent = row.title + '\n\n' + row.body + '\n\n來源：' + row.source_refs.map(ref => ref.ref).join('、');
      } catch (error) {
        if (editing === transaction && output?.isConnected) output.textContent = '回讀未完成：' + error.message;
      }
    } else if (button.hasAttribute("data-live-save-draft")) {
      event.stopImmediatePropagation();
      const transaction = editing;
      const isCurrent = () => editing === transaction && dialog.open && button.isConnected;
      const title = document.querySelector("#live-edit-title").value.trim();
      const body = document.querySelector("#draft-content").value.trim();
      if (!title || !body) { toast("請填寫標題與內容。"); return; }
      button.disabled = true;
      try {
        const {rebase_revision, ...request} = transaction;
        if (document.querySelector('#live-rebase')?.checked) request.expected_supersedes_revision = rebase_revision;
        const receipt = await api("/api/hub/revise", "demo-owner", {...request, title, body});
        await refreshLive();
        if (!isCurrent()) return;
        dialog.close();
        editing = null;
        state.selected = receipt.id;
        state.detailTab = "content";
        render();
        toast(`已儲存 v${receipt.revision}，原版本與來源保留。`);
      } catch (error) {
        if (!isCurrent()) return;
        toast(`儲存失敗（${error.message}），內容仍在視窗中，請核對版本後重試。`);
        button.disabled = false;
      }
    } else if (button.hasAttribute("data-live-parent")) {
      event.stopImmediatePropagation();
      state.selected = button.dataset.liveParent; state.view = "review"; state.detailTab = "content"; render();
    } else if (button.hasAttribute("data-live-partial")) {
      event.stopImmediatePropagation();
      const record = selectedLive();
      const sources = [...record.sourceRefs, ...Object.values(record.reviewContext.conflict.sides).flatMap(side => side.source_refs)];
      extracting = {id: record.id, revision: record.revision, operation_id: crypto.randomUUID(),
        source_refs: [...new Map(sources.map(ref => [ref.ref + ':' + ref.digest, ref])).values()]};
      openDialog("分出可獨立確認內容", '<p>只填不依賴待裁決部分也能獨立理解的內容。來源沿原提案及雙方佐證；原衝突繼續保留，新草稿仍須核准。</p>' +
        '<label class="field-label" for="part-title">獨立內容標題</label><input id="part-title" maxlength="120">' +
        '<label class="field-label" for="part-body">獨立內容</label><textarea id="part-body" maxlength="4096"></textarea>' +
        '<label class="field-label" for="part-reason">可獨立確認的理由</label><textarea id="part-reason" maxlength="1000"></textarea>',
        '<button class="button" data-close>取消</button><button class="button primary" data-live-extract>建立待審草稿</button>');
    } else if (button.hasAttribute("data-live-extract")) {
      event.stopImmediatePropagation();
      const transaction = extracting;
      const title = document.querySelector("#part-title").value.trim();
      const body = document.querySelector("#part-body").value.trim();
      const reason = document.querySelector("#part-reason").value.trim();
      if (!title || !body || !reason) { toast("請填寫獨立內容與理由。"); return; }
      button.disabled = true;
      try {
        const receipt = await api("/api/hub/confirmed-part", "demo-owner", {...transaction, title, body, reason});
        await refreshLive();
        if (extracting !== transaction || !dialog.open || !button.isConnected) return;
        dialog.close(); extracting = null; state.selected = receipt.id; state.detailTab = "content";
        state.note = ""; state.resolution = ""; render(); toast("已分出待審草稿；原衝突繼續保留。");
      } catch (error) {
        if (extracting !== transaction || !dialog.open || !button.isConnected) return;
        toast(`分出失敗（${error.message}），內容仍保留。`); button.disabled = false;
      }
    } else if (button.hasAttribute("data-live-respond")) {
      event.stopImmediatePropagation();
      const record = selectedLive();
      openDialog("示範提交人回覆補件", '<p>以原提交人「示範同仁」回覆同一提案，送回後仍須 Owner 審核。</p>' +
        '<p>補件要求：' + escapeHtml(record.reviewContext.supplement.reason) + '</p>' +
        '<label class="field-label" for="supplement-body">補充後完整內容</label><textarea id="supplement-body" maxlength="4096">' + escapeHtml(record.body) + '</textarea>' +
        '<label class="field-label" for="supplement-note">補充說明</label><textarea id="supplement-note" maxlength="1000"></textarea>',
        '<button class="button" data-close>取消</button><button class="button primary" data-live-response="' + crypto.randomUUID() +
        '" data-live-id="' + record.id + '" data-live-revision="' + record.revision + '">送回再審</button>');
    } else if (button.hasAttribute("data-live-response")) {
      event.stopImmediatePropagation();
      const id = button.dataset.liveId;
      const revision = Number(button.dataset.liveRevision);
      const body = document.querySelector("#supplement-body").value.trim();
      const note = document.querySelector("#supplement-note").value.trim();
      if (!body || !note) { toast("請填寫完整內容與補充說明。"); return; }
      button.disabled = true;
      try {
        await api("/api/hub/supplement-response", "demo-submitter", {id, revision,
          operation_id: button.dataset.liveResponse, body, note});
        await refreshLive();
        if (!dialog.open || !button.isConnected) return;
        dialog.close(); state.note = ""; render(); toast("已回到同一提案再審，尚未核准。");
      } catch (error) {
        if (!dialog.open || !button.isConnected) return;
        toast(`補件失敗（${error.message}），內容仍保留。`); button.disabled = false;
      }
    } else if (button.hasAttribute("data-live-submit")) {
      event.stopImmediatePropagation();
      const title = document.querySelector("#live-title").value.trim();
      const body = document.querySelector("#live-body").value.trim();
      if (!title || !body) { toast("請填寫標題與內容。"); return; }
      button.disabled = true;
      try {
        const receipt = await api("/api/hub/submit", "demo-submitter", {title, body, submission_id: submissionId});
        await refreshLive();
        if (!dialog.open || !button.isConnected) return;
        dialog.close();
        state.view = "review";
        state.filter = "all";
        state.selected = receipt.id;
        render();
        toast("已送入本機待審清單。");
      } catch (error) {
        if (!dialog.open || !button.isConnected) return;
        toast(`提交失敗（${error.message}），內容仍在視窗中。`);
        button.disabled = false;
      }
    } else if (button.hasAttribute("data-live-evidence") || (button.hasAttribute("data-source") && selectedLive())) {
      const record = button.dataset.liveEvidence
        ? records.find(item => item.live && item.id === button.dataset.liveEvidence) : selectedLive();
      if (!record) return;
      event.stopImmediatePropagation();
      if (button.dataset.source === "A" || button.dataset.source === "B") {
        const side = record.reviewContext.conflict.sides[button.dataset.source];
        openDialog("衝突來源 " + button.dataset.source, '<p><strong>' + escapeHtml(side.title) + '</strong></p><p>' +
          escapeHtml(side.body) + '</p><p>適用條件：' + escapeHtml(side.conditions || '尚待確認') + '</p><p>' +
          side.source_refs.map(ref => escapeHtml(ref.ref)).join('<br>') + '</p>');
        return;
      }
      openLiveEvidence(record);
    } else if (button.dataset.action && selectedLive()) {
      event.stopImmediatePropagation();
      openLiveDecision(selectedLive(), button.dataset.action);
    } else if (button.hasAttribute("data-live-decision")) {
      event.stopImmediatePropagation();
      const id = button.dataset.liveId;
      const revision = Number(button.dataset.liveRevision);
      const decision = button.dataset.liveDecision;
      const note = document.querySelector("#live-note").value.trim();
      if (decision !== "APPROVE" && !note) { toast("請填寫處理理由。"); return; }
      button.disabled = true;
      try {
        const workflow = decision === "SUPPLEMENT" || decision === "RESOLVE";
        await api(workflow ? "/api/hub/" + (decision === "SUPPLEMENT" ? "supplement-request" : "resolve-conflict") : "/api/hub/review", "demo-owner", {
          id, revision, ...(workflow ? {operation_id: button.dataset.liveOperation, reason: note,
            ...(decision === "RESOLVE" ? {choice: button.dataset.liveChoice} : {})} : {decision, note,
            ...(decision === 'APPROVE' && document.querySelector('#classification-choice') ? {classification_feedback: {
              disposition: document.querySelector('#classification-choice').value,
              note: document.querySelector('#classification-reason').value.trim()}} : {})}),
        });
        await refreshLive();
        if (!dialog.open || !button.isConnected) return;
        dialog.close();
        state.note = ""; state.resolution = "";
        state.view = decision === "APPROVE" ? "knowledge" : "review";
        state.selected = workflow ? id : "K-028";
        render();
        toast({APPROVE:"已核准，可在公司知識查看。",REJECT:"已退回，未進入公司知識。",
          SUPPLEMENT:"已要求補件，未進入公司知識。",RESOLVE:"裁決已存為新草稿，請核對內容後再核准。"}[decision]);
      } catch (error) {
        if (!dialog.open || !button.isConnected) return;
        toast(`審核失敗（${error.message}），請核對後重試。`);
        button.disabled = false;
      }
    } else if (button.dataset.read) {
      const record = records.find(item => item.id === button.dataset.read && item.live);
      if (!record) return;
      event.stopImmediatePropagation();
      openDialog(`本機 DEMO 留檔 · ${record.id}`,
        `<p><strong>${record.title}</strong></p>${classificationSummary(record, false)}` +
        `<p>${escapeHtml(record.finalBody)}</p><p><strong>審核紀錄</strong><br>${escapeHtml(record.decisionNote)}</p>` +
        '<h3>版本與決定</h3>' + historyMarkup(record.events || []) +
        record.previousVersions.map(version => '<details class="prior-version"><summary>查看舊草稿 v' + version.revision + '</summary><p>' + escapeHtml(version.body) + '</p></details>').join('') +
        `<p>知識內容由${escapeHtml(record.knowledgeApproval?.owner || '未記錄核准人')}核准 · 版本 v${record.revision}<br>來源 ${escapeHtml(record.rawSource)}</p>`,
        '<button class="button" data-close>關閉</button><button class="button primary" data-live-evidence="' + record.id + '">查看原始佐證</button>');
    }
  }, true);

  refreshLive().catch(error => toast(`本機 DEMO 載入失敗（${error.message}）。`));
})();
