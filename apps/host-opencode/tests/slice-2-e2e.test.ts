/**
 * End-to-end smoke: real `plugins/dev/skills/engineering/afk/SKILL.md`
 * + the real `plugins/dev/hooks/claude.hooks.json` flow through the
 * planner and produce a non-empty, structurally valid dist plan.
 *
 * No filesystem writes happen here — the test exercises the pure
 * plan path against the actual source tree the user ships. The
 * `writeEmit` smoke is in `slice-2-cli.test.ts` (subprocess).
 */
import { readFileSync } from "node:fs";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { listPluginDirs } from "../src/plugin-discovery.js";
import { planEmit } from "../src/emit.js";
import { planPluginSkills } from "../src/skills-to-opencode.js";
import { planPluginHooks } from "../src/hooks-to-events.js";

const PLUGINS_ROOT = fileURLToPath(new URL("../../../plugins/", import.meta.url));
const devManifest = JSON.parse(readFileSync(join(PLUGINS_ROOT, "dev/.claude-plugin/plugin.json"), "utf8"));
const publicDevSkills = devManifest.skills.map((path: string) => basename(path)).sort();

describe("end-to-end against the real source tree", () => {
  it("discovers dev, memory, brain under plugins/", () => {
    const plugins = listPluginDirs(PLUGINS_ROOT).map((p) => p.name);
    expect(plugins).toContain("dev");
    expect(plugins).toContain("memory");
    expect(plugins).toContain("brain");
  });

  it("projects exactly the installed Dev profile", () => {
    const result = planPluginSkills(PLUGINS_ROOT, "dev");
    const names = result.plans.map(p => p.name).sort();
    expect(names).toEqual(publicDevSkills);
    // in-progress skills are skipped (writing-beats, writing-fragments,
    // writing-shape are all in-progress only)
    for (const skipped of ["writing-beats", "writing-fragments", "writing-shape"]) {
      expect(names).not.toContain(skipped);
    }
    // No errors on the curated set
    expect(result.errors).toEqual([]);
  });

  it("keeps only the hooks declared by the installed Dev profile", () => {
    const events = planPluginHooks(PLUGINS_ROOT, "dev").map(p => p.opencodeEvent).sort();
    const installed = JSON.parse(readFileSync(join(PLUGINS_ROOT, "dev/hooks/claude.hooks.json"), "utf8"));
    const expected = [];
    if (installed.hooks.SessionStart?.length) expected.push("config");
    if (installed.hooks.PreToolUse?.length) expected.push("tool.execute.before");
    expect(events).toEqual(expected);
  });

  it("emits a full plan with skills and hooks for every plugin", () => {
    const plan = planEmit({
      pluginsRoot: PLUGINS_ROOT,
      plugins: ["dev", "memory", "brain"],
      configText: "plugins:\n  dev:\n    enabled: true\n",
      env: { OPENROUTER_API_KEY: "sk-or-test" },
    });
    expect(plan.byPlugin.length).toBe(3);
    const dev = plan.byPlugin.find((p) => p.plugin === "dev")!;
    const memory = plan.byPlugin.find((p) => p.plugin === "memory")!;
    expect(dev.skills.plans).toHaveLength(publicDevSkills.length);
    // Two, not three, since #4031: the PostToolUse path-brief hook went with
    // the CLI command it invoked.
    expect(dev.hooks).toHaveLength(planPluginHooks(PLUGINS_ROOT, "dev").length);
    expect(memory.hooks.map((p) => p.opencodeEvent).sort()).toEqual([
      "config",
      "experimental.session.compacting",
      "session.idle",
      "tool.execute.after",
    ]);
    expect(dev.provider.model).toBe("openrouter/anthropic/claude-3.5-sonnet");
    expect(dev.provider.provider.openrouter).toBeDefined();
  });
});
