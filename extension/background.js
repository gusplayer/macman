// Macman: puts tabs you are not using to sleep (chrome.tabs.discard) when the Mac runs short of
// memory. A sleeping tab keeps its place, title and history and reloads when you open it again.
// Never touched: the tab in front of each window, pinned tabs, tabs playing audio, and tabs the
// browser marks as not discardable (forms with unsaved text).

const RULES = [
  // available memory below this share of the total -> tabs idle longer than this many minutes
  { below: 0.08, idleMin: 2 },
  { below: 0.15, idleMin: 15 },
  { below: 1.01, idleMin: 240 },   // always: tabs untouched for 4 hours
];

async function memoryRatio() {
  const m = await chrome.system.memory.getInfo();
  return m.availableCapacity / m.capacity;
}

async function sweep() {
  const ratio = await memoryRatio();
  const rule = RULES.find((r) => ratio < r.below);
  const cutoff = Date.now() - rule.idleMin * 60 * 1000;
  const tabs = await chrome.tabs.query({ active: false, pinned: false, audible: false, discarded: false });
  let slept = 0;
  for (const t of tabs) {
    if (t.autoDiscardable === false || !t.lastAccessed || t.lastAccessed > cutoff) continue;
    try {
      await chrome.tabs.discard(t.id);
      slept++;
    } catch (e) {
      // the tab closed or became active meanwhile
    }
  }
  const asleep = (await chrome.tabs.query({ discarded: true })).length;
  chrome.action.setBadgeText({ text: asleep ? String(asleep) : "" });
  chrome.action.setBadgeBackgroundColor({ color: "#6b7280" });
  chrome.action.setTitle({
    title: `Macman: ${asleep} pestañas dormidas · memoria libre ${Math.round(ratio * 100)}%` +
      (slept ? ` · ahora dormí ${slept}` : ""),
  });
}

chrome.runtime.onInstalled.addListener(() => chrome.alarms.create("sweep", { periodInMinutes: 1 }));
chrome.runtime.onStartup.addListener(() => chrome.alarms.create("sweep", { periodInMinutes: 1 }));
chrome.alarms.onAlarm.addListener((a) => { if (a.name === "sweep") sweep(); });
// clicking the icon sweeps right away with the current rule
chrome.action.onClicked.addListener(() => sweep());
