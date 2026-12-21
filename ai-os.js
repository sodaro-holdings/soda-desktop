/* Soda-Desktop - AI Dev Dashboard client module */
(function(){
"use strict";

const q = s => document.querySelector(s);
const qa = s => [...document.querySelectorAll(s)];
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const fmtBytes = b => b >= 1e9 ? (b/1e9).toFixed(2)+" GB" : b >= 1e6 ? (b/1e6).toFixed(1)+" MB" : b >= 1e3 ? (b/1e3).toFixed(1)+" KB" : b+" B";
const fmtTime = ts => ts ? new Date(ts*1000).toLocaleDateString([], {month:"short", day:"numeric"}) : "";

const S = {
  tab: "apps",
  settings: null,
  env: null,
  ollamaLocal: null,
  ollamaRemote: null,
  ollamaUpdate: null,
  activeOllamaUpdate: false,
  fcc: null,
  hermes: null,
  hermesUpdate: null,
  hermesOutput: "",
  activeHermesJob: null,
  activeHermesUpdate: false,
  activeHermesInstall: false,
  geminiModels: [],
  museModels: [],
  grokModels: [],
  openaiModels: [],
  deepseekModels: [],
  copilotModels: [],
  fccModels: [],
  provider: "gemini",
  model: "gemini-3.5-flash-lite",
  chat: [],
  context: [], // {label, content, path}
  devTools: true,
  activeChatJob: null,
  activePullJob: null,
  activeShellJob: null,
  notes: [],
  notesCats: {},
  noteCat: "all",
  noteQuery: "",
  activeNote: null,
  noteMode: "preview", // preview | edit
  skills: [],
  skillsTotal: 0,
  skillsMatched: 0,
  skillsByTool: {},
  skillTool: "all",
  skillQuery: "",
  activeSkill: null,
  activeSkillJob: false,
  filePath: "",
  fileData: null,
  activeFile: null,
  termCwd: "",
  termHist: [],
  termHistIdx: -1,
  termLog: "Soda Desktop Terminal ready (zsh -lc).\nUse the quick chips or type any command below.\n",
  codeBlocks: {},
};

let codeSeq = 0;

function toast(msg, lvl){
  if (typeof window.toast === "function") return window.toast(msg, lvl);
  const d = document.createElement("div");
  d.className = "toast " + (lvl || "");
  d.textContent = msg;
  const host = q("#toasts");
  if (host) { host.appendChild(d); setTimeout(() => d.remove(), 3800); }
}

async function api(path, opts){
  opts = opts || {};
  const headers = Object.assign({"X-SD-Token": window.SD_TOKEN || ""}, opts.headers || {});
  const init = { method: opts.method || "GET", headers, cache: "no-store" };
  if (opts.body !== undefined) {
    headers["Content-Type"] = "application/json";
    init.body = JSON.stringify(opts.body);
  }
  const r = await fetch(path, init);
  let j;
  try { j = await r.json(); } catch (e) { throw new Error("HTTP " + r.status); }
  if (r.status === 403 && j && /bad token/i.test(j.error || "")) {
    if (!window.__SD_RELOADING) { window.__SD_RELOADING = true; location.reload(); }
    throw new Error("Session refreshed — reloading…");
  }
  if (!r.ok && !j.error && !j.message) throw new Error("HTTP " + r.status);
  return j;
}

async function pollJob(jobId, onTick){
  while (true) {
    await new Promise(r => setTimeout(r, 450));
    const res = await api("/api/jobs/" + jobId);
    if (!res.ok) throw new Error(res.error || "Job disappeared");
    const j = res.job;
    if (onTick) onTick(j);
    if (j.status !== "running") return j;
  }
}

/* ---------- safe markdown & AI action blocks ---------- */
function renderMarkdown(raw){
  S.codeBlocks = S.codeBlocks || {};
  const text = String(raw || "").replace(/\r\n/g, "\n");
  // Extract <<<FILE_WRITE path="...">>>...<<<END>>> and <<<SHELL>>>...<<<END>>> and ```...```
  const parts = [];
  const re = /<<<FILE_WRITE\s+path="([^"]+)"\s*>>>\n([\s\S]*?)\n?<<<END>>>|<<<SHELL>>>\n([\s\S]*?)\n?<<<END>>>|```([A-Za-z0-9_+-]*)\n([\s\S]*?)```/g;
  let last = 0, m;
  while ((m = re.exec(text)) !== null) {
    if (m.index > last) parts.push({ type: "md", text: text.slice(last, m.index) });
    if (m[1] !== undefined) {
      parts.push({ type: "file", path: m[1], code: m[2] });
    } else if (m[3] !== undefined) {
      parts.push({ type: "shell", code: m[3].trim() });
    } else {
      parts.push({ type: "code", lang: (m[4] || "").toLowerCase(), code: m[5] });
    }
    last = re.lastIndex;
  }
  if (last < text.length) parts.push({ type: "md", text: text.slice(last) });

  return parts.map(p => {
    if (p.type === "file") {
      const id = "blk" + (++codeSeq);
      S.codeBlocks[id] = p;
      const isHtml = /\.(html?|svg)$/i.test(p.path);
      return `<div class="action-card"><div class="code-card-hdr"><span>FILE WRITE: <strong>${esc(p.path)}</strong></span><span class="row-wrap">${isHtml ? `<button class="btn sm cyan" data-prev="${id}">Preview</button>` : ""}<button class="btn sm" data-copy="${id}">Copy</button><button class="btn sm primary" data-apply="${id}">Apply File</button></span></div><pre>${esc(p.code)}</pre></div>`;
    }
    if (p.type === "shell") {
      const id = "blk" + (++codeSeq);
      S.codeBlocks[id] = p;
      return `<div class="action-card shell"><div class="code-card-hdr"><span>SHELL COMMAND</span><span class="row-wrap"><button class="btn sm" data-copy="${id}">Copy</button><button class="btn sm primary" data-runsh="${id}">Run in Terminal</button></span></div><pre>${esc(p.code)}</pre></div>`;
    }
    if (p.type === "code") {
      const id = "blk" + (++codeSeq);
      S.codeBlocks[id] = p;
      const isHtml = p.lang === "html" || p.lang === "htm" || p.lang === "svg" || /^\s*<!doctype html|^\s*<html/i.test(p.code);
      return `<div class="code-card"><div class="code-card-hdr"><span>${esc(p.lang || "code")}</span><span class="row-wrap">${isHtml ? `<button class="btn sm cyan" data-prev="${id}">Preview HTML</button>` : ""}<button class="btn sm" data-copy="${id}">Copy</button></span></div><pre>${esc(p.code)}</pre></div>`;
    }
    return mdText(p.text);
  }).join("");
}

