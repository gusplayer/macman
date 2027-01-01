// The panel: asks this Mac for its summary (bin/summary.py) and shows it. It never changes anything there.
"use strict";

const EVERY = 15000;
const main = document.getElementById("main");
let texts = {}, last = null, timer = null, asking = false;

// Names can contain anything: they are always text, never HTML.
function el(tag, cls, ...kids) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  for (const k of kids) if (k !== null && k !== undefined) e.append(k);
  return e;
}
const t = (key, ...data) => data.reduce((s, d) => s.replace("%s", () => d), texts[key] || key);

function key(value) {
  try {
    if (value === undefined) return localStorage.getItem("key");
    value === null ? localStorage.removeItem("key") : localStorage.setItem("key", value);
  } catch { /* private browsing: it works until the page is closed */ }
  return key.now = value === undefined ? key.now : value;
}

const number = (n, digits = 0) => n.toLocaleString(texts.lang, { minimumFractionDigits: digits, maximumFractionDigits: digits });
const memory = mb => mb >= 1024 ? number(mb / 1024, 1) + " GB" : number(mb) + " MB";
const money = n => "$" + number(n, 2);
function ago(secs) {
  if (secs < 60) return t("now");
  if (secs < 3600) return t("mins", Math.floor(secs / 60));
  if (secs < 172800) return t("hours", Math.floor(secs / 3600));
  return t("days", Math.floor(secs / 86400));
}
function when(at) {
  const d = new Date(at * 1000), today = d.toDateString() === new Date().toDateString();
  return d.toLocaleString(texts.lang, today ? { hour: "numeric", minute: "2-digit" } : { weekday: "short", hour: "numeric", minute: "2-digit" });
}

const card = (title, ...kids) => el("section", "card", el("h2", "", title), ...kids);
const level = (l, text) => el("span", "level " + l, text);
function row(name, detail, right, below, cls = "") {
  return el("div", "row " + cls, el("div", "", el("div", "name", name), el("div", "soft", detail)),
    el("div", "num", right, below ? el("div", "soft", below) : null));
}
function meter(name, pct, l, detail, note) {
  const fill = el("i", l === "ok" ? "" : l), track = el("div", "track", fill);
  pct = Math.max(0, Math.min(100, Math.round(pct)));
  fill.style.width = pct + "%";
  track.setAttribute("role", "meter");
  track.setAttribute("aria-label", name);
  track.setAttribute("aria-valuemin", 0); track.setAttribute("aria-valuemax", 100); track.setAttribute("aria-valuenow", pct);
  return el("div", "meter", el("div", "top", el("span", "name", name), note), track, el("div", "soft num", detail));
}

function theMac(h) {
  const rows = [
    meter(t("memory"), 100 * h.memory.used_mb / h.memory.total_mb, h.memory.level,
      t("of", memory(h.memory.used_mb), memory(h.memory.total_mb)) + " · " + t("swap") + " " + memory(h.swap.used_mb),
      level(h.memory.level, t("level_" + h.memory.level))),
    meter(t("disk"), 100 * (1 - h.disk.free_gb / h.disk.total_gb), h.disk.level,
      t("free", number(h.disk.free_gb) + " GB", number(h.disk.total_gb) + " GB"), level(h.disk.level, t("level_" + h.disk.level))),
  ];
  if (h.cpu.load !== null) rows.push(meter(t("cpu"), 100 * h.cpu.load / h.cpu.cores, h.cpu.level,
    t("load", number(h.cpu.load, 1), h.cpu.cores), level(h.cpu.level, t("level_" + h.cpu.level))));
  if (h.battery) rows.push(meter(t("battery"), h.battery.pct, "ok", t(h.battery.plugged ? "plugged" : "unplugged"), el("span", "num", h.battery.pct + " %")));
  return card(t("mac"), ...rows);
}

function sessions(list) {
  if (!list.length) return card(t("sessions"), el("p", "soft", t("no_sessions")));
  return card(t("sessions"), ...list.map(s => row(s.project, t(s.state) + " · " + ago(s.idle_s) + " · " + s.account,
    memory(s.memory_mb), money(s.usd), s.state === "asking" ? "asking" : "")));
}

