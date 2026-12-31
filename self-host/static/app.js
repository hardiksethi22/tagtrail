(() => {
  "use strict";

  const state = {
    devices: [],
    selectedId: null,
    sightings: [],
    window: "24h",
    apple2faMethod: "trusted_device",
    map: { lat: 20, lon: 0, zoom: 2, dragging: false, lastX: 0, lastY: 0 },
    tiles: new Map(),
  };

  const el = (id) => document.getElementById(id);
  let sightingsRequest = 0;
  let sessionGeneration = 0;

  function toast(msg) {
    const node = el("status-toast");
    node.textContent = msg;
    node.hidden = false;
    clearTimeout(toast._t);
    toast._t = setTimeout(() => { node.hidden = true; }, 4500);
  }

  async function api(path, opts = {}) {
    const requestSession = sessionGeneration;
    const res = await fetch(path, {
      credentials: "same-origin",
      headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
      ...opts,
    });
    const data = await res.json().catch(() => ({}));
    if (res.status === 401 && path !== "/api/login") {
      if (requestSession === sessionGeneration) showLogin();
      throw new Error("Please unlock your workspace.");
    }
    if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
    return data;
  }

  function showLogin() {
    sessionGeneration++;
    sightingsRequest++;
    clearTimeout(toast._t);
    toast._t = null;
    state.devices = [];
    state.selectedId = null;
    state.sightings = [];
    state.apple2faMethod = "trusted_device";
    state.map = { lat: 20, lon: 0, zoom: 2, dragging: false, lastX: 0, lastY: 0 };
    state.tiles.clear();
    el("login-screen").hidden = false;
    el("login-error").textContent = "";
    el("login-error").hidden = true;
    el("app").hidden = true;
    el("device-list").replaceChildren();
    el("sighting-list").replaceChildren();
    el("sighting-count").textContent = "0";
    el("hero-card").hidden = true;
    el("status-toast").hidden = true;
    el("google-status").textContent = "Trackers & Android phones";
    el("apple-status").textContent = "iPhones, Macs, Watches & AirTags";
    el("apple-accessories").replaceChildren();
    el("export-csv").href = "/api/export.csv";
    el("apple-email").value = "";
    el("apple-password").value = "";
    el("apple-2fa-code").value = "";
    el("apple-2fa-form").hidden = true;
    if (el("connections-dialog").open) el("connections-dialog").close();
  }

  function showApp() {
    el("login-screen").hidden = true;
    el("app").hidden = false;
    resizeCanvas();
  }

  function relTime(ms) {
    if (ms == null) return "No sightings";
    const diff = Math.max(0, Math.round((Date.now() - ms) / 1000));
    if (diff < 60) return "just now";
    if (diff < 3600) return `${Math.round(diff / 60)}m ago`;
    if (diff < 86400) return `${Math.round(diff / 3600)}h ago`;
    return `${Math.round(diff / 86400)}d ago`;
  }

  function sightingTime(sighting) {
    const hasProviderTime = sighting.provider_timestamp_ms != null;
    return `${hasProviderTime ? "Reported" : "Recorded"} ${relTime(sighting.provider_timestamp_ms ?? sighting.ingested_at_ms)}`;
  }

  function formatCoord(lat, lon) {
    return `${lat.toFixed(5)}, ${lon.toFixed(5)}`;
  }

  // Minimal Web Mercator canvas renderer (zero external JS/CDN dependencies).
  function lonToX(lon, zoom) { return ((lon + 180) / 360) * 256 * Math.pow(2, zoom); }
  function latToY(lat, zoom) {
    const clamped = Math.max(-85.0511, Math.min(85.0511, lat));
    const rad = (clamped * Math.PI) / 180;
    return ((1 - Math.log(Math.tan(rad) + 1 / Math.cos(rad)) / Math.PI) / 2) * 256 * Math.pow(2, zoom);
  }
  function xToLon(x, zoom) { return (x / (256 * Math.pow(2, zoom))) * 360 - 180; }
  function yToLat(y, zoom) {
    const n = Math.PI - (2 * Math.PI * y) / (256 * Math.pow(2, zoom));
    return (180 / Math.PI) * Math.atan(0.5 * (Math.exp(n) - Math.exp(-n)));
  }

  function cssVar(name) {
    return getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  }

  function getTile(z, x, y) {
    const key = `${z}/${x}/${y}`;
    if (state.tiles.has(key)) return state.tiles.get(key);
    const img = new Image();
    img.crossOrigin = "anonymous";
    const entry = { img, ready: false, failed: false };
    img.onload = () => { entry.ready = true; drawMap(); };
    img.onerror = () => { entry.failed = true; };
    img.src = `https://tile.openstreetmap.org/${z}/${x}/${y}.png`;
    if (state.tiles.size > 160) {
      const oldest = state.tiles.keys().next().value;
      state.tiles.delete(oldest);
    }
    state.tiles.set(key, entry);
    return entry;
  }

  function resizeCanvas() {
    const canvas = el("map-canvas");
    const rect = canvas.getBoundingClientRect();
    const dpr = window.devicePixelRatio || 1;
    canvas.width = Math.max(1, Math.floor(rect.width * dpr));
    canvas.height = Math.max(1, Math.floor(rect.height * dpr));
    drawMap();
  }

  function drawMap() {
    const canvas = el("map-canvas");
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    const dpr = window.devicePixelRatio || 1;
    const w = canvas.width / dpr;
    const h = canvas.height / dpr;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    ctx.fillStyle = cssVar("--canvas");
    ctx.fillRect(0, 0, w, h);

    const z = Math.round(state.map.zoom);
    const scale = Math.pow(2, state.map.zoom - z);
    const tileSize = 256 * scale;
    const cx = lonToX(state.map.lon, state.map.zoom);
    const cy = latToY(state.map.lat, state.map.zoom);
    const maxTile = Math.pow(2, z);

    const x0 = Math.floor((cx - w / 2) / tileSize);
    const x1 = Math.floor((cx + w / 2) / tileSize);
    const y0 = Math.floor((cy - h / 2) / tileSize);
    const y1 = Math.floor((cy + h / 2) / tileSize);

    const isDark = window.matchMedia("(prefers-color-scheme: dark)").matches;
    ctx.save();
    if (isDark) ctx.filter = "invert(0.92) hue-rotate(180deg) saturate(0.75) brightness(0.88)";
    for (let tx = x0; tx <= x1; tx++) {
      for (let ty = y0; ty <= y1; ty++) {
        if (ty < 0 || ty >= maxTile) continue;
        const wrappedX = ((tx % maxTile) + maxTile) % maxTile;
        const px = tx * tileSize - (cx - w / 2);
        const py = ty * tileSize - (cy - h / 2);
        const tile = getTile(z, wrappedX, ty);
        if (tile.ready) {
          ctx.drawImage(tile.img, px, py, tileSize + 0.5, tileSize + 0.5);
        } else {
          ctx.strokeStyle = cssVar("--hairline");
          ctx.strokeRect(px, py, tileSize, tileSize);
        }
      }
    }
    ctx.restore();

    const geo = state.sightings
      .filter((s) => s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude))
      .slice()
      .reverse();

    const accent = cssVar("--accent");
    const surface = cssVar("--surface");
    if (geo.length > 1) {
      ctx.beginPath();
      geo.forEach((s, idx) => {
        const px = lonToX(s.longitude, state.map.zoom) - (cx - w / 2);
        const py = latToY(s.latitude, state.map.zoom) - (cy - h / 2);
        if (idx === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      });
      ctx.strokeStyle = surface;
      ctx.lineWidth = 5;
      ctx.lineJoin = "round";
      ctx.lineCap = "round";
      ctx.stroke();

      ctx.strokeStyle = accent;
      ctx.lineWidth = 2.6;
      ctx.stroke();
    }

    geo.forEach((s, idx) => {
      const px = lonToX(s.longitude, state.map.zoom) - (cx - w / 2);
      const py = latToY(s.latitude, state.map.zoom) - (cy - h / 2);
      const isLatest = idx === geo.length - 1;
      if (isLatest && Number.isFinite(s.accuracy) && s.accuracy > 0) {
        const metersPerPx = (156543.03392 * Math.cos((s.latitude * Math.PI) / 180)) / Math.pow(2, state.map.zoom);
        const rad = Math.max(8, Math.min(220, s.accuracy / Math.max(metersPerPx, 0.1)));
        ctx.beginPath();
        ctx.arc(px, py, rad, 0, Math.PI * 2);
        ctx.fillStyle = isDark ? "rgba(120, 174, 255, 0.16)" : "rgba(29, 78, 137, 0.12)";
        ctx.fill();
        ctx.strokeStyle = accent;
        ctx.lineWidth = 1;
        ctx.stroke();
      }
      ctx.beginPath();
      ctx.arc(px, py, isLatest ? 7.5 : 4.2, 0, Math.PI * 2);
      ctx.fillStyle = isLatest ? accent : surface;
      ctx.fill();
      ctx.strokeStyle = isLatest ? surface : accent;
      ctx.lineWidth = isLatest ? 2.5 : 1.75;
      ctx.stroke();
    });
  }

  function fitTrail() {
    const geo = state.sightings.filter((s) => s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude));
    if (!geo.length) {
      drawMap();
      return;
    }
    const lats = geo.map((s) => s.latitude);
    const lons = geo.map((s) => s.longitude);
    const minLat = Math.min(...lats), maxLat = Math.max(...lats);
    const minLon = Math.min(...lons), maxLon = Math.max(...lons);
    state.map.lat = (minLat + maxLat) / 2;
    state.map.lon = (minLon + maxLon) / 2;
    const span = Math.max(maxLat - minLat, maxLon - minLon);
    if (span < 0.002) state.map.zoom = 15;
    else if (span < 0.01) state.map.zoom = 14;
    else if (span < 0.04) state.map.zoom = 12;
    else if (span < 0.15) state.map.zoom = 10;
    else if (span < 1) state.map.zoom = 8;
    else state.map.zoom = 4;
    drawMap();
  }

  function renderDevices() {
    const list = el("device-list");
    list.replaceChildren();
    if (!state.devices.length) {
      const p = document.createElement("p");
      p.className = "muted";
      p.style.padding = "12px";
      p.textContent = "No devices yet. Open Accounts to import secrets.json, connect iCloud, or import an AirTag keyfile.";
      list.appendChild(p);
      el("hero-card").hidden = true;
      return;
    }
    state.devices.forEach((d) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "device-row" + (d.id === state.selectedId ? " is-selected" : "");
      btn.setAttribute("aria-current", d.id === state.selectedId ? "true" : "false");

      const top = document.createElement("div");
      top.className = "device-row-top";
      const name = document.createElement("span");
      name.className = "device-row-name";
      name.textContent = d.name;
      const badge = document.createElement("span");
      badge.className = `badge is-${d.network}`;
      badge.textContent = d.kind === "phone" ? "Phone" : d.network;
      top.append(name, badge);

      const sub = document.createElement("span");
      sub.className = "device-row-sub mono";
      if (d.latest_time_ms == null) {
        sub.textContent = "No sightings";
      } else if (d.latest_provider_timestamp_ms === undefined) {
        sub.textContent = relTime(d.latest_time_ms);
      } else {
        sub.textContent = `${d.latest_provider_timestamp_ms != null ? "Reported" : "Recorded"} ${relTime(d.latest_time_ms)}`;
      }

      btn.append(top, sub);
      btn.addEventListener("click", () => selectDevice(d.id));
      list.appendChild(btn);
    });
  }

  function renderHero() {
    const d = state.devices.find((item) => item.id === state.selectedId);
    const card = el("hero-card");
    if (!d) { card.hidden = true; return; }
    card.hidden = false;
    el("hero-name").textContent = d.name;
    el("hero-network").textContent = `${d.network} · ${d.kind}`;
    el("hero-network").className = `badge is-${d.network}`;
    const latest = state.sightings[0];
    el("hero-meta").textContent = latest
      ? (latest.kind === "geographic"
          ? `${formatCoord(latest.latitude, latest.longitude)} · ${sightingTime(latest)}`
          : `${latest.semantic_label} · ${sightingTime(latest)}`)
      : "No sightings in this window";
    const isAirTag = d.id.startsWith("airtag:");
    const isApple = d.profile_id === "apple-profile";
    el("sound-btn").disabled = isAirTag;
    el("stop-sound-btn").hidden = isApple;
    el("export-csv").href = `/api/export.csv?device_id=${encodeURIComponent(d.id)}`;
  }

  function renderSightings(emptyMessage = "No sightings recorded in this window.") {
    const list = el("sighting-list");
    list.replaceChildren();
    el("sighting-count").textContent = String(state.sightings.length);
    if (!state.sightings.length) {
      const p = document.createElement("p");
      p.className = "muted";
      p.style.padding = "8px";
      p.textContent = emptyMessage;
      list.appendChild(p);
      return;
    }
    state.sightings.forEach((s) => {
      const row = document.createElement("div");
      row.className = "sighting-row" + (s.kind === "semantic" ? " is-landmark" : "");
      const primary = document.createElement("span");
      primary.className = "mono";
      primary.textContent = s.kind === "geographic"
        ? `${formatCoord(s.latitude, s.longitude)}${s.accuracy ? ` (±${Math.round(s.accuracy)}m)` : ""}`
        : s.semantic_label;
      const when = document.createElement("span");
      when.className = "muted mono";
      when.textContent = sightingTime(s);
      row.append(primary, when);
      list.appendChild(row);
    });
  }

  async function selectDevice(id) {
    const session = sessionGeneration;
    state.selectedId = id;
    renderDevices();
    clearSightings();
    try {
      const loaded = await loadSightings();
      if (loaded && session === sessionGeneration) fitTrail();
    } catch (err) {
      if (session === sessionGeneration && !el("app").hidden) {
        toast(`Could not load sightings: ${err.message}`);
      }
    }
  }

  function clearSightings() {
    state.sightings = [];
    renderHero();
    renderSightings(state.selectedId ? "Loading sightings…" : undefined);
    if (state.selectedId) el("hero-meta").textContent = "Loading sightings…";
    drawMap();
  }

  async function loadDevices() {
    const session = sessionGeneration;
    const data = await api("/api/devices");
    if (session !== sessionGeneration) return;
    const previousSelectedId = state.selectedId;
    state.devices = data.devices || [];
    if (!state.selectedId && state.devices.length) state.selectedId = state.devices[0].id;
    else if (state.selectedId && !state.devices.some((d) => d.id === state.selectedId)) {
      state.selectedId = state.devices[0]?.id || null;
    }
    renderDevices();
    if (state.selectedId !== previousSelectedId) {
      clearSightings();
    }
    if (await loadSightings()) {
      if (state.selectedId) fitTrail();
      else drawMap();
    }
  }

  async function loadSightings() {
    const request = ++sightingsRequest;
    if (!state.selectedId) {
      state.sightings = [];
      renderHero();
      renderSightings();
      return true;
    }
    const deviceId = state.selectedId;
    let data;
    try {
      data = await api(`/api/sightings?device_id=${encodeURIComponent(deviceId)}&window=${encodeURIComponent(state.window)}`);
    } catch (err) {
      if (request !== sightingsRequest) return false;
      if (!state.sightings.length && !el("app").hidden) {
        el("hero-meta").textContent = "Could not load sightings.";
        renderSightings("Could not load sightings.");
      }
      throw err;
    }
    if (request !== sightingsRequest) return false;
    state.sightings = data.sightings || [];
    renderHero();
    renderSightings();
    return true;
  }

  async function loadStatus() {
    const session = sessionGeneration;
    const st = await api("/api/status");
    if (session !== sessionGeneration) return;
    el("google-status").textContent = st.google_connected
      ? `Connected (${st.google_email || "Google Find Hub"})`
      : "Not connected — import secrets.json";
    const accCount = (st.apple_accessories || []).length;
    el("apple-status").textContent = st.apple_connected
      ? `Connected (${st.apple_email}) · ${accCount} AirTag(s)`
      : (accCount ? `${accCount} AirTag(s) · iCloud not connected` : "iPhones, Macs, Watches & AirTags");
    const list = el("apple-accessories");
    list.replaceChildren();
    (st.apple_accessories || []).forEach((acc) => {
      const li = document.createElement("li");
      li.className = "accessory-item";
      const label = document.createElement("span");
      label.textContent = `${acc.name} (${acc.model})`;
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "btn btn-ghost btn-sm";
      btn.textContent = "Remove";
      btn.addEventListener("click", async () => {
        const actionSession = sessionGeneration;
        try {
          await api("/api/apple/accessory/remove", { method: "POST", body: JSON.stringify({ id: acc.id }) });
          if (actionSession !== sessionGeneration) return;
          await loadStatus();
          await loadDevices();
        } catch (err) {
          if (actionSession === sessionGeneration && !el("app").hidden) {
            toast(`Could not remove AirTag: ${err.message}`);
          }
        }
      });
      li.append(label, btn);
      list.appendChild(li);
    });
  }

  function fileToBase64(file) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => {
        const result = String(reader.result || "");
        resolve(result.includes(",") ? result.split(",")[1] : result);
      };
      reader.onerror = reject;
      reader.readAsDataURL(file);
    });
  }

  function bindEvents() {
    el("login-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      el("login-error").hidden = true;
      try {
        await api("/api/login", { method: "POST", body: JSON.stringify({ token: el("login-token").value }) });
      } catch (err) {
        el("login-error").textContent = err.message;
        el("login-error").hidden = false;
        return;
      }
      el("login-token").value = "";
      showApp();
      const session = sessionGeneration;
      try {
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) toast(`Could not load workspace: ${err.message}`);
      }
    });

    el("logout-btn").addEventListener("click", async () => {
      try {
        await api("/api/logout", { method: "POST", body: "{}" });
        showLogin();
      } catch (err) {
        if (!el("app").hidden) toast(`Could not lock workspace: ${err.message}`);
      }
    });

    el("open-connections").addEventListener("click", async () => {
      const session = sessionGeneration;
      try {
        await loadStatus();
        if (session === sessionGeneration && !el("app").hidden) {
          el("connections-dialog").showModal();
        }
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) {
          toast(`Could not load accounts: ${err.message}`);
        }
      }
    });
    el("close-connections").addEventListener("click", () => el("connections-dialog").close());

    el("google-secrets-file").addEventListener("change", async (e) => {
      const file = e.target.files?.[0];
      if (!file) return;
      try {
        const bundle = JSON.parse(await file.text());
        await api("/api/google/import", { method: "POST", body: JSON.stringify({ bundle }) });
        toast("Google secrets.json imported.");
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) {
        toast(`Google import failed: ${err.message}`);
      } finally {
        e.target.value = "";
      }
    });

    el("google-refresh").addEventListener("click", async () => {
      const session = sessionGeneration;
      try {
        await api("/api/google/refresh", { method: "POST", body: "{}" });
        if (session !== sessionGeneration) return;
        await loadDevices();
        if (session === sessionGeneration) toast("Google devices refreshed.");
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) toast(err.message);
      }
    });
    el("google-disconnect").addEventListener("click", async () => {
      const session = sessionGeneration;
      try {
        await api("/api/google/disconnect", { method: "POST", body: "{}" });
        if (session !== sessionGeneration) return;
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) {
          toast(`Could not disconnect Google: ${err.message}`);
        }
      }
    });

    el("apple-login-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      try {
        const res = await api("/api/apple/login", {
          method: "POST",
          body: JSON.stringify({ email: el("apple-email").value, password: el("apple-password").value }),
        });
        el("apple-password").value = "";
        if (res.status === "requires_2fa") {
          state.apple2faMethod = res.method || "trusted_device";
          el("apple-2fa-form").hidden = false;
          toast("Enter the 6-digit Apple 2FA code.");
        } else {
          el("apple-2fa-form").hidden = true;
          toast("iCloud Find My connected.");
          await Promise.all([loadStatus(), loadDevices()]);
        }
      } catch (err) { toast(`Apple login failed: ${err.message}`); }
    });

    el("apple-2fa-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      try {
        await api("/api/apple/2fa", {
          method: "POST",
          body: JSON.stringify({ code: el("apple-2fa-code").value, method: state.apple2faMethod }),
        });
        el("apple-2fa-code").value = "";
        el("apple-2fa-form").hidden = true;
        toast("iCloud 2FA verified.");
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) { toast(`2FA failed: ${err.message}`); }
    });

    el("apple-accessory-file").addEventListener("change", async (e) => {
      const file = e.target.files?.[0];
      if (!file) return;
      try {
        const base64 = await fileToBase64(file);
        await api("/api/apple/accessory", { method: "POST", body: JSON.stringify({ filename: file.name, base64 }) });
        toast("AirTag keyfile imported.");
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) { toast(`AirTag import failed: ${err.message}`); }
      finally { e.target.value = ""; }
    });

    el("apple-refresh").addEventListener("click", async () => {
      const session = sessionGeneration;
      try {
        await api("/api/apple/refresh", { method: "POST", body: "{}" });
        if (session !== sessionGeneration) return;
        await loadDevices();
        if (session === sessionGeneration) toast("Apple devices refreshed.");
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) toast(err.message);
      }
    });
    el("apple-disconnect").addEventListener("click", async () => {
      const session = sessionGeneration;
      try {
        await api("/api/apple/disconnect", { method: "POST", body: "{}" });
        if (session !== sessionGeneration) return;
        el("apple-2fa-form").hidden = true;
        await Promise.all([loadStatus(), loadDevices()]);
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) {
          toast(`Could not disconnect Apple: ${err.message}`);
        }
      }
    });

    el("locate-btn").addEventListener("click", async () => {
      if (!state.selectedId) return;
      const session = sessionGeneration;
      el("locate-btn").disabled = true;
      try {
        const res = await api("/api/poll", { method: "POST", body: JSON.stringify({ device_id: state.selectedId }) });
        if (session !== sessionGeneration) return;
        toast(`Recorded ${res.inserted} new sighting(s).`);
        await loadDevices();
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) {
          toast(`Locate failed: ${err.message}`);
        }
      } finally {
        if (session === sessionGeneration) el("locate-btn").disabled = false;
      }
    });

    el("sound-btn").addEventListener("click", async () => {
      if (!state.selectedId) return;
      const session = sessionGeneration;
      try {
        await api("/api/sound/start", { method: "POST", body: JSON.stringify({ device_id: state.selectedId }) });
        if (session === sessionGeneration) toast("Play sound command sent.");
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) toast(`Sound failed: ${err.message}`);
      }
    });

    el("stop-sound-btn").addEventListener("click", async () => {
      if (!state.selectedId) return;
      const session = sessionGeneration;
      try {
        await api("/api/sound/stop", { method: "POST", body: JSON.stringify({ device_id: state.selectedId }) });
        if (session === sessionGeneration) toast("Stop sound command sent.");
      } catch (err) {
        if (session === sessionGeneration && !el("app").hidden) toast(`Stop sound failed: ${err.message}`);
      }
    });

    document.querySelectorAll(".window-pills .pill").forEach((pill) => {
      pill.addEventListener("click", async () => {
        const session = sessionGeneration;
        document.querySelectorAll(".window-pills .pill").forEach((p) => {
          p.classList.remove("is-active");
          p.setAttribute("aria-pressed", "false");
        });
        pill.classList.add("is-active");
        pill.setAttribute("aria-pressed", "true");
        state.window = pill.dataset.window;
        clearSightings();
        try {
          const loaded = await loadSightings();
          if (loaded && session === sessionGeneration) fitTrail();
        } catch (err) {
          if (session === sessionGeneration && !el("app").hidden) {
            toast(`Could not load sightings: ${err.message}`);
          }
        }
      });
    });

    el("zoom-in").addEventListener("click", () => { state.map.zoom = Math.min(18, state.map.zoom + 1); drawMap(); });
    el("zoom-out").addEventListener("click", () => { state.map.zoom = Math.max(2, state.map.zoom - 1); drawMap(); });
    el("fit-trail").addEventListener("click", fitTrail);

    const canvas = el("map-canvas");
    canvas.addEventListener("pointerdown", (e) => {
      state.map.dragging = true;
      state.map.lastX = e.clientX;
      state.map.lastY = e.clientY;
      canvas.setPointerCapture(e.pointerId);
    });
    canvas.addEventListener("pointermove", (e) => {
      if (!state.map.dragging) return;
      const dx = e.clientX - state.map.lastX;
      const dy = e.clientY - state.map.lastY;
      state.map.lastX = e.clientX;
      state.map.lastY = e.clientY;
      state.map.lon = xToLon(lonToX(state.map.lon, state.map.zoom) - dx, state.map.zoom);
      state.map.lat = yToLat(latToY(state.map.lat, state.map.zoom) - dy, state.map.zoom);
      drawMap();
    });
    canvas.addEventListener("pointerup", () => { state.map.dragging = false; });
    canvas.addEventListener("wheel", (e) => {
      e.preventDefault();
      state.map.zoom = Math.max(2, Math.min(18, state.map.zoom + (e.deltaY < 0 ? 0.5 : -0.5)));
      drawMap();
    }, { passive: false });

    window.addEventListener("resize", resizeCanvas);
    const darkMedia = window.matchMedia?.("(prefers-color-scheme: dark)");
    if (typeof darkMedia?.addEventListener === "function") {
      darkMedia.addEventListener("change", drawMap);
    }
  }

  async function boot() {
    bindEvents();
    try {
      await api("/api/status");
    } catch {
      showLogin();
      return;
    }
    showApp();
    const session = sessionGeneration;
    try {
      await Promise.all([loadStatus(), loadDevices()]);
    } catch (err) {
      if (session === sessionGeneration && !el("app").hidden) toast(`Could not load workspace: ${err.message}`);
    }
  }

  boot();
})();