function mdInline(s){
  let h = esc(s);
  h = h.replace(/`([^`]+)`/g, '<code class="inl">$1</code>');
  h = h.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  h = h.replace(/\*([^*]+)\*/g, '<em>$1</em>');
  return h;
}

function mdText(s){
  const lines = s.split("\n");
  let html = "", inList = false;
  const closeList = () => { if (inList) { html += "</ul>"; inList = false; } };
  for (const raw of lines) {
    const line = raw.trimEnd();
    if (!line.trim()) { closeList(); continue; }
    let m;
    if ((m = line.match(/^(#{1,4})\s+(.*)$/))) {
      closeList();
      const lvl = m[1].length;
      html += `<h${lvl}>${mdInline(m[2])}</h${lvl}>`;
    } else if ((m = line.match(/^\s*[-*•]\s+(.*)$/))) {
      if (!inList) { html += "<ul>"; inList = true; }
      html += `<li>${mdInline(m[1])}</li>`;
    } else {
      closeList();
      html += `<p>${mdInline(line)}</p>`;
    }
  }
  closeList();
  return html;
}

/* ---------- tab switching ---------- */
function setTab(tab){
  S.tab = tab;
  window.SD_ACTIVE_TAB = tab;
  const appEl = q("#app");
  if (appEl) appEl.classList.toggle("ai-view", tab !== "apps");
  qa(".navtab").forEach(b => b.classList.toggle("on", b.dataset.tab === tab));
  qa(".view-pane").forEach(v => v.classList.toggle("on", v.id === "view-" + tab));

  if (tab === "studio") renderStudio();
  if (tab === "ollama") refreshOllamaView();
  if (tab === "hermes") refreshHermesView();
  if (tab === "skills") { if (!S.skills.length) loadSkills(false); else renderSkills(); }
  if (tab === "notes") { if (!S.notes.length) loadNotes(false); else renderNotes(); }
  if (tab === "files") { if (!S.fileData) loadFiles(S.filePath || ""); else renderFiles(); }
  if (tab === "terminal") renderTerminal();
}

/* ---------- bootstrap data ---------- */
async function initData(){
  try {
    const sr = await api("/api/settings");
    if (sr.ok) {
      S.settings = sr.settings;
      if (sr.settings.gemini && sr.settings.gemini.hasKey) {
        S.provider = "gemini";
        S.model = sr.settings.gemini.model || "gemini-3.5-flash-lite";
      } else {
        S.provider = sr.settings.ollama.activeTarget === "remote" ? "ollama-remote" : "ollama-local";
        S.model = sr.settings.ollama.defaultModel || "qwen3.5:4b";
      }
      S.termCwd = (sr.settings.workspace && sr.settings.workspace.roots && sr.settings.workspace.roots[0]) || "";
    }
  } catch (e) { console.warn("settings init", e); }

  try {
    const er = await api("/api/ai/env");
    if (er.ok) S.env = er;
  } catch (e) {}

  checkOllamaBadges();
  checkHermesBadge();
  checkFccStatus();
  loadSkillsBadge();
  if (S.settings && S.settings.gemini && S.settings.gemini.hasKey) {
    loadGeminiModels(true);
  }
  if (S.settings && S.settings.muse && S.settings.muse.hasKey) {
    loadOpenAICompatModels("muse", true);
  }
  if (S.settings && S.settings.grok && S.settings.grok.hasKey) {
    loadOpenAICompatModels("grok", true);
  }
  for (const [p] of EXTRA_PROVS) if (provReady(p)) loadOpenAICompatModels(p, true);
}

async function checkOllamaBadges(){
  try {
    S.ollamaLocal = await api("/api/ollama/status?target=local");
  } catch (e) { S.ollamaLocal = { reachable: false, models: [], running: [] }; }
  if (S.settings && S.settings.ollama && S.settings.ollama.remoteUrl) {
    try { S.ollamaRemote = await api("/api/ollama/status?target=remote"); }
    catch (e) { S.ollamaRemote = { reachable: false, models: [], running: [] }; }
  } else {
    S.ollamaRemote = null;
  }
  updateBadges();
  renderStatusBar();
  if (S.tab === "ollama") renderOllama();
  if (S.tab === "studio") renderStudioSelectors();
}

function updateBadges(){
  const ob = q("#badge-ollama");
  if (ob) {
    const locOk = S.ollamaLocal && S.ollamaLocal.reachable;
    const remOk = S.ollamaRemote && S.ollamaRemote.reachable;
    if (locOk || remOk) { ob.textContent = "ON"; ob.className = "badge ok"; }
    else { ob.textContent = "OFF"; ob.className = "badge warn"; }
  }
  const sb = q("#badge-ai");
  if (sb) {
    const gOk = S.settings && S.settings.gemini && S.settings.gemini.hasKey;
    const mOk = S.settings && S.settings.muse && S.settings.muse.hasKey;
    const xOk = S.settings && S.settings.grok && S.settings.grok.hasKey;
    const oOk = (S.ollamaLocal && S.ollamaLocal.reachable) || (S.ollamaRemote && S.ollamaRemote.reachable);
    const active = [gOk && "Gemini", mOk && "Muse", xOk && "Grok", provReady("openai") && "ChatGPT", provReady("deepseek") && "DeepSeek", provReady("copilot") && "Copilot", provReady("fcc") && "Free LLM", oOk && "Ollama"].filter(Boolean);
    sb.textContent = active.length > 1 ? `${active.length} ready` : (active[0] || "Setup");
    sb.className = "badge " + (active.length ? "ok" : "warn");
  }
}

async function checkHermesBadge(){
  try {
    const r = await api("/api/hermes/status");
    if (r.ok) S.hermes = r;
  } catch (e) { S.hermes = null; }
  const hb = q("#badge-hermes");
  if (hb) {
    if (S.hermes && S.hermes.gatewayReachable) { hb.textContent = "GW"; hb.className = "badge ok"; }
    else if (S.hermes && S.hermes.installed) { hb.textContent = "CLI"; hb.className = "badge ok"; }
    else { hb.textContent = "Setup"; hb.className = "badge warn"; }
  }
  renderStatusBar();
  if (S.tab === "hermes") renderHermes();
}

/* ---------- AI STATUS BAR (Claude, Muse, Quick, Grok, ChatGPT, DeepSeek, Copilot + stack) ---------- */
function findLocalAppByRe(re){
  const list = (typeof window.SD_GET_APPS === "function") ? (window.SD_GET_APPS() || []) : [];
  const matches = list.filter(a => re.test(a.name || "") || re.test(a.bundleId || ""));
  if (!matches.length) return null;
  // Prefer running native app over stopped Chrome app shim
  matches.sort((a, b) => {
    const ar = a.status?.state === "running" ? 2 : a.status?.state === "background" ? 1 : 0;
    const br = b.status?.state === "running" ? 2 : b.status?.state === "background" ? 1 : 0;
    if (br !== ar) return br - ar;
    const ac = /Chrome\.app/.test(a.bundleId || "") ? 0 : 1;
    const bc = /Chrome\.app/.test(b.bundleId || "") ? 0 : 1;
    return bc - ac;
  });
  return matches[0];
}

function renderStatusBar(){
  const host = q("#ai-sb-chips");
  if (!host) return;

  const claudeApp = findLocalAppByRe(/^claude$/i);
  const museApp   = findLocalAppByRe(/\bmuse\b/i);
  const quickApp  = findLocalAppByRe(/amazon quick|aws quick|^quick$/i);
  const grokApp   = findLocalAppByRe(/\bgrok\b/i);
  const extraApps = {};
  for (const [p] of EXTRA_PROVS) extraApps[p] = findLocalAppByRe(EXTRA_APP_RE[p]);

  const fmtMem = mb => mb >= 1024 ? (mb/1024).toFixed(1) + " GB" : Math.round(mb) + " MB";
  const chip = (id, label, cls, meta, title) =>
    `<button class="sb-chip ${cls}" data-sb="${id}" title="${esc(title)}"><i class="sb-dot"></i><span>${esc(label)}</span>${meta ? `<span class="sb-meta">${esc(meta)}</span>` : ""}</button>`;

  const appChip = (id, label, app, apiReady, apiLabel, fallbackHint) => {
    if (app && app.status && app.status.state !== "stopped") {
      const m = app.status.memMB ? fmtMem(app.status.memMB) : app.status.state;
      return chip(id, label, "on", apiReady ? `${m} · API` : m, `${app.name} is ${app.status.state} — click to focus`);
    }
    if (apiReady) {
      return chip(id, label, "ready", apiLabel || "API ready", `${label} API is ready — click to open in AI Studio`);
    }
    if (app) {
      return chip(id, label, "", "stopped", `Click to open ${app.name}`);
    }
    return chip(id, label, "", fallbackHint || "setup", `${label} — click to configure or open`);
  };

  const gOk = !!(S.settings && S.settings.gemini && S.settings.gemini.hasKey);
  const mOk = !!(S.settings && S.settings.muse && S.settings.muse.hasKey);
  const xOk = !!(S.settings && S.settings.grok && S.settings.grok.hasKey);
  const oOk = !!((S.ollamaLocal && S.ollamaLocal.reachable) || (S.ollamaRemote && S.ollamaRemote.reachable));
  const hGw = !!(S.hermes && S.hermes.gatewayReachable);

  const items = [
    appChip("claude", "Claude", claudeApp, false, "", "not found"),
    appChip("muse",   "Muse",   museApp,   mOk, "API ready", "add key"),
    appChip("quick",  "Quick",  quickApp,  false, "", "not installed"),
    appChip("grok",   "Grok",   grokApp,   xOk, "API ready", "setup"),
    ...EXTRA_PROVS.map(([p]) => appChip(p, provInfo(p).short, extraApps[p], provReady(p), "API ready", "web")),
    `<span style="width:1px;height:18px;background:var(--line);margin:0 2px"></span>`,
    chip("gemini", "Gemini", gOk ? "ready" : "", gOk ? (S.settings?.gemini?.model || "ready") : "add key", "Open Google AI Gemini in AI Studio"),
    chip("ollama", "Ollama", oOk ? "on" : "", oOk ? (`v${(S.ollamaLocal?.reachable ? S.ollamaLocal.version : S.ollamaRemote?.version) || "on"}`) : "off", "Open Ollama & Models"),
    chip("hermes", "Hermes", hGw ? "on" : (S.hermes?.installed ? "ready" : ""), hGw ? "GW :8642" : (S.hermes?.installed ? "CLI" : "setup"), "Open Hermes tab"),
  ];
  host.innerHTML = items.join("");
}

window.SD_RENDER_STATUSBAR = renderStatusBar;

async function loadGeminiModels(quiet){
  try {
    const r = await api("/api/gemini/models");
    if (r.ok) {
      const all = r.models || [];
      // Put general chat/coding models first, filter out pure TTS/robotics/transcribe unless nothing else exists
      const preferred = ["gemini-3.5-flash-lite", "gemini-3.5-flash", "gemini-3.8-flash", "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-pro-latest"];
      const filtered = all.filter(m => !/tts|transcribe|robotics|nano-banana|image/i.test(m.id));
      filtered.sort((a, b) => {
        const ia = preferred.indexOf(a.id), ib = preferred.indexOf(b.id);
        if (ia >= 0 || ib >= 0) return (ia < 0 ? 999 : ia) - (ib < 0 ? 999 : ib);
        return b.id.localeCompare(a.id);
      });
      S.geminiModels = filtered.length ? filtered : all;
      // Auto-upgrade deprecated model if current selection isn't in the live list
      if (S.provider === "gemini" && S.geminiModels.length && !S.geminiModels.some(m => m.id === S.model)) {
        const next = S.geminiModels.find(m => m.id === "gemini-3.5-flash-lite") || S.geminiModels[0];
        S.model = next.id;
      }
      if (!quiet) toast(`Loaded ${S.geminiModels.length} Gemini models`);
      if (S.tab === "studio") renderStudioSelectors();
    } else if (!quiet) {
      toast(r.error || "Could not load Gemini models", "warn");
    }
  } catch (e) {
    if (!quiet) toast("Gemini check failed: " + e.message, "bad");
  }
}

/* Extra OpenAI-compatible providers: ChatGPT, DeepSeek, Copilot, Free Claude Code (FCC) */
const EXTRA_PROVS = [["openai","o"],["deepseek","d"],["copilot","c"],["fcc","f"]];
function provInfo(p){
  return ({
    openai:   { label: "ChatGPT (OpenAI)", short: "ChatGPT",  model: "gpt-6.2-sol",    url: "https://api.openai.com/v1",
                def: ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.1-terra", "gpt-6-luna"] },
    deepseek: { label: "DeepSeek",         short: "DeepSeek", model: "deepseek-flash", url: "https://api.deepseek.com",
                def: ["deepseek-flash", "deepseek-v4-pro"] },
    copilot:  { label: "Copilot",          short: "Copilot",  model: "",               url: "", keyOptional: true, def: [] },
    fcc:      { label: "Free Claude Code (FCC)", short: "Free LLM", model: "nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b", url: "http://127.0.0.1:8082/v1",
                keyOptional: true, def: ["nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b"] },
  })[p];
}
const EXTRA_APP_RE = {
  openai:   /^chatgpt$|com\.openai\.chat/i,
  deepseek: /deepseek/i,
  copilot:  /^(microsoft )?copilot$|com\.microsoft\.copilot/i,
  fcc:      /free claude code/i,
};
function provReady(p){
  const s = S.settings && S.settings[p];
  if (!s) return false;
  if (p === "fcc") return !!(S.fcc && S.fcc.reachable);
  return p === "copilot" ? !!s.baseUrl : !!s.hasKey;
}

async function checkFccStatus(){
  try {
    const r = await api("/api/fcc/status");
    if (r.ok) {
      S.fcc = r;
      if (r.reachable && Array.isArray(r.models) && r.models.length) {
        S.fccModels = r.models.map(id => ({ id, displayName: id }));
      }
    }
  } catch (e) { S.fcc = { reachable: false, installed: false, modelCount: 0, models: [] }; }
  updateBadges();
  renderStatusBar();
  if (S.tab === "ollama") renderOllama();
  if (S.tab === "studio") renderStudioSelectors();
}

async function loadOpenAICompatModels(prov, quiet){
  const label = prov === "muse" ? "Muse" : prov === "grok" ? "Grok" : (provInfo(prov)?.short || prov);
  try {
    const r = await api(`/api/${prov}/models`);
    if (r.ok) {
      const all = r.models || [];
      const filtered = all.filter(m => !/image|video|voice|audio|tts|embed|whisper|dall-e|moderation|realtime|transcribe|sora/i.test(m.id));
      const list = filtered.length ? filtered : all;
      if (prov === "muse") S.museModels = list;
      else if (prov === "grok") S.grokModels = list;
      else S[prov + "Models"] = list;
      if (S.provider === prov && list.length && !list.some(m => m.id === S.model)) {
        S.model = list[0].id;
      }
      if (!quiet) toast(`Loaded ${list.length} ${label} models`);
      if (S.tab === "studio") renderStudioSelectors();
    } else if (!quiet) {
      toast(r.error || `Could not load ${label} models`, "warn");
    }
  } catch (e) {
    if (!quiet) toast(`${label} check failed: ` + e.message, "bad");
  }
}

/* ---------- AI STUDIO ---------- */
function renderStudioSelectors(){
  const provEl = q("#st-provider");
  const modEl = q("#st-model");
  if (!provEl || !modEl) return;
  provEl.value = S.provider;
  let models = [];
  if (S.provider === "gemini") {
    const def = ["gemini-3.5-flash-lite", "gemini-3.5-flash", "gemini-3.8-flash", "gemini-flash-latest", "gemini-pro-latest"];
    models = S.geminiModels.length ? S.geminiModels.map(m => m.id) : def;
  } else if (S.provider === "muse") {
    const def = ["muse-spark-1.3", "muse-wonder", "muse-ember-1.1", "muse-glimmer-1.5"];
    models = S.museModels.length ? S.museModels.map(m => m.id) : def;
  } else if (S.provider === "grok") {
    const def = ["grok-4.7", "grok-4.6", "grok-4.5", "grok-4.3", "grok-4.20-0309-reasoning", "grok-4.20-0309-non-reasoning"];
    models = S.grokModels.length ? S.grokModels.map(m => m.id) : def;
  } else if (provInfo(S.provider)) {
    const pi = provInfo(S.provider);
    const got = S[S.provider + "Models"] || [];
    models = got.length ? got.map(m => m.id) : pi.def.slice();
  } else {
    const src = S.provider === "ollama-remote" ? S.ollamaRemote : S.ollamaLocal;
    models = (src && src.models && src.models.length) ? src.models.map(m => m.name) : [(S.settings?.ollama?.defaultModel || "qwen3.5:4b")];
  }
  if (S.model && !models.includes(S.model)) models.unshift(S.model);
  modEl.innerHTML = models.map(m => `<option value="${esc(m)}"${m === S.model ? " selected" : ""}>${esc(m)}</option>`).join("");

  const stPill = q("#st-status");
  if (stPill) {
    if (S.provider === "gemini") {
      const ok = S.settings && S.settings.gemini && S.settings.gemini.hasKey;
      stPill.className = "pill " + (ok ? "ok" : "warn");
      stPill.textContent = ok ? "Google AI key ready" : "Add Gemini API key in Settings";
    } else if (S.provider === "muse") {
      const ok = S.settings && S.settings.muse && S.settings.muse.hasKey;
      stPill.className = "pill " + (ok ? "ok" : "warn");
      stPill.textContent = ok ? "Meta Muse key ready" : "Add Muse API key in Settings";
    } else if (S.provider === "grok") {
      const ok = S.settings && S.settings.grok && S.settings.grok.hasKey;
      stPill.className = "pill " + (ok ? "ok" : "warn");
      stPill.textContent = ok ? "xAI Grok key ready" : "Add Grok API key in Settings";
    } else if (provInfo(S.provider)) {
      const pi = provInfo(S.provider);
      const ok = provReady(S.provider);
      stPill.className = "pill " + (ok ? "ok" : "warn");
      stPill.textContent = ok ? `${pi.label} ready` : (pi.keyOptional ? `Add ${pi.short} endpoint URL in Settings` : `Add ${pi.short} API key in Settings`);
    } else {
      const src = S.provider === "ollama-remote" ? S.ollamaRemote : S.ollamaLocal;
      const ok = src && src.reachable;
      stPill.className = "pill " + (ok ? "ok" : "warn");
      stPill.textContent = ok ? `Ollama connected (${src.models.length} models)` : "Ollama offline — check Ollama tab";
    }
  }
}

function renderContextPills(){
  const box = q("#st-ctx");
  if (!box) return;
  if (!S.context.length) { box.innerHTML = `<span class="muted">No files or notes attached yet.</span>`; return; }
  box.innerHTML = S.context.map((c, i) => `<span class="pill acc">${esc(c.label)}<button data-rmctx="${i}" title="Remove">×</button></span>`).join("");
}

function renderChat(){
  const log = q("#st-log");
  if (!log) return;
  if (!S.chat.length) {
    log.innerHTML = `<div class="panel" style="margin:auto;max-width:600px;text-align:center">
      <h3>Soda Desktop AI Studio</h3>
      <p class="muted">Build web apps, debug scripts, or query your Claude notes using <strong>Google AI (Gemini)</strong> or <strong>local/remote Ollama</strong>.</p>
      <div class="row-wrap" style="justify-content:center;margin-top:12px">
        <button class="btn sm" data-starter="Build a clean single-file HTML/CSS/JS Pomodoro timer web app I can preview right here.">Web App Starter</button>
        <button class="btn sm" data-starter="Summarize my attached Claude notes and suggest next development steps.">Summarize Notes</button>
        <button class="btn sm" data-starter="Give me the best local Ollama + Google AI workflow for my Mac.">Tune My AI OS</button>
      </div>
    </div>`;
    return;
  }
  S.codeBlocks = {};
  log.innerHTML = S.chat.map(m => {
    const cls = m.role === "user" ? "user" : (m.error ? "error" : "assistant");
    const meta = m.role === "user" ? "You" : `${esc(m.provider || "")} · ${esc(m.model || "")}${m.durationMs ? ` · ${(m.durationMs/1000).toFixed(1)}s` : ""}`;
    const body = m.role === "user" ? `<p style="white-space:pre-wrap;margin:0">${esc(m.content)}</p>` : renderMarkdown(m.content);
    return `<div class="msg ${cls}"><div class="msg-meta">${meta}</div>${body}</div>`;
  }).join("");
  if (S.activeChatJob) {
    log.innerHTML += `<div class="msg assistant"><div class="msg-meta">Thinking… <button class="btn sm danger" id="st-stop-job">Stop</button></div><span class="muted">Running on ${esc(S.provider)} (${esc(S.model)})…</span></div>`;
  }
  log.scrollTop = log.scrollHeight;
}

function renderStudio(){
  renderStudioSelectors();
  renderContextPills();
  const dt = q("#st-devtools"); if (dt) dt.checked = S.devTools;
  renderChat();
}

async function sendChat(overridePrompt){
  const ta = q("#st-prompt");
  const text = (overridePrompt !== undefined ? overridePrompt : (ta ? ta.value : "")).trim();
  if (!text || S.activeChatJob) return;
  if (ta && overridePrompt === undefined) ta.value = "";
  S.chat.push({ role: "user", content: text });
  S.activeChatJob = "pending";
  renderChat();

  try {
    const res = await api("/api/ai/chat", {
      method: "POST",
      body: {
        provider: S.provider,
        model: S.model,
        messages: S.chat.filter(m => !m.error).map(m => ({ role: m.role, content: m.content })),
        context: S.context,
        devTools: S.devTools,
      }
    });
    if (!res.ok) throw new Error(res.error || "Chat failed to start");
    S.activeChatJob = res.job.id;
    renderChat();
    const done = await pollJob(res.job.id);
    if (done.status === "done") {
      S.chat.push({ role: "assistant", content: done.reply, provider: done.provider, model: done.model, durationMs: done.durationMs });
    } else {
      S.chat.push({ role: "assistant", error: true, content: done.error || "Request " + done.status, provider: S.provider, model: S.model });
    }
  } catch (e) {
    S.chat.push({ role: "assistant", error: true, content: e.message, provider: S.provider, model: S.model });
  } finally {
    S.activeChatJob = null;
    renderChat();
  }
}

function attachContext(label, content, path){
  const idx = S.context.findIndex(c => c.path && c.path === path);
  if (idx >= 0) S.context.splice(idx, 1);
  S.context.push({ label, content: String(content || "").slice(0, 60000), path });
  toast(`Attached “${label}” to AI Studio`);
  renderContextPills();
}

function openPreview(html){
  const f = q("#preview-frame");
  if (f) f.srcdoc = html;
  q("#modal-preview").classList.remove("hidden");
}

/* ---------- OLLAMA & MODELS ---------- */
async function refreshOllamaView(){
  if (!S.env) {
    try { const er = await api("/api/ai/env"); if (er.ok) S.env = er; } catch (e) {}
  }
  await checkOllamaBadges();
  renderOllama();
}

function renderOllama(){
  const root = q("#ollama-content");
  if (!root) return;
  const hw = (S.env && S.env.hardware) || {};
  const tools = (S.env && S.env.tools) || {};
  const warns = (S.env && S.env.warnings) || [];
  const tips = (S.env && S.env.tips) || [];
  const recs = (S.env && S.env.recommendedModels) || [];
  const cfg = (S.settings && S.settings.ollama) || {};
  const activeTarget = cfg.activeTarget || "local";
  const st = activeTarget === "remote" ? (S.ollamaRemote || { reachable: false, models: [], running: [] }) : (S.ollamaLocal || { reachable: false, models: [], running: [] });

  const toolChips = Object.entries(tools).sort((a,b) => a[0].localeCompare(b[0])).map(([k, v]) =>
    `<span class="pill ${v.installed ? "ok" : ""}">${esc(k)}: ${v.installed ? "✓" : "—"}</span>`).join("");

  const warnHtml = warns.map(w => `<div class="alert">${esc(w)}</div>`).join("")
    + tips.map(t => `<div class="alert info">${esc(t)}</div>`).join("");
  const runningHtml = (st.running || []).length
    ? st.running.map(m => `<div class="model-card"><div class="row-wrap" style="justify-content:space-between"><strong>${esc(m.name)}</strong><span class="pill ok">${fmtBytes(m.size)} in RAM</span></div><div class="row-wrap"><button class="btn sm danger" data-unload="${esc(m.name)}">Unload (Free RAM)</button></div></div>`).join("")
    : `<div class="muted">No models currently loaded in memory.</div>`;

  const dp = (S.env && S.env.deviceProfile) || {};
  const matchStr = dp.matchString || (S.settings && S.settings.deviceMatch) || "";
  const matchLabel = (dp.matched && dp.matched.label) || matchStr;
  const retireSet = new Set((dp.matched && dp.matched.retireModels) || []);
  const updateProfileCmd = matchStr ? `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile ${matchStr}` : "";

  const instHtml = (st.models || []).length
    ? st.models.map(m => `<div class="model-card"><div class="row-wrap" style="justify-content:space-between"><strong>${esc(m.name)}</strong><span class="row-wrap">${retireSet.has(m.name) ? `<span class="pill warn">Older / retire</span>` : ""}<span class="pill">${fmtBytes(m.size)}</span></span></div><div class="muted">${esc([m.family, m.params, m.quant].filter(Boolean).join(" · "))}</div><div class="row-wrap"><button class="btn sm primary" data-usemodel="${esc(m.name)}">Use in AI Studio</button><button class="btn sm cyan" data-pull="${esc(m.name)}" ${st.reachable && !S.activePullJob ? "" : "disabled"}>Update</button><button class="btn sm danger" data-delmodel="${esc(m.name)}">Delete</button></div></div>`).join("")
    : `<div class="muted">${st.reachable ? "No models pulled yet on this Ollama target." : "Target is offline."}</div>`;

  const recHtml = recs.map(r => `<div class="model-card"><div class="row-wrap" style="justify-content:space-between"><strong>${esc(r.name)}</strong><span class="pill ${/best|great/i.test(r.fit) ? "ok" : "warn"}">${esc(r.fit)}</span></div><div class="muted">${esc(r.size)} · ${esc(r.role)}</div><div class="muted">${esc(r.note)}</div><div class="row-wrap"><button class="btn sm cyan" data-pull="${esc(r.name)}" ${st.reachable && !S.activePullJob ? "" : "disabled"}>Pull Model</button></div></div>`).join("");
  const ou = S.ollamaUpdate;
  const updPill = ou
    ? (ou.updateAvailable ? `<span class="pill warn">Update v${esc(ou.latestVersion)} available${ou.cachedUpdate ? " (cached)" : ""}</span>` : (ou.latestVersion ? `<span class="pill ok">Up to date (v${esc(ou.localVersion || ou.latestVersion)})</span>` : `<span class="pill">${esc(ou.error || "Check failed")}</span>`))
    : "";

  root.innerHTML = `
    <div style="grid-column:1/-1">${warnHtml}</div>
    <div class="panel">
      <div class="panel-hdr"><h3>Hardware &amp; Dev Environment</h3><span class="row-wrap">${matchStr ? `<button class="btn sm cyan" id="ol-apply-prof" title="Apply saved ${esc(matchStr)} profile">Apply ${esc(matchStr)}</button><button class="btn sm" id="ol-save-prof" title="Save current Ollama & Hermes settings to ${esc(matchStr)}.json">Save Profile</button>` : ""}<button class="btn sm" id="ol-refresh">Refresh</button></span></div>
      <div class="row-wrap" style="margin-bottom:10px">
        <span class="pill acc">${esc(hw.cpu || "Mac")}</span>
        ${matchStr ? `<span class="pill ok" title="${esc(matchLabel)}">Match: ${esc(matchStr)}</span>` : ""}
        <span class="pill">macOS ${esc(hw.osVersion || "?")}</span>
        <span class="pill">${esc(hw.cores || "?")} cores / ${esc(hw.memGB || "?")} GB RAM</span>
        <span class="pill">${esc(hw.diskFreeGB || "?")} GB disk free</span>
      </div>
      <div class="tool-grid">${toolChips}</div>
      <div style="margin-top:14px">
        <div class="muted" style="margin-bottom:4px"><strong>Quick setup &amp; update commands</strong> (click Copy, run in Terminal tab):</div>
        ${updateProfileCmd ? `<div class="cmd-copy"><span>${esc(updateProfileCmd)}</span><button class="btn sm" data-copytxt="${esc(updateProfileCmd)}">Copy</button></div>` : ""}
        <div class="cmd-copy"><span>ollama serve</span><button class="btn sm" data-copytxt="ollama serve">Copy</button></div>
        <div class="cmd-copy"><span>OLLAMA_HOST=0.0.0.0:11434 ollama serve</span><button class="btn sm" data-copytxt="OLLAMA_HOST=0.0.0.0:11434 ollama serve">Copy</button></div>
      </div>
    </div>

    <div class="panel">
      <div class="panel-hdr"><h3>Ollama Target &amp; Settings</h3>
        <span class="row-wrap">${updPill}<span class="pill ${st.reachable ? "ok" : "warn"}">${st.reachable ? `Connected v${esc(st.version || "?")}` : "Offline"}</span></span>
      </div>
      <div class="grid2">
        <div class="field"><label>Active Target</label><select class="sel" id="ol-target"><option value="local"${activeTarget==="local"?" selected":""}>Local Mac Ollama</option><option value="remote"${activeTarget==="remote"?" selected":""}>Remote Ollama (LAN / Ubuntu)</option></select></div>
        <div class="field"><label>Default Model</label><input class="inp" id="ol-defmodel" value="${esc(cfg.defaultModel || "qwen3.5:4b")}"></div>
        <div class="field"><label>Local URL</label><input class="inp" id="ol-localurl" value="${esc(cfg.localUrl || "http://127.0.0.1:11434")}"></div>
        <div class="field"><label>Remote URL (e.g. http://192.168.1.50:11434)</label><input class="inp" id="ol-remoteurl" value="${esc(cfg.remoteUrl || "")}" placeholder="http://home-lab:11434"></div>
        <div class="field"><label>Context Window (num_ctx)</label><input class="inp" type="number" id="ol-ctx" value="${esc(cfg.numCtx || 16384)}"></div>
        <div class="field"><label>CPU Threads (num_thread)</label><input class="inp" type="number" id="ol-threads" value="${esc(cfg.numThread || hw.cores || 8)}"></div>
        <div class="field"><label>Keep Alive</label><input class="inp" id="ol-keep" value="${esc(cfg.keepAlive || "5m")}"></div>
        <div class="field"><label>Temperature (0–2)</label><input class="inp" type="number" step="0.1" id="ol-temp" value="${esc(cfg.temperature ?? 0.4)}"></div>
      </div>
      <div class="row-wrap">
        <button class="btn primary" id="ol-save">Save Ollama Settings</button>
        <button class="btn" id="ol-test">Test Typed URL</button>
        <button class="btn cyan" id="ol-start">Start Local</button>
        <button class="btn danger" id="ol-stop">Stop Local</button>
        <button class="btn" id="ol-checkupd">Check Update</button>
        <button class="btn cyan" id="ol-update"${S.activeOllamaUpdate ? " disabled" : ""}>${S.activeOllamaUpdate ? "Updating…" : "Update Ollama"}</button>
      </div>
      ${st.openAiBaseUrl ? `<div class="cmd-copy" style="margin-top:10px"><span>OpenAI / Hermes endpoint: ${esc(st.openAiBaseUrl)}</span><button class="btn sm" data-copytxt="${esc(st.openAiBaseUrl)}">Copy</button></div>` : ""}
      ${st.error && !st.reachable ? `<div class="muted" style="margin-top:6px;color:var(--bad-txt,#fca5a5)">${esc(st.error)}</div>` : ""}
    </div>

    <div class="panel">
      <div class="panel-hdr"><h3>Loaded in Memory</h3></div>
      <div class="grid3">${runningHtml}</div>
      <div class="panel-hdr" style="margin-top:14px"><h3>Installed Models on ${esc(activeTarget)}</h3></div>
      <div class="grid3">${instHtml}</div>
    </div>

    <div class="panel">
      <div class="panel-hdr"><h3>Recommended Local Models (${esc(hw.cpu || "Mac")} / ${esc(hw.memGB || "?")} GB RAM)</h3>${S.activePullJob ? `<span class="pill warn">Pulling model…</span>` : ""}</div>
      <div class="row-wrap" style="margin-bottom:10px">
        <input class="inp" id="ol-pullname" placeholder="Custom model tag (e.g. qwen3.5:4b, gemma4:e4b)" style="flex:1">
        <button class="btn cyan" id="ol-pullcustom" ${st.reachable && !S.activePullJob ? "" : "disabled"}>Pull</button>
      </div>
      <div class="grid2">${recHtml}</div>
    </div>

    <div class="panel" style="grid-column:1/-1">
      <div class="panel-hdr">
        <h3>Free LLM Proxy — Free Claude Code (FCC · <code>Alishahryar1/free-claude-code</code>)</h3>
        <span class="row-wrap">
          <span class="pill ${S.fcc?.reachable ? "ok" : "warn"}">${S.fcc?.reachable ? `Connected (${S.fcc.modelCount || 0} models)` : (S.fcc?.installed ? "Installed · Offline" : "Not installed")}</span>
          <button class="btn sm" id="fcc-refresh">Refresh</button>
        </span>
      </div>
      <div class="muted" style="margin-bottom:8px">Routes Claude Code, Hermes, Codex, Antigravity &amp; Soda AI Studio to free/local/cloud providers through local <code>${esc(S.fcc?.baseUrl || "http://127.0.0.1:8082/v1")}</code>.${S.fcc?.activeModel ? ` Active: <code>${esc(S.fcc.activeModel)}</code>` : ""}${S.fcc?.fallbacks ? ` · Fallbacks: <code>${esc(S.fcc.fallbacks)}</code>` : ""}</div>
      <div class="row-wrap" style="margin-bottom:10px">
        ${Object.entries(S.fcc?.providers || {}).map(([k, ok]) => `<span class="pill ${ok ? "ok" : ""}">${esc(k)}: ${ok ? "✓" : "—"}</span>`).join("")}
      </div>
      <div class="row-wrap" style="margin-bottom:10px">
        <button class="btn primary" id="fcc-autoconfig" title="Sync saved Soda Desktop keys + Ollama fallback into ~/.fcc/.env and reload FCC">Auto-Configure Free LLMs</button>
        <button class="btn cyan" id="fcc-start">Start FCC</button>
        <button class="btn" id="fcc-studio">Use in AI Studio</button>
        <button class="btn" id="fcc-admin">Open Admin UI</button>
        <button class="btn" id="fcc-install-term">Install FCC in Terminal</button>
      </div>
      <details style="margin-bottom:10px">
        <summary class="muted" style="cursor:pointer"><strong>Quick Free API Key Setup</strong> (paste any free-tier key and click Save &amp; Auto-Configure)</summary>
        <div class="grid2" style="margin-top:8px">
          <div class="field"><label>NVIDIA NIM Key (build.nvidia.com)</label><input class="inp" type="password" id="fcc-k-nvidia" placeholder="nvapi-… (optional)"></div>
          <div class="field"><label>Groq Key (console.groq.com)</label><input class="inp" type="password" id="fcc-k-groq" placeholder="gsk_… (optional)"></div>
          <div class="field"><label>Cerebras Key (cloud.cerebras.ai)</label><input class="inp" type="password" id="fcc-k-cerebras" placeholder="csk-… (optional)"></div>
          <div class="field"><label>OpenRouter Key (openrouter.ai/keys)</label><input class="inp" type="password" id="fcc-k-openrouter" placeholder="sk-or-… (optional)"></div>
          <div class="field"><label>SambaNova Key (cloud.sambanova.ai)</label><input class="inp" type="password" id="fcc-k-sambanova" placeholder="optional"></div>
          <div class="field"><label>Mistral Key (console.mistral.ai)</label><input class="inp" type="password" id="fcc-k-mistral" placeholder="optional"></div>
        </div>
        <button class="btn sm primary" id="fcc-save-keys">Save Keys &amp; Sync to FCC</button>
      </details>
      <div class="grid2">
        <div class="cmd-copy"><span>curl -fsSL "https://raw.githubusercontent.com/Alishahryar1/free-claude-code/main/scripts/install.sh" | sh</span><button class="btn sm" data-copytxt='curl -fsSL "https://raw.githubusercontent.com/Alishahryar1/free-claude-code/main/scripts/install.sh" | sh'>Copy</button></div>
        <div class="cmd-copy"><span>fcc-claude · fcc-hermes · fcc-codex · fcc-agy</span><button class="btn sm" data-copytxt="fcc-claude">Copy</button></div>
      </div>
    </div>
  `;
}

async function saveOllamaSettings(){
  const body = {
    ollama: {
      activeTarget: q("#ol-target").value,
      defaultModel: q("#ol-defmodel").value.trim(),
      localUrl: q("#ol-localurl").value.trim(),
      remoteUrl: q("#ol-remoteurl").value.trim(),
      numCtx: parseInt(q("#ol-ctx").value, 10) || 2048,
      numThread: parseInt(q("#ol-threads").value, 10) || 2,
      keepAlive: q("#ol-keep").value.trim() || "5m",
      temperature: parseFloat(q("#ol-temp").value) || 0.4,
    }
  };
  const r = await api("/api/settings", { method: "POST", body });
  if (r.ok) {
    S.settings = r.settings;
    toast("Ollama settings saved");
    await checkOllamaBadges();
  } else toast(r.error || "Failed to save", "bad");
}

async function pullOllamaModel(name){
  const target = S.settings?.ollama?.activeTarget || "local";
  if (!name) return;
  toast(`Starting pull for ${name}…`);
  S.activePullJob = name;
  renderOllama();
  try {
    const res = await api("/api/ollama/pull", { method: "POST", body: { model: name, target } });
    if (!res.ok) throw new Error(res.error || "Pull failed");
    const done = await pollJob(res.job.id);
    toast(done.status === "done" ? done.output : (done.error || "Pull failed"), done.status === "done" ? "" : "bad");
  } catch (e) { toast(e.message, "bad"); }
  finally { S.activePullJob = null; await checkOllamaBadges(); }
}

async function probeOllamaForm(){
  const target = q("#ol-target").value;
  const typedUrl = (target === "remote" ? q("#ol-remoteurl").value : q("#ol-localurl").value).trim();
  const r = await api("/api/ollama/probe", { method: "POST", body: { target, url: typedUrl } });
  if (target === "remote") S.ollamaRemote = r;
  else S.ollamaLocal = r;
  updateBadges();
  renderOllama();
  toast(r.reachable ? `Connected to ${r.url} (${r.version || "ok"})` : (r.error || "Ollama unreachable"), r.reachable ? "" : "warn");
}

/* ---------- HERMES AGENT ---------- */
async function refreshHermesView(){
  await checkOllamaBadges();
  await checkHermesBadge();
  renderHermes();
}

function renderHermes(){
  const root = q("#hermes-content");
  if (!root) return;
  const h = S.hermes || {};
  const hc = (S.settings && S.settings.hermes) || {};
  const hw = (S.env && S.env.hardware) || {};
  const mode = hc.endpointMode || h.endpointMode || "ollama-local";
  const upd = h.update || {};
  const hu = S.hermesUpdate;
  const updBadge = hu
    ? (hu.updateAvailable ? `<span class="pill warn">Update v${esc(hu.latestVersion)} available${hu.localVersion ? ` (local v${esc(hu.localVersion)})` : ""}</span>` : (hu.latestVersion ? `<span class="pill ok">Up to date (v${esc(hu.localVersion || hu.latestVersion)})</span>` : `<span class="pill">${esc(hu.error || "Check failed")}</span>`))
    : (upd.available
      ? `<span class="pill warn">Update available (${esc(upd.behind)} commits behind)</span>`
      : (h.installed ? `<span class="pill ok">${upd.version ? esc(upd.version) : "Up to date"}</span>` : ""));
  const defMod = hc.model || h.liveConfig?.defaultModel || S.settings?.ollama?.defaultModel || "qwen3.5:4b";

  root.innerHTML = `
    <div style="grid-column:1/-1">
      ${hw.isIntel ? `<div class="alert info">Intel Mac (<code>x86_64</code>): Hermes Desktop GUI is Apple Silicon–only. Use Hermes CLI (<code>hermes update</code> / <code>Install / Repair CLI</code>) with Soda Desktop locally.</div>` : ""}
      ${!h.installed ? `<div class="alert">Hermes CLI is not installed or needs repair on this Mac. Click <strong>Install / Repair CLI</strong> below, or configure your endpoint and write <code>~/.hermes/config.yaml</code>.</div>` : ""}
    </div>

    <div class="panel">
      <div class="panel-hdr"><h3>Hermes Status</h3><span class="row-wrap"><button class="btn sm" id="hm-checkupd">Check Update</button><button class="btn sm cyan" id="hm-update"${h.installed && !S.activeHermesUpdate && !S.activeHermesInstall ? "" : " disabled"}>${S.activeHermesUpdate ? "Updating…" : "Update Hermes"}</button><button class="btn sm" id="hm-install"${!S.activeHermesInstall && !S.activeHermesUpdate ? "" : " disabled"}>${S.activeHermesInstall ? "Installing…" : "Install / Repair CLI"}</button><button class="btn sm" id="hm-refresh">Refresh</button></span></div>
      <div class="row-wrap" style="margin-bottom:10px">
        <span class="pill ${h.installed ? "ok" : "warn"}">CLI: ${h.installed ? esc(h.version || "installed") : "not installed"}</span>
        ${updBadge}
        <span class="pill ${h.configExists ? "ok" : ""}">~/.hermes/config.yaml: ${h.configExists ? (h.liveConfig?.defaultModel ? `model: ${esc(h.liveConfig.defaultModel)}` : "present") : "missing"}</span>
        <span class="pill ${h.endpointOk ? "ok" : "warn"}">Inference: ${h.endpointOk ? "ready" : "offline"}</span>
        <span class="pill ${h.gatewayReachable ? "ok" : ""}">Gateway :8642: ${h.gatewayReachable ? "running" : "stopped"}</span>
      </div>
      ${h.endpointUrl ? `<div class="cmd-copy"><span>Active endpoint: ${esc(h.endpointUrl)}</span><button class="btn sm" data-copytxt="${esc(h.endpointUrl)}">Copy</button></div>` : ""}
      ${h.endpointError && !h.endpointOk ? `<div class="muted" style="margin-top:6px;color:var(--bad-txt,#fca5a5)">${esc(h.endpointError)}</div>` : ""}
      <div style="margin-top:14px">
        <div class="muted" style="margin-bottom:4px"><strong>Update &amp; Setup Commands</strong>:</div>
        <div class="cmd-copy"><span>hermes update</span><span class="row-wrap"><button class="btn sm" data-copytxt="hermes update">Copy</button><button class="btn sm cyan" data-runterm="hermes update">Terminal</button></span></div>
        <div class="cmd-copy"><span>curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash -s -- --channel stable</span><button class="btn sm" data-copytxt="curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash -s -- --channel stable">Copy</button></div>
        <div class="cmd-copy"><span>ollama launch hermes</span><button class="btn sm" data-copytxt="ollama launch hermes">Copy</button></div>
        <div class="cmd-copy"><span>hermes setup</span><button class="btn sm" data-copytxt="hermes setup">Copy</button></div>
      </div>
    </div>

    <div class="panel">
      <div class="panel-hdr"><h3>Hermes Configuration</h3></div>
      <div class="grid2">
        <div class="field"><label>Inference Backend</label>
          <select class="sel" id="hm-mode">
            <option value="ollama-local"${mode==="ollama-local"?" selected":""}>Ollama Local (/v1)</option>
            <option value="ollama-remote"${mode==="ollama-remote"?" selected":""}>Ollama Remote / Ubuntu (/v1)</option>
            <option value="gemini"${mode==="gemini"?" selected":""}>Google AI Gemini (OpenAI-compat)</option>
            <option value="muse"${mode==="muse"?" selected":""}>Meta Muse (api.meta.ai/v1)</option>
            <option value="grok"${mode==="grok"?" selected":""}>xAI Grok (api.x.ai/v1)</option>
            <option value="openai"${mode==="openai"?" selected":""}>ChatGPT / OpenAI (api.openai.com/v1)</option>
            <option value="deepseek"${mode==="deepseek"?" selected":""}>DeepSeek (api.deepseek.com)</option>
            <option value="copilot"${mode==="copilot"?" selected":""}>Copilot (your OpenAI-compat endpoint)</option>
            <option value="fcc"${mode==="fcc"?" selected":""}>Free Claude Code (local :8082 /v1)</option>
            <option value="custom"${mode==="custom"?" selected":""}>Custom OpenAI-compat URL</option>
          </select>
        </div>
        <div class="field"><label>Model</label><input class="inp" id="hm-model" value="${esc(defMod)}" placeholder="qwen3.5:4b"></div>
        <div class="field"><label>Custom Base URL (only for Custom mode)</label><input class="inp" id="hm-customurl" value="${esc(hc.customBaseUrl || "")}" placeholder="http://192.168.1.50:11434/v1"></div>
        <div class="field"><label>Context Length</label><input class="inp" type="number" id="hm-ctx" value="${esc(hc.contextLength || 16384)}"></div>
        <div class="field"><label>Gateway URL</label><input class="inp" id="hm-gwurl" value="${esc(hc.gatewayUrl || "http://127.0.0.1:8642")}"></div>
        <div class="field"><label>Gateway API Key (${hc.hasGatewayKey ? `saved ${esc(hc.gatewayKeyHint)}` : "optional"})</label><input class="inp" type="password" id="hm-gwkey" placeholder="Leave blank to keep existing"></div>
      </div>
      <div class="row-wrap" style="margin-bottom:10px;gap:14px">
        <label class="row-wrap" style="font-size:12px;cursor:pointer"><input type="checkbox" id="hm-gwen"${hc.gatewayEnabled?" checked":""}> Enable API Gateway</label>
        <label class="row-wrap" style="font-size:12px;cursor:pointer"><input type="checkbox" id="hm-updchk"${hc.updateCheck!==false?" checked":""}> Auto-check updates</label>
        <label class="row-wrap" style="font-size:12px;cursor:pointer"><input type="checkbox" id="hm-updbak"${hc.preUpdateBackup?" checked":""}> Pre-update backup</label>
      </div>
      <div class="row-wrap">
        <button class="btn" id="hm-save">Save Settings</button>
        <button class="btn primary" id="hm-write">Save &amp; Patch ~/.hermes Config</button>
        <button class="btn cyan" id="hm-gw-start">Start Gateway</button>
        <button class="btn danger" id="hm-gw-stop">Stop Gateway</button>
      </div>
    </div>

    <div class="panel" style="grid-column:1/-1">
      <div class="panel-hdr"><h3>Quick Hermes Runner</h3><button class="btn sm cyan" id="hm-open-studio">Use Hermes Model in AI Studio</button></div>
      <div class="row-wrap" style="margin-bottom:8px">
        <input class="inp" id="hm-prompt" style="flex:1" placeholder="Ask local Hermes CLI to run a task (requires hermes CLI installed)…">
        <button class="btn primary" id="hm-run"${h.installed && !S.activeHermesJob ? "" : " disabled"}>${S.activeHermesJob ? "Running…" : "Run"}</button>
      </div>
      <pre class="term-out" style="max-height:260px">${esc(S.hermesOutput || "Ready. Run a Hermes CLI prompt, check updates, or click Update Hermes above.")}</pre>
    </div>
  `;
}

async function saveHermesConfig(writeFiles){
  const body = {
    endpointMode: q("#hm-mode").value,
    model: q("#hm-model").value.trim() || S.settings?.ollama?.defaultModel || "qwen3.5:4b",
    customBaseUrl: q("#hm-customurl").value.trim(),
    contextLength: parseInt(q("#hm-ctx").value, 10) || 16384,
    gatewayUrl: q("#hm-gwurl").value.trim() || "http://127.0.0.1:8642",
    gatewayEnabled: q("#hm-gwen").checked,
    updateCheck: q("#hm-updchk").checked,
    preUpdateBackup: q("#hm-updbak").checked,
    writeFiles: !!writeFiles,
  };
  const gk = q("#hm-gwkey").value.trim();
  if (gk) body.gatewayKey = gk;
  const r = await api("/api/hermes/configure", { method: "POST", body });
  if (r.ok) {
    S.settings = r.settings;
    S.hermes = r.hermes;
    toast(r.message || "Hermes updated");
    await checkHermesBadge();
  } else toast(r.error || "Failed", "bad");
}

async function checkHermesUpdate(){
  try {
    const r = await api("/api/hermes/update-check");
    if (r.ok) {
      S.hermesUpdate = r;
      renderHermes();
      toast(r.updateAvailable ? `Hermes v${r.latestVersion} available (local ${r.localVersion ? "v"+r.localVersion : "not installed"})` : `Hermes v${r.localVersion || "?"} is up to date`);
    }
  } catch (e) { toast("Hermes update check failed: " + e.message, "bad"); }
}

async function runHermesInstall(){
  if (S.activeHermesInstall) return;
  S.activeHermesInstall = true;
  S.hermesOutput += "\n$ install.sh --channel stable --non-interactive --no-gateway-service\n";
  renderHermes();
  try {
    const res = await api("/api/hermes/install", { method: "POST" });
    if (!res.ok) throw new Error(res.error || "Failed to start Hermes installer");
    const done = await pollJob(res.job.id);
    S.hermesOutput += (done.output || done.error || "(done)") + "\n";
    toast(done.status === "done" ? "Hermes CLI installed/repaired" : (done.error || "Hermes install failed"), done.status === "done" ? "" : "bad");
  } catch (e) {
    S.hermesOutput += `[error: ${e.message}]\n`;
    toast(e.message, "bad");
  } finally {
    S.activeHermesInstall = false;
    await checkHermesBadge();
  }
}

async function runHermesUpdate(){
  if (S.activeHermesUpdate) return;
  S.activeHermesUpdate = true;
  S.hermesOutput += "\n$ hermes update\n";
  renderHermes();
  try {
    const res = await api("/api/hermes/update", { method: "POST" });
    if (!res.ok) throw new Error(res.error || "Failed to start hermes update");
    const done = await pollJob(res.job.id);
    S.hermesOutput += (done.output || done.error || "(done)") + "\n";
    toast(done.status === "done" ? "Hermes updated" : (done.error || "Hermes update failed"), done.status === "done" ? "" : "bad");
  } catch (e) {
    S.hermesOutput += `[error: ${e.message}]\n`;
    toast(e.message, "bad");
  } finally {
    S.activeHermesUpdate = false;
    await checkHermesBadge();
  }
}

async function checkOllamaUpdate(){
  try {
    const r = await api("/api/ollama/update-check");
    if (r.ok) {
      S.ollamaUpdate = r;
      renderOllama();
      toast(r.updateAvailable ? `Ollama v${r.latestVersion} available (local v${r.localVersion})` : `Ollama v${r.localVersion || "?"} is up to date`);
    }
  } catch (e) { toast("Update check failed: " + e.message, "bad"); }
}

async function runOllamaUpdate(){
  if (S.activeOllamaUpdate) return;
  S.activeOllamaUpdate = true;
  renderOllama();
  toast("Checking/updating Ollama…");
  try {
    const res = await api("/api/ollama/update", { method: "POST" });
    if (!res.ok) throw new Error(res.error || "Failed to start Ollama update");
    const done = await pollJob(res.job.id);
    toast(done.status === "done" ? (done.output?.trim().slice(0, 120) || "Ollama update complete") : (done.error || "Ollama update failed"), done.status === "done" ? "" : "warn");
  } catch (e) { toast(e.message, "bad"); }
  finally { S.activeOllamaUpdate = false; await refreshOllamaView(); }
}

async function runHermesPrompt(){
  const prompt = (q("#hm-prompt").value || "").trim();
  if (!prompt || S.activeHermesJob) return;
  q("#hm-prompt").value = "";
  S.activeHermesJob = "pending";
  S.hermesOutput += `\n> ${prompt}\n`;
  renderHermes();
  try {
    const res = await api("/api/hermes/run", { method: "POST", body: { prompt, cwd: S.termCwd } });
    if (!res.ok) throw new Error(res.error || "Failed to start Hermes");
    S.activeHermesJob = res.job.id;
    const done = await pollJob(res.job.id);
    S.hermesOutput += (done.output || done.error || "(done)") + "\n";
  } catch (e) { S.hermesOutput += `[error: ${e.message}]\n`; }
  finally { S.activeHermesJob = null; renderHermes(); }
}

/* ---------- AI SKILLS ---------- */
async function loadSkillsBadge(){
  try {
    const r = await api("/api/skills/list?limit=20");
    if (r.ok) {
      S.skillsTotal = r.total || 0;
      S.skillsByTool = r.byTool || {};
      const sb = q("#badge-skills");
      if (sb) { sb.textContent = String(S.skillsTotal); sb.className = "badge " + (S.skillsTotal ? "ok" : ""); }
    }
  } catch (e) {}
}

let skillSearchTimer = null;
async function loadSkills(force){
  const params = new URLSearchParams();
  if (force) params.set("refresh", "1");
  if (S.skillQuery) params.set("q", S.skillQuery);
  if (S.skillTool && S.skillTool !== "all") params.set("tool", S.skillTool);
  params.set("limit", "150");
  try {
    const r = await api("/api/skills/list?" + params.toString());
    if (r.ok) {
      S.skills = r.skills || [];
      S.skillsTotal = r.total || 0;
      S.skillsMatched = r.matched || 0;
      S.skillsByTool = r.byTool || {};
      const sb = q("#badge-skills");
      if (sb) { sb.textContent = String(S.skillsTotal); sb.className = "badge " + (S.skillsTotal ? "ok" : ""); }
      renderSkills();
    }
  } catch (e) { toast("Failed to load skills: " + e.message, "bad"); }
}

function renderSkills(){
  const cnt = q("#skills-count");
  if (cnt) cnt.textContent = S.skillsMatched !== S.skillsTotal ? `(${S.skillsMatched} / ${S.skillsTotal})` : `(${S.skillsTotal})`;
  const toolsEl = q("#skills-tools");
  if (toolsEl) {
    const labels = { all: "All", universal: "Universal", claude: "Claude", hermes: "Hermes", codex: "Codex", antigravity: "Antigravity" };
    const entries = [["all", S.skillsTotal], ...Object.entries(S.skillsByTool).filter(([, n]) => n > 0)];
    toolsEl.innerHTML = entries.map(([t, n]) => `<button class="filter${S.skillTool===t?" on":""}" data-sktool="${esc(t)}" style="padding:3px 9px;font-size:11.5px">${esc(labels[t] || t)}<span>${n}</span></button>`).join("");
  }
  const listEl = q("#skills-list");
  if (listEl) {
    let rows = S.skills.map(sk => `<button class="list-item${S.activeSkill && S.activeSkill.path === sk.path ? " on" : ""}" data-skpath="${esc(sk.path)}">
      <span class="t">${esc(sk.name)}</span>
      <span class="s">${esc((sk.tools || []).join(" · "))}${sk.description ? " — " + esc(sk.description.slice(0, 72)) : ""}</span>
    </button>`).join("");
    if (S.skillsMatched > S.skills.length) {
      rows += `<div class="muted" style="padding:8px 10px;font-size:11.5px">Showing first ${S.skills.length} of ${S.skillsMatched} matching skills — type to narrow results.</div>`;
    }
    listEl.innerHTML = rows || `<div class="muted" style="padding:12px">No skills found. Add a pack above (e.g. <code>mukul975/Anthropic-Cybersecurity-Skills</code>).</div>`;
  }
  const titleEl = q("#skill-title");
  const prevEl = q("#skill-preview");
  const btnAtt = q("#skill-attach");
  const btnCp = q("#skill-copypath");
  const btnInst = q("#skills-install");
  const btnUpd = q("#skills-update");
  if (btnInst) btnInst.disabled = S.activeSkillJob;
  if (btnUpd) btnUpd.disabled = S.activeSkillJob;
  if (!S.activeSkill) {
    if (titleEl) titleEl.textContent = "Select a skill";
    if (prevEl) prevEl.innerHTML = `<div class="muted">Indexes installed <code>SKILL.md</code> files across <code>~/.agents/skills</code>, <code>~/.claude/skills</code>, <code>~/.hermes/skills</code>, <code>~/.codex/skills</code>, and <code>~/.gemini/antigravity/skills</code>. Click any skill to inspect it or attach it to <strong>AI Studio</strong>.</div>`;
    if (btnAtt) btnAtt.disabled = true;
    if (btnCp) btnCp.disabled = true;
    return;
  }
  if (titleEl) titleEl.textContent = S.activeSkill.name || S.activeSkill.path;
  if (btnAtt) btnAtt.disabled = false;
  if (btnCp) btnCp.disabled = false;
  if (prevEl) prevEl.innerHTML = renderMarkdown(S.activeSkill.content || "");
}

async function openSkill(path){
  const r = await api("/api/skills/read?path=" + encodeURIComponent(path));
  if (!r.ok) { toast(r.error || "Could not read skill", "warn"); return; }
  const meta = S.skills.find(x => x.path === path);
  S.activeSkill = { path: r.path, name: meta?.name || r.path.split("/").slice(-2, -1)[0], content: r.content };
  renderSkills();
}

async function installSkillPack(){
  const inp = q("#skills-pkg");
  const pkg = (inp?.value || "").trim();
  if (!pkg || S.activeSkillJob) return;
  S.activeSkillJob = true;
  renderSkills();
  toast(`Installing skill pack ${pkg}…`);
  try {
    const res = await api("/api/skills/install", { method: "POST", body: { package: pkg } });
    if (!res.ok) throw new Error(res.error || "Install failed");
    const done = await pollJob(res.job.id);
    if (done.status === "done") {
      if (inp) inp.value = "";
      toast(`Installed ${pkg}`);
      await loadSkills(true);
    } else {
      toast(done.error || "Skill install failed", "bad");
    }
  } catch (e) { toast(e.message, "bad"); }
  finally { S.activeSkillJob = false; renderSkills(); }
}

async function updateAllSkills(){
  if (S.activeSkillJob) return;
  S.activeSkillJob = true;
  renderSkills();
  toast("Updating installed skill packs…");
  try {
    const res = await api("/api/skills/update", { method: "POST" });
    if (!res.ok) throw new Error(res.error || "Update failed");
    const done = await pollJob(res.job.id);
    toast(done.status === "done" ? "Skills updated" : (done.error || "Skills update failed"), done.status === "done" ? "" : "warn");
    await loadSkills(true);
  } catch (e) { toast(e.message, "bad"); }
  finally { S.activeSkillJob = false; renderSkills(); }
}

/* ---------- CLAUDE NOTES ---------- */
async function loadNotes(force){
  const params = new URLSearchParams();
  if (force) params.set("refresh", "1");
  if (S.noteQuery) params.set("q", S.noteQuery);
  if (S.noteCat && S.noteCat !== "all") params.set("category", S.noteCat);
  try {
    const r = await api("/api/notes/list?" + params.toString());
    if (r.ok) {
      S.notes = r.notes || [];
      S.notesCats = r.categories || {};
      renderNotes();
    }
  } catch (e) { toast("Failed to load notes: " + e.message, "bad"); }
}

function renderNotes(){
  const catsEl = q("#notes-cats");
  if (catsEl) {
    const entries = [["all", Object.values(S.notesCats).reduce((a,b)=>a+b,0)], ...Object.entries(S.notesCats).sort((a,b)=>b[1]-a[1])];
    catsEl.innerHTML = entries.map(([c, n]) => `<button class="filter${S.noteCat===c?" on":""}" data-ncat="${esc(c)}" style="padding:3px 9px;font-size:11.5px">${esc(c === "all" ? "All" : c)}<span>${n}</span></button>`).join("");
  }
  const listEl = q("#notes-list");
  if (listEl) {
    listEl.innerHTML = S.notes.length
      ? S.notes.map(n => `<button class="list-item${S.activeNote && S.activeNote.path === n.path ? " on" : ""}" data-npath="${esc(n.path)}" data-ncloud="${n.cloudOnly ? 1 : 0}">
          <span class="t">${n.cloudOnly ? "☁ " : ""}${esc(n.name)}</span>
          <span class="s">${esc(n.category)} · ${fmtBytes(n.size)} · ${fmtTime(n.mtime)}</span>
        </button>`).join("")
      : `<div class="muted" style="padding:12px">No notes match.</div>`;
  }
  const titleEl = q("#note-title");
  const prevEl = q("#note-preview");
  const editEl = q("#note-editor");
  const btnSave = q("#note-save");
  const btnAtt = q("#note-attach");
  const btnMode = q("#note-mode");
  if (!S.activeNote) {
    if (titleEl) titleEl.textContent = "Select a Claude note or create a new one";
    if (prevEl) { prevEl.style.display = "block"; prevEl.innerHTML = `<div class="muted">Indexed from <code>~/Documents/Claude/</code>. Files marked ☁ are stored in iCloud only — download them in Finder to view locally.</div>`; }
    if (editEl) editEl.style.display = "none";
    if (btnSave) btnSave.disabled = true;
    if (btnAtt) btnAtt.disabled = true;
    if (btnMode) btnMode.disabled = true;
    return;
  }
  if (titleEl) titleEl.textContent = S.activeNote.path;
  if (btnSave) btnSave.disabled = false;
  if (btnAtt) btnAtt.disabled = false;
  if (btnMode) { btnMode.disabled = false; btnMode.textContent = S.noteMode === "edit" ? "Preview" : "Edit"; }
  if (S.noteMode === "edit") {
    prevEl.style.display = "none";
    editEl.style.display = "block";
    editEl.value = S.activeNote.content;
  } else {
    editEl.style.display = "none";
    prevEl.style.display = "block";
    prevEl.innerHTML = renderMarkdown(S.activeNote.content);
  }
}

async function openNote(path, isCloud){
  if (isCloud) { toast("This file is evicted to iCloud — download it in Finder first.", "warn"); return; }
  const r = await api("/api/notes/read?path=" + encodeURIComponent(path));
  if (!r.ok) { toast(r.error || "Could not read note", "warn"); return; }
  S.activeNote = { path: r.path, content: r.content };
  S.noteMode = /\.md$/i.test(r.path) ? "preview" : "edit";
  renderNotes();
}

async function saveActiveNote(){
  if (!S.activeNote) return;
  const content = S.noteMode === "edit" ? q("#note-editor").value : S.activeNote.content;
  const r = await api("/api/notes/save", { method: "POST", body: { path: S.activeNote.path, content } });
  if (r.ok) { S.activeNote.content = content; toast("Note saved"); loadNotes(true); }
  else toast(r.error || "Save failed", "bad");
}

async function createNewNote(){
  const name = prompt("New note filename (saved in ~/Documents/Claude/AI-Dev-OS-Notes/):", "ai-notes.md");
  if (!name) return;
  const r = await api("/api/notes/save", { method: "POST", body: { name, content: "# " + name.replace(/\.md$/i, "") + "\n\n" } });
  if (r.ok) {
    S.activeNote = { path: r.path, content: "# " + name.replace(/\.md$/i, "") + "\n\n" };
    S.noteMode = "edit";
    await loadNotes(true);
    toast("Created note");
  } else toast(r.error || "Create failed", "bad");
}

/* ---------- LOCAL FILES ---------- */
async function loadFiles(path){
  const url = "/api/files/list" + (path ? "?path=" + encodeURIComponent(path) : "");
  const r = await api(url);
  if (!r.ok) { toast(r.error || "Cannot open folder", "warn"); return; }
  S.fileData = r;
  S.filePath = r.path;
  renderFiles();
}

function renderFiles(){
  const d = S.fileData;
  if (!d) return;
  q("#file-cwd").value = d.path;
  const bm = q("#file-bookmarks");
  bm.innerHTML = (d.bookmarks || []).map(b => `<button class="btn sm" data-bmark="${esc(b.path)}">${esc(b.label)}</button>`).join("");
  const gitEl = q("#file-git");
  if (d.git && d.git.isRepo) {
    gitEl.className = "pill ok";
    gitEl.textContent = "git: " + d.git.branch;
    gitEl.title = (d.git.status || "") + "\n" + (d.git.log || "");
  } else {
    gitEl.className = "pill";
    gitEl.textContent = "not a git repo";
  }
  const list = q("#file-list");
  let rows = "";
  if (d.parent) rows += `<button class="list-item" data-fdir="${esc(d.parent)}"><span class="t">↩ ..</span><span class="s">Parent folder</span></button>`;
  rows += (d.items || []).map(it => `<button class="list-item${S.activeFile && S.activeFile.path === it.path ? " on" : ""}" ${it.isDir ? `data-fdir="${esc(it.path)}"` : `data-fread="${esc(it.path)}" data-fcloud="${it.cloudOnly ? 1 : 0}"`}>
    <span class="t">${it.isDir ? "📁 " : (it.cloudOnly ? "☁ " : "📄 ")}${esc(it.name)}</span>
    <span class="s">${it.isDir ? "Folder" : fmtBytes(it.size)} · ${fmtTime(it.mtime)}</span>
  </button>`).join("");
  list.innerHTML = rows || `<div class="muted" style="padding:10px">Empty folder.</div>`;

  const ed = q("#file-editor");
  const title = q("#file-title");
  if (S.activeFile) {
    title.textContent = S.activeFile.path;
    ed.value = S.activeFile.content;
    ed.disabled = false;
    q("#file-save").disabled = false;
    q("#file-attach").disabled = false;
    q("#file-reveal").disabled = false;
    const isHtml = /\.html?$/i.test(S.activeFile.path);
    q("#file-preview").style.display = isHtml ? "inline-flex" : "none";
  } else {
    title.textContent = "Select a file to inspect or edit";
    ed.value = "";
    ed.disabled = true;
    q("#file-save").disabled = true;
    q("#file-attach").disabled = true;
    q("#file-reveal").disabled = true;
    q("#file-preview").style.display = "none";
  }
}

async function openFile(path, isCloud){
  if (isCloud) { toast("File is in iCloud only — download it in Finder first.", "warn"); return; }
  const r = await api("/api/files/read?path=" + encodeURIComponent(path));
  if (!r.ok) { toast(r.error || "Cannot read file", "warn"); return; }
  S.activeFile = { path: r.path, content: r.content };
  renderFiles();
}

async function saveActiveFile(){
  if (!S.activeFile) return;
  const content = q("#file-editor").value;
  const r = await api("/api/files/write", { method: "POST", body: { path: S.activeFile.path, content } });
  if (r.ok) { S.activeFile.content = content; toast(r.message || "File saved"); }
  else toast(r.error || "Save failed", "bad");
}

/* ---------- TERMINAL ---------- */
function renderTerminal(){
  const cwdEl = q("#term-cwd");
  if (cwdEl && !cwdEl.value) cwdEl.value = S.termCwd || "";
  const out = q("#term-out");
  if (out) { out.textContent = S.termLog; out.scrollTop = out.scrollHeight; }
  const stopBtn = q("#term-stop");
  if (stopBtn) stopBtn.style.display = S.activeShellJob ? "inline-flex" : "none";
}

async function runShell(cmd){
  cmd = (cmd || "").trim();
  if (!cmd || S.activeShellJob) return;
  const cwd = (q("#term-cwd").value || S.termCwd || "").trim();
  S.termCwd = cwd;
  S.termHist.push(cmd);
  S.termHistIdx = S.termHist.length;
  S.termLog += `\n$ ${cmd}\n`;
  renderTerminal();

  try {
    const res = await api("/api/shell/exec", { method: "POST", body: { command: cmd, cwd } });
    if (!res.ok) throw new Error(res.error || "Failed to start command");
    S.activeShellJob = res.job.id;
    renderTerminal();
    const done = await pollJob(res.job.id);
    if (done.status === "done") {
      S.termLog += (done.output || "(no output)\n");
      if (!S.termLog.endsWith("\n")) S.termLog += "\n";
      S.termLog += `[exit ${done.exitCode}${done.timedOut ? " TIMED OUT" : ""} · ${(done.durationMs/1000).toFixed(2)}s]\n`;
    } else {
      S.termLog += `[${done.status}: ${done.error || ""}]\n`;
    }
  } catch (e) {
    S.termLog += `[error: ${e.message}]\n`;
  } finally {
    S.activeShellJob = null;
    renderTerminal();
  }
}

/* ---------- SETTINGS MODAL ---------- */
async function openSettings(){
  if (!S.settings) {
    const r = await api("/api/settings");
    if (r.ok) S.settings = r.settings;
  }
  const s = S.settings || { ollama: {}, gemini: {}, workspace: { roots: [] } };
  q("#set-gkey").value = "";
  q("#set-gkey-status").textContent = s.gemini.hasKey ? `Saved (${s.gemini.keyHint})` : "No key saved yet";
  q("#set-gmodel").value = s.gemini.model || "gemini-3.5-flash-lite";
  q("#set-gtemp").value = s.gemini.temperature ?? 0.4;
  q("#set-mkey").value = "";
  q("#set-mkey-status").textContent = s.muse?.hasKey ? `Saved (${s.muse.keyHint})` : "No key saved yet";
  q("#set-murl").value = s.muse?.baseUrl || "https://api.meta.ai/v1";
  q("#set-mmodel").value = s.muse?.model || "muse-spark-1.3";
  q("#set-xkey").value = "";
  q("#set-xkey-status").textContent = s.grok?.hasKey ? `Saved (${s.grok.keyHint})` : "No key saved yet";
  q("#set-xurl").value = s.grok?.baseUrl || "https://api.x.ai/v1";
  q("#set-xmodel").value = s.grok?.model || "grok-4.7";
  for (const [p, c] of EXTRA_PROVS) {
    const pi = provInfo(p), sp = s[p] || {};
    if (!q(`#set-${c}key`)) continue;
    q(`#set-${c}key`).value = "";
    q(`#set-${c}key-status`).textContent = sp.hasKey ? `Saved (${sp.keyHint})` : (pi.keyOptional ? "Optional — no key saved" : "No key saved yet");
    q(`#set-${c}url`).value = sp.baseUrl || pi.url;
    q(`#set-${c}model`).value = sp.model || pi.model;
  }
  q("#set-sysprompt").value = s.gemini.systemPrompt || "";
  q("#set-fullaccess").checked = !!s.workspace.allowFullMachine;
  q("#set-roots").value = (s.workspace.roots || []).join("\n");
  q("#set-cfgpath").textContent = s.configPath || "";
  q("#modal-settings").classList.remove("hidden");
}

