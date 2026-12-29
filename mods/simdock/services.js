import { exec } from "herdr";

export const SIMSLIM = "https://github.com/MobAI-App/simslim";
const FIND = 'command -v simslim || for f in /opt/homebrew/bin/simslim /usr/local/bin/simslim; do [ -x "$f" ] && echo "$f" && break; done';
let tool = null, groups = null;

export async function findSimslim() {
  tool ??= (await exec("/bin/sh", ["-c", FIND]).catch(() => null))?.stdout.trim() || null;
  return tool;
}

export async function installSimslim() {
  const brew = 'PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"; command -v brew >/dev/null || exit 9; brew install mobai-app/tap/simslim';
  const r = await exec("/bin/sh", ["-c", brew], { timeout: 600000 });
  if (r.code === 9) { await exec("open", [SIMSLIM]); return false; }
  if (r.code !== 0) throw new Error(r.stderr.trim().split("\n").pop() || "brew");
  return Boolean(await findSimslim());
}

export async function simslim(...args) {
  const r = await exec(await findSimslim(), args, { timeout: 600000 });
  if (r.code !== 0) throw new Error((r.stderr || r.stdout).trim().split("\n").pop().replace(/^simslim: /, "") || "simslim");
  return r.stdout;
}
const ask = async (...args) => JSON.parse(await simslim(...args, "--json"));

export async function services(id) {
  if (!(await findSimslim())) return null;
  groups ??= await ask("profiles");
  const [status, memory] = await Promise.all([ask("status", id, "--dropped"), ask("measure", id).catch(() => null)]);
  const off = new Set((status.dropped ?? []).map((g) => g.id)), by = {};
  if (status.auto) {
    const report = await ask("auto", "report", id).catch(() => null);
    for (const s of report?.services ?? []) {
      if (!s.running || !s.slimmed) continue;
      const apps = [...(s.startedFor ?? []), ...(s.usedBy ?? [])].filter((u) => u.app).map((u) => u.name.replace(/\.app$/, ""));
      for (const g of s.categories ?? []) if (apps.length) by[g] = [...new Set([...(by[g] ?? []), ...apps])];
    }
  }
  return {
    auto: Boolean(status.auto), off: off.size, mb: memory ? Math.round(memory.bytes / 1048576) : null,
    groups: groups.map((g) => ({ id: g.id, name: g.name, mb: g.approxMemoryMB, downside: g.downside, on: !off.has(g.id), by: by[g.id] ?? null })),
  };
}
