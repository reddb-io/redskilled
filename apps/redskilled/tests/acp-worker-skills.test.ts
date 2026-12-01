import { execFileSync } from "node:child_process";
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { installWorkerDevSkills } from "../src/acp-worker-skills.js";

describe("Dev skills in a native ACP Worker clone", () => {
  let root: string, checkout: string, dev: string;
  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "acp-skills-"));
    checkout = join(root, "worker");
    dev = join(root, "dev");
    execFileSync("git", ["init", "-q", checkout]);
    await mkdir(join(checkout, ".red"));
    await writeFile(join(checkout, ".red/config.yaml"), "plugins:\n  dev:\n    enabled: true\n");
    await mkdir(join(dev, ".claude-plugin"), { recursive: true });
    for (const path of ["engineering/diagnose", "core/diagnose", "productivity/ff"]) {
      await mkdir(join(dev, "skills", path), { recursive: true });
      await writeFile(join(dev, "skills", path, "SKILL.md"), path);
    }
    await writeFile(join(dev, ".claude-plugin/plugin.json"), JSON.stringify({skills: ["./skills/core/diagnose"]}));
    await writeFile(join(dev, "redskilled-skills.json"), JSON.stringify({
      skills: ["./skills/engineering/diagnose", "./skills/productivity/ff"],
    }));
  });
  afterEach(async () => { await rm(root, { recursive: true, force: true }); });

  it("gives Codex the legacy default while leaving the clone's index clean", async () => {
    await installWorkerDevSkills(checkout, "codex", () => dev);
    expect(await readdir(join(checkout, ".agents/skills"))).toEqual(["diagnose"]);
    expect(await readFile(join(checkout, ".agents/skills/diagnose/SKILL.md"), "utf8")).toBe("engineering/diagnose");
    expect(execFileSync("git", ["-C", checkout, "status", "--porcelain", "--", ".agents"], {encoding: "utf8"})).toBe("");
  });

  it("honors an operator allowlist and preserves project skills", async () => {
    await writeFile(join(checkout, ".red/config.yaml"), "plugins:\n  dev:\n    enabled: true\n    afk:\n      implementer:\n        skills: dev:ff, dev:diagnose\n");
    await mkdir(join(checkout, ".claude/skills/diagnose"), {recursive: true});
    await writeFile(join(checkout, ".claude/skills/diagnose/SKILL.md"), "project");
    await installWorkerDevSkills(checkout, "claude-code", () => dev);
    expect(await readFile(join(checkout, ".claude/skills/ff/SKILL.md"), "utf8")).toBe("productivity/ff");
    expect(await readFile(join(checkout, ".claude/skills/diagnose/SKILL.md"), "utf8")).toBe("project");
  });

  it("never writes through a project-controlled directory link", async () => {
    const elsewhere = join(root, "outside");
    await mkdir(elsewhere);
    await symlink(elsewhere, join(checkout, ".agents"), "junction");
    await installWorkerDevSkills(checkout, "redcode", () => dev);
    expect(await readdir(elsewhere)).toEqual([]);
  });

  it("refuses admission if project ignore rules would publish a generated skill", async () => {
    await writeFile(join(checkout, ".gitignore"), "!.agents/skills/diagnose/\n");
    await expect(installWorkerDevSkills(checkout, "redcode", () => dev)).rejects.toThrow("ignore rules");
  });
});
