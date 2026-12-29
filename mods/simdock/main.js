import { View, div, image, svg } from "gpui-kit";
import { h_flex, v_flex } from "gpui-base";
import {
  agents, checking, exec, focused, layout, layoutOptions, nextCommand, pickFiles, props, run,
  settings, spaces, theme, window,
} from "herdr";
import { chord, desktop, fileName, helperFolder, keyFor, Link, listDevices, remember, simctl, simulators } from "./device.js";
import { installSimslim, services, simslim, SIMSLIM } from "./services.js";
import { say, table } from "./strings.js";

const RING = 12;
const LOAD_MS = 200;
const FIRST_MS = 800;
const ICONS = "mods/simdock/icons";
const LIVE_AFTER_WHEEL = 90;
const DROP_IN = /\.(png|jpe?g|heic|gif|webp|mov|mp4|m4v)$/i;
const BODY = "#1b1b1d", RIM = "#5b5b60";

const icon = (name, size = 16) => svg(`${ICONS}/${name}.svg`).size(size).flex_none();
const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
const sleep = (cx, ms) => new Promise((done) => cx.timer.after(ms, () => done()));
const base = (path) => path.split("/").pop();

function find(node, id) {
  if (!node || node.id === id) return node ?? null;
  for (const child of node.children ?? []) {
    const hit = find(child, id);
    if (hit) return hit;
  }
  return null;
}

function takeSlot() {
  const taken = (globalThis.__simdockSlots ??= new Set());
  let n = 1;
  while (taken.has(`pane-${n}`)) n++;
  taken.add(`pane-${n}`);
  return `pane-${n}`;
}

const at = (e) => (e.local_position && e.bounds
  ? [clamp(e.local_position.x / e.bounds.width, 0, 1), clamp(e.local_position.y / e.bounds.height, 0, 1)] : null);