async function saveSettings(){
  const roots = q("#set-roots").value.split("\n").map(x => x.trim()).filter(Boolean);
  const body = {
    gemini: {
      model: q("#set-gmodel").value.trim() || "gemini-3.5-flash-lite",
      temperature: parseFloat(q("#set-gtemp").value) || 0.4,
      systemPrompt: q("#set-sysprompt").value,
    },
    muse: {
      baseUrl: q("#set-murl").value.trim() || "https://api.meta.ai/v1",
      model: q("#set-mmodel").value.trim() || "muse-spark-1.3",
    },
    grok: {
      baseUrl: q("#set-xurl").value.trim() || "https://api.x.ai/v1",
      model: q("#set-xmodel").value.trim() || "grok-4.7",
    },
    workspace: {
      allowFullMachine: q("#set-fullaccess").checked,
      roots,
    }
  };
  const k = q("#set-gkey").value.trim();
  if (k) body.gemini.apiKey = k;
  const mk = q("#set-mkey").value.trim();
  if (mk) body.muse.apiKey = mk;
  const xk = q("#set-xkey").value.trim();
  if (xk) body.grok.apiKey = xk;
  for (const [p, c] of EXTRA_PROVS) {
    if (!q(`#set-${c}url`)) continue;
    const pi = provInfo(p);
    const ent = {};
    const u = q(`#set-${c}url`).value.trim() || pi.url;
    const mo = q(`#set-${c}model`).value.trim() || pi.model;
    if (u) ent.baseUrl = u;
    if (mo) ent.model = mo;
    const kk = q(`#set-${c}key`).value.trim();
    if (kk) ent.apiKey = kk;
    body[p] = ent;
  }
  const r = await api("/api/settings", { method: "POST", body });
  if (r.ok) {
    S.settings = r.settings;
    toast("Settings saved");
    updateBadges();
    q("#modal-settings").classList.add("hidden");
    if (r.settings.gemini.hasKey) loadGeminiModels(true);
    if (r.settings.muse?.hasKey) loadOpenAICompatModels("muse", true);
    if (r.settings.grok?.hasKey) loadOpenAICompatModels("grok", true);
    for (const [p] of EXTRA_PROVS) if (provReady(p)) loadOpenAICompatModels(p, true);
    if (S.tab === "studio") renderStudioSelectors();
  } else toast(r.error || "Save failed", "bad");
}

