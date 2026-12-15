"use strict";

const data = JSON.parse(document.querySelector("#batch-data").textContent);
const groups = data.overview.groups;
const nodes = groups.flatMap((group) => group.nodes.map((node) => ({ ...node, color: group.color, group: group.title })));
const byId = new Map(nodes.map((node) => [node.id, node]));
const notes = data.concept_notes;
const search = document.querySelector("#search");
const graph = document.querySelector("#graph");
const list = document.querySelector("#list");
const detail = document.querySelector("#detail");
const view = new URLSearchParams(location.search).get("view");
let selected = new URLSearchParams(location.search).get("knowledge");

function el(tag, content) {
  const item = document.createElement(tag);
  if (content != null) item.textContent = content;
  return item;
}

const role = document.querySelector("#role");
for (const [value, label] of Object.entries(data.roles)) {
  const option = el("option", label);
  option.value = value;
  role.append(option);
}
role.value = data.role;
role.addEventListener("change", async () => {
  role.disabled = true;
  try {
    const response = await fetch("/api/role", {
      method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ role: role.value })
    });
    if (!response.ok) throw new Error("角色切換失敗");
    location.assign(`/batch?view=${view === "knowledge" ? "knowledge" : "overview"}`);
  } catch {
    role.disabled = false;
    role.value = data.role;
    detail.replaceChildren(el("p", "角色切換失敗，請再試一次。"));
  }
});

document.querySelector(`#${view === "knowledge" ? "knowledge" : "overview"}-link`).setAttribute("aria-current", "page");
document.querySelector("#counts").textContent = `${data.overview.knowledge_count} 條可見知識 · ${data.overview.edges.length} 條關聯 · ${data.overview.source_count} 張來源票`;
graph.hidden = view === "knowledge";

function select(id) {
  if (!byId.has(id) || !Object.hasOwn(notes, id)) return;
  selected = id;
  const url = new URL(location.href);
  url.searchParams.set("knowledge", id);
  history.replaceState(null, "", url);
  renderDetail();
  renderList();
  renderGraph();
}

function renderDetail() {
  const note = notes[selected];
  if (!note) {
    detail.replaceChildren(el("h2", "選取知識"), el("p", "從圖譜或清單選取節點。"));
    return;
  }
  const heading = el("h2", note.title);
  const meta = el("p", `知識 ID ${selected} · 第 ${note.meta.revision} 版 · ${note.label}`);
  meta.className = "meta";
  const markdown = el("a", "查看 Markdown");
  markdown.href = `/batch/knowledge-note/${encodeURIComponent(selected)}.md`;
  detail.replaceChildren(heading, meta, markdown);
  for (const [label, value] of [["目前理解", note.summary], ["關鍵細節", note.detail]]) {
    detail.append(el("h3", label), el("p", value));
  }
  if (note.related.length) {
    detail.append(el("h3", "關聯知識"));
    const related = el("ul");
    for (const item of note.related) {
      if (!byId.has(item.id)) continue;
      const button = el("button", item.title);
      button.type = "button";
      button.addEventListener("click", () => select(item.id));
      const li = el("li"); li.append(button); related.append(li);
    }
    detail.append(related);
  }
  if (note.sources.length) {
    detail.append(el("h3", "來源"));
    const sources = el("ul");
    for (const source of note.sources) {
      const a = el("a", source.label);
      a.href = source.url;
      a.rel = "noopener noreferrer";
      a.target = "_blank";
      const li = el("li"); li.append(a); sources.append(li);
    }
    detail.append(sources);
  }
}

function filtered() {
  const query = search.value.trim().toLocaleLowerCase();
  return nodes.filter((node) => `${node.title} ${node.source_tickets.join(" ")}`.toLocaleLowerCase().includes(query));
}

function renderList() {
  const visible = filtered();
  list.replaceChildren();
  if (!visible.length) { list.append(el("p", "沒有符合的可見知識。")); return; }
  for (const node of visible) {
    const button = el("button", node.title);
    button.type = "button";
    if (selected === node.id) button.setAttribute("aria-current", "true");
    button.append(el("small", `${node.group} · ${node.source_tickets.join("、")}`));
    button.addEventListener("click", () => select(node.id));
    list.append(button);
  }
}

const NS = "http://www.w3.org/2000/svg";
function svg(tag, attributes = {}) {
  const item = document.createElementNS(NS, tag);
  for (const [key, value] of Object.entries(attributes)) item.setAttribute(key, value);
  return item;
}

function renderGraph() {
  if (view === "knowledge") return;
  const visible = filtered();
  const ids = new Set(visible.map((node) => node.id));
  const columns = Math.max(1, groups.length);
  const width = Math.max(700, columns * 220);
  const rows = Math.max(1, ...groups.map((group) => group.nodes.filter((node) => ids.has(node.id)).length));
  const height = Math.max(360, rows * 72 + 100);
  const canvas = svg("svg", { viewBox: `0 0 ${width} ${height}`, width, height });
  const positions = new Map();
  groups.forEach((group, column) => {
    const groupNodes = group.nodes.filter((node) => ids.has(node.id));
    const x = 110 + column * 220;
    const label = svg("text", { x, y: 30, "text-anchor": "middle", fill: "#416171" });
    label.textContent = group.title;
    canvas.append(label);
    groupNodes.forEach((node, index) => positions.set(node.id, [x, 75 + index * 72]));
  });
  for (const edge of data.overview.edges) {
    const from = positions.get(edge.from), to = positions.get(edge.to);
    if (from && to) canvas.append(svg("line", { x1: from[0], y1: from[1], x2: to[0], y2: to[1], class: "edge" }));
  }
  for (const node of visible) {
    const [x, y] = positions.get(node.id);
    const item = svg("g", { class: `node${selected === node.id ? " selected" : ""}`, tabindex: "0", role: "button", "aria-label": node.title });
    item.append(svg("circle", { cx: x, cy: y, r: 13, fill: node.color || "#20849a" }));
    const label = svg("text", { x, y: y + 31, "text-anchor": "middle" });
    label.textContent = node.title.length > 16 ? `${node.title.slice(0, 15)}…` : node.title;
    item.append(label);
    item.addEventListener("click", () => select(node.id));
    item.addEventListener("keydown", (event) => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); select(node.id); } });
    canvas.append(item);
  }
  graph.replaceChildren(canvas);
}

search.addEventListener("input", () => { renderList(); renderGraph(); });
renderList();
renderGraph();
renderDetail();
