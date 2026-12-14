// The assistant's settings, ported from Parallax WebKit's SettingsAssistant.swift. Shown in the
// column (the gear in the header) and at chrome://parallax-assistant/#settings. Everything here
// lives in this profile's localStorage, next to the threads.
"use strict";

function settingsCard(title, body, footer = "") {
  return `<section class="s-card"><h3>${esc(title)}</h3><div class="s-body">${body}</div>${footer ? `<p class="s-foot">${footer}</p>` : ""}</section>`;
}

function toggleRow(id, title, detail, on) {
  return `<label class="s-row"><span class="s-text"><span class="s-title">${esc(title)}</span>${detail ? `<span class="s-detail">${esc(detail)}</span>` : ""}</span>
    <input type="checkbox" class="switch" data-setting="${id}" ${on ? "checked" : ""}></label>`;
}

function siteList(kind, sites, empty) {
  if (!sites.length) return `<div class="s-empty">${esc(empty)}</div>`;
  return `<ul class="s-list">${sites.map((s) => `<li><span>${esc(s)}</span><button class="icon-button" data-remove="${kind}" data-value="${esc(s)}" title="Remove">${svg("x")}</button></li>`).join("")}</ul>`;
}

function renderSettings() {
  const s = settings();
  const g = grants();
  const info = state.info || {};
  const signed = info.signed_in || {};
  const clis = [["claude", "Claude Code", "claude", "Anthropic"], ["grok", "Grok Build", "grok", "xAI"], ["codex", "Codex", "codex", "OpenAI"], ["cursor", "Cursor CLI", "cursor-agent", "Cursor"]];
  let html = `<div class="s-head"><button class="link-button" data-back type="button">${iconSpan("chevron-left")} Assistant</button></div>`;

  html += settingsCard("Assistants", clis.map(([id, name, bin, maker]) => {
    const path = info[id] || "";
    const status = !path ? `Not found. Install ${bin} and sign in in Terminal.` : signed[id] ? `Signed in · ${path.replace(/^\/Users\/[^/]+/, "~")}` : `Not signed in · run ${bin} in Terminal`;
    return `<div class="s-row"><span class="s-text"><span class="s-title">${esc(name)}</span><span class="s-detail">${esc(status)}</span></span><span class="s-badge ${signed[id] ? "on" : ""}">${signed[id] ? "Ready" : path ? "Sign in" : "Missing"}</span></div>`;
  }).join("") + `<div class="s-row"><span class="s-text"><span class="s-title">Check again</span><span class="s-detail">After signing in to a CLI in Terminal.</span></span><button class="btn" data-action="signin">Check</button></div>`,
  "The column chats with Claude Code (cloud: Anthropic), Grok Build (cloud: xAI), Codex (cloud: OpenAI), Cursor CLI (cloud: Cursor), or a model server on this Mac. The CLIs run here, signed in with your own plan, but send your messages, and any tab you share, to their company's servers.");

  html += settingsCard("Local model", `
    <div class="s-field"><label>Server address</label><input type="text" data-local="endpoint" value="${esc(s.local.endpoint)}" placeholder="http://127.0.0.1:11434/v1"></div>
    <div class="s-field"><label>Model</label><input type="text" data-local="model" value="${esc(s.local.model)}" placeholder="qwen3.5:4b"></div>
    <div class="s-field"><label>Key (if the server needs one)</label><input type="password" data-local="key" value="${esc(s.local.key)}" autocomplete="off"></div>
    <div class="s-row"><span class="s-text"><span class="s-detail" id="probe-status">${esc(state.probeText || "")}</span></span><button class="btn" data-action="probe">Check</button></div>`,
  "An OpenAI-compatible server on this Mac (Ollama, LM Studio, llama.cpp). Once a model is named it shows in the assistant menu, and it can check tab watches for free, without anything leaving the Mac.");

  html += settingsCard("Tab watches", `
    ${toggleRow("watchLocal", "Check watches with the local model", s.local.model ? "Free and private. Otherwise the chat's model (Claude or Grok) checks them." : "Name a local model above first.", s.watchLocal)}
    <div class="s-row"><span class="s-text"><span class="s-title">Check every</span><span class="s-detail">For a new watch, unless you ask for another interval.</span></span>
      <select data-setting-select="watchMinutes">${Watches.CHOICES.map((m) => `<option value="${m}" ${m === s.watchMinutes ? "selected" : ""}>${esc(WatchDiff.intervalText(m))}</option>`).join("")}</select></div>
    ${toggleRow("watchOpensTab", "Switch to the tab when it happens", "", s.watchOpensTab)}`,
  "Ask the assistant “tell me when Nick goes live” and it watches that tab: Groyp Surfer reloads it on a timer, compares the page's text, and asks a model only when the text changed. Watches last until they fire, you stop them, or the window closes. The list is above the chat.");

  const commands = store.get("commands", []);
  html += settingsCard("Assistant access", `
    ${toggleRow("readAll", "Read any page without asking", "Screenshots and reads go ahead on every site. Actions still ask.", g.reads.includes("*"))}
    <div class="s-sub">Always allowed to read</div>${siteList("reads", g.reads.filter((x) => x !== "*"), "No sites yet.")}
    <div class="s-sub">Always allowed to act</div>${siteList("acts", g.acts, "No sites yet.")}
    <div class="s-sub">Commands always allowed (Computer mode)</div>${siteList("commands", commands, "No commands yet.")}`,
  "Reads, screenshots, and anything that changes a page ask first. Always-allow is per site; New Tab pages and local files each count as one site. In Computer mode each command asks first unless you always-allowed it; after a page that tries to instruct the assistant, everything asks again.");

  html += settingsCard("Never let the assistant use these sites", `
    ${siteList("blocked", s.blocked, "No sites blocked.")}
    <div class="s-add"><input type="text" id="block-input" placeholder="bank.example"><button class="btn" data-action="block">Block</button></div>`,
  "Blocks reading, screenshots, clicking, and opening pages on the site and its subdomains, frames from it included. Use it for banking, mail, or work accounts.");

  const log = store.get("injectionLog", []).slice(-20).reverse();
  html += settingsCard("Prompt injection", `
    ${toggleRow("guard", "Warn about pages that try to instruct the assistant", "Groyp Surfer always keeps hidden text from the assistant. This pauses a task when a page's text tries to steer it, and asks you.", s.guard)}
    <div class="s-sub">Warnings ignored on</div>${siteList("ignored", s.ignoredSites, "No sites.")}
    <div class="s-sub">Caught recently ${log.length ? `<button class="link-button" data-action="clear-log">Clear</button>` : ""}</div>
    ${log.length ? `<ul class="s-log">${log.map((e) => `<li><div class="s-detail">${esc(e.outcome)} · ${esc(siteName(e.host))} · ${esc(e.how)} · ${esc(new Date(e.time).toLocaleString(undefined, {month: "short", day: "numeric", hour: "numeric", minute: "2-digit"}))}</div><div>${esc(e.reason)}</div><div class="snippet">“${esc(e.snippet)}”</div></li>`).join("")}</ul>` : `<div class="s-empty">Nothing caught yet.</div>`}`,
  "The check runs on this Mac. The log stays here.");

  const template = typeof s.preamble === "string" ? s.preamble : PREAMBLE;
  html += settingsCard("First message", `
    <textarea id="preamble" class="s-textarea" rows="10" spellcheck="false">${esc(template)}</textarea>
    <div class="s-add"><span class="spacer"></span><button class="btn" data-action="reset-preamble">Reset</button><button class="btn primary" data-action="save-preamble">Save</button></div>`,
  "Groyp Surfer adds this ahead of the first message in a chat; the column shows only what you typed. A new chat picks up edits. {{tab_title}}, {{tab_url}} and {{start_page}} fill in from the tab on screen, {{details}} adds Groyp Surfer's longer guidance. Clear the box to send nothing extra.");

  $("settings").innerHTML = html;
  hydrateIcons($("settings"));
  for (const back of $("settings").querySelectorAll("[data-back]")) back.addEventListener("click", () => showView("thread"));
}

