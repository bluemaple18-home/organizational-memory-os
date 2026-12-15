"use strict";

const role = document.querySelector("#role");
const search = document.querySelector("#search");
const topics = document.querySelector("#topics");
const detail = document.querySelector("#detail");
const count = document.querySelector("#count");
const questionForm = document.querySelector("#question-form");
const questionInput = document.querySelector("#question");
const ask = document.querySelector("#ask");
let selected = new URLSearchParams(location.search).get("topic");
let records = [];
let activeRequest;
let submittedQuestion = "";
let submittedContext = "";
let previousQuestion = "";
let answerRequest;

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function sourceLinks(refs) {
  const list = element("ul", null, "sources");
  list.setAttribute("aria-label", "Jira 來源");
  const seen = new Set();
  for (const { ref } of refs) {
    const match = /^(SSP-\d+)#\/(?:comments\/(\d+)|fields\/(?:summary|description\/sections\/(\d+)))$/.exec(ref);
    if (!match) continue;
    const [, issue, comment, section] = match;
    const url = new URL(`/browse/${issue}`, "https://multiforcedatateam.atlassian.net");
    if (comment) url.searchParams.set("focusedCommentId", comment);
    if (seen.has(ref)) continue;
    seen.add(ref);

    const link = element("a", comment ? `${issue} · 留言 ${comment}` : section ? `${issue} · 描述段落 ${section}` : issue);
    link.href = url.href;
    link.target = "_blank";
    link.rel = "noopener noreferrer";
    const item = element("li");
    item.append(link);
    list.append(item);
  }
  return list;
}

function renderDetail() {
  const record = records.find(({ id }) => id === selected);
  if (!record) {
    detail.replaceChildren(element("h2", selected ? "這個角色無法查看此主題" : "請選擇主題"));
    if (selected) detail.append(element("p", "可切換回有權限的角色，或從清單選擇其他主題。"));
    return;
  }

  detail.replaceChildren();
  renderRecord(detail, record);
}

function renderRecord(container, record) {
  const header = element("div", null, "record-heading");
  const markdown = element("a", "查看 Markdown");
  markdown.href = `/knowledge-note/${encodeURIComponent(record.id)}.md`;
  header.append(element("h2", record.title), markdown);
  container.append(header, element("p", `知識 ID ${record.id} · 第 ${record.meta.revision} 版`, "record-id"));
  if (record.focus) container.append(element("p", record.focus, "record-focus"));
  container.append(element("p", record.body));
  if (record.source_refs.length) container.append(sourceLinks(record.source_refs));
  for (const aspect of record.aspects) {
    const section = element("section", null, "aspect");
    section.append(element("h3", aspect.title), element("p", aspect.body), sourceLinks(aspect.source_refs));
    container.append(section);
  }
  const revision = element("details", null, "revision");
  revision.append(element("summary", "建立與修訂紀錄"));
  const fields = element("dl");
  const labels = {
    created_by: "建立者", created_as: "建立時角色", created_at: "建立時間（UTC）",
    updated_by: "最後修改者", updated_at: "最後修改時間（UTC）"
  };
  for (const [key, title] of Object.entries(labels)) {
    fields.append(element("dt", title), element("dd", record.meta[key] ?? (key.startsWith("updated") ? "尚無內容修訂" : "未記錄")));
  }
  const history = element("ul");
  for (const event of record.timeline) history.append(element("li", event));
  revision.append(fields, history);
  container.append(revision);
}

