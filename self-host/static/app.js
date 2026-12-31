(() => {
  "use strict";

  const STAGE_LABELS = {
    "fcm-connecting": "Connecting push…",
    "trail-requested": "Requesting trail…",
    "current-requested": "Requesting live fix…",
    "reregistering-fcm": "Re-registering push…",
    "push-received": "Push received…",
    "decrypting": "Decrypting…",
  };

  const MAX_GROUP_WINDOW_MS = 30 * 60 * 1000;
  const MAX_SEGMENT_GAP_MS = 60 * 60 * 1000;
  const EARTH_RADIUS_M = 6371000;

  const state = {
    devices: [],
    selectedId: null,
    sightings: [],
    selectedSightingId: null,
    window: "24h",
    mapStyle: "standard",
    grouped: true,
    search: "",
    inspectorOpen: true,
    locating: false,
    pollStage: "",
    apple2faMethod: "trusted_device",
    settings: {
      poll_interval_seconds: 900,
      movement_threshold_meters: 150,
      retention_days: 0,
      reverse_geocoding_enabled: false,
      map_style: "standard",
      grouped_sightings: true,
      webhook_configured: false,
    },
    geocodeCache: new Map(),
    map: { lat: 20, lon: 0, zoom: 2, dragging: false, moved: false, lastX: 0, lastY: 0, startX: 0, startY: 0 },
    tiles: new Map(),
    hitPoints: [],
  };

  const el = (id) => document.getElementById(id);
  const safeSetText = (id, text) => { const n = el(id); if (n) n.textContent = text; };
  let sightingsRequest = 0;
  let sessionGeneration = 0;
  let pulseFrame = null;
  let pulsePhase = 0;
  let autoRefreshTimer = null;

  function toast(msg) {
    const node = el("status-toast");
    node.textContent = msg;
    node.hidden = false;
    clearTimeout(toast._t);
    toast._t = setTimeout(() => { node.hidden = true; }, 4500);
  }

  function hasReducedMotion() {
    try {
      return Boolean(window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches);
    } catch {
      return false;
    }
  }

  function isDarkScheme() {
    try {
      return Boolean(window.matchMedia?.("(prefers-color-scheme: dark)")?.matches);
    } catch {
      return false;
    }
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

  function stopPulse() {
    if (pulseFrame != null && typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(pulseFrame);
    }
    pulseFrame = null;
  }

  function startPulse() {
    stopPulse();
    if (!state.locating || hasReducedMotion() || typeof requestAnimationFrame !== "function") return;
    const tick = () => {
      if (!state.locating) { stopPulse(); return; }
      pulsePhase = (pulsePhase + 0.035) % 1;
      drawMap();
      pulseFrame = requestAnimationFrame(tick);
    };
    pulseFrame = requestAnimationFrame(tick);
  }

  function setPollStage(stage) {
    state.pollStage = stage || "";
    const pill = el("poll-stage");
    if (!pill) return;
    if (!state.pollStage) {
      pill.hidden = true;
      pill.textContent = "";
      return;
    }
    pill.textContent = STAGE_LABELS[state.pollStage] || state.pollStage;
    pill.hidden = false;
  }

  function stopAutoRefresh() {
    if (autoRefreshTimer != null) {
      clearTimeout(autoRefreshTimer);
      autoRefreshTimer = null;
    }
  }

  function scheduleAutoRefresh() {
    stopAutoRefresh();
    if (typeof document.visibilityState === "undefined") return;
    autoRefreshTimer = setTimeout(async () => {
      if (el("app").hidden) return;
      if (document.visibilityState === "visible" && !state.locating) {
        const session = sessionGeneration;
        try {
          const data = await api("/api/devices");
          if (session === sessionGeneration) {
            state.devices = data.devices || [];
            renderDevices();
            const ok = await loadSightings();
            if (ok && session === sessionGeneration) drawMap();
          }
        } catch {
          // Silent background refresh failure.
        }
      }
      if (!el("app").hidden) scheduleAutoRefresh();
    }, 60000);
  }

  function showLogin() {
    sessionGeneration++;
    sightingsRequest++;
    stopPulse();
    stopAutoRefresh();
    clearTimeout(toast._t);
    toast._t = null;
    state.devices = [];
    state.selectedId = null;
    state.sightings = [];
    state.selectedSightingId = null;
    state.search = "";
    state.locating = false;
    state.pollStage = "";
    state.apple2faMethod = "trusted_device";
    state.geocodeCache.clear();
    state.map = { lat: 20, lon: 0, zoom: 2, dragging: false, moved: false, lastX: 0, lastY: 0, startX: 0, startY: 0 };
    state.tiles.clear();
    state.hitPoints = [];
    el("login-screen").hidden = false;
    el("login-error").textContent = "";
    el("login-error").hidden = true;
    el("app").hidden = true;
    el("device-list").replaceChildren();
    el("sighting-list").replaceChildren();
    el("sighting-count").textContent = "0";
    safeSetText("device-count", "0");
    safeSetText("sidebar-subtitle", "Self-Hosted");
    el("hero-card").hidden = true;
    el("status-toast").hidden = true;
    setPollStage("");
    el("google-status").textContent = "Trackers & Android phones";
    el("apple-status").textContent = "iPhones, Macs, Watches & AirTags";
    el("apple-accessories").replaceChildren();
    el("export-csv").href = "/api/export.csv";
    el("apple-email").value = "";
    el("apple-password").value = "";
    el("apple-2fa-code").value = "";
    el("apple-2fa-form").hidden = true;
    const searchInput = el("sighting-search");
    if (searchInput) searchInput.value = "";
    renderInspector();
    if (el("connections-dialog").open) el("connections-dialog").close();
    const settingsDlg = el("settings-dialog");
    if (settingsDlg && settingsDlg.open) settingsDlg.close();
  }

  function showApp() {
    el("login-screen").hidden = true;
    el("app").hidden = false;
    resizeCanvas();
    scheduleAutoRefresh();
  }

  function relTime(ms) {
    if (ms == null) return "No sightings";
    const diff = Math.max(0, Math.round((Date.now() - ms) / 1000));
    if (diff < 60) return "just now";
    if (diff < 3600) return `${Math.round(diff / 60)}m ago`;
    if (diff < 86400) return `${Math.round(diff / 3600)}h ago`;
    return `${Math.round(diff / 86400)}d ago`;
  }

  function effectiveTime(s) {
    return s.provider_timestamp_ms != null ? s.provider_timestamp_ms : s.ingested_at_ms;
  }

  function sightingTime(sighting) {
    const hasProviderTime = sighting.provider_timestamp_ms != null;
    return `${hasProviderTime ? "Reported" : "Recorded"} ${relTime(sighting.provider_timestamp_ms ?? sighting.ingested_at_ms)}`;
  }

  function formatCoord(lat, lon) {
    return `${lat.toFixed(5)}, ${lon.toFixed(5)}`;
  }

  function formatUtcAndLocal(ms) {
    if (ms == null) return "—";
    try {
      const d = new Date(ms);
      return `${d.toLocaleString()} (${d.toISOString().replace("T", " ").slice(0, 19)}Z)`;
    } catch {
      return String(ms);
    }
  }

  function haversineMeters(lat1, lon1, lat2, lon2) {
    const toRad = Math.PI / 180;
    const p1 = lat1 * toRad;
    const p2 = lat2 * toRad;
    const dp = (lat2 - lat1) * toRad;
    const dl = (lon2 - lon1) * toRad;
    const a = Math.sin(dp / 2) ** 2 + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) ** 2;
    return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(a)));
  }

  // Matches ARCHITECTURE.md Simplifier grouping rules 1:1.
  function groupSightings(listNewestFirst, grouped) {
    if (!grouped) {
      return listNewestFirst.map((s) => ({ representative: s, items: [s], count: 1 }));
    }
    const ordered = listNewestFirst.slice().reverse();
    const groups = [];
    for (const s of ordered) {
      const prevGroup = groups[groups.length - 1];
      const prev = prevGroup ? prevGroup.items[prevGroup.items.length - 1] : null;
      const canGroup =
        prev &&
        s.kind === "geographic" &&
        prev.kind === "geographic" &&
        Number.isFinite(s.latitude) && Number.isFinite(s.longitude) &&
        Number.isFinite(prev.latitude) && Number.isFinite(prev.longitude) &&
        Number.isFinite(s.accuracy) && s.accuracy >= 0 &&
        Number.isFinite(prev.accuracy) && prev.accuracy >= 0 &&
        Math.abs(effectiveTime(s) - effectiveTime(prev)) <= MAX_GROUP_WINDOW_MS &&
        haversineMeters(prev.latitude, prev.longitude, s.latitude, s.longitude) <=
          Math.max(10, Math.min(50, Math.max(prev.accuracy, s.accuracy)));
      if (canGroup) {
        prevGroup.items.push(s);
        prevGroup.representative = s;
        prevGroup.count = prevGroup.items.length;
      } else {
        groups.push({ representative: s, items: [s], count: 1 });
      }
    }
    return groups.reverse();
  }

  // Break polyline into segments at semantic reports or time gaps > 60 minutes.
  function buildTrailSegments(listNewestFirst) {
    const chronological = listNewestFirst.slice().reverse();
    const segments = [];
    const gapConnectors = [];
    let current = [];
    let prevGeo = null;
    for (const s of chronological) {
      const isGeo = s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude);
      if (!isGeo) {
        if (current.length) {
          segments.push(current);
          current = [];
        }
        continue;
      }
      if (prevGeo) {
        const dt = Math.abs(effectiveTime(s) - effectiveTime(prevGeo));
        if (dt > MAX_SEGMENT_GAP_MS) {
          if (current.length) segments.push(current);
          gapConnectors.push([prevGeo, s]);
          current = [s];
          prevGeo = s;
          continue;
        }
      }
      current.push(s);
      prevGeo = s;
    }
    if (current.length) segments.push(current);
    return { segments, gapConnectors, geo: chronological.filter((s) => s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude)) };
  }

  function deviceGlyphKind(device) {
    if (!device) return "tag";
    const lower = String(device.name || "").toLowerCase();
    if (lower.includes("airtag")) return "tag";
    if (lower.includes("iphone") || lower.includes("pixel") || lower.includes("galaxy") || lower.includes("android") || lower.includes("oneplus") || lower.includes("phone") || device.kind === "phone") return "phone";
    if (lower.includes("mac") || lower.includes("laptop") || lower.includes("book")) return "laptop";
    if (lower.includes("watch")) return "watch";
    if (lower.includes("key")) return "key";
    if (lower.includes("bag") || lower.includes("backpack") || lower.includes("luggage")) return "bag";
    if (lower.includes("car") || lower.includes("vehicle")) return "car";
    if (lower.includes("wallet") || lower.includes("card")) return "wallet";
    return "tag";
  }

  function makeDeviceSvg(kind, size = 16) {
    if (typeof document.createElementNS !== "function") return null;
    const ns = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("width", String(size));
    svg.setAttribute("height", String(size));
    svg.setAttribute("fill", "none");
    svg.setAttribute("stroke", "currentColor");
    svg.setAttribute("stroke-width", "1.9");
    svg.setAttribute("stroke-linecap", "round");
    svg.setAttribute("stroke-linejoin", "round");
    const add = (tag, attrs) => {
      const node = document.createElementNS(ns, tag);
      Object.entries(attrs).forEach(([k, v]) => node.setAttribute(k, String(v)));
      svg.appendChild(node);
    };
    if (kind === "phone") {
      add("rect", { x: 7, y: 2.5, width: 10, height: 19, rx: 2.4 });
      add("line", { x1: 11, y1: 18, x2: 13, y2: 18 });
    } else if (kind === "laptop") {
      add("rect", { x: 4, y: 5, width: 16, height: 11, rx: 1.8 });
      add("line", { x1: 2, y1: 18.5, x2: 22, y2: 18.5 });
    } else if (kind === "key") {
      add("circle", { cx: 8, cy: 12, r: 4 });
      add("line", { x1: 12, y1: 12, x2: 21, y2: 12 });
      add("line", { x1: 18, y1: 12, x2: 18, y2: 15.5 });
      add("line", { x1: 21, y1: 12, x2: 21, y2: 14.5 });
    } else if (kind === "bag") {
      add("rect", { x: 5, y: 8, width: 14, height: 12, rx: 3 });
      add("path", { d: "M9 8V6a3 3 0 0 1 6 0v2" });
    } else if (kind === "watch") {
      add("rect", { x: 7, y: 6, width: 10, height: 12, rx: 2.5 });
      add("path", { d: "M9 6l.6-3h4.8L15 6M9 18l.6 3h4.8l.6-3" });
    } else {
      add("circle", { cx: 12, cy: 12, r: 5.5 });
      add("circle", { cx: 12, cy: 12, r: 1.6, fill: "currentColor", stroke: "none" });
      add("path", { d: "M12 2.8v1.6M12 19.6v1.6M2.8 12h1.6M19.6 12h1.6" });
    }
    return svg;
  }

  // Minimal Web Mercator canvas renderer supporting Standard (Carto Positron/Dark Matter),
  // Imagery (Esri World Imagery), and Hybrid (Imagery + Carto labels).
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

  function cssVar(name, fallback = "") {
    const v = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
    return v || fallback;
  }

  function tileUrl(layer, z, x, y) {
    if (layer === "dark") return `https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/${z}/${y}/${x}`;
    if (layer === "dark_labels") return `https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Reference/MapServer/tile/${z}/${y}/${x}`;
    if (layer === "light") return `https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/${z}/${y}/${x}`;
    if (layer === "light_labels") return `https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Reference/MapServer/tile/${z}/${y}/${x}`;
    if (layer === "imagery") return `https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/${z}/${y}/${x}`;
    if (layer === "labels") return `https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/${z}/${y}/${x}`;
    return `https://tile.openstreetmap.org/${z}/${x}/${y}.png`;
  }

  function getTile(layer, z, x, y) {
    const key = `${layer}/${z}/${x}/${y}`;
    if (state.tiles.has(key)) return state.tiles.get(key);
    const img = new Image();
    img.crossOrigin = "anonymous";
    const entry = { img, ready: false, failed: false };
    img.onload = () => { entry.ready = true; drawMap(); };
    img.onerror = () => { entry.failed = true; };
    img.src = tileUrl(layer, z, x, y);
    if (state.tiles.size > 240) {
      const oldest = state.tiles.keys().next().value;
      state.tiles.delete(oldest);
    }
    state.tiles.set(key, entry);
    return entry;
  }

  function updateAttribution() {
    const node = el("map-attribution");
    if (!node) return;
    if (state.mapStyle === "imagery") node.textContent = "© Esri, Maxar, Earthstar Geographics";
    else if (state.mapStyle === "hybrid") node.textContent = "© Esri, Maxar · Boundaries & Places";
    else node.textContent = "© Esri, HERE, Garmin · © OpenStreetMap contributors";
  }

  function resizeCanvas() {
    const canvas = el("map-canvas");
    if (!canvas) return;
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

    const isDark = isDarkScheme();
    ctx.fillStyle = cssVar("--canvas", isDark ? "#101113" : "#F5F5F7");
    ctx.fillRect(0, 0, w, h);

    const maxZoomForStyle = state.mapStyle === "standard" ? 16 : 18;
    const z = Math.max(1, Math.min(maxZoomForStyle, Math.round(state.map.zoom)));
    const scale = Math.pow(2, state.map.zoom - z);
    const tileSize = 256 * scale;
    const cx = lonToX(state.map.lon, state.map.zoom);
    const cy = latToY(state.map.lat, state.map.zoom);
    const maxTile = Math.pow(2, z);

    const x0 = Math.floor((cx - w / 2) / tileSize);
    const x1 = Math.floor((cx + w / 2) / tileSize);
    const y0 = Math.floor((cy - h / 2) / tileSize);
    const y1 = Math.floor((cy + h / 2) / tileSize);

    const baseLayer = state.mapStyle === "standard" ? (isDark ? "dark" : "light") : "imagery";
    const overlayLayer = state.mapStyle === "standard" ? (isDark ? "dark_labels" : "light_labels") : (state.mapStyle === "hybrid" ? "labels" : null);
    const hairline = cssVar("--hairline", "rgba(128,128,128,0.12)");
    for (let tx = x0; tx <= x1; tx++) {
      for (let ty = y0; ty <= y1; ty++) {
        if (ty < 0 || ty >= maxTile) continue;
        const wrappedX = ((tx % maxTile) + maxTile) % maxTile;
        const px = tx * tileSize - (cx - w / 2);
        const py = ty * tileSize - (cy - h / 2);
        const tile = getTile(baseLayer, z, wrappedX, ty);
        if (tile.ready) {
          ctx.drawImage(tile.img, px, py, tileSize + 0.5, tileSize + 0.5);
        } else {
          ctx.strokeStyle = hairline;
          ctx.strokeRect(px, py, tileSize, tileSize);
        }
        if (overlayLayer) {
          const labelTile = getTile(overlayLayer, z, wrappedX, ty);
          if (labelTile.ready) ctx.drawImage(labelTile.img, px, py, tileSize + 0.5, tileSize + 0.5);
        }
      }
    }

    const { segments, gapConnectors, geo } = buildTrailSegments(state.sightings);
    const accent = cssVar("--accent", isDark ? "#78AEFF" : "#1D4E89");
    const surface = cssVar("--surface", isDark ? "#1C1C1E" : "#FFFFFF");
    const landmark = cssVar("--landmark", isDark ? "#E09A6A" : "#8A4B24");
    const toScreen = (s) => [
      lonToX(s.longitude, state.map.zoom) - (cx - w / 2),
      latToY(s.latitude, state.map.zoom) - (cy - h / 2),
    ];

    // Gap connectors (dashed subtle lines across gaps > 60 min).
    if (gapConnectors.length && typeof ctx.setLineDash === "function") {
      ctx.save();
      ctx.setLineDash([5, 6]);
      ctx.strokeStyle = accent;
      ctx.globalAlpha = 0.42;
      ctx.lineWidth = 1.6;
      gapConnectors.forEach(([a, b]) => {
        const [ax, ay] = toScreen(a);
        const [bx, by] = toScreen(b);
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      });
      ctx.restore();
    }

    // 4-tier recency-faded trail legs matching MapCanvasView.swift.
    const tierOpacity = [0.38, 0.58, 0.78, 1.0];
    const tierWidth = [2.3, 2.55, 2.8, 3.1];
    const totalPts = Math.max(1, geo.length - 1);
    const geoIndex = new Map(geo.map((s, idx) => [s, idx]));

    segments.forEach((seg) => {
      for (let i = 1; i < seg.length; i++) {
        const a = seg[i - 1];
        const b = seg[i];
        const [ax, ay] = toScreen(a);
        const [bx, by] = toScreen(b);
        const recency = (geoIndex.get(b) || 0) / totalPts;
        const tier = Math.min(3, Math.floor(recency * 4));

        ctx.save();
        ctx.lineCap = "round";
        ctx.lineJoin = "round";
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.strokeStyle = surface;
        ctx.globalAlpha = Math.max(0.5, tierOpacity[tier]);
        ctx.lineWidth = tierWidth[tier] + 2.4;
        ctx.stroke();

        ctx.strokeStyle = accent;
        ctx.globalAlpha = tierOpacity[tier];
        ctx.lineWidth = tierWidth[tier];
        ctx.stroke();
        ctx.restore();
      }
    });

    // Draw markers + record hit targets for map click selection.
    const hitPoints = [];
    const selectedDevice = state.devices.find((d) => d.id === state.selectedId);
    const isApple = selectedDevice?.network === "apple";
    const latestColor = isApple ? landmark : accent;

    geo.forEach((s, idx) => {
      const [px, py] = toScreen(s);
      const isLatest = idx === geo.length - 1;
      const isSelected = state.selectedSightingId != null && s.id === state.selectedSightingId;

      if ((isLatest || isSelected) && Number.isFinite(s.accuracy) && s.accuracy > 0) {
        const metersPerPx = (156543.03392 * Math.cos((s.latitude * Math.PI) / 180)) / Math.pow(2, state.map.zoom);
        const rad = Math.max(10, Math.min(240, s.accuracy / Math.max(metersPerPx, 0.1)));
        ctx.beginPath();
        ctx.arc(px, py, rad, 0, Math.PI * 2);
        ctx.fillStyle = isSelected && !isLatest
          ? (isDark ? "rgba(224,154,106,0.16)" : "rgba(138,75,36,0.12)")
          : (isApple ? (isDark ? "rgba(224,154,106,0.16)" : "rgba(138,75,36,0.12)") : (isDark ? "rgba(120,174,255,0.16)" : "rgba(29,78,137,0.12)"));
        ctx.fill();
        ctx.strokeStyle = isSelected && !isLatest ? landmark : latestColor;
        ctx.lineWidth = 1;
        ctx.stroke();
      }

      if (isLatest && state.locating && !hasReducedMotion()) {
        ctx.save();
        const rPulse = 12 + pulsePhase * 34;
        ctx.beginPath();
        ctx.arc(px, py, rPulse, 0, Math.PI * 2);
        ctx.strokeStyle = latestColor;
        ctx.globalAlpha = 1 - pulsePhase;
        ctx.lineWidth = 2.5;
        ctx.stroke();
        ctx.restore();
      }

      if (isLatest) {
        ctx.beginPath();
        ctx.arc(px, py, isSelected ? 12.5 : 10.5, 0, Math.PI * 2);
        ctx.fillStyle = latestColor;
        ctx.fill();
        ctx.strokeStyle = surface;
        ctx.lineWidth = 2.75;
        ctx.stroke();
        ctx.beginPath();
        ctx.arc(px, py, 3.2, 0, Math.PI * 2);
        ctx.fillStyle = surface;
        ctx.fill();
      } else {
        ctx.beginPath();
        ctx.arc(px, py, isSelected ? 7.5 : 4.2, 0, Math.PI * 2);
        ctx.fillStyle = isSelected ? landmark : surface;
        ctx.fill();
        ctx.strokeStyle = isSelected ? surface : accent;
        ctx.lineWidth = isSelected ? 2.4 : 1.75;
        ctx.stroke();
      }
      hitPoints.push({ sighting: s, x: px, y: py, r: isLatest ? 16 : 11 });
    });
    state.hitPoints = hitPoints;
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
    if (span < 0.002) state.map.zoom = 15.5;
    else if (span < 0.01) state.map.zoom = 14;
    else if (span < 0.04) state.map.zoom = 12;
    else if (span < 0.15) state.map.zoom = 10;
    else if (span < 1) state.map.zoom = 8;
    else state.map.zoom = 4;
    drawMap();
  }

  function focusSighting(s) {
    if (!s || s.kind !== "geographic" || !Number.isFinite(s.latitude) || !Number.isFinite(s.longitude)) return;
    state.map.lat = s.latitude;
    state.map.lon = s.longitude;
    if (state.map.zoom < 14) state.map.zoom = 14.5;
    drawMap();
  }

  function renderDevices() {
    const list = el("device-list");
    list.replaceChildren();
    safeSetText("device-count", String(state.devices.length));
    safeSetText("sidebar-subtitle", state.devices.length ? `${state.devices.length} connected` : "Self-Hosted");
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
      const nameWrap = document.createElement("span");
      nameWrap.className = "device-row-name-wrap";
      const svg = makeDeviceSvg(deviceGlyphKind(d), 14);
      if (svg) {
        const iconSpan = document.createElement("span");
        iconSpan.className = "device-glyph-sm";
        iconSpan.appendChild(svg);
        nameWrap.appendChild(iconSpan);
      }
      const name = document.createElement("span");
      name.className = "device-row-name";
      name.textContent = d.name;
      nameWrap.appendChild(name);

      const badge = document.createElement("span");
      badge.className = `badge is-${d.network}`;
      badge.textContent = d.kind === "phone" ? "Phone" : d.network;
      top.append(nameWrap, badge);

      const sub = document.createElement("span");
      sub.className = "device-row-sub mono";
      if (d.latest_time_ms == null) {
        sub.textContent = "No sightings";
      } else if (d.latest_provider_timestamp_ms === undefined) {
        sub.textContent = relTime(d.latest_time_ms);
      } else {
        sub.textContent = `${d.latest_provider_timestamp_ms != null ? "Reported" : "Recorded"} ${relTime(d.latest_time_ms)}`;
      }
      if (d.last_error) {
        sub.setAttribute("title", `Last poll error: ${d.last_error}`);
      } else if (d.tracking_enabled === 0) {
        sub.textContent += " · Paused";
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
    const heroIcon = el("hero-icon");
    if (heroIcon) {
      heroIcon.className = `device-glyph is-${d.network}`;
      heroIcon.replaceChildren();
      const svg = makeDeviceSvg(deviceGlyphKind(d), 18);
      if (svg) heroIcon.appendChild(svg);
    }
    const latest = state.sightings[0];
    if (latest) {
      if (latest.kind === "geographic") {
        const cachedPlace = state.geocodeCache.get(`${latest.latitude.toFixed(4)},${latest.longitude.toFixed(4)}`);
        const placePrefix = cachedPlace ? `${cachedPlace} · ` : "";
        el("hero-meta").textContent = `${placePrefix}${formatCoord(latest.latitude, latest.longitude)} · ${sightingTime(latest)}`;
      } else {
        el("hero-meta").textContent = `${latest.semantic_label} · ${sightingTime(latest)}`;
      }
    } else {
      el("hero-meta").textContent = "No sightings in this window";
    }
    const mapsLink = el("open-maps-link");
    if (mapsLink) {
      if (latest && latest.kind === "geographic" && Number.isFinite(latest.latitude) && Number.isFinite(latest.longitude)) {
        mapsLink.href = `https://maps.google.com/?q=${latest.latitude},${latest.longitude}`;
        mapsLink.hidden = false;
      } else {
        mapsLink.hidden = true;
      }
    }
    const trackToggle = el("device-tracking-toggle");
    if (trackToggle) trackToggle.checked = d.tracking_enabled !== 0;
    const isAirTag = d.id.startsWith("airtag:");
    const isApple = d.profile_id === "apple-profile";
    el("sound-btn").disabled = isAirTag;
    el("stop-sound-btn").hidden = isApple;
    el("export-csv").href = `/api/export.csv?device_id=${encodeURIComponent(d.id)}`;
  }

  function filteredGroups() {
    const groups = groupSightings(state.sightings, state.grouped);
    const q = state.search.trim().toLowerCase();
    if (!q) return groups;
    return groups.filter((g) => {
      const s = g.representative;
      if (s.kind === "semantic" && String(s.semantic_label || "").toLowerCase().includes(q)) return true;
      if (s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude)) {
        const coord = formatCoord(s.latitude, s.longitude);
        const cached = state.geocodeCache.get(`${s.latitude.toFixed(4)},${s.longitude.toFixed(4)}`) || "";
        return coord.includes(q) || cached.toLowerCase().includes(q);
      }
      return false;
    });
  }

  function renderSightings(emptyMessage = "No sightings recorded in this window.") {
    const list = el("sighting-list");
    list.replaceChildren();
    const groups = filteredGroups();
    el("sighting-count").textContent = String(state.search.trim() ? groups.length : state.sightings.length);
    if (!groups.length) {
      const p = document.createElement("p");
      p.className = "muted";
      p.style.padding = "10px";
      p.textContent = state.search.trim() ? "No sightings match your search." : emptyMessage;
      list.appendChild(p);
      renderInspector();
      return;
    }
    groups.forEach((g) => {
      const s = g.representative;
      const row = document.createElement("button");
      row.type = "button";
      const isSelected = state.selectedSightingId != null && (s.id === state.selectedSightingId || g.items.some((item) => item.id === state.selectedSightingId));
      row.className = "sighting-row" + (s.kind === "semantic" ? " is-landmark" : "") + (isSelected ? " is-selected" : "");
      const primary = document.createElement("span");
      primary.className = "sighting-primary mono";
      if (s.kind === "geographic") {
        const cached = state.geocodeCache.get(`${s.latitude.toFixed(4)},${s.longitude.toFixed(4)}`);
        const base = cached || `${formatCoord(s.latitude, s.longitude)}${s.accuracy ? ` (±${Math.round(s.accuracy)}m)` : ""}`;
        primary.textContent = g.count > 1 ? `${base} (${g.count})` : base;
      } else {
        primary.textContent = s.semantic_label;
      }
      const when = document.createElement("span");
      when.className = "sighting-meta mono";
      when.textContent = sightingTime(s);
      row.append(primary, when);
      row.addEventListener("click", () => selectSighting(s, true));
      list.appendChild(row);
    });
    renderInspector();
  }

  function selectSighting(s, recenter = false) {
    state.selectedSightingId = s ? (s.id ?? null) : null;
    if (recenter && s) focusSighting(s);
    renderSightings();
    drawMap();
    if (s && s.kind === "geographic" && state.settings.reverse_geocoding_enabled) {
      lookupGeocode(s.latitude, s.longitude, false);
    }
  }

  async function lookupGeocode(lat, lon, manual = true) {
    const key = `${lat.toFixed(4)},${lon.toFixed(4)}`;
    if (state.geocodeCache.has(key)) return state.geocodeCache.get(key);
    const session = sessionGeneration;
    try {
      const data = await api(`/api/geocode?lat=${encodeURIComponent(lat)}&lon=${encodeURIComponent(lon)}`);
      if (session !== sessionGeneration) return null;
      if (data.disabled) {
        if (manual) toast("Enable Reverse Geocoding in Settings first.");
        return null;
      }
      if (data.label) {
        state.geocodeCache.set(key, data.label);
        renderHero();
        renderSightings();
        return data.label;
      }
    } catch (err) {
      if (manual && session === sessionGeneration) toast(`Address lookup failed: ${err.message}`);
    }
    return null;
  }

  function renderInspector() {
    const body = el("inspector-body");
    if (!body) return;
    body.replaceChildren();
    const active = state.sightings.find((s) => s.id === state.selectedSightingId) || state.sightings[0];
    if (!active) {
      const p = document.createElement("p");
      p.className = "muted";
      p.textContent = "Select a sighting from the map or timeline to inspect its evidence and coordinates.";
      body.appendChild(p);
      return;
    }
    const grid = document.createElement("div");
    grid.className = "kv-grid";
    const addRow = (label, value, isMono = false) => {
      const k = document.createElement("span");
      k.className = "kv-label";
      k.textContent = label;
      const v = document.createElement("span");
      v.className = isMono ? "kv-value mono" : "kv-value";
      v.textContent = value;
      grid.append(k, v);
    };
    if (active.kind === "geographic") {
      const cacheKey = `${active.latitude.toFixed(4)},${active.longitude.toFixed(4)}`;
      const place = state.geocodeCache.get(cacheKey);
      if (place) addRow("Place", place);
      addRow("Coords", formatCoord(active.latitude, active.longitude), true);
      addRow("Accuracy", Number.isFinite(active.accuracy) ? `±${Math.round(active.accuracy)} m` : "Unknown", true);
    } else {
      addRow("Landmark", active.semantic_label || "Semantic");
    }
    const hasProvider = active.provider_timestamp_ms != null;
    addRow("Provenance", hasProvider ? "Reported by provider" : "Recorded on server");
    addRow("Timestamp", formatUtcAndLocal(hasProvider ? active.provider_timestamp_ms : active.ingested_at_ms), true);
    addRow("Source", active.source || "—");
    body.appendChild(grid);

    if (active.kind === "geographic") {
      const actions = document.createElement("div");
      actions.className = "inspector-actions";
      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "btn btn-secondary btn-sm";
      copyBtn.textContent = "Copy Coords";
      copyBtn.addEventListener("click", () => copyText(formatCoord(active.latitude, active.longitude)));
      actions.appendChild(copyBtn);

      if (state.settings.reverse_geocoding_enabled) {
        const geoBtn = document.createElement("button");
        geoBtn.type = "button";
        geoBtn.className = "btn btn-secondary btn-sm";
        geoBtn.textContent = "Look Up Place";
        geoBtn.addEventListener("click", () => lookupGeocode(active.latitude, active.longitude, true));
        actions.appendChild(geoBtn);
      }

      const mapLink = document.createElement("a");
      mapLink.className = "btn btn-ghost btn-sm";
      mapLink.href = `https://maps.google.com/?q=${active.latitude},${active.longitude}`;
      mapLink.target = "_blank";
      mapLink.rel = "noopener noreferrer";
      mapLink.textContent = "Open in Maps";
      actions.appendChild(mapLink);
      body.appendChild(actions);
    }
  }

  async function copyText(text) {
    try {
      if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(text);
        toast("Copied coordinates.");
      } else {
        toast(text);
      }
    } catch {
      toast("Clipboard unavailable.");
    }
  }

  function applySettingsToUi(settings) {
    if (!settings) return;
    state.settings = { ...state.settings, ...settings };
    if (settings.map_style && ["standard", "imagery", "hybrid"].includes(settings.map_style)) {
      state.mapStyle = settings.map_style;
      updateMapStylePills();
    }
    if (typeof settings.grouped_sightings === "boolean") {
      state.grouped = settings.grouped_sightings;
      updateGroupButtons();
    }
    const pollSel = el("setting-poll-interval");
    if (pollSel) pollSel.value = String(state.settings.poll_interval_seconds ?? 900);
    const thresh = el("setting-threshold");
    if (thresh) thresh.value = String(state.settings.movement_threshold_meters ?? 150);
    const ret = el("setting-retention");
    if (ret) ret.value = String(state.settings.retention_days ?? 0);
    const geo = el("setting-geocode");
    if (geo) geo.checked = Boolean(state.settings.reverse_geocoding_enabled);
    const wh = el("setting-webhook-badge");
    if (wh) {
      wh.textContent = state.settings.webhook_configured ? "Configured" : "Not configured";
      wh.className = `badge ${state.settings.webhook_configured ? "is-ok" : "is-warn"}`;
    }
  }

  function updateMapStylePills() {
    document.querySelectorAll(".style-pills .pill").forEach((pill) => {
      const active = pill.dataset.mapStyle === state.mapStyle;
      pill.classList[active ? "add" : "remove"]("is-active");
      pill.setAttribute("aria-pressed", active ? "true" : "false");
    });
    updateAttribution();
  }

  function updateGroupButtons() {
    const gBtn = el("mode-grouped");
    const rBtn = el("mode-raw");
    if (gBtn) {
      gBtn.classList[state.grouped ? "add" : "remove"]("is-active");
      gBtn.setAttribute("aria-pressed", state.grouped ? "true" : "false");
    }
    if (rBtn) {
      rBtn.classList[state.grouped ? "remove" : "add"]("is-active");
      rBtn.setAttribute("aria-pressed", state.grouped ? "false" : "true");
    }
  }

  function toggleInspector() {
    state.inspectorOpen = !state.inspectorOpen;
    const shell = el("app");
    if (shell?.classList) {
      shell.classList[state.inspectorOpen ? "remove" : "add"]("inspector-collapsed");
    }
    const btn = el("toggle-inspector");
    if (btn) {
      btn.classList[state.inspectorOpen ? "add" : "remove"]("is-active");
      btn.setAttribute("aria-pressed", state.inspectorOpen ? "true" : "false");
    }
    setTimeout(resizeCanvas, 240);
  }

  async function selectDevice(id) {
    const session = sessionGeneration;
    state.selectedId = id;
    state.selectedSightingId = null;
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
    state.selectedSightingId = null;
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
      state.selectedSightingId = null;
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
    if (state.selectedSightingId && !state.sightings.some((s) => s.id === state.selectedSightingId)) {
      state.selectedSightingId = null;
    }
    renderHero();
    renderSightings();
    return true;
  }

  async function loadStatus() {
    const session = sessionGeneration;
    const st = await api("/api/status");
    if (session !== sessionGeneration) return;
    if (st.settings) applySettingsToUi(st.settings);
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

  async function runLocate() {
    if (!state.selectedId || state.locating) return;
    const session = sessionGeneration;
    const deviceId = state.selectedId;
    state.locating = true;
    el("locate-btn").disabled = true;
    setPollStage("fcm-connecting");
    startPulse();
    drawMap();
    try {
      let result = null;
      const res = await fetch("/api/poll/stream", {
        method: "POST",
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ device_id: deviceId }),
      });
      if (res.status === 401) {
        if (session === sessionGeneration) showLogin();
        return;
      }
      if (res.ok && res.body && typeof res.body.getReader === "function" && typeof TextDecoder === "function") {
        const reader = res.body.getReader();
        const decoder = new TextDecoder();
        let buffer = "";
        while (true) {
          const { value, done } = await reader.read();
          if (done) break;
          buffer += decoder.decode(value, { stream: true });
          const lines = buffer.split("\n");
          buffer = lines.pop() || "";
          for (const line of lines) {
            if (!line.trim()) continue;
            const evt = JSON.parse(line);
            if (session !== sessionGeneration) return;
            if (evt.event === "progress") setPollStage(evt.stage);
            else if (evt.event === "result") result = evt;
            else if (evt.event === "error") throw new Error(evt.error || "poll-failed");
          }
        }
      } else {
        result = await api("/api/poll", { method: "POST", body: JSON.stringify({ device_id: deviceId }) });
      }
      if (session !== sessionGeneration) return;
      toast(`Recorded ${result?.inserted ?? 0} new sighting(s).`);
      await loadDevices();
    } catch (err) {
      if (session === sessionGeneration && !el("app").hidden) {
        toast(`Locate failed: ${err.message}`);
      }
    } finally {
      if (session === sessionGeneration) {
        state.locating = false;
        stopPulse();
        setPollStage("");
        el("locate-btn").disabled = false;
        drawMap();
      }
    }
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

    const openSettings = el("open-settings");
    if (openSettings) {
      openSettings.addEventListener("click", async () => {
        const session = sessionGeneration;
        try {
          const settings = await api("/api/settings");
          if (session === sessionGeneration && !el("app").hidden) {
            applySettingsToUi(settings);
            el("settings-dialog").showModal();
          }
        } catch (err) {
          if (session === sessionGeneration && !el("app").hidden) toast(`Could not load settings: ${err.message}`);
        }
      });
    }
    const closeSettings = el("close-settings");
    if (closeSettings) closeSettings.addEventListener("click", () => el("settings-dialog").close());

    const settingsForm = el("settings-form");
    if (settingsForm) {
      settingsForm.addEventListener("submit", async (e) => {
        e.preventDefault();
        const session = sessionGeneration;
        try {
          const updated = await api("/api/settings", {
            method: "POST",
            body: JSON.stringify({
              poll_interval_seconds: Number(el("setting-poll-interval").value),
              movement_threshold_meters: Number(el("setting-threshold").value),
              retention_days: Number(el("setting-retention").value),
              reverse_geocoding_enabled: Boolean(el("setting-geocode").checked),
            }),
          });
          if (session !== sessionGeneration) return;
          applySettingsToUi(updated);
          el("settings-dialog").close();
          toast("Settings saved.");
          renderInspector();
        } catch (err) {
          if (session === sessionGeneration) toast(`Could not save settings: ${err.message}`);
        }
      });
    }

    const trackingToggle = el("device-tracking-toggle");
    if (trackingToggle) {
      trackingToggle.addEventListener("change", async (e) => {
        if (!state.selectedId) return;
        const enabled = Boolean(e.target.checked);
        const session = sessionGeneration;
        try {
          await api("/api/device/tracking", {
            method: "POST",
            body: JSON.stringify({ device_id: state.selectedId, tracking_enabled: enabled }),
          });
          if (session !== sessionGeneration) return;
          const dev = state.devices.find((d) => d.id === state.selectedId);
          if (dev) dev.tracking_enabled = enabled ? 1 : 0;
          renderDevices();
          toast(enabled ? "Auto-poll enabled." : "Auto-poll paused.");
        } catch (err) {
          if (session === sessionGeneration) {
            e.target.checked = !enabled;
            toast(`Could not update device: ${err.message}`);
          }
        }
      });
    }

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

    el("locate-btn").addEventListener("click", runLocate);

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

    const copyBtn = el("copy-coords-btn");
    if (copyBtn) {
      copyBtn.addEventListener("click", () => {
        const latest = state.sightings.find((s) => s.kind === "geographic" && Number.isFinite(s.latitude) && Number.isFinite(s.longitude));
        if (latest) copyText(formatCoord(latest.latitude, latest.longitude));
      });
    }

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

    document.querySelectorAll(".style-pills .pill").forEach((pill) => {
      pill.addEventListener("click", () => {
        state.mapStyle = pill.dataset.mapStyle || "standard";
        updateMapStylePills();
        drawMap();
        api("/api/settings", { method: "POST", body: JSON.stringify({ map_style: state.mapStyle }) }).catch(() => {});
      });
    });

    const modeGrouped = el("mode-grouped");
    const modeRaw = el("mode-raw");
    if (modeGrouped) {
      modeGrouped.addEventListener("click", () => {
        state.grouped = true;
        updateGroupButtons();
        renderSightings();
        api("/api/settings", { method: "POST", body: JSON.stringify({ grouped_sightings: true }) }).catch(() => {});
      });
    }
    if (modeRaw) {
      modeRaw.addEventListener("click", () => {
        state.grouped = false;
        updateGroupButtons();
        renderSightings();
        api("/api/settings", { method: "POST", body: JSON.stringify({ grouped_sightings: false }) }).catch(() => {});
      });
    }

    const searchInput = el("sighting-search");
    if (searchInput) {
      searchInput.addEventListener("input", (e) => {
        state.search = e.target.value || "";
        renderSightings();
      });
    }

    const toggleBtn = el("toggle-inspector");
    if (toggleBtn) toggleBtn.addEventListener("click", toggleInspector);

    el("zoom-in").addEventListener("click", () => { state.map.zoom = Math.min(18, state.map.zoom + 1); drawMap(); });
    el("zoom-out").addEventListener("click", () => { state.map.zoom = Math.max(2, state.map.zoom - 1); drawMap(); });
    el("fit-trail").addEventListener("click", fitTrail);

    const canvas = el("map-canvas");
    canvas.addEventListener("pointerdown", (e) => {
      state.map.dragging = true;
      state.map.moved = false;
      state.map.startX = state.map.lastX = e.clientX;
      state.map.startY = state.map.lastY = e.clientY;
      canvas.setPointerCapture(e.pointerId);
    });
    canvas.addEventListener("pointermove", (e) => {
      if (!state.map.dragging) return;
      const dx = e.clientX - state.map.lastX;
      const dy = e.clientY - state.map.lastY;
      if (Math.abs(e.clientX - state.map.startX) + Math.abs(e.clientY - state.map.startY) > 4) {
        state.map.moved = true;
      }
      state.map.lastX = e.clientX;
      state.map.lastY = e.clientY;
      state.map.lon = xToLon(lonToX(state.map.lon, state.map.zoom) - dx, state.map.zoom);
      state.map.lat = yToLat(latToY(state.map.lat, state.map.zoom) - dy, state.map.zoom);
      drawMap();
    });
    canvas.addEventListener("pointerup", (e) => {
      const wasClick = state.map.dragging && !state.map.moved;
      state.map.dragging = false;
      if (!wasClick) return;
      const rect = canvas.getBoundingClientRect();
      const px = e.clientX - rect.left;
      const py = e.clientY - rect.top;
      let hit = null;
      let bestDist = Infinity;
      for (const pt of state.hitPoints) {
        const d = Math.hypot(px - pt.x, py - pt.y);
        if (d <= pt.r && d < bestDist) { hit = pt.sighting; bestDist = d; }
      }
      if (hit) selectSighting(hit, false);
    });
    canvas.addEventListener("dblclick", () => {
      state.map.zoom = Math.min(18, state.map.zoom + 1);
      drawMap();
    });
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

    if (typeof document.addEventListener === "function") {
      document.addEventListener("keydown", (e) => {
        if (el("app").hidden) return;
        const mod = e.metaKey || e.ctrlKey;
        const key = String(e.key || "").toLowerCase();
        if (mod && key === "f") {
          e.preventDefault();
          if (!state.inspectorOpen) toggleInspector();
          el("sighting-search")?.focus?.();
        } else if (mod && e.shiftKey && key === "h") {
          e.preventDefault();
          toggleInspector();
        } else if (mod && key === "e") {
          e.preventDefault();
          el("export-csv")?.click?.();
        } else if (!mod && key === "r" && !["INPUT", "TEXTAREA", "SELECT"].includes(e.target?.tagName || "")) {
          e.preventDefault();
          runLocate();
        } else if (key === "escape" && state.selectedSightingId) {
          state.selectedSightingId = null;
          renderSightings();
          drawMap();
        }
      });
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
