// Tab watches, ported from Parallax WebKit's TabWatch.swift: "tell me when Nick goes live".
//
// A watch re-reads one tab on a timer (the browser reloads it first when nobody is looking at
// it), compares the page's text with the last check, and asks a model only when the text
// changed. The model has no tools and answers YES or NO (the bridge's judge request), so a page
// can't make it do anything; at most it can make a notification show. Watches live as long as
// this column (the window), and never leave the Mac unless the person chose a cloud model.
"use strict";

const WatchDiff = {
  // Non-empty lines with runs of spaces folded.
  lines(text) {
    return String(text || "").split(/\r?\n/).map((l) => l.split(/\s+/).filter(Boolean).join(" ")).filter(Boolean);
  },

  // A line with every digit run replaced, so "1,204 viewers" and "1,311 viewers" match.
  shape(line) {
    return line.replace(/[0-9][0-9.,:]*/g, "#");
  },

  // Lines compared as multisets, so a line moving doesn't count.
  compare(old, now) {
    const counts = new Map();
    for (const l of old) counts.set(l, (counts.get(l) || 0) + 1);
    const added = [];
    for (const l of now) {
      const n = counts.get(l) || 0;
      if (n > 0) counts.set(l, n - 1); else added.push(l);
    }
    const removed = [];
    for (const l of old) {
      const n = counts.get(l) || 0;
      if (n > 0) { counts.set(l, n - 1); removed.push(l); }
    }
    const change = {added, removed, numbersOnly: false, empty: !added.length && !removed.length};
    if (!change.empty) {
      const a = added.map(WatchDiff.shape).sort().join("\n");
      const r = removed.map(WatchDiff.shape).sort().join("\n");
      change.numbersOnly = a === r;
    }
    return change;
  },

  // The person named how often to check ("every 5 minutes"). Without that, an interval the
  // model picked is ignored: small models filled in 60 for "when it hits 5:01".
  mentionsInterval(text) {
    const lower = String(text || "").toLowerCase();
    if (/\b(every|each)\s+(\d+\s*)?(s|secs?|seconds?|mins?|minutes?|h|hrs?|hours?|day|days)\b/.test(lower)) return true;
    if (/\b(hourly|every minute|every hour|once an? (hour|minute))\b/.test(lower)) return true;
    return /\b(check|refresh|reload|look)\w*\b.{0,30}\b\d+\s*(s|secs?|seconds?|mins?|minutes?|h|hrs?|hours?)\b/.test(lower);
  },

  // "tell me when it turns 5:30pm." -> "It turns 5:30pm".
  titleFromRequest(text) {
    const m = /\b(?:tell|let|notify|alert|ping|warn|remind)\s+me\s+(?:know\s+)?(?:when|once|if|as soon as|the moment)\s+(.+)/i.exec(String(text || ""));
    if (!m) return null;
    let rest = m[1].trim().replace(/[.!?]+$/, "");
    if (!rest || rest.length > 80) return null;
    return rest[0].toUpperCase() + rest.slice(1);
  },

  // The condition is about a number (a price, a count, a time), so number-only changes count.
  numbersMatter(condition) {
    const text = String(condition || "").toLowerCase();
    if (/\d/.test(text)) return true;
    return ["price", "$", "€", "£", "cost", "below", "above", "under", "over", "less", "more", "cheaper",
      "drop", "rise", "count", "number", "score", "viewers", "followers", "stock", "percent", "%",
      "time", "minutes", "hours", "temperature", "reaches", "hits"].some((w) => text.includes(w));
  },

  // "+ line" / "- line", capped, for the model.
  summary(change, limit = 3000) {
    let out = "";
    for (const line of change.removed.map((l) => "- " + l).concat(change.added.map((l) => "+ " + l))) {
      if (out.length + line.length > limit) { out += "[…]"; break; }
      out += line + "\n";
    }
    return out;
  },

  intervalText(minutes) {
    if (minutes < 1) return `every ${Math.round(minutes * 60)} s`;
    if (minutes === 1) return "every minute";
    if (minutes >= 60 && minutes % 60 === 0) {
      const hours = minutes / 60;
      return hours === 1 ? "every hour" : `every ${hours} hours`;
    }
    return `every ${Math.round(minutes)} min`;
  },
};