export default class SimDock extends View {
  init(_props, cx) {
    this.language = "en";
    if (!checking()) cx.spawn(async (cx) => {
      const r = await exec("defaults", ["read", "-g", "AppleLanguages"]).catch(() => null);
      if (/^\s*\(\s*"?ko/.test(r?.stdout ?? "")) this.language = "ko";
      cx.notify();
    });
    if (props()?.part === "button") return;
    this.slot = props()?.slot ?? takeSlot();
    this.space = focused()?.space ?? "";
    this.tab = focused()?.tab ?? null;
    this.chosen = {};
    this.seen = {};
    this.picks = 0;
    this.saving = 0;
    this.focus = cx.focus_handle();
    this.devices = null;
    this.phase = { is: "starting" };
    this.order = Array.from({ length: RING }, (_, i) => i);
    this.picture = null;
    this.scale = 3;
    this.zoom = null;
    this.stage = { width: 380, height: 640 };
    this.menu = null;
    this.note = null;
    this.macClipboard = true;
    if (checking()) return;
    cx.spawn((cx) => this.connect(cx));
    cx.spawn(async (cx) => {
      for (;;) {
        const command = await nextCommand();
        if (command === "focus") this.focus.focus();
        else if (command === "home" || command === "lock") this.link?.send("button", { name: command });
        cx.notify();
      }
    });
    cx.timer.every(500, (cx) => { this.rest(); this.follow(cx); if (this.wheel && Date.now() - this.wheel.last > 1000) this.endWheel(cx); });
  }

  async close() {
    this.closed = true;
    globalThis.__simdockSlots?.delete(this.slot);
    this.link?.close();
  }

  get place() { return /^(panel|pane-1)$/.test(this.slot) ? this.space : `${this.space}/${this.slot}`; }

  others(id) {
    const theirs = Object.keys(this.chosen).filter((place) => this.chosen[place] === id).map((place) => place.split("/")[0]);
    return spaces().filter((s) => s.id !== this.space && theirs.includes(s.id)).map((s) => s.name);
  }

  target() {
    const list = this.devices ?? [], mine = this.chosen[this.place];
    return list.find((d) => d.id === mine) ?? list.find((d) => d.on && !this.others(d.id).length) ?? null;
  }

  follow(cx) {
    if (this.following || this.saving) return;
    this.following = true;
    cx.spawn(async (cx) => {
      try { await this.catchUp(cx); } finally { this.following = false; }
    });
  }

  async catchUp(cx) {
    const space = this.slot === "panel" ? focused()?.space ?? this.space : this.space, moved = space !== this.space, picks = this.picks;
    const chosen = await simulators().catch(() => this.chosen);
    if (this.closed || picks !== this.picks) return;
    this.chosen = chosen;
    if (moved) Object.assign(this, { space, menu: null, note: null });
    const now = this.phase.device?.id, mine = this.chosen[this.place];
    if (mine && mine !== this.looked && !this.devices?.some((d) => d.id === mine)) {
      const devices = await listDevices().catch(() => null);
      if (devices) Object.assign(this, { devices, looked: mine });
      if (this.closed || picks !== this.picks) return;
    }
    const next = this.target();
    if (moved || (next?.id === mine ? next?.id !== now : this.others(now).length)) this.turnTo(next, cx);
  }

  turnTo(device, cx) {
    if (device && device.id === this.phase.device?.id) return;
    this.hurry = true;
    this.link?.close();
    this.recall(device);
    this.set(device ? (device.on ? "connecting" : this.booting === device.id ? "booting" : "off") : "starting", cx, device ? { device } : {});
  }

  recall(device) {
    const before = device && this.seen[device.id];
    this.picture = before?.picture ?? null;
    this.order = before?.order ?? Array.from({ length: RING }, (_, i) => i);
  }

  async wait(cx, ms) {
    for (let t = 0; t < ms && !this.hurry && !this.closed; t += 100) await sleep(cx, 100);
    this.hurry = false;
  }

  set(is, cx, more = {}) {
    const next = { is, ...more };
    if (JSON.stringify(next) === JSON.stringify(this.phase)) return;
    this.phase = next;
    cx.notify();
  }

  hidden() { return this.slot === "panel" ? Boolean(find(layout(), "simdock")?.hidden) : focused()?.tab !== this.tab; }

  rest() {
    if (!this.link) return;
    if (this.hidden()) return this.link.close();
    this.beat = (this.beat ?? 0) + 1;
    if (this.beat % 10 === 0) this.link.send("here");
    const slow = window()?.visible === false;
    if (!this.picture || slow === this.slow) return;
    this.slow = slow;
    this.link.send("view", { slow });
  }

  async connect(cx) {
    this.chosen = await simulators().catch(() => ({}));
    while (!this.closed) {
      let device = null;
      try {
        if (this.hidden()) { await this.wait(cx, 700); continue; }
        this.devices = await listDevices();
        device = this.target();
        if (device?.id !== this.phase.device?.id) this.recall(device);
        if (!device) { this.set(this.devices.length ? "pick" : "none", cx); await this.wait(cx, 2500); continue; }
        if (!device.on) {
          this.set(this.booting === device.id ? "booting" : "off", cx, { device });
          await this.wait(cx, 1200);
          continue;
        }
        const late = cx.timer.after(900, (cx) => this.set("building", cx, { device }));
        try { await helperFolder(); } finally { late.cancel(); }
        this.set(this.booting === device.id ? "booting" : "connecting", cx, { device });
        this.link = await Link.open(device.id);
        if (this.closed) return this.link.close();
        this.booting = null;
        this.slow = false;
        this.edge = 0;
        this.duo = false;
        this.slim = undefined;
        this.loadState(device, cx);
        if (!this.hidden() && this.target()?.id === device.id) await this.link.read((m) => this.hear(m, device, cx));
      } catch (e) {
        if (this.booting !== device?.id || !device) this.set("error", cx, { device, message: String(e?.message ?? e) });
      }
      this.link?.close();
      this.link = null;
      this.recording = false;
      await this.wait(cx, 1500);
    }
  }

  hear(m, device, cx) {
    switch (m.t) {
      case "hello":
        this.duo = m.duo;
        this.pad = m.pad;
        this.pose = m.pose;
        this.scale = m.scale;
        this.recording = m.recording;
        break;
      case "frame": {
        const { link } = this, now = Date.now();
        link.ready ??= now + (this.seen[device.id] ? 0 : FIRST_MS);
        cx.timer.after(Math.max(LOAD_MS, link.ready - now), (cx) => {
          if (this.link !== link) return;
          this.order = [...this.order.filter((i) => i !== m.slot), m.slot];
          this.picture = { ...m, from: device.id.slice(0, 8), pad: this.pad, duo: this.duo, scale: this.scale };
          this.seen[device.id] = { picture: this.picture, order: this.order };
          this.phase = { is: "live", device };
          cx.notify();
        });
        return;
      }
      case "pose": this.pose = m.name; break;
      case "recording": this.recording = true; this.note = null; break;
      case "recorded": this.recording = false; this.tell(say(this.s.saved, base(m.path)), cx, m.path); break;
      case "screenshot":
        if (m.for) this.attach(m.for, m.path, cx);
        else this.tell(say(this.s.saved, base(m.path)), cx, m.path);
        break;
      case "clip": this.tell(m.way === "out" ? this.s.got : this.s.sent, cx); break;
      case "error": this.recording = m.what === "record" ? false : this.recording; this.tell(say(this.s.failed, m.what), cx); break;
      case "finger": {
        const spot = (this.spot = m.down || this.spot ? { p: m.p } : null);
        if (!m.down) cx.timer.after(450, (cx) => { if (this.spot === spot) { this.spot = null; cx.notify(); } });
        break;
      }
      case "off": this.link?.close(); break;
    }
    cx.notify();
  }

  pick(device, cx) {
    this.menu = null;
    this.chosen = { ...this.chosen, [this.place]: device.id };
    this.picks++;
    this.saving++;
    this.work(cx, () => remember(this.place, device.id).finally(() => { this.saving--; }));
    this.turnTo(device, cx);
    if (!device.on) this.boot(device, cx);
    cx.notify();
  }

  boot(device, cx) {
    this.booting = device.id;
    this.set("booting", cx, { device });
    this.work(cx, () => simctl("boot", device.id).catch((e) => { if (!/state: Boot/.test(e.message)) throw e; }));
  }

  tell(text, cx, path = null) {
    const note = (this.note = { text, path });
    cx.timer.after(path ? 9000 : 4000, (cx) => { if (this.note === note) { this.note = null; cx.notify(); } });
    cx.notify();
  }

  work(cx, job, done) {
    cx.spawn(async (cx) => {
      try {
        await job(cx);
        if (done) this.tell(done, cx);
      } catch (e) {
        this.booting = null;
        this.tell(say(this.s.failed, String(e?.message ?? e)), cx);
      }
      cx.notify();
    });
  }

  loadState(device, cx) {
    cx.spawn(async (cx) => {
      this.look = (await simctl("ui", device.id, "appearance").catch(() => "")).trim();
      this.clean = /Time:/.test(await simctl("status_bar", device.id, "list").catch(() => ""));
      cx.notify();
    });
  }

  loadServices(cx) {
    const { device } = this.phase;
    if (!device) return;
    cx.spawn(async (cx) => {
      this.slim = await services(device.id).catch((e) => ({ error: String(e?.message ?? e), groups: [] }));
      cx.notify();
    });
  }

  switchServices(cx, ...args) {
    const { device } = this.phase;
    if (!device || this.switching) return;
    this.switching = this.s.switching;
    this.work(cx, async (cx) => {
      try { await simslim(...args.map((a) => (a === "$" ? device.id : a))); } finally { this.switching = null; this.loadServices(cx); }
    });
  }

  serviceRows(t) {
    const s = this.s, slim = this.slim, busy = Boolean(this.switching);
    const line = (i) => div().id(`line-${i}`).h(1).mx(8).my(5).flex_none().bg(t.border);
    const dim = (id, text) => div().id(id).px(9).py(4).flex_none().text_size(11.5).text_color(t.dim).child(text);
    if (slim === undefined) return [dim("checking", s.checking)];
    if (slim === null) return [
      dim("needs", s.needsSimslim),
      this.row(t, "install", { label: s.install }, (cx) => {
        this.menu = null;
        this.switching = s.installing;
        this.work(cx, async (cx) => { try { if (await installSimslim()) this.loadServices(cx); } finally { this.switching = null; } });
      }),
      this.row(t, "about", { label: s.about }, () => { exec("open", [SIMSLIM]); }),
    ];
    if (slim.error) return [dim("error", say(s.failed, slim.error))];
    const memory = slim.mb === null ? [] : [dim("memory", say(s.using, slim.mb >= 1000 ? `${(slim.mb / 1024).toFixed(1)} GB` : `${slim.mb} MB`))];
    return [
      ...memory,
      this.row(t, "demand", { label: s.demand, on: slim.auto, enabled: !busy },
        (cx) => (slim.auto ? this.switchServices(cx, "auto", "off", "$") : this.switchServices(cx, "auto", "$", "--no-reboot"))),
      line(0), dim("head", busy ? this.switching : slim.auto ? s.demandHead : s.chosen),
      ...slim.groups.map((g) => this.row(t, `service-${g.id}`, {
        label: s.groups[g.id] ?? g.name, on: slim.auto ? Boolean(g.by) : g.on, hint: g.by ? say(s.running, g.by.join(", ")) : `${g.mb} MB`, enabled: !busy && (!slim.auto || Boolean(g.by)),
      }, (cx) => { if (!slim.auto) this.switchServices(cx, g.on ? "disable" : "enable", "$", g.id); }).tooltip(g.downside)),
      line(1), this.row(t, "stock", { label: s.stock, enabled: !busy && (slim.auto || slim.off > 0) }, (cx) => { this.menu = null; this.booting = this.phase.device.id; this.switchServices(cx, "off", "$"); }),
    ];
  }

  key(c) { this.link?.send("key", c); }

  paste() { this.macClipboard ? this.link?.send("clip-in", { paste: true }) : this.key(chord("v", "cmd")); }

  add(paths, cx) {
    const { device } = this.phase;
    if (!device || !paths?.length) return;
    const odd = paths.find((p) => !DROP_IN.test(p) && !/\.app\/?$/.test(p));
    if (odd) return this.tell(say(this.s.cantAdd, base(odd)), cx);
    this.work(cx, async () => {
      const media = paths.filter((p) => DROP_IN.test(p));
      if (media.length) await simctl("addmedia", device.id, ...media);
      for (const app of paths.filter((p) => !DROP_IN.test(p))) await simctl("install", device.id, app);
    }, say(this.s.added, paths.map(base).join(", ")));
  }

  agent() {
    const now = focused(), here = agents().filter((a) => a.tab === now?.tab);
    return here.find((a) => a.address === now?.terminal) ?? here[0] ?? null;
  }

  screenshot(cx, forAgent) {
    const agent = forAgent ? this.agent() : null;
    if (forAgent && !agent) return this.tell(this.s.noAgent, cx);
    const name = fileName(this.phase.device, "png");
    if (!agent) return this.link?.send("screenshot", { path: `${desktop()}/${name}` });
    cx.spawn(async () => {
      const folder = (await helperFolder()).replace(/[^/]+$/, "screenshots");
      await exec("mkdir", ["-p", folder]);
      this.link?.send("screenshot", { path: `${folder}/${name}`, copy: true, for: agent.address });
    });
  }

  attach(terminal, path, cx) {
    const agent = agents().find((a) => a.address === terminal);
    if (!agent) return this.tell(this.s.noAgent, cx, path);
    run("pane.focus", { terminal });
    cx.timer.after(120, () => run("terminal.paste"));
    this.tell(say(this.s.attached, agent.program?.name ?? terminal), cx, path);
  }

  turn() { this.link?.send("turn"); }

  touch(points, down, edge = false) { this.link?.send("touch", { p: points, down, edge }); }

  fingers(p, two) { return two ? [p, [1 - p[0], 1 - p[1]]] : [p]; }

  press(e, cx) {
    this.focus.focus();
    this.menu = null;
    this.endWheel(cx);
    const p = at(e);
    if (!p) return;
    this.finger = { p, two: Boolean(e.modifiers.alt), edge: p[1] > 0.965 };
    this.touch(this.fingers(p, this.finger.two), true, this.finger.edge);
    cx.notify();
  }

  drag(e) {
    if (!this.finger) return;
    if (e.pressed_button !== "left") return this.lift();
    const p = at(e);
    if (!p) return;
    this.finger.p = p;
    this.touch(this.fingers(p, this.finger.two), true, this.finger.edge);
  }

  lift(e) {
    const f = this.finger;
    if (!f) return;
    this.finger = null;
    this.touch(this.fingers((e && at(e)) ?? f.p, f.two), false, f.edge);
  }

  scroll(e, cx) {
    if (this.finger || !e.bounds) return;
    const start = at(e).map((v) => clamp(v, 0.12, 0.88));
    const lines = e.delta_lines ? 24 : 1, d = e.delta_lines ?? e.delta;
    const dx = (d.x * lines) / e.bounds.width, dy = (d.y * lines) / e.bounds.height;
    if (!dx && !dy) return;
    let w = this.wheel;
    if (w && (w.p[0] + dx < 0.06 || w.p[0] + dx > 0.94 || w.p[1] + dy < 0.06 || w.p[1] + dy > 0.94)) { this.endWheel(cx); w = null; }
    if (!w) {
      w = this.wheel = { p: start };
      this.touch([w.p], true);
    }
    w.p = [clamp(w.p[0] + dx, 0.06, 0.94), clamp(w.p[1] + dy, 0.06, 0.94)];
    w.last = Date.now();
    this.touch([w.p], true);
    w.end?.cancel();
    this.settle(w, 0, cx);
  }

  settle(w, held, cx) {
    w.end = cx.timer.after(held ? 16 : LIVE_AFTER_WHEEL, (cx) => {
      if (this.wheel !== w) return;
      if (held === 2) return this.endWheel();
      this.touch([w.p.map((v) => v + (held ? 0 : 0.0015))], true);
      this.settle(w, held + 1, cx);
    });
  }

  endWheel() {
    const w = this.wheel;
    if (!w) return;
    this.wheel = null;
    w.end?.cancel();
    this.touch([w.p], false);
  }

  pinch(e) {
    const p = at(e);
    if (!p) return;
    if (e.touch_phase === "started" || !this.spread) this.spread = { p: p.map((v) => clamp(v, 0.25, 0.75)), d: 0.12 };
    const s = this.spread;
    s.d = clamp(s.d * (1 + e.delta), 0.02, 0.24);
    const done = e.touch_phase === "ended" || e.touch_phase === "cancelled";
    this.touch([[s.p[0] - s.d, s.p[1] - s.d], [s.p[0] + s.d, s.p[1] + s.d]], !done);
    if (done) this.spread = null;
  }

  typed(e, cx) {
    const c = keyFor(e);
    if (!c || !this.link) return;
    cx.stop_propagation();
    if (e.keystroke === "cmd-v") return this.paste();
    this.key(c);
  }

  get s() {
    const choice = layoutOptions().language;
    return table(choice === "en" || choice === "ko" ? choice : this.language);
  }

  fit() {
    const pic = this.picture ?? { w: 1, h: 2, full: 2600 };
    const room = { w: this.stage.width - 36, h: this.stage.height - 48 };
    const fitted = Math.min(room.w / pic.w, room.h / pic.h);
    const actual = pic.full / (pic.scale ?? this.scale) / Math.max(pic.w, pic.h);
    const k = Math.max(0.05, this.zoom === null ? fitted : this.zoom * actual);
    const size = { w: Math.round(pic.w * k), h: Math.round(pic.h * k), zoom: k / actual };
    const edge = Math.min(pic.full, Math.ceil((Math.max(size.w, size.h) * 2 * (settings().zoom ?? 1)) / 200) * 200);
    const behind = theme().background, wanted = `${edge} ${behind}`;
    if (this.link && this.picture && wanted !== this.edge) {
      this.edge = wanted;
      this.link.send("view", { slow: this.slow, edge, behind });
    }
    return size;
  }

  zoomBy(step) {
    const steps = [0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3], now = this.fit().zoom;
    this.zoom = step > 0 ? steps.find((z) => z > now + 0.01) ?? 3 : [...steps].reverse().find((z) => z < now - 0.01) ?? 0.25;
  }

  menus() {
    const s = this.s, id = this.phase.device?.id, live = this.phase.is === "live";
    const press = (name) => () => this.link?.send("button", { name });
    const keys = (...c) => () => this.key(chord(...c));
    const line = { line: true };
    return {
      edit: [
        { label: s.undo, hint: "⌘Z", act: keys("z", "cmd") }, { label: s.redo, hint: "⇧⌘Z", act: keys("z", "shift", "cmd") }, line,
        { label: s.cut, hint: "⌘X", act: keys("x", "cmd") }, { label: s.copy, hint: "⌘C", act: keys("c", "cmd") },
        { label: s.paste, hint: "⌘V", act: () => this.paste() },
        { label: s.remove, act: keys("backspace") }, { label: s.selectAll, hint: "⌘A", act: keys("a", "cmd") }, line,
        { label: s.macClipboard, on: this.macClipboard, stay: true, act: () => { this.macClipboard = !this.macClipboard; } },
        { label: s.getClipboard, act: () => this.link?.send("clip-out") },
        { label: s.sendClipboard, act: () => this.link?.send("clip-in") },
      ],
      device: [
        { label: s.appearance, hint: this.look === "dark" ? s.dark : s.light, sub: ["light", "dark"].map((look) => ({
          label: s[look], on: this.look === look, act: (cx) => this.work(cx, async () => { await simctl("ui", id, "appearance", look); this.look = look; }) })) },
        { label: s.statusBar, hint: this.clean ? "9:41" : s.live, sub: [
          { label: s.live, on: !this.clean, act: (cx) => this.work(cx, async () => { await simctl("status_bar", id, "clear"); this.clean = false; }) },
          { label: s.clean, on: this.clean, act: (cx) => this.work(cx, async () => {
            await simctl("status_bar", id, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
              "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100");
            this.clean = true;
          }) }] },
        { label: s.services, hint: this.slim ? (this.slim.auto ? s.onDemand : this.slim.off ? say(s.someOff, this.slim.off) : s.allOn) : "", sheet: "services" },
        { label: s.keyboard, act: press("keyboard") },
        { label: s.add, act: (cx) => { cx.spawn(async (cx) => this.add(await pickFiles({ multiple: true }), cx)); } }, line,
        { label: s.lock, act: press("lock") }, { label: s.siri, act: press("siri") },
        { label: s.volumeUp, act: press("volume-up") }, { label: s.volumeDown, act: press("volume-down") },
      ],
      view: [
        { label: s.zoomIn, always: true, act: () => this.zoomBy(1) }, { label: s.zoomOut, always: true, act: () => this.zoomBy(-1) },
        { label: s.fit, always: true, on: this.zoom === null, act: () => { this.zoom = null; } },
        { label: s.actual, always: true, on: this.zoom === 1, act: () => { this.zoom = 1; } },
      ],
      live,
    };
  }

  sheet(t, left, width, rows) {
    const room = Math.max(160, this.stage.height - 8), long = rows.length * 28 + 12 > room;
    return div().id("sheet").absolute().top(4).left(Math.max(8, Math.min(left, this.stage.width - width - 8))).w(width).when(long, (el) => el.h(room))
      .p(5).rounded(10).bg(t.popover).border(1).border_color(t.border).shadow_lg().text_size(12.8)
      .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
      .on_scroll_wheel((_e, cx) => cx.stop_propagation())
      .on_mouse_down_out((_e, cx) => { this.shut = { id: this.menu?.id, at: Date.now() }; this.menu = null; cx.notify(); })
      .child(v_flex().id("sheet-rows").w_full().when(long, (el) => el.h_full().overflow_y_scrollbar()).children(rows));
  }

  row(t, id, { label, hint, on, enabled = true, icon: lead, inset, open }, act) {
    return h_flex().id(id).h(28).px(9).gap(8).rounded(6).flex_none().items_center().text_color(enabled ? t.foreground : t.dim)
      .when(enabled, (el) => el.hover((h) => h.bg(t.selected)).on_click((_e, cx) => { act(cx); cx.notify(); }))
      .when(Boolean(inset), (el) => el.pl(24))
      .when(Boolean(lead), (el) => el.child(lead))
      .child(div().flex_1().min_w(0).truncate().child(label))
      .when(Boolean(hint), (el) => el.child(div().flex_none().text_color(t.dim).child(hint)))
      .when(open !== undefined, (el) => el.child(icon(open ? "chevron" : "chevron-right", 13).text_color(t.dim)))
      .when(Boolean(on), (el) => el.child(icon("check", 14).text_color(t.accent)));
  }

  menuRows(t, items, live) {
    const divider = (i) => div().id(`line-${i}`).h(1).mx(8).my(5).flex_none().bg(t.border);
    return items.flatMap((item, i) => {
      if (item.line) return [divider(i)];
      const enabled = live || Boolean(item.always);
      if (item.sheet) return [this.row(t, `item-${i}`, { ...item, enabled, open: false }, (cx) => { this.menu = { id: item.sheet }; this.loadServices(cx); })];
      const pick = (it) => (cx) => { if (!it.stay) this.menu = null; it.act(cx); };
      if (!item.sub) return [this.row(t, `item-${i}`, { ...item, enabled }, pick(item))];
      const open = this.menu.open === i;
      return [this.row(t, `item-${i}`, { ...item, enabled, open }, () => { this.menu = { ...this.menu, open: open ? null : i }; }),
        ...(open ? item.sub.map((it, j) => this.row(t, `item-${i}-${j}`, { ...it, enabled, inset: true }, pick(it))) : [])];
    });
  }

  popup(t) {
    if (!this.menu) return null;
    const width = Math.min(262, this.stage.width - 16);
    if (this.menu.id === "devices") {
      let os = null;
      const rows = (this.devices ?? []).flatMap((d) => {
        const head = d.os === os ? [] : [div().id(`os-${d.os}`).h(24).px(9).pt(6).flex_none().text_size(11.5).text_color(t.dim).child(d.os)];
        os = d.os;
        const dot = div().size(7).rounded(4).flex_none().when(d.on, (el) => el.bg(t.ansi2)).when(!d.on, (el) => el.border(1).border_color(t.dim));
        return [...head, this.row(t, `device-${d.id}`, { label: d.name, icon: dot, on: d.id === this.phase.device?.id, hint: this.others(d.id).join(", ") }, (cx) => this.pick(d, cx))];
      });
      return this.sheet(t, 8, Math.min(300, this.stage.width - 16), rows.length ? rows : [div().p(9).text_color(t.muted).child(this.s.none)]);
    }
    if (this.menu.id === "services") return this.sheet(t, 40, Math.min(330, this.stage.width - 16), this.serviceRows(t));
    const all = this.menus();
    return this.sheet(t, { edit: 8, device: 40, view: 76 }[this.menu.id], width, this.menuRows(t, all[this.menu.id], all.live));
  }

  small(t, id, name, label, act, { on = false, enabled = true, color } = {}) {
    return div().id(id).size(28).flex_none().flex().items_center().justify_center().rounded(7)
      .text_color(color ?? (on ? t.foreground : t.muted)).when(on, (el) => el.bg(t.selected)).when(!enabled, (el) => el.opacity(0.4))
      .accessibility_label(label).tooltip(label)
      .when(enabled, (el) => el.hover((h) => h.bg(t.hover).text_color(color ?? t.foreground)).on_click((_e, cx) => { act(cx); cx.notify(); }))
      .child(icon(name, 17));
  }

  head(t) {
    const s = this.s;
    const toggle = (id, cx) => {
      const again = this.shut?.id === id && Date.now() - this.shut.at < 100;
      this.menu = again || this.menu?.id === id ? null : { id };
      if (this.menu && id === "devices") cx.spawn(async (cx) => { this.devices = await listDevices(); cx.notify(); });
      if (this.menu && id === "device" && this.phase.device) { this.loadState(this.phase.device, cx); this.loadServices(cx); }
      cx.notify();
    };
    const opener = (id, el) => el.on_mouse_down("left", (_e, cx) => { cx.stop_propagation(); toggle(id, cx); });
    const title = (id) => opener(id, h_flex().id(`menu-${id}`).h(26).px(8).gap(3).rounded(6).flex_none().items_center().text_size(12.8)
      .text_color(t.foreground).when(this.menu?.id === id, (el) => el.bg(t.selected)).hover((h) => h.bg(t.hover)))
      .child(s[id]).child(icon("chevron", 12).text_color(t.dim));
    const device = this.phase.device ?? this.target();
    const zoom = (id, name, act, on) => this.small(t, id, name, s[{ "zoom-out": "zoomOut", "zoom-fit": "fit", "zoom-actual": "actual", "zoom-in": "zoomIn" }[id]], act, { on });
    return v_flex().flex_none().border_b(1).border_color(t.border)
      .child(h_flex().h(36).px(8).gap(2).items_center().children(["edit", "device", "view"].map(title)).child(div().flex_1())
        .when(this.slot === "panel", (el) => el.child(this.small(t, "hide", "close", s.hide, () => run("layout.hide", { id: "simdock" })))))
      .child(h_flex().h(34).px(8).pb(4).gap(2).items_center()
        .child(opener("devices", h_flex().id("pick-device").h(28).px(8).gap(6).rounded(6).items_center().min_w(0)
          .when(this.menu?.id === "devices", (el) => el.bg(t.selected)).hover((h) => h.bg(t.hover)))
          .child(div().min_w(0).truncate().text_size(13).text_color(t.foreground).child(device?.name ?? s.pick))
          .when(Boolean(device), (el) => el.child(div().flex_none().text_size(12).text_color(t.dim).child(device.os)))
          .child(icon("chevron", 12).text_color(t.dim)))
        .child(div().flex_1())
        .child(zoom("zoom-out", "minus", () => this.zoomBy(-1)))
        .child(zoom("zoom-fit", "fit", () => { this.zoom = null; }, this.zoom === null))
        .child(zoom("zoom-actual", "actual", () => { this.zoom = 1; }, this.zoom === 1))
        .child(zoom("zoom-in", "plus", () => this.zoomBy(1))));
  }

  corners(size) {
    const { pad, duo, panel, turn } = this.picture ?? {};
    const short = Math.min(size.w, size.h), round = short * (pad ? 0.025 : duo ? 0.115 : 0.135);
    if (!duo || panel !== 1) return [round, round, round, round];
    const tight = short * 0.02, folded = [tight, round, round, tight];
    return folded.map((_, i) => folded[(i - turn + 4) % 4]);
  }

  phone(t) {
    const pic = this.picture;
    if (!pic || !["live", "connecting"].includes(this.phase.is)) return this.message(t);
    const size = this.fit(), bent = Boolean(pic.bent);
    const rim = bent ? 0 : Math.max(5, Math.min(size.w, size.h) * 0.024), r = bent ? [0, 0, 0, 0] : this.corners(size);
    const shape = (el, more) => el.rounded_tl(r[0] + more).rounded_tr(r[1] + more).rounded_br(r[2] + more).rounded_bl(r[3] + more);
    const live = this.phase.is === "live";
    return shape(div().id("phone").flex_none(), rim).when(!bent, (el) => el.p(rim).bg(BODY).border(1.5).border_color(RIM).shadow_lg())
      .child(shape(div().id("screen").relative().w(size.w).h(size.h).overflow_hidden().bg(bent ? t.background : "#000000"), 0)
        .cursor_default().accessibility_label(this.phase.device?.name ?? "Simulator")
        .when(live, (el) => el
          .on_mouse_down("left", (e, cx) => { cx.stop_propagation(); this.press(e, cx); })
          .on_window_mouse_move((e) => this.drag(e))
          .on_window_mouse_up("left", (e) => this.lift(e))
          .on_scroll_wheel((e, cx) => { cx.stop_propagation(); this.scroll(e, cx); })
          .on_pinch((e) => this.pinch(e)))
        .on_drop((e, cx) => this.add(e.paths, cx))
        .children(this.order.map((i) => shape(image(`mods/simdock-frames/${pic.from}-${i}.jpg`).id(`frame-${i}`).absolute().top(0).left(0).w(size.w).h(size.h), 0)))
        .when(Boolean(this.spot), (el) => el.child(div().id("spot").absolute().size(30).rounded(15).border(2).border_color("#ffffff").bg("#3b82f6aa")
          .left(this.spot.p[0] * size.w - 15).top(this.spot.p[1] * size.h - 15))));
  }

  message(t) {
    const s = this.s, { is, device, message } = this.phase, name = device?.name ?? "";
    const text = { starting: "", building: s.building, none: s.none, pick: s.noneHere, off: say(s.off, name), booting: say(s.booting, name), connecting: say(s.connecting, name), error: message }[is] ?? "";
    const wait = ["starting", "building", "booting", "connecting"].includes(is);
    return v_flex().items_center().gap(12).px(24).text_size(13).text_color(is === "error" ? t.blocked : t.muted)
      .child(icon("simulator", 30).text_color(t.dim))
      .when(wait, (el) => el.child(svg("mods/workspace-chrome/spinner.svg").size(15).text_color(t.muted).spin(900)))
      .when(Boolean(text), (el) => el.child(div().text_center().child(text)))
      .when(is === "off", (el) => el.child(div().id("boot").px(14).py(6).rounded(7).bg(t.solid).text_color(t.solid_foreground)
        .hover((h) => h.opacity(0.9)).on_click((_e, cx) => this.boot(device, cx)).child(s.boot)))
      .when(is === "pick", (el) => el.child(div().id("choose").px(14).py(6).rounded(7).bg(t.solid).text_color(t.solid_foreground)
        .hover((h) => h.opacity(0.9)).on_mouse_down("left", (_e, cx) => { cx.stop_propagation(); this.menu = { id: "devices" }; cx.notify(); }).child(s.pick)));
  }

  tools(t) {
    const s = this.s, live = this.phase.is === "live", o = { enabled: live };
    const bar = () => div().w(1).h(18).mx(3).flex_none().bg(t.border);
    const pose = (name) => this.small(t, `pose-${name}`, name, s[name], () => this.link?.send("pose", { name }), { ...o, on: this.pose === name });
    return h_flex().flex_none().justify_center().px(8).pb(8)
      .child(h_flex().h(38).px(5).gap(2).items_center().rounded(12).border(1).border_color(t.border).bg(t.surface)
        .child(this.small(t, "home", "home", s.home, () => this.link?.send("button", { name: "home" }), o))
        .child(this.small(t, "rotate", "rotate", s.rotate, () => this.turn(), o))
        .when(Boolean(this.duo), (el) => el.child(bar()).children(["closed", "book", "open"].map(pose)))
        .child(bar())
        .child(this.small(t, "screenshot", "camera", s.screenshot, (cx) => this.screenshot(cx, false), o))
        .child(this.small(t, "record", this.recording ? "stop" : "video", this.recording ? s.stop : s.record,
          () => this.link?.send("record", this.recording ? {} : { path: `${desktop()}/${fileName(this.phase.device, "mov")}` }),
          { ...o, on: this.recording, color: this.recording ? t.blocked : undefined }))
        .child(this.small(t, "agent", "agent", s.agent, (cx) => this.screenshot(cx, true), o)));
  }

  footer(t) {
    const note = this.note ?? (this.recording ? { text: this.s.recording } : this.switching ? { text: this.switching } : null);
    return h_flex().h(26).px(12).pb(6).flex_none().justify_center().items_center().text_size(12).text_color(t.muted)
      .when(Boolean(note), (el) => el.child(div().id("note").min_w(0).truncate().child(note.text)
        .when(Boolean(note.path), (n) => n.text_color(t.accent).drag_paths([note.path]).on_click(() => { exec("open", ["-R", note.path]); }))));
  }

  button(t) {
    const on = !find(layout(), "simdock")?.hidden, s = this.s;
    return h_flex().size_full().items_end().justify_end().pr(10)
      .child(h_flex().h(35).items_center().flex_none()
        .child(h_flex().id("simdock-toggle").h(28).px(9).gap(6).flex_none().items_center().rounded(7).text_size(12.5)
          .text_color(on ? t.foreground : t.muted).when(on, (el) => el.bg(t.selected)).hover((h) => h.bg(t.hover))
          .accessibility_label(s.simulator).on_mouse_down("left", (_e, cx) => cx.stop_propagation())
          .on_click(() => run("layout.toggle", { id: "simdock" })).child(icon("simulator", 14)).child(s.simulator)));
  }

  render() {
    const t = theme();
    if (props()?.part === "button") return this.button(t);
    const popup = this.popup(t);
    const stage = div().id("stage").relative().flex_1().min_h(0).w_full()
      .on_size_change((size, cx) => {
        const z = settings().zoom ?? 1;
        this.stage = { width: size.width / z, height: size.height / z };
        cx.notify();
      })
      .child(v_flex().id("scroll").size_full().when(this.zoom !== null, (el) => el.overflow_scrollbar())
        .child(v_flex().flex_none().items_center().justify_center().min_w("100%").min_h("100%").p(6).child(this.phone(t))));
    return v_flex().id("simdock").size_full().min_w(0).bg(t.background).text_color(t.foreground)
      .track_focus(this.focus).on_key_down((e, cx) => this.typed(e, cx))
      .child(this.head(t))
      .child(popup ? stage.child(popup) : stage)
      .child(this.tools(t)).child(this.footer(t));
  }
}
