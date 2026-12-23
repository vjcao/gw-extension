const ext = typeof browser !== "undefined" ? browser : chrome;

function sendBg(msg) {
  return new Promise((resolve) => {
    const maybePromise = ext.runtime.sendMessage(msg, (res) => resolve(res || { ok: false, error: "No response" }));
    if (maybePromise && typeof maybePromise.then === "function") {
      maybePromise.then(resolve);
    }
  });
}

const el = {
  daemonDot: document.getElementById("daemonDot"),
  daemonStatus: document.getElementById("daemonStatus"),
  errorBanner: document.getElementById("errorBanner"),
  mainView: document.getElementById("mainView"),
  settingsView: document.getElementById("settingsView"),
  settingsBtn: document.getElementById("settingsBtn"),
  powerToggle: document.getElementById("powerToggle"),
  powerStateText: document.getElementById("powerStateText"),
  activeNodeText: document.getElementById("activeNodeText"),
  modeBtns: Array.from(document.querySelectorAll(".mode-btn")),
  searchInput: document.getElementById("searchInput"),
  pingAllBtn: document.getElementById("pingAllBtn"),
  nodeList: document.getElementById("nodeList"),
  cfgControllerUrl: document.getElementById("cfgControllerUrl"),
  cfgSecret: document.getElementById("cfgSecret"),
  cfgProxyHost: document.getElementById("cfgProxyHost"),
  cfgProxyPort: document.getElementById("cfgProxyPort"),
  cfgProxyGroup: document.getElementById("cfgProxyGroup"),
  cfgBypassDomains: document.getElementById("cfgBypassDomains"),
  cancelSettingsBtn: document.getElementById("cancelSettingsBtn"),
  saveSettingsBtn: document.getElementById("saveSettingsBtn"),
};

let state = {
  settings: null,
  online: false,
  mode: "rule",
  nodes: [],
  selectedNode: "",
  delays: {},
};

function showError(msg) {
  if (!msg) {
    el.errorBanner.classList.add("hidden");
    el.errorBanner.textContent = "";
    return;
  }
  el.errorBanner.textContent = msg;
  el.errorBanner.classList.remove("hidden");
}

function setOnlineStatus(online, label) {
  state.online = online;
  el.daemonDot.className = `dot ${online ? "online" : "offline"}`;
  el.daemonStatus.className = `pill ${online ? "online" : "offline"}`;
  el.daemonStatus.textContent = label || (online ? "mihomo online" : "daemon offline");
}

function renderPowerCard() {
  const on = Boolean(state.settings && state.settings.enabled);
  el.powerToggle.checked = on;
  el.powerStateText.textContent = on ? "Browser Proxy ON" : "Browser Proxy OFF";
  if (on) {
    el.activeNodeText.textContent = state.selectedNode
      ? `Active: ${state.selectedNode}`
      : `Routing via ${state.settings.proxyHost}:${state.settings.proxyPort}`;
  } else {
    el.activeNodeText.textContent = "Direct browser traffic";
  }
}

function renderModes() {
  for (const btn of el.modeBtns) {
    btn.classList.toggle("active", btn.dataset.mode === state.mode);
  }
}

function renderNodes() {
  const q = el.searchInput.value.trim().toLowerCase();
  const filtered = state.nodes.filter((name) => !q || name.toLowerCase().includes(q));

  if (!state.online) {
    el.nodeList.innerHTML = `<div class="empty-state">Start local mihomo daemon and check Settings (⚙️) for your API secret.</div>`;
    return;
  }
  if (filtered.length === 0) {
    el.nodeList.innerHTML = `<div class="empty-state">No matching nodes.</div>`;
    return;
  }

  el.nodeList.innerHTML = "";
  for (const name of filtered) {
    const btn = document.createElement("button");
    btn.className = `node-item${name === state.selectedNode ? " selected" : ""}`;
    btn.addEventListener("click", () => selectNode(name));

    const nameSpan = document.createElement("span");
    nameSpan.className = "node-name";
    nameSpan.textContent = name;

    const delaySpan = document.createElement("span");
    const delay = state.delays[name];
    delaySpan.className = "node-delay";
    if (delay === "testing") {
      delaySpan.textContent = "...";
    } else if (delay === -1) {
      delaySpan.textContent = "Timed out";
      delaySpan.classList.add("slow");
    } else if (typeof delay === "number" && delay > 0) {
      delaySpan.textContent = `${delay} ms`;
      delaySpan.classList.add("fast");
    } else {
      delaySpan.textContent = "";
    }

    btn.appendChild(nameSpan);
    btn.appendChild(delaySpan);
    el.nodeList.appendChild(btn);
  }
}

