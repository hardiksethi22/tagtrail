(function () {
  const DEMO_TRACKERS = {
    keyring: {
      name: "Demo Keyring",
      sightings: [
        { id: "k3", label: "Ocean Beach Trail", rel: "11m ago", abs: "Today, 16:38", coords: "37.77120° N, 122.47810° W", acc: "±18 m", prov: "synthetic fixture", x: 420, y: 120, hoursAgo: 0.2 },
        { id: "k2", label: "Sutro Baths", rel: "22m ago", abs: "Today, 16:27", coords: "37.76990° N, 122.48280° W", acc: "±18 m", prov: "synthetic fixture", x: 280, y: 185, hoursAgo: 0.4 },
        { id: "k1", label: "Lands End", rel: "33m ago", abs: "Today, 16:16", coords: "37.76940° N, 122.48620° W", acc: "±18 m", prov: "synthetic fixture", x: 145, y: 245, hoursAgo: 0.6 }
      ]
    },
    backpack: {
      name: "Demo Backpack",
      sightings: [
        { id: "b2", label: "Yerba Buena Gardens", rel: "34m ago", abs: "Today, 16:15", coords: "37.77610° N, 122.41720° W", acc: "±18 m", prov: "synthetic fixture", x: 385, y: 140, hoursAgo: 0.6 },
        { id: "b1", label: "Market Street", rel: "90m ago", abs: "Today, 15:19", coords: "37.77490° N, 122.41940° W", acc: "±18 m", prov: "synthetic fixture", x: 185, y: 230, hoursAgo: 1.5 }
      ]
    }
  };

  let activeTracker = "keyring";
  let activeWindow = "24h";
  let simplified = true;
  let selectedId = "k3";

  const deviceTitle = document.querySelector("[data-preview-device]");
  const subtitle = document.querySelector("[data-preview-subtitle]");
  const feedList = document.querySelector("[data-feed-list]");
  const inspector = document.querySelector("[data-inspector-detail]");
  const svgTrail = document.querySelector("[data-svg-trail]");
  const modeToggle = document.querySelector("[data-toggle-raw]");

  function visibleSightings() {
    const tracker = DEMO_TRACKERS[activeTracker];
    const maxHours = activeWindow === "1h" ? 1 : activeWindow === "24h" ? 24 : activeWindow === "7d" ? 168 : Infinity;
    return tracker.sightings.filter((item) => item.hoursAgo <= maxHours);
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

    // Render SVG map topography lines, points, and dashed path
    svgTrail.innerHTML = "";
    const topoPaths = [
      "M -20 90 Q 140 60 280 110 T 580 75",
      "M -20 275 Q 160 230 320 295 T 580 265",
      "M 60 -10 Q 95 160 40 370",
      "M 475 -10 Q 445 180 495 370"
    ];
    topoPaths.forEach((d) => {
      const road = document.createElementNS("http://www.w3.org/2000/svg", "path");
      road.setAttribute("d", d);
      road.setAttribute("fill", "none");
      road.setAttribute("stroke", "rgba(148, 163, 184, 0.11)");
      road.setAttribute("stroke-width", "1.4");
      svgTrail.appendChild(road);
    });
    if (items.length > 1) {
      const pts = [...items].reverse().map((i) => `${i.x},${i.y}`).join(" ");
      const poly = document.createElementNS("http://www.w3.org/2000/svg", "polyline");
      poly.setAttribute("points", pts);
      poly.setAttribute("fill", "none");
      poly.setAttribute("stroke", "url(#trailGrad)");
      poly.setAttribute("stroke-width", "3");
      poly.setAttribute("stroke-dasharray", "6 5");
      poly.setAttribute("stroke-linecap", "round");
      svgTrail.appendChild(poly);
    }

    items.forEach((item, idx) => {
      const isSelected = item.id === selectedId;
      const isLatest = idx === 0;
      if (isSelected || isLatest) {
        const acc = document.createElementNS("http://www.w3.org/2000/svg", "circle");
        acc.setAttribute("cx", item.x);
        acc.setAttribute("cy", item.y);
        acc.setAttribute("r", "26");
        acc.setAttribute("fill", "rgba(79, 99, 235, 0.14)");
        acc.setAttribute("stroke", "rgba(79, 99, 235, 0.45)");
        acc.setAttribute("stroke-width", "1.2");
        svgTrail.appendChild(acc);
      }
      const dot = document.createElementNS("http://www.w3.org/2000/svg", "circle");
      dot.setAttribute("cx", item.x);
      dot.setAttribute("cy", item.y);
      dot.setAttribute("r", isSelected || isLatest ? "8" : "5");
      dot.setAttribute("fill", isSelected || isLatest ? "url(#trailGrad)" : "#ffffff");
      dot.setAttribute("stroke", isSelected ? "#ffffff" : "rgba(0,0,0,0.4)");
      dot.setAttribute("stroke-width", isSelected ? "2" : "1");
      dot.style.cursor = "pointer";
      dot.addEventListener("click", () => {
        selectedId = item.id;
        render();
      });
      svgTrail.appendChild(dot);

      const label = document.createElementNS("http://www.w3.org/2000/svg", "text");
      label.setAttribute("x", item.x);
      label.setAttribute("y", item.y - 14);
      label.setAttribute("text-anchor", "middle");
      label.setAttribute("fill", isSelected || isLatest ? "#e2e8f0" : "#94a3b8");
      label.setAttribute("font-size", "11");
      label.setAttribute("font-weight", isSelected || isLatest ? "600" : "500");
      label.textContent = item.label;
      svgTrail.appendChild(label);
    });

    // Render feed list
    feedList.textContent = "";
    items.forEach((item) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "feed-row" + (item.id === selectedId ? " is-selected" : "");
      const titleSpan = document.createElement("span");
      titleSpan.className = "feed-row-title";
      titleSpan.textContent = item.label;
      const timeSpan = document.createElement("span");
      timeSpan.className = "feed-row-time";
      timeSpan.textContent = item.rel;
      btn.append(titleSpan, timeSpan);
      btn.addEventListener("click", () => {
        selectedId = item.id;
        render();
      });
      feedList.appendChild(btn);
    });

    const selected = items.find((i) => i.id === selectedId);
    inspector.textContent = "";
    if (selected) {
      const heading = document.createElement("h4");
      heading.textContent = selected.label;
      const kv = document.createElement("div");
      kv.className = "inspector-kv";
      const rows = [
        ["Coordinates", selected.coords, true],
        ["Reported", selected.abs, false],
        ["Accuracy", selected.acc, false],
        ["Provenance", selected.prov, false]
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
      empty.style.color = "var(--text-muted)";
      empty.textContent = "No sightings in this window.";
      inspector.appendChild(empty);
    }
  }

  document.querySelectorAll("[data-tracker]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-tracker]").forEach((b) => b.classList.remove("is-active"));
      btn.classList.add("is-active");
      activeTracker = btn.dataset.tracker;
      selectedId = DEMO_TRACKERS[activeTracker].sightings[0].id;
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

  render();

  function isSafeGitHubAssetUrl(rawUrl) {
    if (typeof rawUrl !== "string") return false;
    try {
      const parsed = new URL(rawUrl);
      if (parsed.protocol !== "https:") return false;
      const host = parsed.hostname.toLowerCase();
      return host === "github.com" || host === "objects.githubusercontent.com" || host.endsWith(".github.com") || host.endsWith(".githubusercontent.com");
    } catch {
      return false;
    }
  }

  // Resolve latest GitHub Release download links dynamically
  fetch("https://api.github.com/repos/hardiksethi22/tagtrail/releases/latest")
    .then((res) => (res.ok ? res.json() : null))
    .then((release) => {
      if (!release || !Array.isArray(release.assets)) return;
      const dmg = release.assets.find((a) => typeof a?.name === "string" && a.name.endsWith(".dmg"));
      const zip = release.assets.find((a) => typeof a?.name === "string" && a.name.endsWith(".zip"));
      if (dmg && isSafeGitHubAssetUrl(dmg.browser_download_url)) {
        document.querySelectorAll("[data-download-dmg]").forEach((el) => {
          el.href = dmg.browser_download_url;
        });
        const label = document.querySelector("[data-download-label]");
        if (label && typeof release.tag_name === "string") {
          label.textContent = `Download ${release.tag_name} (.dmg)`;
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
      const meta = document.querySelector("[data-release-meta]");
      if (meta && typeof release.tag_name === "string") {
        meta.textContent = `${release.tag_name} · macOS 14+ (Apple Silicon) · Ad-hoc signed · Open source`;
      }
    })
    .catch(() => {});
})();
