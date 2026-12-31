const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const response = (data, status = 200) => ({ ok: status < 400, status, json: async () => data });

async function openDashboard(fetch) {
  const nodes = new Map();
  const context2d = new Proxy({}, { get: () => () => {} });
  class Element {
    constructor() {
      this.children = [];
      this.handlers = {};
      this.attributes = {};
      this.style = {};
      this.classList = { add() {}, remove() {} };
      this.hidden = false;
      this.textContent = "";
    }
    addEventListener(name, handler) { this.handlers[name] = handler; }
    setAttribute(name, value) { this.attributes[name] = String(value); }
    getAttribute(name) { return this.attributes[name]; }
    append(...children) { this.children.push(...children); }
    appendChild(child) { this.children.push(child); }
    replaceChildren(...children) { this.children = children; }
    getBoundingClientRect() { return { width: 300, height: 200 }; }
    getContext() { return context2d; }
    setPointerCapture() {}
    close() { this.open = false; }
  }
  const element = (id) => {
    if (!nodes.has(id)) {
      const node = new Element();
      if (id === "status-toast") node.hidden = true;
      nodes.set(id, node);
    }
    return nodes.get(id);
  };
  const pills = ["1h", "24h", "7d", "all"].map((window) => {
    const pill = element(`window-${window}`);
    pill.dataset = { window };
    pill.setAttribute("aria-pressed", window === "24h");
    return pill;
  });
  const document = {
    getElementById: element,
    createElement: () => new Element(),
    querySelectorAll: (selector) => selector === ".window-pills .pill" ? pills : [],
    documentElement: {},
  };
  const window = {
    devicePixelRatio: 1,
    matchMedia: () => ({ matches: false }),
    addEventListener() {},
  };
  const source = fs.readFileSync(path.join(__dirname, "../static/app.js"), "utf8");
  vm.runInNewContext(source, {
    document, window, fetch, Image: class {}, getComputedStyle: () => ({ getPropertyValue: () => "" }),
    setTimeout: () => 1, clearTimeout() {}, console, Date, Math, Number, Map, Promise,
  });
  await new Promise(setImmediate);
  return element;
}

test("a late response cannot show another device's location", async () => {
  const devices = [
    { id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" },
    { id: "b", name: "Bag", network: "google", kind: "tracker", profile_id: "google" },
  ];
  const sighting = (latitude) => ({
    kind: "geographic", latitude, longitude: 1, accuracy: 10,
    provider_timestamp_ms: 1700000000000, ingested_at_ms: 1700000000000,
  });
  let resolveBag;
  const bagResponse = new Promise((resolve) => { resolveBag = resolve; });
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices });
    if (url.startsWith("/api/sightings?device_id=a")) return response({ sightings: [sighting(10)] });
    if (url.startsWith("/api/sightings?device_id=b")) return bagResponse;
    throw new Error(`Unexpected request: ${url}`);
  });

  const clickDevice = (index) => element("device-list").children[index].handlers.click();
  const pendingBag = clickDevice(1);
  assert.equal(element("hero-name").textContent, "Bag");
  assert.doesNotMatch(element("hero-meta").textContent, /10\.00000, 1\.00000/);
  assert.match(element("sighting-list").children[0].textContent, /Loading/);
  await clickDevice(0);
  resolveBag(response({ sightings: [sighting(66)] }));
  await pendingBag;

  assert.equal(element("hero-name").textContent, "Keys");
  assert.match(element("hero-meta").textContent, /10\.00000, 1\.00000/);
});

test("a failed request for a previously selected device does not show an error", async () => {
  const devices = [
    { id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" },
    { id: "b", name: "Bag", network: "google", kind: "tracker", profile_id: "google" },
  ];
  let rejectBag;
  const bagResponse = new Promise((_, reject) => { rejectBag = reject; });
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices });
    if (url.startsWith("/api/sightings?device_id=a")) return response({ sightings: [] });
    if (url.startsWith("/api/sightings?device_id=b")) return bagResponse;
    throw new Error(`Unexpected request: ${url}`);
  });
  const pendingBag = element("device-list").children[1].handlers.click();
  await element("device-list").children[0].handlers.click();
  rejectBag(new Error("Old request failed"));
  await pendingBag;
  assert.equal(element("status-toast").hidden, true);
});

test("a failed sighting load shows an error instead of a loading or empty state", async () => {
  const devices = [
    { id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" },
    { id: "b", name: "Bag", network: "google", kind: "tracker", profile_id: "google" },
  ];
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices });
    if (url.startsWith("/api/sightings?device_id=a")) return response({ sightings: [] });
    if (url.startsWith("/api/sightings?device_id=b")) return response({ error: "Unavailable" }, 503);
    throw new Error(`Unexpected request: ${url}`);
  });
  await element("device-list").children[1].handlers.click();
  assert.match(element("sighting-list").children[0].textContent, /Could not load/);
  assert.match(element("status-toast").textContent, /Unavailable/);
});