async function refreshDaemon() {
  showError("");
  const [cfgRes, proxiesRes] = await Promise.all([
    sendBg({ type: "mihomoRequest", path: "/configs" }),
    sendBg({ type: "mihomoRequest", path: "/proxies" }),
  ]);

  if (!cfgRes.ok) {
    setOnlineStatus(false, cfgRes.status === 401 ? "bad secret" : "daemon offline");
    showError(
      cfgRes.status === 401
        ? "Unauthorized (401): Open ⚙️ Settings and paste your API secret from local/secret.txt."
        : `Cannot reach mihomo at ${state.settings.controllerUrl}. Run: ./daemon/gw-daemon.sh start`
    );
    renderNodes();
    return;
  }

  setOnlineStatus(true, "mihomo online");
  state.mode = (cfgRes.data && cfgRes.data.mode ? String(cfgRes.data.mode).toLowerCase() : "rule");
  renderModes();

  if (proxiesRes.ok && proxiesRes.data && proxiesRes.data.proxies) {
    const groupName = state.settings.proxyGroup || "PROXY";
    const group = proxiesRes.data.proxies[groupName];
    if (group && Array.isArray(group.all)) {
      state.nodes = group.all;
      state.selectedNode = group.now || "";
      // Seed cached delays from mihomo history if available
      for (const n of state.nodes) {
        const p = proxiesRes.data.proxies[n];
        if (p && Array.isArray(p.history) && p.history.length > 0) {
          const last = p.history[p.history.length - 1];
          if (last && typeof last.delay === "number" && last.delay > 0) {
            state.delays[n] = last.delay;
          }
        }
      }
    } else {
      showError(`Proxy group "${groupName}" not found in mihomo config.`);
    }
  }

  renderPowerCard();
  renderNodes();
}

async function selectNode(name) {
  const groupName = encodeURIComponent(state.settings.proxyGroup || "PROXY");
  const res = await sendBg({
    type: "mihomoRequest",
    method: "PUT",
    path: `/proxies/${groupName}`,
    body: { name },
  });
  if (!res.ok) {
    showError(`Failed to switch node: ${res.error}`);
    return;
  }
  state.selectedNode = name;
  renderPowerCard();
  renderNodes();
}

async function setMode(mode) {
  const res = await sendBg({
    type: "mihomoRequest",
    method: "PATCH",
    path: "/configs",
    body: { mode },
  });
  if (!res.ok) {
    showError(`Failed to switch mode: ${res.error}`);
    return;
  }
  state.mode = mode;
  renderModes();
}

async function pingAllNodes() {
  if (!state.online || state.nodes.length === 0) return;
  el.pingAllBtn.disabled = true;
  el.pingAllBtn.textContent = "Testing...";

  const targets = state.nodes.filter((n) => n !== "DIRECT" && n !== "REJECT" && n !== "AUTO-FASTEST");
  for (const n of targets) state.delays[n] = "testing";
  renderNodes();

  const concurrency = 6;
  let idx = 0;
  async function worker() {
    while (idx < targets.length) {
      const name = targets[idx++];
      const path = `/proxies/${encodeURIComponent(name)}/delay?timeout=4000&url=${encodeURIComponent("https://www.gstatic.com/generate_204")}`;
      const res = await sendBg({ type: "mihomoRequest", path, timeoutMs: 5000 });
      state.delays[name] = res.ok && res.data && typeof res.data.delay === "number" ? res.data.delay : -1;
      renderNodes();
    }
  }

  await Promise.all(Array.from({ length: Math.min(concurrency, targets.length) }, worker));
  el.pingAllBtn.disabled = false;
  el.pingAllBtn.textContent = "Test";
}

function toggleSettings(show) {
  el.settingsView.classList.toggle("hidden", !show);
  el.mainView.classList.toggle("hidden", show);
  if (show && state.settings) {
    el.cfgControllerUrl.value = state.settings.controllerUrl || "";
    el.cfgSecret.value = state.settings.secret || "";
    el.cfgProxyHost.value = state.settings.proxyHost || "127.0.0.1";
    el.cfgProxyPort.value = String(state.settings.proxyPort || 7890);
    el.cfgProxyGroup.value = state.settings.proxyGroup || "PROXY";
    el.cfgBypassDomains.value = (state.settings.bypassDomains || []).join(", ");
  }
}

// Event Listeners
el.powerToggle.addEventListener("change", async () => {
  const res = await sendBg({ type: "setEnabled", enabled: el.powerToggle.checked });
  if (res.ok) {
    state.settings.enabled = res.enabled;
    renderPowerCard();
  } else {
    showError(`Proxy toggle failed: ${res.error}`);
    el.powerToggle.checked = !el.powerToggle.checked;
  }
});

for (const btn of el.modeBtns) {
  btn.addEventListener("click", () => setMode(btn.dataset.mode));
}

el.searchInput.addEventListener("input", renderNodes);
el.pingAllBtn.addEventListener("click", pingAllNodes);
el.settingsBtn.addEventListener("click", () => toggleSettings(el.settingsView.classList.contains("hidden")));
el.cancelSettingsBtn.addEventListener("click", () => toggleSettings(false));

el.saveSettingsBtn.addEventListener("click", async () => {
  const bypassDomains = el.cfgBypassDomains.value
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);

  const res = await sendBg({
    type: "saveSettings",
    settings: {
      controllerUrl: el.cfgControllerUrl.value.trim() || "http://127.0.0.1:9090",
      secret: el.cfgSecret.value.trim(),
      proxyHost: el.cfgProxyHost.value.trim() || "127.0.0.1",
      proxyPort: Number(el.cfgProxyPort.value) || 7890,
      proxyGroup: el.cfgProxyGroup.value.trim() || "PROXY",
      bypassDomains,
    },
  });
  if (res.ok) {
    state.settings = res.settings;
    toggleSettings(false);
    await refreshDaemon();
  } else {
    showError(`Failed to save settings: ${res.error}`);
  }
});

// Init
(async function init() {
  const res = await sendBg({ type: "getSettings" });
  if (res.ok) {
    state.settings = res.settings;
    renderPowerCard();
    await refreshDaemon();
  } else {
    showError(`Init error: ${res.error}`);
  }
})();