async function loadAnswer() {
  answerRequest?.abort();
  const request = new AbortController();
  answerRequest = request;
  ask.disabled = true;
  detail.replaceChildren(element("p", "正在查詢知識…", "empty"));
  try {
    const response = await fetch("/api/answer", {
      method: "POST",
      body: new URLSearchParams({ question: submittedQuestion, previous_question: submittedContext }),
      signal: request.signal
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const { results, follow_up: followUp } = await response.json();
    if (answerRequest !== request) return;
    if (!followUp) previousQuestion = submittedQuestion;

    if (results.length) {
      detail.replaceChildren(...results.map((record) => {
        const answer = element("section", null, "answer");
        renderRecord(answer, record);
        return answer;
      }));
    } else {
      detail.replaceChildren(element("h2", "查無可用的知識"), element("p", "可以補充你做了什麼，以及看到什麼狀況。"));
    }
  } catch (error) {
    if (answerRequest !== request || error.name === "AbortError") return;
    detail.replaceChildren(element("h2", "查詢失敗，請再試一次"));
  } finally {
    if (answerRequest === request) ask.disabled = false;
  }
}

function renderTopics() {
  const query = search.value.trim().toLowerCase();
  const visible = records.filter((record) => [record, ...record.aspects].some((entry) =>
    [entry.title, entry.body].some((value) => value.toLowerCase().includes(query))));
  count.textContent = `${visible.length} 條`;
  if (!visible.length) {
    topics.replaceChildren(element("p", "沒有符合的主題", "empty"));
    return;
  }
  const buttons = visible.map((record) => {
    const button = element("button", null, "topic");
    button.type = "button";
    button.dataset.topic = record.id;
    if (!submittedQuestion && record.id === selected) button.setAttribute("aria-current", "true");
    const arrow = element("span", "›");
    arrow.setAttribute("aria-hidden", "true");
    button.append(element("span", record.title), arrow);
    return button;
  });
  topics.replaceChildren(...buttons);
}

function saveSelection() {
  const url = new URL(location.href);
  if (selected) url.searchParams.set("topic", selected);
  history.replaceState(null, "", url);
}

async function loadRole(chosen) {
  activeRequest?.abort();
  answerRequest?.abort();
  answerRequest = undefined;
  const request = new AbortController();
  activeRequest = request;
  records = [];
  topics.replaceChildren();
  count.textContent = "";
  search.disabled = true;
  role.disabled = true;
  questionInput.disabled = true;
  ask.disabled = true;
  detail.replaceChildren(element("p", "正在載入知識…", "empty"));

  try {
    if (chosen) {
      const switchResponse = await fetch("/api/role", {
        method: "POST", body: new URLSearchParams({ role: chosen }), signal: request.signal
      });
      if (!switchResponse.ok) throw new Error(`HTTP ${switchResponse.status}`);
    }
    const response = await fetch("/api/preview", { signal: request.signal });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const data = await response.json();
    if (activeRequest !== request) return;

    role.replaceChildren(...Object.entries(data.roles).map(([value, label]) => new Option(label, value)));
    role.value = data.role;
    role.disabled = false;
    document.querySelector('#batch-graph').hidden = !data.batch_graph;
    records = data.records;
    if (!selected) selected = records.find(({ title }) => title.includes("網站申請通知信"))?.id ?? records[0]?.id;
    saveSelection();
    search.disabled = false;
    questionInput.disabled = false;
    ask.disabled = false;
    renderTopics();
    if (submittedQuestion) loadAnswer();
    else renderDetail();
  } catch (error) {
    if (activeRequest !== request || error.name === "AbortError") return;
    const retry = element("button", "重新載入", "topic");
    retry.type = "button";
    retry.addEventListener("click", () => loadRole(chosen));
    detail.replaceChildren(element("h2", "目前無法載入知識"), retry);
  }
}

topics.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-topic]");
  if (!button) return;
  answerRequest?.abort();
  answerRequest = undefined;
  submittedQuestion = "";
  submittedContext = "";
  previousQuestion = "";
  ask.disabled = false;
  selected = button.dataset.topic;
  saveSelection();
  topics.querySelector("[aria-current]")?.removeAttribute("aria-current");
  button.setAttribute("aria-current", "true");
  renderDetail();
});
questionForm.addEventListener("submit", (event) => {
  event.preventDefault();
  const value = questionInput.value.trim();
  if (ask.disabled || !value) return;
  submittedContext = previousQuestion;
  submittedQuestion = value;
  topics.querySelector("[aria-current]")?.removeAttribute("aria-current");
  loadAnswer();
});
role.addEventListener("change", () => loadRole(role.value));
search.addEventListener("input", renderTopics);
loadRole();