/* ---------- wire events ---------- */
function bindEvents(){
  q("#navtabs")?.addEventListener("click", e => {
    const b = e.target.closest(".navtab"); if (b) setTab(b.dataset.tab);
  });
  q("#ai-sb-chips")?.addEventListener("click", e => {
    const b = e.target.closest("[data-sb]"); if (!b) return;
    const id = b.dataset.sb;
    if (id === "claude") {
      const a = findLocalAppByRe(/^claude$/i);
      if (a && window.SD_ACT) return window.SD_ACT("launch", a);
      return toast("Claude.app not found", "warn");
    }
    if (id === "grok") {
      const a = findLocalAppByRe(/\bgrok\b/i);
      if (a && window.SD_ACT) return window.SD_ACT("launch", a);
      S.provider = "grok"; S.model = S.settings?.grok?.model || "grok-4.7";
      return setTab("studio");
    }
    if (id === "muse") {
      const a = findLocalAppByRe(/\bmuse\b/i);
      if (a && window.SD_ACT) return window.SD_ACT("launch", a);
      if (S.settings?.muse?.hasKey) { S.provider = "muse"; S.model = S.settings?.muse?.model || "muse-spark-1.3"; return setTab("studio"); }
      return openSettings();
    }
    if (id === "quick") {
      const a = findLocalAppByRe(/amazon quick|aws quick|^quick$/i);
      if (a && window.SD_ACT) return window.SD_ACT("launch", a);
      return toast("Quick app isn't installed locally yet — share its app name or URL if you'd like it linked here", "warn");
    }
    if (id === "gemini") {
      if (S.settings?.gemini?.hasKey) { S.provider = "gemini"; S.model = S.settings?.gemini?.model || "gemini-3.5-flash-lite"; return setTab("studio"); }
      return openSettings();
    }
    if (provInfo(id)) {
      const a = findLocalAppByRe(EXTRA_APP_RE[id]);
      if (a && window.SD_ACT) return window.SD_ACT("launch", a);
      if (provReady(id)) { S.provider = id; S.model = S.settings?.[id]?.model || provInfo(id).model; return setTab("studio"); }
      api("/api/ai/open-web", { method: "POST", body: { site: id } })
        .then(r => toast(r.message || r.error || "Opening\u2026", r.ok ? "" : "warn"))
        .catch(e => toast("Could not open web page: " + e.message, "bad"));
      return;
    }
    if (id === "ollama") return setTab("ollama");
    if (id === "hermes") return setTab("hermes");
  });
  q("#btn-settings")?.addEventListener("click", openSettings);
  q("#set-close")?.addEventListener("click", () => q("#modal-settings").classList.add("hidden"));
  q("#set-save")?.addEventListener("click", saveSettings);
  q("#set-clear-key")?.addEventListener("click", async () => {
    const r = await api("/api/settings", { method: "POST", body: { gemini: { clearKey: true } } });
    if (r.ok) { S.settings = r.settings; q("#set-gkey-status").textContent = "Cleared"; toast("Gemini API key cleared"); updateBadges(); }
  });
  q("#set-test-gemini")?.addEventListener("click", () => loadGeminiModels(false));
  q("#set-clear-mkey")?.addEventListener("click", async () => {
    const r = await api("/api/settings", { method: "POST", body: { muse: { clearKey: true } } });
    if (r.ok) { S.settings = r.settings; q("#set-mkey-status").textContent = "Cleared"; toast("Muse API key cleared"); updateBadges(); }
  });
  q("#set-test-muse")?.addEventListener("click", () => loadOpenAICompatModels("muse", false));
  q("#set-clear-xkey")?.addEventListener("click", async () => {
    const r = await api("/api/settings", { method: "POST", body: { grok: { clearKey: true } } });
    if (r.ok) { S.settings = r.settings; q("#set-xkey-status").textContent = "Cleared"; toast("Grok API key cleared"); updateBadges(); }
  });
  q("#set-test-grok")?.addEventListener("click", () => loadOpenAICompatModels("grok", false));
  for (const [p, c] of EXTRA_PROVS) {
    q(`#set-clear-${c}key`)?.addEventListener("click", async () => {
      const r = await api("/api/settings", { method: "POST", body: { [p]: { clearKey: true } } });
      if (r.ok) { S.settings = r.settings; q(`#set-${c}key-status`).textContent = "Cleared"; toast(`${provInfo(p).short} API key cleared`); updateBadges(); }
    });
    q(`#set-test-${p}`)?.addEventListener("click", () => loadOpenAICompatModels(p, false));
  }
  q("#prev-close")?.addEventListener("click", () => { q("#modal-preview").classList.add("hidden"); q("#preview-frame").srcdoc = ""; });
  q("#modal-preview")?.addEventListener("click", e => { if (e.target.id === "modal-preview") { q("#modal-preview").classList.add("hidden"); q("#preview-frame").srcdoc = ""; } });
  q("#modal-settings")?.addEventListener("click", e => { if (e.target.id === "modal-settings") q("#modal-settings").classList.add("hidden"); });

  // Studio
  q("#st-provider")?.addEventListener("change", e => {
    S.provider = e.target.value;
    if (S.provider === "gemini") S.model = S.settings?.gemini?.model || "gemini-3.5-flash-lite";
    else if (S.provider === "muse") S.model = S.settings?.muse?.model || "muse-spark-1.3";
    else if (S.provider === "grok") S.model = S.settings?.grok?.model || "grok-4.7";
    else if (provInfo(S.provider)) S.model = S.settings?.[S.provider]?.model || provInfo(S.provider).model;
    else S.model = (S.provider === "ollama-remote" ? S.ollamaRemote : S.ollamaLocal)?.models?.[0]?.name || S.settings?.ollama?.defaultModel || "qwen3.5:4b";
    renderStudioSelectors();
  });
  q("#st-model")?.addEventListener("change", e => { S.model = e.target.value; });
  q("#st-devtools")?.addEventListener("change", e => { S.devTools = e.target.checked; });
  q("#st-send")?.addEventListener("click", () => sendChat());
  q("#st-clear")?.addEventListener("click", () => { S.chat = []; renderChat(); });
  q("#st-attach-skill")?.addEventListener("click", () => setTab("skills"));
  q("#st-attach-note")?.addEventListener("click", () => setTab("notes"));
  q("#st-attach-file")?.addEventListener("click", () => setTab("files"));
  q("#st-prompt")?.addEventListener("keydown", e => {
    if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); sendChat(); }
  });
  q("#st-ctx")?.addEventListener("click", e => {
    const b = e.target.closest("[data-rmctx]");
    if (b) { S.context.splice(Number(b.dataset.rmctx), 1); renderContextPills(); }
  });
  q("#st-log")?.addEventListener("click", async e => {
    const st = e.target.closest("[data-starter]"); if (st) return sendChat(st.dataset.starter);
    if (e.target.id === "st-stop-job" && S.activeChatJob && S.activeChatJob !== "pending") {
      await api("/api/jobs/" + S.activeChatJob + "/kill", { method: "POST" });
      return;
    }
    const cp = e.target.closest("[data-copy]");
    if (cp && S.codeBlocks[cp.dataset.copy]) {
      navigator.clipboard?.writeText(S.codeBlocks[cp.dataset.copy].code).then(() => toast("Copied"));
    }
    const pv = e.target.closest("[data-prev]");
    if (pv && S.codeBlocks[pv.dataset.prev]) openPreview(S.codeBlocks[pv.dataset.prev].code);
    const ap = e.target.closest("[data-apply]");
    if (ap && S.codeBlocks[ap.dataset.apply]) {
      const blk = S.codeBlocks[ap.dataset.apply];
      if (!confirm(`Write file to:\n${blk.path}?`)) return;
      const r = await api("/api/files/write", { method: "POST", body: { path: blk.path, content: blk.code } });
      toast(r.ok ? r.message : (r.error || "Write failed"), r.ok ? "" : "bad");
    }
    const rs = e.target.closest("[data-runsh]");
    if (rs && S.codeBlocks[rs.dataset.runsh]) {
      const blk = S.codeBlocks[rs.dataset.runsh];
      setTab("terminal");
      q("#term-cmd").value = blk.code;
      runShell(blk.code);
    }
  });

  // Ollama view delegation
  q("#ollama-content")?.addEventListener("click", async e => {
    if (e.target.id === "ol-refresh") { checkFccStatus(); return refreshOllamaView(); }
    if (e.target.id === "fcc-refresh") return checkFccStatus();
    if (e.target.id === "fcc-autoconfig" || e.target.id === "fcc-save-keys") {
      const keys = {};
      const map = { nvidia_nim: "#fcc-k-nvidia", groq: "#fcc-k-groq", cerebras: "#fcc-k-cerebras", openrouter: "#fcc-k-openrouter", sambanova: "#fcc-k-sambanova", mistral: "#fcc-k-mistral" };
      for (const [k, sel] of Object.entries(map)) {
        const v = (q(sel)?.value || "").trim();
        if (v) keys[k] = v;
      }
      const r = await api("/api/fcc/autoconfig", { method: "POST", body: { keys } });
      toast(r.message || "FCC auto-configured", r.ok ? "" : "bad");
      setTimeout(checkFccStatus, 2200);
      return;
    }
    if (e.target.id === "fcc-start") {
      const r = await api("/api/fcc/start", { method: "POST" });
      toast(r.message || "Done", r.ok ? "" : "warn");
      setTimeout(checkFccStatus, 1800);
      return;
    }
    if (e.target.id === "fcc-studio") {
      S.provider = "fcc";
      S.model = S.fccModels?.[0]?.id || S.settings?.fcc?.model || "nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b";
      return setTab("studio");
    }
    if (e.target.id === "fcc-admin") {
      const r = await api("/api/open-url", { method: "POST", body: { provider: "fcc" } });
      if (!r.ok) toast(r.error || "Could not open Admin UI", "warn");
      return;
    }
    if (e.target.id === "fcc-install-term") {
      const cmd = 'curl -fsSL "https://raw.githubusercontent.com/Alishahryar1/free-claude-code/main/scripts/install.sh" | sh';
      setTab("terminal");
      q("#term-cmd").value = cmd;
      return runShell(cmd);
    }
    if (e.target.id === "ol-test") return probeOllamaForm();
    if (e.target.id === "ol-save") return saveOllamaSettings();
    if (e.target.id === "ol-start") {
      const r = await api("/api/ollama/start", { method: "POST" });
      toast(r.message || "Done", r.ok ? "" : "warn");
      setTimeout(refreshOllamaView, 1500);
      return;
    }
    if (e.target.id === "ol-stop") {
      const r = await api("/api/ollama/stop", { method: "POST" });
      toast(r.message || "Stopped", r.ok ? "" : "warn");
      setTimeout(refreshOllamaView, 800);
      return;
    }
    if (e.target.id === "ol-checkupd") return checkOllamaUpdate();
    if (e.target.id === "ol-update") return runOllamaUpdate();
    if (e.target.id === "ol-apply-prof") {
      const m = S.env?.deviceProfile?.matchString || "";
      const r = await api("/api/device/apply-profile", { method: "POST", body: { matchString: m, writeHermes: true } });
      if (r.ok) { S.settings = r.settings; toast(r.message || "Profile applied"); await refreshOllamaView(); await checkHermesBadge(); }
      else toast(r.error || "Apply failed", "bad");
      return;
    }
    if (e.target.id === "ol-save-prof") {
      const m = S.env?.deviceProfile?.matchString || "";
      const r = await api("/api/device/save-profile", { method: "POST", body: { matchString: m } });
      toast(r.ok ? (r.message || "Profile saved") : (r.error || "Save failed"), r.ok ? "" : "bad");
      if (r.ok) { try { const er = await api("/api/ai/env"); if (er.ok) S.env = er; } catch (err) {} renderOllama(); }
      return;
    }
    if (e.target.id === "ol-pullcustom") return pullOllamaModel(q("#ol-pullname").value.trim());
    const cp = e.target.closest("[data-copytxt]");
    if (cp) return navigator.clipboard?.writeText(cp.dataset.copytxt).then(() => toast("Copied command"));
    const pl = e.target.closest("[data-pull]");
    if (pl) return pullOllamaModel(pl.dataset.pull);
    const um = e.target.closest("[data-usemodel]");
    if (um) {
      S.provider = (S.settings?.ollama?.activeTarget === "remote") ? "ollama-remote" : "ollama-local";
      S.model = um.dataset.usemodel;
      setTab("studio");
      return;
    }
    const ul = e.target.closest("[data-unload]");
    if (ul) {
      const target = S.settings?.ollama?.activeTarget || "local";
      const r = await api("/api/ollama/unload", { method: "POST", body: { model: ul.dataset.unload, target } });
      toast(r.message || "Done", r.ok ? "" : "warn");
      return checkOllamaBadges();
    }
    const dl = e.target.closest("[data-delmodel]");
    if (dl && confirm(`Delete model ${dl.dataset.delmodel}?`)) {
      const target = S.settings?.ollama?.activeTarget || "local";
      const r = await api("/api/ollama/delete", { method: "POST", body: { model: dl.dataset.delmodel, target } });
      toast(r.message || "Done", r.ok ? "" : "warn");
      return checkOllamaBadges();
    }
  });

  // Hermes view delegation
  q("#hermes-content")?.addEventListener("click", async e => {
    if (e.target.id === "hm-refresh") return refreshHermesView();
    if (e.target.id === "hm-checkupd") return checkHermesUpdate();
    if (e.target.id === "hm-update") return runHermesUpdate();
    if (e.target.id === "hm-install") return runHermesInstall();
    if (e.target.id === "hm-save") return saveHermesConfig(false);
    if (e.target.id === "hm-write") return saveHermesConfig(true);
    if (e.target.id === "hm-run") return runHermesPrompt();
    if (e.target.id === "hm-gw-start") {
      const r = await api("/api/hermes/gateway/start", { method: "POST" });
      toast(r.message || "Done", r.ok ? "" : "warn");
      setTimeout(checkHermesBadge, 1500);
      return;
    }
    if (e.target.id === "hm-gw-stop") {
      const r = await api("/api/hermes/gateway/stop", { method: "POST" });
      toast(r.message || "Stopped", r.ok ? "" : "warn");
      setTimeout(checkHermesBadge, 800);
      return;
    }
    if (e.target.id === "hm-open-studio") {
      const m = S.settings?.hermes?.endpointMode;
      S.provider = m === "ollama-remote" ? "ollama-remote" : m === "gemini" ? "gemini" : m === "muse" ? "muse" : m === "grok" ? "grok" : provInfo(m) ? m : "ollama-local";
      S.model = S.settings?.hermes?.model || S.hermes?.liveConfig?.defaultModel || S.settings?.ollama?.defaultModel || "qwen3.5:4b";
      S.devTools = true;
      setTab("studio");
      return;
    }
    const cp = e.target.closest("[data-copytxt]");
    if (cp) return navigator.clipboard?.writeText(cp.dataset.copytxt).then(() => toast("Copied"));
    const rt = e.target.closest("[data-runterm]");
    if (rt) { setTab("terminal"); q("#term-cmd").value = rt.dataset.runterm; runShell(rt.dataset.runterm); }
  });

  // Skills
  q("#skills-search")?.addEventListener("input", e => {
    S.skillQuery = e.target.value;
    clearTimeout(skillSearchTimer);
    skillSearchTimer = setTimeout(() => loadSkills(false), 120);
  });
  q("#skills-refresh")?.addEventListener("click", () => loadSkills(true));
  q("#skills-install")?.addEventListener("click", installSkillPack);
  q("#skills-pkg")?.addEventListener("keydown", e => { if (e.key === "Enter") installSkillPack(); });
  q("#skills-update")?.addEventListener("click", updateAllSkills);
  q("#skills-tools")?.addEventListener("click", e => {
    const b = e.target.closest("[data-sktool]"); if (b) { S.skillTool = b.dataset.sktool; loadSkills(false); }
  });
  q("#skills-list")?.addEventListener("click", e => {
    const b = e.target.closest("[data-skpath]"); if (b) openSkill(b.dataset.skpath);
  });
  q("#skill-copypath")?.addEventListener("click", () => {
    if (S.activeSkill) navigator.clipboard?.writeText(S.activeSkill.path).then(() => toast("Copied skill path"));
  });
  q("#skill-attach")?.addEventListener("click", () => {
    if (!S.activeSkill) return;
    attachContext(`Skill: ${S.activeSkill.name}`, S.activeSkill.content, S.activeSkill.path);
    setTab("studio");
  });

  // Notes
  q("#notes-search")?.addEventListener("input", e => { S.noteQuery = e.target.value; loadNotes(false); });
  q("#notes-refresh")?.addEventListener("click", () => loadNotes(true));
  q("#notes-new")?.addEventListener("click", createNewNote);
  q("#notes-cats")?.addEventListener("click", e => {
    const b = e.target.closest("[data-ncat]"); if (b) { S.noteCat = b.dataset.ncat; loadNotes(false); }
  });
  q("#notes-list")?.addEventListener("click", e => {
    const b = e.target.closest("[data-npath]"); if (b) openNote(b.dataset.npath, b.dataset.ncloud === "1");
  });
  q("#note-mode")?.addEventListener("click", () => {
    if (!S.activeNote) return;
    if (S.noteMode === "edit") S.activeNote.content = q("#note-editor").value;
    S.noteMode = S.noteMode === "edit" ? "preview" : "edit";
    renderNotes();
  });
  q("#note-save")?.addEventListener("click", saveActiveNote);
  q("#note-attach")?.addEventListener("click", () => {
    if (!S.activeNote) return;
    const c = S.noteMode === "edit" ? q("#note-editor").value : S.activeNote.content;
    attachContext(S.activeNote.path.split("/").pop(), c, S.activeNote.path);
    setTab("studio");
  });

  // Files
  q("#file-go")?.addEventListener("click", () => loadFiles(q("#file-cwd").value.trim()));
  q("#file-cwd")?.addEventListener("keydown", e => { if (e.key === "Enter") loadFiles(q("#file-cwd").value.trim()); });
  q("#file-bookmarks")?.addEventListener("click", e => {
    const b = e.target.closest("[data-bmark]"); if (b) loadFiles(b.dataset.bmark);
  });
  q("#file-list")?.addEventListener("click", e => {
    const d = e.target.closest("[data-fdir]"); if (d) return loadFiles(d.dataset.fdir);
    const f = e.target.closest("[data-fread]"); if (f) return openFile(f.dataset.fread, f.dataset.fcloud === "1");
  });
  q("#file-save")?.addEventListener("click", saveActiveFile);
  q("#file-preview")?.addEventListener("click", () => { if (S.activeFile) openPreview(q("#file-editor").value); });
  q("#file-attach")?.addEventListener("click", () => {
    if (!S.activeFile) return;
    attachContext(S.activeFile.path.split("/").pop(), q("#file-editor").value, S.activeFile.path);
    setTab("studio");
  });
  q("#file-reveal")?.addEventListener("click", async () => {
    if (!S.activeFile) return;
    await api("/api/files/reveal", { method: "POST", body: { path: S.activeFile.path } });
  });
  q("#file-new")?.addEventListener("click", async () => {
    const name = prompt("New file name in current folder:");
    if (!name) return;
    const full = S.filePath.replace(/\/$/, "") + "/" + name.replace(/^\/+/, "");
    const r = await api("/api/files/write", { method: "POST", body: { path: full, content: "" } });
    if (r.ok) { await loadFiles(S.filePath); openFile(full, false); }
    else toast(r.error || "Failed", "bad");
  });
  q("#file-mkdir")?.addEventListener("click", async () => {
    const name = prompt("New folder name:");
    if (!name) return;
    const full = S.filePath.replace(/\/$/, "") + "/" + name.replace(/^\/+/, "");
    const r = await api("/api/files/mkdir", { method: "POST", body: { path: full } });
    if (r.ok) loadFiles(S.filePath);
    else toast(r.error || "Failed", "bad");
  });

  // Terminal
  q("#term-run")?.addEventListener("click", () => { const v = q("#term-cmd").value; q("#term-cmd").value = ""; runShell(v); });
  q("#term-clear")?.addEventListener("click", () => { S.termLog = ""; renderTerminal(); });
  q("#term-stop")?.addEventListener("click", async () => {
    if (S.activeShellJob) await api("/api/jobs/" + S.activeShellJob + "/kill", { method: "POST" });
  });
  q("#term-cmd")?.addEventListener("keydown", e => {
    if (e.key === "Enter") { e.preventDefault(); const v = e.target.value; e.target.value = ""; runShell(v); }
    else if (e.key === "ArrowUp" && S.termHist.length) {
      e.preventDefault();
      S.termHistIdx = Math.max(0, S.termHistIdx - 1);
      e.target.value = S.termHist[S.termHistIdx] || "";
    } else if (e.key === "ArrowDown" && S.termHist.length) {
      e.preventDefault();
      S.termHistIdx = Math.min(S.termHist.length, S.termHistIdx + 1);
      e.target.value = S.termHist[S.termHistIdx] || "";
    }
  });
  q("#term-chips")?.addEventListener("click", e => {
    const b = e.target.closest("[data-tcmd]"); if (b) runShell(b.dataset.tcmd);
  });

  // Keyboard shortcuts
  document.addEventListener("keydown", e => {
    if ((e.metaKey || e.ctrlKey) && e.key === ",") { e.preventDefault(); openSettings(); return; }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "s") {
      if (S.tab === "notes" && S.activeNote) { e.preventDefault(); saveActiveNote(); }
      else if (S.tab === "files" && S.activeFile) { e.preventDefault(); saveActiveFile(); }
      return;
    }
    if ((e.metaKey || e.ctrlKey) && /^[1-8]$/.test(e.key)) {
      const map = ["apps", "studio", "ollama", "hermes", "skills", "notes", "files", "terminal"];
      e.preventDefault(); setTab(map[Number(e.key) - 1]);
    }
  });
}

window.SD_ACTIVE_TAB = "apps";
document.addEventListener("DOMContentLoaded", () => {
  bindEvents();
  renderStatusBar();
  initData();
});
})();
