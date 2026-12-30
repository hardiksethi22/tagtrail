(function () {
  "use strict";

  const SVG_NS = "http://www.w3.org/2000/svg";

  const DEMO_TRACKERS = {
    keyring: {
      name: "Demo Keyring",
      alertDistance: "420 m from Lands End",
      sightings: [
        { id: "k5", group: "g3", label: "Ocean Beach Trail", rel: "11m ago", abs: "Today, 16:38 UTC", coords: "37.77120° N, 122.47810° W", acc: "±18 m", prov: "synthetic fixture", x: 428, y: 112, hoursAgo: 0.18 },
        { id: "k4", group: "g3", label: "Ocean Beach Trail", rel: "14m ago", abs: "Today, 16:35 UTC", coords: "37.77112° N, 122.47824° W", acc: "±20 m", prov: "synthetic fixture", x: 416, y: 120, hoursAgo: 0.23 },
        { id: "k3", group: "g2", label: "Sutro Baths", rel: "28m ago", abs: "Today, 16:21 UTC", coords: "37.76990° N, 122.48280° W", acc: "±16 m", prov: "synthetic fixture", x: 282, y: 184, hoursAgo: 0.47 },
        { id: "k2", group: "g2", label: "Sutro Baths", rel: "33m ago", abs: "Today, 16:16 UTC", coords: "37.76985° N, 122.48292° W", acc: "±22 m", prov: "synthetic fixture", x: 270, y: 191, hoursAgo: 0.55 },
        { id: "k1", group: "g1", label: "Lands End", rel: "52m ago", abs: "Today, 15:57 UTC", coords: "37.76940° N, 122.48620° W", acc: "±18 m", prov: "synthetic fixture", x: 142, y: 252, hoursAgo: 0.87 }
      ]
    },
    backpack: {
      name: "Demo Backpack",
      alertDistance: "310 m from Market Street",
      sightings: [
        { id: "b3", group: "bg2", label: "Yerba Buena Gardens", rel: "34m ago", abs: "Today, 16:15 UTC", coords: "37.77610° N, 122.41720° W", acc: "±14 m", prov: "synthetic fixture", x: 392, y: 138, hoursAgo: 0.57 },
        { id: "b2", group: "bg2", label: "Yerba Buena Gardens", rel: "39m ago", abs: "Today, 16:10 UTC", coords: "37.77604° N, 122.41731° W", acc: "±18 m", prov: "synthetic fixture", x: 381, y: 144, hoursAgo: 0.65 },
        { id: "b1", group: "bg1", label: "Market Street", rel: "2h ago", abs: "Today, 14:49 UTC", coords: "37.77490° N, 122.41940° W", acc: "±24 m", prov: "synthetic fixture", x: 176, y: 232, hoursAgo: 2.0 },
        { id: "b0", group: "bg0", label: "Ferry Building", rel: "3d ago", abs: "3 days ago, 09:12 UTC", coords: "37.79550° N, 122.39370° W", acc: "±19 m", prov: "synthetic fixture", x: 472, y: 258, hoursAgo: 72.0 }
      ]
    }
  };

  let activeTracker = "keyring";
  let activeWindow = "24h";
  let simplified = true;
  let selectedId = "k5";
  let ringingTracker = null;
  let alertTimer = null;

  const deviceTitle = document.querySelector("[data-preview-device]");
  const subtitle = document.querySelector("[data-preview-subtitle]");
  const feedList = document.querySelector("[data-feed-list]");
  const inspector = document.querySelector("[data-inspector-detail]");
  const svgTrail = document.querySelector("[data-svg-trail]");
  const modeToggle = document.querySelector("[data-toggle-raw]");
  const playSoundBtn = document.querySelector("[data-play-sound]");
  const soundLabel = document.querySelector("[data-sound-label]");
  const statusDot = document.querySelector("[data-status-dot]");
  const statusText = document.querySelector("[data-status-text]");
  const simulateAlertBtn = document.querySelector("[data-simulate-alert]");
  const alertToast = document.querySelector("[data-alert-toast]");
  const alertTitle = document.querySelector("[data-alert-title]");
  const alertDetail = document.querySelector("[data-alert-detail]");
  const alertViewBtn = document.querySelector("[data-alert-view]");
  const alertDismissBtn = document.querySelector("[data-alert-dismiss]");

  function windowLimitHours() {
    if (activeWindow === "1h") return 1;
    if (activeWindow === "24h") return 24;
    if (activeWindow === "7d") return 168;
    return Infinity;
  }

  function visibleSightings() {
    const tracker = DEMO_TRACKERS[activeTracker];
    const maxHours = windowLimitHours();
    const filtered = tracker.sightings.filter((item) => item.hoursAgo <= maxHours);
    if (!simplified) {
      return filtered.map((item) => ({ ...item, groupCount: 1 }));
    }
    const grouped = [];
    const seen = new Map();
    filtered.forEach((item) => {
      if (seen.has(item.group)) {
        seen.get(item.group).groupCount += 1;
      } else {
        const entry = { ...item, groupCount: 1 };
        seen.set(item.group, entry);
        grouped.push(entry);
      }
    });
    return grouped;
  }

  function makeSvgEl(tag, attrs) {
    const el = document.createElementNS(SVG_NS, tag);
    Object.keys(attrs).forEach((key) => {
      el.setAttribute(key, String(attrs[key]));
    });
    return el;
  }

  function updateSoundUI() {
    const isRinging = ringingTracker === activeTracker;
    playSoundBtn.setAttribute("aria-pressed", String(isRinging));
    playSoundBtn.classList.toggle("is-ringing", isRinging);
    soundLabel.textContent = isRinging ? "Stop Sound" : "Play Sound";
    statusDot.classList.toggle("is-ringing", isRinging);
    statusText.textContent = isRinging
      ? "Sound playing (simulated relay)"
      : "Ready · Local SQLite";
  }

  function hideAlertToast() {
    if (alertTimer) {
      window.clearTimeout(alertTimer);
      alertTimer = null;
    }
    alertToast.hidden = true;
  }

  function showMovementAlert() {
    const tracker = DEMO_TRACKERS[activeTracker];
    const latest = tracker.sightings[0];
    alertTitle.textContent = `${tracker.name} moved`;
    alertDetail.textContent = `${tracker.alertDistance} · Now near ${latest.label} (${latest.rel})`;
    alertToast.hidden = false;
    if (alertTimer) {
      window.clearTimeout(alertTimer);
    }
    alertTimer = window.setTimeout(hideAlertToast, 6500);
  }

  function render() {
    const tracker = DEMO_TRACKERS[activeTracker];
    const items = visibleSightings();
    if (!items.some((i) => i.id === selectedId)) {
      selectedId = items[0] ? items[0].id : null;
    }

    deviceTitle.textContent = tracker.name;
    const noun = simplified
      ? (items.length === 1 ? "group" : "groups")
      : (items.length === 1 ? "sighting" : "sightings");
    subtitle.textContent = `${items.length} ${noun} in ${activeWindow}`;
    modeToggle.textContent = simplified ? "Grouped" : "Raw";
    modeToggle.setAttribute("aria-pressed", String(!simplified));
    updateSoundUI();

    svgTrail.replaceChildren();
    const topoPaths = [
      "M -20 96 Q 140 58 280 108 T 580 78",
      "M -20 278 Q 160 226 320 292 T 580 264",
      "M 64 -10 Q 98 164 44 370",
      "M 476 -10 Q 446 180 494 370"
    ];
    topoPaths.forEach((d) => {
      svgTrail.appendChild(
        makeSvgEl("path", {
          d,
          fill: "none",
          stroke: "var(--map-road)",
          "stroke-width": "1.35"
        })
      );
    });

    if (items.length > 1) {
      const pts = [...items].reverse().map((i) => `${i.x},${i.y}`).join(" ");
      svgTrail.appendChild(
        makeSvgEl("polyline", {
          points: pts,
          fill: "none",
          stroke: "var(--accent)",
          "stroke-width": "2.6",
          "stroke-dasharray": "6 5",
          "stroke-linecap": "round",
          "stroke-linejoin": "round",
          opacity: "0.85"
        })
      );
    }

    const isRinging = ringingTracker === activeTracker;
    items.forEach((item, idx) => {
      const isSelected = item.id === selectedId;
      const isLatest = idx === 0;

      if (isLatest && isRinging) {
        svgTrail.appendChild(
          makeSvgEl("circle", {
            cx: item.x,
            cy: item.y,
            r: 22,
            fill: "none",
            stroke: "var(--accent)",
            "stroke-width": "2",
            class: "sound-pulse"
          })
        );
        svgTrail.appendChild(
          makeSvgEl("circle", {
            cx: item.x,
            cy: item.y,
            r: 22,
            fill: "none",
            stroke: "var(--accent)",
            "stroke-width": "1.6",
            class: "sound-pulse sound-pulse-delay"
          })
        );
      }

      if (isSelected || isLatest) {
        svgTrail.appendChild(
          makeSvgEl("circle", {
            cx: item.x,
            cy: item.y,
            r: 26,
            fill: "var(--accent-ring)",
            stroke: "var(--accent)",
            "stroke-opacity": "0.55",
            "stroke-width": "1.2"
          })
        );
      }

      const dot = makeSvgEl("circle", {
        cx: item.x,
        cy: item.y,
        r: isSelected || isLatest ? 7.5 : 5,
        fill: isSelected || isLatest ? "var(--accent)" : "var(--map-dot-hist)",
        stroke: isSelected || isLatest ? "var(--surface)" : "var(--map-dot-hist-stroke)",
        "stroke-width": isSelected || isLatest ? "2" : "1.5"
      });
      dot.style.cursor = "pointer";
      dot.addEventListener("click", () => {
        selectedId = item.id;
        render();
      });
      svgTrail.appendChild(dot);

      const label = makeSvgEl("text", {
        x: item.x,
        y: item.y - 16,
        "text-anchor": "middle",
        fill: isSelected || isLatest ? "var(--map-label)" : "var(--map-label-muted)",
        "font-size": "11.5",
        "font-weight": isSelected || isLatest ? "650" : "500"
      });
      label.textContent = item.label;
      svgTrail.appendChild(label);
    });

    feedList.replaceChildren();
    items.forEach((item) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "feed-row" + (item.id === selectedId ? " is-selected" : "");

      const mainSpan = document.createElement("span");
      mainSpan.className = "feed-row-main";

      const titleSpan = document.createElement("span");
      titleSpan.className = "feed-row-title";
      titleSpan.textContent = item.label;
      mainSpan.appendChild(titleSpan);

      if (simplified && item.groupCount > 1) {
        const metaSpan = document.createElement("span");
        metaSpan.className = "feed-row-meta tabular";
        metaSpan.textContent = `${item.groupCount} reports grouped`;
        mainSpan.appendChild(metaSpan);
      }

      const timeSpan = document.createElement("span");
      timeSpan.className = "feed-row-time";
      timeSpan.textContent = item.rel;

      btn.append(mainSpan, timeSpan);
      btn.addEventListener("click", () => {
        selectedId = item.id;
        render();
      });
      feedList.appendChild(btn);
    });

    if (items.length === 0) {
      const empty = document.createElement("p");
      empty.style.margin = "12px 10px";
      empty.style.fontSize = "12.5px";
      empty.style.color = "var(--ink-muted)";
      empty.textContent = "No sightings inside this time window.";
      feedList.appendChild(empty);
    }

    const selected = items.find((i) => i.id === selectedId);
    inspector.replaceChildren();
    if (selected) {
      const heading = document.createElement("h4");
      heading.textContent = selected.label;
      const kv = document.createElement("div");
      kv.className = "inspector-kv";
      const rows = [
        ["Coordinates", selected.coords, true],
        ["Reported", selected.abs, false],
        ["Accuracy", selected.acc, false],
        ["Provenance", selected.prov, false],
        ["Sound relay", ringingTracker === activeTracker ? "Playing (sim)" : "Idle", false]
      ];
      rows.forEach(([label, val, mono]) => {
        const keyEl = document.createElement("span");
        keyEl.textContent = label;
        const valEl = document.createElement(mono ? "code" : "span");
        valEl.textContent = val;
        kv.append(keyEl, valEl);
      });
      inspector.append(heading, kv);
    } else {
      const empty = document.createElement("p");
      empty.style.margin = "0";
      empty.style.color = "var(--ink-muted)";
      empty.textContent = "Select a sighting to inspect its metadata.";
      inspector.appendChild(empty);
    }
  }

  document.querySelectorAll("[data-tracker]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-tracker]").forEach((b) => b.classList.remove("is-active"));
      btn.classList.add("is-active");
      activeTracker = btn.dataset.tracker;
      selectedId = DEMO_TRACKERS[activeTracker].sightings[0].id;
      hideAlertToast();
      render();
    });
  });

  document.querySelectorAll("[data-window]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-window]").forEach((b) => b.classList.remove("is-active"));
      btn.classList.add("is-active");
      activeWindow = btn.dataset.window;
      render();
    });
  });

  modeToggle.addEventListener("click", () => {
    simplified = !simplified;
    render();
  });

  playSoundBtn.addEventListener("click", () => {
    ringingTracker = ringingTracker === activeTracker ? null : activeTracker;
    render();
  });

  simulateAlertBtn.addEventListener("click", showMovementAlert);
  alertDismissBtn.addEventListener("click", hideAlertToast);
  alertViewBtn.addEventListener("click", () => {
    selectedId = DEMO_TRACKERS[activeTracker].sightings[0].id;
    hideAlertToast();
    render();
  });

  // Copy Homebrew command with instant visual + screen-reader feedback
  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    const labelEl = btn.querySelector("[data-copy-label]");
    const statusEl = document.querySelector("[data-copy-status]");
    let resetTimer = null;

    btn.addEventListener("click", () => {
      const target = document.getElementById(btn.dataset.copyTarget);
      if (!target) return;
      const text = target.textContent.trim();

      const markCopied = () => {
        btn.classList.add("is-copied");
        if (labelEl) labelEl.textContent = "Copied";
        if (statusEl) statusEl.textContent = "Homebrew install command copied to clipboard.";
        if (resetTimer) window.clearTimeout(resetTimer);
        resetTimer = window.setTimeout(() => {
          btn.classList.remove("is-copied");
          if (labelEl) labelEl.textContent = "Copy";
          if (statusEl) statusEl.textContent = "";
        }, 2200);
      };

      if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        navigator.clipboard.writeText(text).then(markCopied).catch(() => {
          fallbackCopy(text, markCopied);
        });
      } else {
        fallbackCopy(text, markCopied);
      }
    });
  });

  function fallbackCopy(text, onDone) {
    const textarea = document.createElement("textarea");
    textarea.value = text;
    textarea.setAttribute("readonly", "");
    textarea.style.position = "fixed";
    textarea.style.opacity = "0";
    document.body.appendChild(textarea);
    textarea.select();
    try {
      document.execCommand("copy");
      onDone();
    } catch {
      // Clipboard denied; user can still select the command text directly.
    } finally {
      document.body.removeChild(textarea);
    }
  }

  render();

  function isSafeGitHubAssetUrl(rawUrl) {
    if (typeof rawUrl !== "string") return false;
    try {
      const parsed = new URL(rawUrl);
      if (parsed.protocol !== "https:") return false;
      const host = parsed.hostname.toLowerCase();
      return (
        host === "github.com" ||
        host === "objects.githubusercontent.com" ||
        host.endsWith(".github.com") ||
        host.endsWith(".githubusercontent.com")
      );
    } catch {
      return false;
    }
  }

  // Resolve latest GitHub Release download links dynamically with clean fallback
  fetch("https://api.github.com/repos/hardiksethi22/tagtrail/releases/latest")
    .then((res) => (res.ok ? res.json() : null))
    .then((release) => {
      if (!release || !Array.isArray(release.assets)) return;
      const dmg = release.assets.find((a) => typeof a?.name === "string" && a.name.endsWith(".dmg"));
      const zip = release.assets.find((a) => typeof a?.name === "string" && a.name.endsWith(".zip"));
      const apk = release.assets.find((a) => typeof a?.name === "string" && a.name.endsWith(".apk"));
      const tag = typeof release.tag_name === "string" ? release.tag_name : null;

      if (dmg && isSafeGitHubAssetUrl(dmg.browser_download_url)) {
        document.querySelectorAll("[data-download-dmg]").forEach((el) => {
          el.href = dmg.browser_download_url;
        });
        const label = document.querySelector("[data-download-label]");
        if (label && tag) {
          label.textContent = `Download ${tag} (macOS)`;
        }
        const dmgCode = document.querySelector("[data-dmg-filename]");
        if (dmgCode) {
          dmgCode.textContent = dmg.name;
        }
      }
      if (zip && isSafeGitHubAssetUrl(zip.browser_download_url)) {
        document.querySelectorAll("[data-download-zip]").forEach((el) => {
          el.href = zip.browser_download_url;
        });
      }
      if (apk && isSafeGitHubAssetUrl(apk.browser_download_url)) {
        document.querySelectorAll("[data-download-apk]").forEach((el) => {
          el.href = apk.browser_download_url;
        });
        const apkLabel = document.querySelector("[data-apk-label]");
        if (apkLabel && tag) {
          apkLabel.textContent = `Download ${tag} APK`;
        }
        const apkCode = document.querySelector("[data-apk-filename]");
        if (apkCode) {
          apkCode.textContent = apk.name;
        }
      }
      const meta = document.querySelector("[data-release-meta]");
      if (meta && tag) {
        meta.textContent = `${tag} · macOS 14+ (Apple Silicon) · Android 8.0+ (API 26) · GPLv3 · Ad-hoc signed`;
      }
    })
    .catch(() => {});
})();
