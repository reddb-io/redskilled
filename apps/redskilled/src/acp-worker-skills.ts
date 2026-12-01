import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { existsSync } from "node:fs";
import { appendFile, cp, lstat, mkdir, readFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { parse } from "yaml";
import { DEFAULT_IMPLEMENTER_DEV_SKILLS, operatorSkillCatalogPath } from "@reddb-io/shared/dev-skill-catalog.js";
import { pluginEnabledInConfig } from "@reddb-io/shared/plugin-gate.js";
import type { AcpAgentId } from "@reddb-io/protocol-acp";

function installedDevRoot(): string | undefined {
  // A packaged daemon runs from core/dist beside the npm sibling packages.
  const fromBundle = createRequire(import.meta.url);
  try {
    return dirname(fromBundle.resolve("@reddb-io/red-skills-dev/package.json"));
  } catch {
    // The workstation installer expands the same package set into plugins/.
    const roots = [
      join(dirname(fileURLToPath(import.meta.url)), "../plugins/dev"),
      join(homedir(), ".red/skills/current/plugins/dev"),
    ];
    return roots.find(root => existsSync(join(root, ".claude-plugin/plugin.json")));
  }
}

async function statEntry(path: string) {
  try { return await lstat(path); }
  catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw error;
  }
}

// Only called on the daemon-created disposable clone before its child starts.
// A repository's tracked skills take precedence. Never follow a repo-supplied
// symlink into another workspace or the operator's home.
export async function installWorkerDevSkills(
  checkout: string,
  runner: AcpAgentId,
  resolveRoot = installedDevRoot,
): Promise<void> {
  if (!(await statEntry(join(checkout, ".red")))?.isDirectory()) return;
  const configFile = join(checkout, ".red/config.yaml");
  if (!(await statEntry(configFile))?.isFile()) return;
  const config = await readFile(configFile, "utf8");
  if (!pluginEnabledInConfig(config, "dev")) return;
  const dev = resolveRoot();
  if (!dev) return;
  const implementer = parse(config)?.plugins?.dev?.afk?.implementer;
  const allowlist = implementer && Object.hasOwn(implementer, "skills") ? String(implementer.skills ?? "") : undefined;
  const wanted = new Set(typeof allowlist === "string"
    ? allowlist.split(",").map(entry => entry.trim())
    : DEFAULT_IMPLEMENTER_DEV_SKILLS.map(name => "dev:" + name));
  const catalog: { skills: string[] } = JSON.parse(await readFile(operatorSkillCatalogPath(dev), "utf8"));
  const hostDir = runner === "claude-code" ? ".claude" : runner === "pi" ? ".pi" : ".agents";
  let destination = checkout;
  for (const part of [hostDir, "skills"]) {
    destination = join(destination, part);
    const entry = await statEntry(destination);
    if (entry && !entry.isDirectory()) return;
    if (!entry) await mkdir(destination);
  }

  const added: string[] = [];
  for (const entry of catalog.skills) {
    const match = /^\.\/skills\/[a-z0-9-]+\/([a-z0-9-]+)$/.exec(entry);
    if (!match || !wanted.has("dev:" + match[1])) continue;
    const target = join(destination, match[1]);
    if (await statEntry(target)) continue;
    await appendFile(join(checkout, ".git/info/exclude"), "\n/" + hostDir + "/skills/" + match[1] + "/\n");
    await cp(join(dev, entry), target, { recursive: true });
    added.push(hostDir + "/skills/" + match[1]);
  }
  if (added.length > 0) {
    // A tracked .gitignore can override .git/info/exclude. Never launch a
    // Worker whose ordinary git add would publish the installed skill files.
    const { stdout } = await promisify(execFile)("git", [
      "-C", checkout, "ls-files", "--others", "--exclude-standard", "--directory", "--", ...added,
    ]);
    if (stdout) throw new Error("Project ignore rules expose generated Worker skills: " + stdout.trim());
  }
}
