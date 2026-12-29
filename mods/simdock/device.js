import { exec, appHome, home, readTextFile, writeTextFile } from "herdr";
import net from "net";

export async function simctl(...args) {
  const r = await exec("xcrun", ["simctl", ...args], { timeout: 120000 });
  if (r.code !== 0) {
    const lines = (r.stderr || r.stdout).trim().split("\n"), last = lines.at(-1);
    throw new Error((/see stderr/.test(last) ? lines[0] : last) || `simctl ${args[0]}`);
  }
  return r.stdout;
}

export async function listDevices() {
  const { devices } = JSON.parse(await simctl("list", "devices", "available", "-j"));
  return Object.entries(devices).flatMap(([runtime, list]) => {
    const m = /\.iOS-(\d+)-(\d+)/.exec(runtime);
    return m ? list.map((d) => ({ id: d.udid, name: d.name, os: `iOS ${m[1]}.${m[2]}`, on: d.state === "Booted" })) : [];
  }).sort((a, b) => b.os.localeCompare(a.os, undefined, { numeric: true }));
}

const SPACES = () => `${appHome()}/data/simdock/spaces.json`;
const read = (text) => { try { return JSON.parse(text ?? "{}"); } catch { return {}; } };

export const simulators = async () => read(await readTextFile(SPACES()).catch(() => null));

export async function remember(place, id) {
  await exec("mkdir", ["-p", `${appHome()}/data/simdock`]);
  for (let tries = 0; ; tries++) {
    const text = await readTextFile(SPACES());
    try { return await writeTextFile(SPACES(), `${JSON.stringify({ ...read(text), [place]: id }, null, 2)}\n`, text); }
    catch (e) { if (tries === 3) throw e; }
  }
}

let building = null;
export function helperFolder() {
  building ??= exec("/bin/sh", [`${appHome()}/mods/simdock/helper/build.sh`], { timeout: 300000 }).then((r) => {
    if (r.code !== 0) throw new Error(r.stderr.trim().split("\n").pop() || "build.sh");
    return r.stdout.trim().split("\n").pop();
  }).catch((e) => { building = null; throw e; });
  return building;
}

const ascii = (text) => text.replace(/[\u0080-\uffff]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`);

function decode(bytes) {
  let s = "";
  for (const b of bytes) s += `${b < 128 ? String.fromCharCode(b) : `%${b.toString(16)}`}`;
  return /%[89a-f]/.test(s) ? decodeURIComponent(s.replace(/%(?![89a-f][0-9a-f])/g, "%25")) : s;
}

export class Link {
  static async open(udid) {
    const r = await exec(`${await helperFolder()}/simdockd`, ["start", "--home", appHome(), "--udid", udid]);
    if (r.code !== 0) throw new Error(r.stderr.trim().split("\n").pop() || "simdockd");
    const { port, token } = JSON.parse(r.stdout);
    const link = new Link();
    link.socket = await net.connect("127.0.0.1", port);
    link.last = link.socket.write(`${token}\n`);
    return link;
  }

  send(t, body = {}) {
    if (this.closed) return;
    this.last = this.last.then(() => this.socket.write(`${ascii(JSON.stringify({ t, ...body }))}\n`)).catch(() => {});
  }

  async read(on) {
    let rest = [];
    for (;;) {
      const chunk = await this.socket.read(1 << 16).catch(() => null);
      if (chunk == null || this.closed) break;
      let from = 0;
      for (let i = chunk.indexOf(10); i >= 0; i = chunk.indexOf(10, from)) {
        on(JSON.parse(decode([...rest, ...chunk.subarray(from, i)])));
        rest = [];
        from = i + 1;
      }
      rest.push(...chunk.subarray(from));
    }
    this.close();
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    this.socket.close();
  }
}

const KEYS = {
  enter: 40, escape: 41, backspace: 42, tab: 43, space: 44, "-": 45, "=": 46, "[": 47, "]": 48, "\\": 49,
  ";": 51, "'": 52, "`": 53, ",": 54, ".": 55, "/": 56, home: 74, pageup: 75, delete: 76, end: 77,
  pagedown: 78, right: 79, left: 80, down: 81, up: 82,
};
for (let i = 0; i < 26; i++) KEYS[String.fromCharCode(97 + i)] = 4 + i;
for (let i = 0; i < 10; i++) KEYS["1234567890"[i]] = 30 + i;
const SHIFTED = {
  "!": "1", "@": "2", "#": "3", $: "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", _: "-", "+": "=",
  "{": "[", "}": "]", "|": "\\", ":": ";", '"': "'", "~": "`", "<": ",", ">": ".", "?": "/",
};
export const MOD = { ctrl: 224, shift: 225, alt: 226, cmd: 227 };

export function keyFor(e) {
  let key = e.key, shift = e.modifiers.shift;
  if (SHIFTED[key]) [key, shift] = [SHIFTED[key], true];
  if (/^[A-Z]$/.test(key)) [key, shift] = [key.toLowerCase(), true];
  const usage = KEYS[key];
  if (!usage) return null;
  const mods = [];
  if (e.modifiers.control) mods.push(MOD.ctrl);
  if (shift) mods.push(MOD.shift);
  if (e.modifiers.alt) mods.push(MOD.alt);
  if (e.modifiers.platform) mods.push(MOD.cmd);
  return { usage, mods };
}

export const chord = (key, ...mods) => ({ usage: KEYS[key], mods: mods.map((m) => MOD[m]) });

export function fileName(device, extension) {
  const d = new Date(), two = (n) => String(n).padStart(2, "0");
  const day = `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`;
  return `${device.name.replace(/[/:]/g, "-")} ${day} at ${two(d.getHours())}.${two(d.getMinutes())}.${two(d.getSeconds())}.${extension}`;
}
export const desktop = () => `${home()}/Desktop`;