function limits(list) {
  const rows = [];
  for (const a of list) for (const w of a.windows) {
    const next = w.full_at ? t("full", when(w.full_at)) : w.resets_at ? t("resets", when(w.resets_at)) : "";
    rows.push(meter(a.account + " · " + t("window_" + w.id), w.used_pct, w.level, next, el("span", "num", w.used_pct + " %")));
  }
  return rows.length ? card(t("limits"), ...rows) : null;
}

function alerts(list) {
  if (!list.length) return card(t("alerts"), el("p", "soft", t("no_alerts")));
  const kinds = { info: "info", warn: "busy", critical: "danger" }, now = Date.now() / 1000;
  const over = a => a.level === "info" && (a.topic === "memory" || a.topic === "disk");
  return card(t("alerts"), ...list.map(a => row(t("topic_" + a.topic), ago(now - a.at),
    over(a) ? level("ok", t("alert_over")) : level(kinds[a.level], t("alert_" + a.level)))));
}

function show(d, offline) {
  const wait = d.sessions.filter(s => s.state === "asking").length;
  const title = wait === 1 ? t("asking_one") : wait ? t("asking_many", wait) : t(d.health.level);
  const secs = Date.now() / 1000 - d.generated_at;
  const head = el("header", "", el("h1", "", offline ? t("offline") : title));
  if (offline) {
    const p = el("p", "", t("offline_why") + " " + (secs < 60 ? t("last_now") : t("last", ago(secs))));
    p.setAttribute("role", "alert");
    head.append(p);
  } else {
    if (wait) head.append(el("p", "", t(d.health.level)));
    head.append(el("p", "soft", ago(secs)));
  }
  main.className = offline ? "stale" : "";
  main.replaceChildren(head, el("div", "columns",
    el("div", "stack", sessions(d.sessions), limits(d.limits)),
    el("div", "stack", theMac(d.health), alerts(d.alerts),
      card(t("spend"), row(t("spend_24h"), "", money(d.spend.usd_24h)), row(t("spend_7d"), "", money(d.spend.usd_7d))))));
}

function askForCode() {
  clearTimeout(timer);
  const input = el("input"), button = el("button", "", t("pair_button")), error = el("p"), label = el("label", "", t("pair_code"));
  input.id = "code"; label.htmlFor = "code"; error.setAttribute("role", "alert");
  Object.assign(input, { autocomplete: "one-time-code", autocapitalize: "characters", spellcheck: false, maxLength: 9, required: true });
  const form = el("form", "", label, input, button, error);
  form.addEventListener("submit", async e => {
    e.preventDefault();
    button.disabled = true;
    error.textContent = "";
    try {
      const r = await fetch("/pair", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: input.value }) });
      if (r.ok) { key((await r.json()).key); main.replaceChildren(el("p", "soft", t("loading"))); return refresh(); }
      error.textContent = t("pair_wrong");
    } catch { error.textContent = t("offline") + ". " + t("offline_why"); }
    button.disabled = false;
    input.select();
  });
  main.className = "";
  main.replaceChildren(el("header", "", el("h1", "", t("pair_title")), el("p", "soft", t("pair_help"))), form);
  input.focus();
}

async function refresh() {
  clearTimeout(timer);
  if (document.hidden || asking) return;          // nobody is looking: the Mac is left alone
  if (!key()) return askForCode();
  asking = true;
  try {
    const r = await fetch("/summary.json", { headers: { Authorization: "Bearer " + key() }, signal: AbortSignal.timeout(20000) });
    if (r.status === 401) { key(null); last = null; return askForCode(); }
    if (!r.ok) throw new Error(r.status);
    last = await r.json();
    show(last, false);
  } catch {
    if (last) show(last, true); else main.replaceChildren(el("header", "", el("h1", "", t("offline")), el("p", "", t("offline_why"))));
  } finally { asking = false; }
  timer = setTimeout(refresh, EVERY);
}

async function start() {
  try {
    texts = await (await fetch("/texts.json")).json();
    document.documentElement.lang = texts.lang;
  } catch { return setTimeout(start, 5000); }
  main.replaceChildren(el("p", "soft", t("loading")));
  refresh();
}
document.addEventListener("visibilitychange", refresh);
start();