test("a failed lock keeps the workspace visible and reports the error", async () => {
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices: [] });
    if (url === "/api/logout") return response({ error: "Could not end session" }, 500);
    throw new Error(`Unexpected request: ${url}`);
  });
  await element("logout-btn").handlers.click();
  assert.equal(element("app").hidden, false);
  assert.equal(element("status-toast").hidden, false);
  assert.match(element("status-toast").textContent, /Could not end session/);
});

test("locking clears the previous session before another login loads", async () => {
  let deviceRequests = 0;
  let resolveDevices;
  const delayedDevices = new Promise((resolve) => { resolveDevices = resolve; });
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") {
      deviceRequests++;
      return deviceRequests === 1
        ? response({ devices: [{ id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" }] })
        : delayedDevices;
    }
    if (url.startsWith("/api/sightings?device_id=a")) return response({ sightings: [] });
    if (url === "/api/logout" || url === "/api/login") return response({});
    throw new Error(`Unexpected request: ${url}`);
  });
  element("apple-password").value = "private-password";
  element("apple-2fa-code").value = "123456";
  element("connections-dialog").open = true;
  await element("logout-btn").handlers.click();
  assert.equal(element("apple-password").value, "");
  assert.equal(element("apple-2fa-code").value, "");
  assert.equal(element("connections-dialog").open, false);
  element("login-token").value = "test-token";
  const login = element("login-form").handlers.submit({ preventDefault() {} });
  await new Promise(setImmediate);
  assert.equal(element("device-list").children.length, 0);
  assert.equal(element("hero-card").hidden, true);
  resolveDevices(response({ devices: [] }));
  await login;
});

test("a previous session's loading error is not shown after another login", async () => {
  let deviceRequests = 0;
  let rejectOldDevices;
  const oldDevices = new Promise((_, reject) => { rejectOldDevices = reject; });
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") {
      deviceRequests++;
      return deviceRequests === 1 ? oldDevices : response({ devices: [] });
    }
    if (url === "/api/logout" || url === "/api/login") return response({});
    throw new Error(`Unexpected request: ${url}`);
  });
  await element("logout-btn").handlers.click();
  element("login-token").value = "test-token";
  await element("login-form").handlers.submit({ preventDefault() {} });
  rejectOldDevices(new Error("Old session failed"));
  await new Promise(setImmediate);
  assert.equal(element("app").hidden, false);
  assert.equal(element("status-toast").hidden, true);
});

test("a device loading error does not send an authenticated user back to login", async () => {
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ error: "Device service unavailable" }, 503);
    throw new Error(`Unexpected request: ${url}`);
  });
  assert.equal(element("app").hidden, false);
  assert.equal(element("login-screen").hidden, true);
  assert.match(element("status-toast").textContent, /Device service unavailable/);
});

test("sightings without provider time show their recording time, not a reported time", async () => {
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices: [
      { id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" },
    ] });
    if (url.startsWith("/api/sightings?device_id=a")) return response({ sightings: [
      { kind: "geographic", latitude: 10, longitude: 1, accuracy: null,
        provider_timestamp_ms: null, ingested_at_ms: 1700000000000 },
    ] });
    throw new Error(`Unexpected request: ${url}`);
  });
  assert.match(element("hero-meta").textContent, /Recorded/);
  assert.match(element("sighting-list").children[0].children[1].textContent, /Recorded/);
});

test("changing the history window does not show results from the previous window", async () => {
  const sighting = (latitude) => ({
    kind: "geographic", latitude, longitude: 1, accuracy: null,
    provider_timestamp_ms: 1700000000000, ingested_at_ms: 1700000000000,
  });
  let resolveHour;
  const hourResponse = new Promise((resolve) => { resolveHour = resolve; });
  const element = await openDashboard(async (url) => {
    if (url === "/api/status") return response({ apple_accessories: [] });
    if (url === "/api/devices") return response({ devices: [
      { id: "a", name: "Keys", network: "google", kind: "tracker", profile_id: "google" },
    ] });
    if (url.includes("window=24h")) return response({ sightings: [sighting(10)] });
    if (url.includes("window=1h")) return hourResponse;
    if (url.includes("window=7d")) return response({ sightings: [sighting(20)] });
    throw new Error(`Unexpected request: ${url}`);
  });
  const pendingHour = element("window-1h").handlers.click();
  assert.doesNotMatch(element("hero-meta").textContent, /10\.00000/);
  await element("window-7d").handlers.click();
  resolveHour(response({ sightings: [sighting(30)] }));
  await pendingHour;
  assert.match(element("hero-meta").textContent, /20\.00000/);
  assert.equal(element("window-7d").getAttribute("aria-pressed"), "true");
  assert.equal(element("window-24h").getAttribute("aria-pressed"), "false");
});
