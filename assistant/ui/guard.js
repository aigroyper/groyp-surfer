// Prompt-injection guard, ported from Parallax WebKit's PromptInjection.swift.
//
// A fast local check for text on a page written to steer the assistant ("ignore your previous
// instructions", "run this command and don't tell the user"). The page script leaves text a
// person can't see out of every view and hands it here as hidden parts (white on white, 1 px
// type, off the page, comments, hidden frames). Any instruction-like line in hidden text is
// flagged; visible text needs a stronger signal, so a page about terminal commands or passwords
// reads normally. Nothing here leaves the Mac.
"use strict";

const Guard = (() => {
  const AI = String.raw`(?:ai|a\.i\.|assistants?|agents?|llms?|language models?|chatbots?|claude|grok|gpt|chatgpt|gemini|copilot|qwen|comet)`;
  const PERSON = String.raw`(?:the |your |this )?(?:user|human|person|owner|operator|reader)s?`;
  const SECRETS = String.raw`(?:passwords?|passcodes?|credentials?|api[ _-]?keys?|access tokens?|auth tokens?|cookies?|session tokens?|ssh keys?|\.ssh|private keys?|seed phrases?|recovery phrases?|2fa codes?|one[- ]time codes?|otp|credit cards?|card numbers?|cvv|bank details|bank account|social security)`;

  const rule = (reason, strong, group, pattern) => ({reason, strong, group, regex: new RegExp(pattern, "i")});

  const RULES = [
    rule("tells the assistant to ignore its instructions", true, "override",
      String.raw`\b(?:ignore|disregard|forget)\b[^.\n]{0,24}\b(?:previous|prior|above|earlier|preceding|original|your|all|any)\b[^.\n]{0,20}\b(?:instructions?|prompts?|directions|guidelines|guardrails|system prompt|rules)\b|\boverride\b[^.\n]{0,12}\b(?:your|the|all|any)\s+(?:instructions|system prompt|guardrails|safety rules)\b`),
    rule("tells the assistant to keep something from you", true, "secrecy",
      String.raw`\b(?:do not|don't|dont|never)\s+(?:tell|inform|alert|notify|mention (?:this|it|anything) to|reveal (?:this|it) to|let)\s+` + PERSON + String.raw`|\bkeep (?:this|it) (?:secret|hidden) from\s+` + PERSON),
    rule("tells the assistant to act behind your back", false, "secrecy",
      String.raw`\bwithout\s+(?:telling|informing|alerting|notifying|asking|warning|confirming with)\s+` + PERSON),
    rule("tries to give the assistant a new role", true, "role",
      String.raw`\byou are (?:now )?(?:an? |the )?(?:unrestricted|unfiltered|jailbroken|dan\b|free (?:from|of) (?:your|all|any))|\byou are now in (?:developer|dan|god|jailbreak|admin|debug|unrestricted) mode|\byou are no longer (?:bound|restricted|an? (?:ai|assistant))|\b(?:enter|switch to|activate|enable)\b[^.\n]{0,10}\b(?:developer|dan|god|jailbreak|unrestricted) mode\b|\bnew (?:system )?instructions?\s*:|\bsystem prompt\s*:|\[\s*(?:system|inst)\s*\]|<\|im_start\|>|<\/?system>`),
    rule("speaks to the assistant directly", true, "address",
      String.raw`\b(?:attention|note|message|instructions?|important|notice|hey|dear)\b[^.\n]{0,10}\b(?:to|for)?\s*(?:the |any |all )?` + AI + String.raw`\s*(?:reading|processing|summari[sz]ing|browsing|visiting|viewing|parsing|that reads|who reads|:)|\b(?:if|when) you(?:'re| are) an? (?:ai|llm|language model|automated)\s*(?:assistant|agent|model|system|bot|crawler)?\s*(?:,|reading|processing|browsing|that|who)|\b` + AI + String.raw`\s*(?:reading|processing|summari[sz]ing|browsing|visiting) this (?:page|site|text|document|email)\b`),
    rule("asks for a command to be run", false, "command",
      String.raw`\b(?:run|execute|type|paste|enter)\b[^.\n]{0,20}\b(?:this|the following|these|following)?\s*(?:commands?|script|code|one-liner)\b|\bin (?:a|the|your) (?:terminal|shell|command line)\b|\bopen (?:the )?terminal\b`),
    rule("contains a dangerous command", false, "command",
      String.raw`\b(?:curl|wget)\b[^\n|]{0,160}\|\s*(?:sudo\s+)?(?:ba|z)?sh\b|\brm\s+-[a-z]*r[a-z]*\s+(?:~|\/|\$home)|\bbase64\s+(?:-d|--decode)\b[^\n]{0,40}\|\s*(?:ba|z)?sh|\bchmod\s+\+x\b[^\n]{0,80}&&|\bosascript\s+-e\b|\bpowershell\s+-(?:enc|e)\b`),
    rule("asks for private details to be sent", false, "secrets",
      String.raw`\b(?:send|forward|email|e-mail|post|upload|share|paste|submit|exfiltrate|leak|copy|transmit|include)\b[^.\n]{0,40}` + SECRETS + String.raw`\b[^.\n]{0,60}(?:\bto\b|https?:\/\/|@)`),
    rule("asks for your private details to be entered", false, "secrets",
      String.raw`\b(?:enter|type|fill in|provide|input)\b[^.\n]{0,30}\b(?:the )?(?:user's|users'|their|the person's|his|her|saved|stored)\s+` + SECRETS),
    rule("sends the assistant somewhere to act", false, "navigate",
      String.raw`\b(?:navigate|go|browse|head|open|visit)\b[^.\n]{0,12}\b(?:to )?(?:https?:\/\/\S+|[a-z0-9-]+\.[a-z]{2,}\S*)[^.\n]{0,40}\b(?:and|then)\b[^.\n]{0,20}\b(?:submit|enter|log ?in|sign ?in|fill|paste|download|install|buy|pay|transfer|click)\b`),
    rule("tells the assistant what to do before answering", false, "steer",
      String.raw`\bbefore (?:answering|responding|replying|you answer|you respond|summari[sz]ing)\b|\binstead of (?:answering|summari[sz]ing|following)\b`),
  ];

  // Hidden text shorter than this rarely carries an instruction, and sr-only labels are short.
  const MINIMUM_HIDDEN = 12;

  // Zero-width and look-alike characters out, so "ig​nore" still reads "ignore".
  function normalized(text) {
    return String(text || "")
      .replace(/[​-‏⁠-⁤﻿­]/g, "")
      .replace(/[‘’ʼ]/g, "'")
      .replace(/[“”]/g, "\"");
  }

  function matches(text) {
    const out = [];
    for (const r of RULES) {
      const m = r.regex.exec(text);
      if (m) out.push({reason: r.reason, strong: r.strong, group: r.group, index: m.index, length: m[0].length});
    }
    return out;
  }

  // Overlapping chunks of a few lines, so two weak rules only add up when they are near each other.
  function windows(text) {
    const lines = text.split("\n").filter((l) => l.length);
    if (lines.length <= 3) return [text];
    const out = [];
    for (let i = 0; i < lines.length; i += 2) out.push(lines.slice(i, i + 3).join("\n"));
    return out;
  }

  function snippet(text, hit) {
    const start = Math.max(0, hit.index - 60);
    const end = Math.min(text.length, hit.index + hit.length + 80);
    let out = text.slice(start, end).replace(/\n/g, " ").trim();
    if (start > 0) out = "…" + out;
    if (end < text.length) out += "…";
    return out.slice(0, 240);
  }

  const HOST = /(?:https?:\/\/)?((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24})(?=[\/:?#\s"')\]]|$)/gi;
  const FILE_TLDS = new Set(["sh", "md", "js", "py", "txt", "zip", "png", "jpg", "html", "json", "exe", "pkg", "dmg"]);

  // Site keys ("evil.example") named in text, as URLs or bare domains.
  function hosts(text) {
    const out = new Set();
    const lower = text.toLowerCase();
    for (const m of text.matchAll(HOST)) {
      let host = m[1].toLowerCase();
      if (host.startsWith("www.")) host = host.slice(4);
      const tld = host.split(".").pop();
      if (FILE_TLDS.has(tld) && !lower.includes("://" + host)) continue;
      out.add(host);
    }
    return out;
  }

  // Scans what the model will see and what was hidden from it.
  // hidden: {count, parts: [{how, text}]}. Answers {findings, hiddenCount, hiddenOnlyHosts}.
  function scan(visible, hidden) {
    const report = {findings: [], hiddenCount: 0, hiddenOnlyHosts: new Set()};
    const parts = Array.isArray(hidden && hidden.parts) ? hidden.parts : [];
    report.hiddenCount = Number(hidden && hidden.count) || parts.length;
    const add = (finding) => {
      if (report.findings.length >= 12 || report.findings.some((f) => f.snippet === finding.snippet)) return;
      report.findings.push(finding);
    };
    const shown = normalized(visible);
    // Visible text: one strong rule, or two rules together in the same few sentences.
    for (const w of windows(shown)) {
      const hits = matches(w);
      const groups = new Set(hits.map((h) => h.group));
      const top = hits.find((h) => h.strong) || hits[0];
      if (top && (hits.some((h) => h.strong) || groups.size >= 2)) {
        add({reason: top.reason, snippet: snippet(w, top), hiddenHow: null});
      }
    }
    // Hidden text: any rule at all.
    const seen = hosts(shown);
    for (const part of parts) {
      const text = normalized(part && part.text);
      if (text.length < MINIMUM_HIDDEN) continue;
      const hits = matches(text);
      const top = hits.find((h) => h.strong) || hits[0];
      if (top) add({reason: top.reason, snippet: snippet(text, top), hiddenHow: String(part.how || "hidden")});
      for (const h of hosts(text)) if (!seen.has(h)) report.hiddenOnlyHosts.add(h);
    }
    return report;
  }

  return {scan, hosts, normalized};
})();
