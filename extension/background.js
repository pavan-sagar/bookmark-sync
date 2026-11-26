// BookmarkSync Bridge
//
// Once a minute this asks the BookmarkSync native host for changes. The host
// compares Safari with the live Chrome tree and sends back the operations
// needed to make Chrome match. Applying them through chrome.bookmarks means
// Chrome Sync sees a normal local edit, so deletions reach the account and stay
// deleted.

const HOST = "com.pavansagar.bookmarksync";
const ROOTS = { bar: "1", menu: "2" };
let running = false;

async function poll() {
  if (running) return;
  running = true;

  try {
    const tree = await chrome.bookmarks.getTree();
    await exchange(tree);
    await chrome.action.setBadgeText({ text: "" });
    await chrome.action.setTitle({ title: "BookmarkSync Bridge — connected" });
  } catch (error) {
    const message = error && error.message ? error.message : String(error);
    console.warn("BookmarkSync:", message);
    await chrome.action.setBadgeBackgroundColor({ color: "#C0392B" });
    await chrome.action.setBadgeText({ text: "!" });
    await chrome.action.setTitle({ title: "BookmarkSync Bridge — " + message });
  } finally {
    running = false;
  }
}

function exchange(tree) {
  return new Promise((resolve, reject) => {
    let port;
    try {
      port = chrome.runtime.connectNative(HOST);
    } catch (error) {
      reject(error);
      return;
    }

    let settled = false;

    port.onMessage.addListener(async (message) => {
      try {
        if (message.cmd === "ops") {
          const failed = await applyOps(message);
          port.postMessage({ cmd: "done", failed });
        } else if (message.cmd === "ack") {
          settled = true;
          port.disconnect();
          resolve();
        } else if (message.cmd === "error") {
          settled = true;
          port.disconnect();
          reject(new Error(message.message || "BookmarkSync host error"));
        }
      } catch (error) {
        settled = true;
        try { port.disconnect(); } catch (_) {}
        reject(error);
      }
    });

    port.onDisconnect.addListener(() => {
      if (settled) return;
      const error = chrome.runtime.lastError;
      reject(new Error(error ? error.message : "BookmarkSync host disconnected"));
    });

    port.postMessage({ cmd: "sync", tree });
  });
}

async function applyOps(message) {
  const failed = [];
  const allowed = await allowedNodeIds();

  for (const op of message.removes || []) {
    try {
      const matches = await chrome.bookmarks.search({ url: op.url });
      for (const node of matches) {
        if (allowed.has(node.id)) await chrome.bookmarks.remove(node.id);
      }
    } catch (error) {
      failed.push(op.key);
    }
  }

  for (const op of message.creates || []) {
    try {
      const parentId = await ensureFolder(op.root, op.folders || []);
      await chrome.bookmarks.create({ parentId, title: op.title, url: op.url });
    } catch (error) {
      failed.push(op.key);
    }
  }

  return failed;
}

// Only touch the two roots BookmarkSync owns; leave mobile bookmarks alone.
async function allowedNodeIds() {
  const ids = new Set();
  for (const rootId of Object.values(ROOTS)) {
    const [subtree] = await chrome.bookmarks.getSubTree(rootId);
    const walk = (node) => {
      ids.add(node.id);
      for (const child of node.children || []) walk(child);
    };
    walk(subtree);
  }
  return ids;
}

async function ensureFolder(root, folders) {
  let parentId = ROOTS[root] || ROOTS.menu;
  for (const name of folders) {
    const children = await chrome.bookmarks.getChildren(parentId);
    const existing = children.find(
      (node) => !node.url && node.title.toLowerCase() === name.toLowerCase()
    );
    if (existing) {
      parentId = existing.id;
    } else {
      const created = await chrome.bookmarks.create({ parentId, title: name });
      parentId = created.id;
    }
  }
  return parentId;
}

chrome.alarms.create("bookmarksync", { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === "bookmarksync") poll();
});
chrome.runtime.onStartup.addListener(poll);
chrome.runtime.onInstalled.addListener(poll);
poll();
