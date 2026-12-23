// Cross-browser (Chrome MV3 + Firefox MV3) background controller for GW Browser VPN.

const ext = typeof browser !== "undefined" ? browser : chrome;
const isFirefox = typeof browser !== "undefined" && Boolean(browser.proxy && browser.proxy.onRequest);

const DEFAULT_SETTINGS = {
  enabled: false,
  proxyHost: "127.0.0.1",
  proxyPort: 7890,
  controllerUrl: "http://127.0.0.1:9090",
  secret: "",
  proxyGroup: "PROXY",
  bypassDomains: [],
};

let currentSettings = { ...DEFAULT_SETTINGS };

function storageGet(keys) {
  return new Promise((resolve) => {
    const maybePromise = ext.storage.local.get(keys, (res) => resolve(res || {}));
    if (maybePromise && typeof maybePromise.then === "function") {
      maybePromise.then(resolve);
    }
  });
}

function storageSet(items) {
  return new Promise((resolve) => {
    const maybePromise = ext.storage.local.set(items, () => resolve());
    if (maybePromise && typeof maybePromise.then === "function") {
      maybePromise.then(resolve);
    }
  });
}

async function loadSettings() {
  const stored = await storageGet(Object.keys(DEFAULT_SETTINGS));
  currentSettings = {
    ...DEFAULT_SETTINGS,
    ...stored,
    proxyPort: Number(stored.proxyPort || DEFAULT_SETTINGS.proxyPort),
    bypassDomains: Array.isArray(stored.bypassDomains) ? stored.bypassDomains : [],
  };
  return currentSettings;
}

function shouldBypassHost(hostname) {
  if (!hostname) return true;
  const h = hostname.toLowerCase();
  if (h === "localhost" || h === "127.0.0.1" || h === "::1" || h.endsWith(".local")) {
    return true;
  }
  for (const rule of currentSettings.bypassDomains) {
    const clean = rule.trim().toLowerCase().replace(/^\*\./, "");
    if (!clean) continue;
    if (h === clean || h.endsWith("." + clean)) {
      return true;
    }
  }
  return false;
}

// Firefox per-request proxy handler (browser-only, with remote DNS via proxyDNS: true)
function handleFirefoxProxyRequest(requestInfo) {
  if (!currentSettings.enabled) {
    return { type: "direct" };
  }
  try {
    const url = new URL(requestInfo.url);
    if (shouldBypassHost(url.hostname)) {
      return { type: "direct" };
    }
  } catch {
    return { type: "direct" };
  }
  return {
    type: "socks",
    host: currentSettings.proxyHost,
    port: Number(currentSettings.proxyPort),
    proxyDNS: true,
  };
}

if (isFirefox) {
  browser.proxy.onRequest.addListener(handleFirefoxProxyRequest, { urls: ["<all_urls>"] });
}

async function updateBadge(enabled, error = false) {
  const actionApi = ext.action || ext.browserAction;
  if (!actionApi) return;
  if (error) {
    await actionApi.setBadgeText({ text: "ERR" });
    await actionApi.setBadgeBackgroundColor({ color: "#ef4444" });
  } else if (enabled) {
    await actionApi.setBadgeText({ text: "ON" });
    await actionApi.setBadgeBackgroundColor({ color: "#22c55e" });
  } else {
    await actionApi.setBadgeText({ text: "" });
  }
}

async function applyProxyState() {
  if (!isFirefox && chrome.proxy && chrome.proxy.settings) {
    if (currentSettings.enabled) {
      const bypassList = [
        "localhost",
        "127.0.0.1",
        "::1",
        "<local>",
        ...currentSettings.bypassDomains.filter(Boolean),
      ];
      await new Promise((resolve, reject) => {
        chrome.proxy.settings.set(
          {
            value: {
              mode: "fixed_servers",
              rules: {
                singleProxy: {
                  scheme: "socks5",
                  host: currentSettings.proxyHost,
                  port: Number(currentSettings.proxyPort),
                },
                bypassList,
              },
            },
            scope: "regular",
          },
          () => {
            if (chrome.runtime.lastError) reject(new Error(chrome.runtime.lastError.message));
            else resolve();
          }
        );
      });
    } else {
      await new Promise((resolve) => {
        chrome.proxy.settings.clear({ scope: "regular" }, () => resolve());
      });
    }
  }
  await updateBadge(currentSettings.enabled, false);
}

async function mihomoFetch(path, options = {}) {
  const base = (currentSettings.controllerUrl || DEFAULT_SETTINGS.controllerUrl).replace(/\/+$/, "");
  const headers = {
    "Content-Type": "application/json",
    ...(options.headers || {}),
  };
  if (currentSettings.secret) {
    headers["Authorization"] = `Bearer ${currentSettings.secret}`;
  }

  const controller = new AbortController();
  const timeoutMs = options.timeoutMs || 5000;
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  try {
    const resp = await fetch(`${base}${path}`, {
      method: options.method || "GET",
      headers,
      body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
      signal: controller.signal,
    });
    const text = await resp.text();
    let data = null;
    if (text) {
      try {
        data = JSON.parse(text);
      } catch {
        data = text;
      }
    }
    if (!resp.ok) {
      return { ok: false, status: resp.status, error: (data && data.message) || text || `HTTP ${resp.status}` };
    }
    return { ok: true, status: resp.status, data };
  } catch (err) {
    return { ok: false, status: 0, error: err.name === "AbortError" ? "Request timed out" : String(err.message || err) };
  } finally {
    clearTimeout(timer);
  }
}

async function handleMessage(msg) {
  await loadSettings();

  switch (msg.type) {
    case "getSettings":
      return { ok: true, settings: currentSettings };

    case "saveSettings": {
      const next = {
        ...currentSettings,
        ...msg.settings,
        proxyPort: Number((msg.settings && msg.settings.proxyPort) || currentSettings.proxyPort),
      };
      currentSettings = next;
      await storageSet(next);
      await applyProxyState();
      return { ok: true, settings: currentSettings };
    }

    case "setEnabled": {
      currentSettings.enabled = Boolean(msg.enabled);
      await storageSet({ enabled: currentSettings.enabled });
      await applyProxyState();
      return { ok: true, enabled: currentSettings.enabled };
    }

    case "mihomoRequest": {
      return await mihomoFetch(msg.path, {
        method: msg.method || "GET",
        body: msg.body,
        timeoutMs: msg.timeoutMs || 5000,
      });
    }

    default:
      return { ok: false, error: `Unknown message type: ${msg.type}` };
  }
}

ext.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  handleMessage(msg)
    .then(sendResponse)
    .catch((err) => sendResponse({ ok: false, error: String(err.message || err) }));
  return true;
});

// Restore proxy state on browser startup / extension install
loadSettings().then(applyProxyState);
