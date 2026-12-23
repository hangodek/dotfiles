const NATIVE_HOST = "com.han.spotify_bridge";
const SPOTIFY_URL = "https://open.spotify.com/*";

let nativePort = null;
let connectInFlight = null;
let reconnectTimer = null;
let activeSpotifyTabId = null;

function clearReconnect() {
  if (reconnectTimer !== null) {
    clearTimeout(reconnectTimer);
    reconnectTimer = null;
  }
}

function scheduleReconnect(delayMs) {
  if (reconnectTimer !== null) return;
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    ensureNativeConnection();
  }, delayMs);
}

async function findSpotifyTab() {
  const tabs = await chrome.tabs.query({ url: SPOTIFY_URL });
  if (!tabs || tabs.length === 0) return null;

  if (activeSpotifyTabId !== null) {
    const remembered = tabs.find((t) => t.id === activeSpotifyTabId);
    if (remembered) return remembered;
  }

  const audible = tabs.find((t) => t.audible);
  if (audible) return audible;

  const active = tabs.find((t) => t.active);
  return active || tabs[0];
}

function postToNative(msg) {
  if (!nativePort) return false;
  try {
    nativePort.postMessage(msg);
    return true;
  } catch (_err) {
    nativePort = null;
    return false;
  }
}

async function ensureContentInjected(tabId) {
  try {
    await chrome.scripting.executeScript({
      target: { tabId },
      world: "MAIN",
      files: ["page_hook.js"],
    });
  } catch (_err) {}
  try {
    await chrome.scripting.executeScript({
      target: { tabId },
      files: ["content.js"],
    });
  } catch (_err) {}
}

async function sendTabRpc(tabId, method, params) {
  try {
    return await chrome.tabs.sendMessage(tabId, {
      type: "han_spotify_rpc",
      method,
      params,
    });
  } catch (err) {
    await ensureContentInjected(tabId);
    return await chrome.tabs.sendMessage(tabId, {
      type: "han_spotify_rpc",
      method,
      params,
    });
  }
}

async function handleNativeRequest(req) {
  if (!req || typeof req !== "object") return;
  const reqId = req.id || "";
  const method = String(req.method || "");
  const params = req.params && typeof req.params === "object" ? req.params : {};

  if (method === "ping") {
    const tab = await findSpotifyTab();
    postToNative({ id: reqId, ok: true, result: { pong: true, hasTab: !!tab } });
    return;
  }

  if (method === "reloadExtension") {
    postToNative({ id: reqId, ok: true, result: { reloading: true } });
    setTimeout(() => chrome.runtime.reload(), 80);
    return;
  }

  if (method === "reloadTab") {
    const tab = await findSpotifyTab();
    if (!tab || tab.id === undefined) {
      postToNative({ id: reqId, ok: false, error: "no_spotify_tab" });
      return;
    }
    await chrome.tabs.reload(tab.id);
    postToNative({ id: reqId, ok: true, result: { reloadedTab: tab.id } });
    return;
  }

  const tab = await findSpotifyTab();
  if (!tab || tab.id === undefined) {
    postToNative({ id: reqId, ok: false, error: "no_spotify_tab" });
    return;
  }

  activeSpotifyTabId = tab.id;
  try {
    const reply = await sendTabRpc(tab.id, method, params);
    if (reply && reply.ok) {
      postToNative({ id: reqId, ok: true, result: reply.result || {} });
    } else {
      postToNative({
        id: reqId,
        ok: false,
        error: (reply && reply.error) || "content_error",
      });
    }
  } catch (err) {
    postToNative({
      id: reqId,
      ok: false,
      error: err && err.message ? err.message : "tab_unreachable",
    });
  }
}

// Startup events call this concurrently; share one attempt so only one native host is spawned.
function ensureNativeConnection() {
  if (nativePort) return Promise.resolve();
  if (!connectInFlight) {
    connectInFlight = openNativeConnection().finally(() => {
      connectInFlight = null;
    });
  }
  return connectInFlight;
}

// Request an initial snapshot immediately (injecting content.js if tab was open pre-install).
async function pushInitialSnapshot(tabId) {
  try {
    const snap = await sendTabRpc(tabId, "getState", { includeLibrary: true });
    if (snap && snap.ok) {
      postToNative({ type: "state", data: snap.result });
    }
  } catch (_err) {
    // Content script may still be initializing; it will push when ready.
  }
}

async function openNativeConnection() {
  const tab = await findSpotifyTab();
  if (!tab || nativePort) return;

  try {
    const port = chrome.runtime.connectNative(NATIVE_HOST);
    nativePort = port;
    clearReconnect();

    port.onMessage.addListener((msg) => {
      handleNativeRequest(msg);
    });

    port.onDisconnect.addListener(() => {
      if (nativePort && nativePort !== port) return;
      nativePort = null;
      findSpotifyTab().then((t) => {
        if (t) scheduleReconnect(2000);
      });
    });

    void pushInitialSnapshot(tab.id);
  } catch (_err) {
    nativePort = null;
    scheduleReconnect(3000);
  }
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || typeof msg !== "object") return false;
  if (sender && sender.tab && sender.tab.id !== undefined) {
    activeSpotifyTabId = sender.tab.id;
  }

  if (msg.type === "han_spotify_state") {
    (async () => {
      await ensureNativeConnection();
      postToNative({ type: "state", data: msg.data || {} });
    })();
    sendResponse({ ok: true });
    return false;
  }

  if (msg.type === "han_spotify_hello") {
    ensureNativeConnection().then(() => sendResponse({ ok: true }));
    return true;
  }

  return false;
});

chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  if (tab && typeof tab.url === "string" && tab.url.startsWith("https://open.spotify.com/")) {
    activeSpotifyTabId = tabId;
    if (changeInfo.status === "complete") {
      ensureNativeConnection();
    }
  }
});

chrome.tabs.onRemoved.addListener(async (tabId) => {
  if (tabId === activeSpotifyTabId) activeSpotifyTabId = null;
  const tab = await findSpotifyTab();
  if (!tab && nativePort) {
    postToNative({
      type: "state",
      data: { connected: false, tabOpen: false },
    });
    try {
      nativePort.disconnect();
    } catch (_err) {}
    nativePort = null;
    clearReconnect();
  }
});

chrome.runtime.onStartup.addListener(() => {
  ensureNativeConnection();
});

chrome.runtime.onInstalled.addListener(() => {
  findSpotifyTab().then((tab) => {
    if (tab && tab.id !== undefined) {
      ensureContentInjected(tab.id).then(() => ensureNativeConnection());
    }
  });
});

ensureNativeConnection();