$("settings").addEventListener("change", (event) => {
  const box = event.target.closest("[data-setting]");
  if (box) {
    const key = box.dataset.setting;
    if (key === "readAll") {
      const g = grants();
      g.reads = box.checked ? [...new Set([...g.reads, "*"])] : g.reads.filter((x) => x !== "*");
      store.set("grants", g);
    } else {
      saveSettings({[key]: box.checked});
    }
    return;
  }
  const select = event.target.closest("[data-setting-select]");
  if (select) { saveSettings({[select.dataset.settingSelect]: Number(select.value)}); return; }
  const local = event.target.closest("[data-local]");
  if (local) {
    const next = Object.assign({}, settings().local, {[local.dataset.local]: local.value.trim()});
    saveSettings({local: next});
    refreshPicker();
  }
});

$("settings").addEventListener("click", (event) => {
  const remove = event.target.closest("[data-remove]");
  if (remove) {
    const value = remove.dataset.value;
    const kind = remove.dataset.remove;
    if (kind === "reads" || kind === "acts") {
      const g = grants();
      g[kind] = g[kind].filter((x) => x !== value);
      store.set("grants", g);
    } else if (kind === "commands") {
      store.set("commands", store.get("commands", []).filter((x) => x !== value));
    } else if (kind === "blocked") {
      saveSettings({blocked: settings().blocked.filter((x) => x !== value)});
    } else if (kind === "ignored") {
      saveSettings({ignoredSites: settings().ignoredSites.filter((x) => x !== value)});
    }
    renderSettings();
    return;
  }
  const action = event.target.closest("[data-action]");
  if (!action) return;
  switch (action.dataset.action) {
    case "signin":
      send("bridge", {type: "signin", id: uuid()});
      break;
    case "probe": {
      const local = settings().local;
      state.probeText = "Checking…";
      $("probe-status").textContent = state.probeText;
      send("bridge", {type: "probe", id: uuid(), endpoint: local.endpoint, key: local.key || ""});
      break;
    }
    case "block": {
      const input = $("block-input");
      let host = String(input.value || "").trim().toLowerCase();
      host = host.replace(/^[a-z]+:\/\//, "").replace(/\/.*$/, "").replace(/^www\./, "");
      if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(host)) { input.focus(); return; }
      saveSettings({blocked: [...new Set([...settings().blocked, host])]});
      renderSettings();
      break;
    }
    case "clear-log":
      store.set("injectionLog", []);
      renderSettings();
      break;
    case "reset-preamble":
      saveSettings({preamble: null});
      renderSettings();
      break;
    case "save-preamble":
      saveSettings({preamble: $("preamble").value});
      notice("First message saved. New chats use it.");
      break;
  }
});

$("settings").addEventListener("keydown", (event) => {
  if (event.key === "Enter" && event.target.id === "block-input") {
    event.preventDefault();
    $("settings").querySelector('[data-action="block"]').click();
  }
});

// The bridge's answer to Check on the local model.
window.onProbe = (msg) => {
  if (msg.ok) {
    const models = (msg.models || []).slice(0, 8);
    state.probeText = models.length ? "Reached the server. Models: " + models.join(", ") : "Reached the server.";
    if (models.length && !settings().local.model) {
      saveSettings({local: Object.assign({}, settings().local, {model: models[0]})});
      refreshPicker();
    }
  } else {
    state.probeText = "Couldn't reach it: " + (msg.error || "no answer");
  }
  if (state.view === "settings") renderSettings();
};