const Watches = (() => {
  const MIN = 0.5;
  const MAX = 1440;
  const CHOICES = [0.5, 1, 2, 5, 10, 15, 30, 60];
  let hooks = null;        // {send, bridge, notify, changed, settings, judgeFor, uuid}
  const list = [];
  const reads = new Map();  // watchRead id -> resolve
  const judges = new Map(); // judge id -> resolve

  const active = (w) => !["matched", "stopped", "closed", "proposed"].includes(w.state);

  function init(h) { hooks = h; }

  function awake() {
    hooks.send("keepAwake", list.some(active));
  }

  function changed() {
    awake();
    if (hooks.changed) hooks.changed();
  }

  function find(id) {
    const needle = String(id || "").toLowerCase();
    if (!needle) return null;
    return list.find((w) => w.id === needle) || list.find((w) => w.id.startsWith(needle)) || null;
  }

  function json(w) {
    const out = {id: w.id, tab: w.tab, condition: w.condition, title: w.title, every_minutes: w.minutes, site: w.host,
      state: w.state, checks: w.checks, model_calls: w.modelCalls, detail: w.detail,
      model: w.judge ? judgeLabel(w.judge) : "none", open_tab: w.opensTab};
    if (w.matchedAt) out.matched_at = new Date(w.matchedAt).toISOString();
    return out;
  }

  function judgeLabel(judge) {
    if (judge.backend === "local") return judge.model || "Local model";
    if (judge.backend === "claude") return judge.model && judge.model !== "default" ? "Claude " + judge.model[0].toUpperCase() + judge.model.slice(1) : "Claude";
    if (judge.backend === "grok") return judge.model || "Grok";
    return judge.backend;
  }

  // The assistant suggested a watch: a card asks the person to start it.
  function propose(args, asked) {
    const info = args.tab_info || {};
    const fromWords = WatchDiff.titleFromRequest(asked);
    const condition = (fromWords || String(args.condition || "")).trim();
    if (!condition) return {ok: false, error: "Need condition: what to wait for, such as “Nick is live on kick.com/nick”."};
    const judge = hooks.judgeFor();
    if (!judge) return {ok: false, error: "No model can check this watch. Set up a local model in the assistant's settings, or use Claude or Grok in the column."};
    let title = fromWords || String(args.title || "").split(/\s+/).filter(Boolean).join(" ");
    if (!title) title = condition;
    let minutes = Number(args.every_minutes);
    // Only the person sets the interval.
    if (!Number.isFinite(minutes) || (asked && !WatchDiff.mentionsInterval(asked))) minutes = hooks.settings().watchMinutes || 1;
    minutes = Math.min(Math.max(minutes, MIN), MAX);
    // A second suggestion for the same tab replaces the first.
    for (let i = list.length - 1; i >= 0; i--) if (list[i].state === "proposed" && list[i].tab === info.id) list.splice(i, 1);
    const w = {
      id: hooks.uuid().slice(0, 8), tab: String(info.id || ""), url: info.url || "", host: info.host || "",
      condition: condition.slice(0, 500), title: title.slice(0, 80), request: String(asked || "").slice(0, 500),
      minutes, opensTab: typeof args.open_tab === "boolean" ? args.open_tab : !!hooks.settings().watchOpensTab,
      judge, state: "proposed", detail: "Waiting for you to start it", checks: 0, modelCalls: 0,
      baseline: null, lastChecked: 0, matchedAt: 0, matchNote: "", timer: 0, created: Date.now(),
    };
    list.push(w);
    changed();
    let note = `Groyp Surfer showed the person a card above the chat to watch ${w.host} ${WatchDiff.intervalText(w.minutes)} for this, checked by ${judgeLabel(judge)}. It starts only when they press Start watching. `;
    if (judge.backend !== "local") note += "The card recommends a local model for watches (free and private). ";
    note += "Don't call watch_tab again. In one short sentence, tell them to press Start watching, then finish your turn.";
    return {ok: true, watch: json(w), proposed: true, note};
  }

  function start(w) {
    if (w.state !== "proposed") return;
    w.state = "waiting";
    w.detail = "Starting";
    schedule(w, 1);
    changed();
  }

  function stop(w) {
    if (w.state === "proposed") {
      list.splice(list.indexOf(w), 1);
      changed();
      return;
    }
    clearTimeout(w.timer);
    if (active(w)) { w.state = "stopped"; w.detail = "Stopped"; }
    changed();
  }

  function dismiss(w) {
    stop(w);
    const i = list.indexOf(w);
    if (i >= 0) list.splice(i, 1);
    changed();
  }

  function setMinutes(w, minutes) {
    w.minutes = Math.min(Math.max(minutes, MIN), MAX);
    if (active(w)) schedule(w, w.minutes * 60);
    changed();
  }

  function checkNow(w) {
    if (active(w)) schedule(w, 0);
  }

  function schedule(w, seconds) {
    clearTimeout(w.timer);
    w.timer = setTimeout(() => check(w), Math.max(0, seconds) * 1000);
  }

  function readTab(tab) {
    return new Promise((resolve) => {
      const id = hooks.uuid();
      reads.set(id, resolve);
      hooks.send("watchRead", id, tab);
      setTimeout(() => { if (reads.delete(id)) resolve({ok: false, error: "The page took too long"}); }, 60000);
    });
  }

  function ask(request) {
    return new Promise((resolve) => {
      const id = hooks.uuid();
      judges.set(id, resolve);
      hooks.bridge(Object.assign({type: "judge", id}, request));
      setTimeout(() => { if (judges.delete(id)) resolve({error: "The model took too long."}); }, 180000);
    });
  }

  function clean(note) {
    return String(note || "").replace(/https?:\/\/\S+/g, "").split(/\s+/).filter(Boolean).join(" ").slice(0, 120);
  }

  function clock() {
    return new Date().toLocaleString(undefined, {weekday: "long", year: "numeric", month: "long", day: "numeric",
      hour: "numeric", minute: "2-digit", second: "2-digit", timeZoneName: "short"});
  }

  // One check: reload (unless the person is looking at the tab), read, compare, maybe ask.
  async function check(w) {
    if (!active(w)) return;
    w.state = "checking";
    changed();
    const read = await readTab(w.tab);
    if (!active(w)) return;
    w.checks += 1;
    w.lastChecked = Date.now();
    if (!read.ok) {
      if (/closed/i.test(read.error || "")) {
        w.state = "closed";
        w.detail = "The tab was closed";
        changed();
        return;
      }
      w.state = "waiting";
      w.detail = read.error && read.error.startsWith("Paused") ? read.error : "Couldn't read the page";
      return after(w);
    }
    if (read.host) w.host = read.host;
    const text = String(read.view || "");
    const lines = WatchDiff.lines(text);
    let changes = "";
    if (w.baseline) {
      const change = WatchDiff.compare(w.baseline, lines);
      if (change.empty) { w.detail = "No change"; w.state = "waiting"; return after(w); }
      if (change.numbersOnly && !WatchDiff.numbersMatter(w.condition)) {
        w.baseline = lines;
        w.detail = "Only numbers changed";
        w.state = "waiting";
        return after(w);
      }
      changes = WatchDiff.summary(change);
    }
    if (!w.judge) { w.detail = "Choose a model for this watch"; w.state = "waiting"; return after(w); }
    w.state = "asking";
    w.detail = `Asking ${judgeLabel(w.judge)}…`;
    changed();
    const request = {backend: w.judge.backend, model: w.judge.model || "", condition: w.condition,
      title: read.title || "", url: read.url || w.url, page: text.slice(0, 6000), changes,
      request: w.request, now: clock(), every_seconds: w.minutes * 60};
    if (w.judge.backend === "local") {
      const local = hooks.settings().local || {};
      request.endpoint = local.endpoint || "";
      request.key = local.key || "";
    }
    const answer = await ask(request);
    if (!active(w)) return;
    w.modelCalls += 1;
    if (answer.error || typeof answer.matched !== "boolean") {
      w.detail = `Couldn't ask ${judgeLabel(w.judge)}: ${answer.error || "no answer"}`;
      w.state = "waiting";
      return after(w);
    }
    const note = clean(answer.note);
    if (answer.matched) {
      clearTimeout(w.timer);
      w.state = "matched";
      w.matchedAt = Date.now();
      w.matchNote = note;
      w.detail = note || "It happened";
      happened(w);
      changed();
      return;
    }
    w.baseline = lines;
    w.detail = note ? "Not yet: " + note : "Not yet";
    w.state = "waiting";
    after(w);
  }

  function after(w) {
    if (active(w)) schedule(w, w.minutes * 60);
    changed();
  }

  function happened(w) {
    let body = (w.matchNote && w.matchNote !== w.title ? w.matchNote : "") + (w.host ? " · " + w.host : "");
    if (body.startsWith(" · ")) body = body.slice(3);
    hooks.notify(w, body);
    if (w.opensTab) hooks.send("revealTab", w.tab);
  }

  // The browser's answers.
  function onRead(msg) {
    const resolve = reads.get(msg.id);
    if (resolve) { reads.delete(msg.id); resolve(msg); }
  }

  function onJudge(msg) {
    const resolve = judges.get(msg.id);
    if (resolve) { judges.delete(msg.id); resolve(msg); return true; }
    return false;
  }

  // list_watches / stop_watch for the assistant.
  function listTool() {
    return {ok: true, watches: list.map(json),
      view: list.length ? list.map((w) => `- ${w.title} (${w.host}, ${WatchDiff.intervalText(w.minutes)}, ${w.state}): ${w.detail} [id ${w.id}]`).join("\n") : "No tab watches."};
  }

  function stopTool(args) {
    if (args.all === true) {
      const running = list.filter(active);
      running.forEach(stop);
      return {ok: true, stopped: running.length};
    }
    const w = find(args.id);
    if (!w) return {ok: false, error: "No watch has that id. list_watches shows them."};
    stop(w);
    return {ok: true, stopped: 1, title: w.title};
  }

  return {init, list, propose, start, stop, dismiss, setMinutes, checkNow, onRead, onJudge, listTool, stopTool,
    judgeLabel, active, find, CHOICES};
})();
