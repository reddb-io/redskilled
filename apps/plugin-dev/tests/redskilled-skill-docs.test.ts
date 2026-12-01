import { operatorSkillCatalogPath } from "../src/runtime/dev-skill-catalog.js";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const ROOT = join(import.meta.dirname, "..", "..", "..");
const SKILL_PATH = "plugins/dev/skills/engineering/redskilled/SKILL.md";
const CANONICAL = "npx -y -p @reddb-io/red-skills@<version> red-skills-redskilled";

async function readRepoFile(path: string): Promise<string> {
  return readFile(join(ROOT, path), "utf8");
}

describe("redskilled operator skill (#3249)", () => {
  it("registers the per-machine skill in every source inventory", async () => {
    const [manifestText, rootReadme, bucketReadme, askRed] = await Promise.all([
      readFile(operatorSkillCatalogPath(join(ROOT, "plugins", "dev")), "utf8"),
      readRepoFile("README.md"),
      readRepoFile("plugins/dev/skills/engineering/README.md"),
      readRepoFile("plugins/dev/skills/engineering/ask-red/SKILL.md"),
    ]);
    const manifest = JSON.parse(manifestText) as { skills: string[] };

    expect(manifest.skills).toContain("./skills/engineering/redskilled");
    expect(rootReadme).toContain("[`redskilled`](https://github.com/reddb-io/red-skills/blob/main/plugins/dev/skills/engineering/redskilled/SKILL.md)");
    expect(bucketReadme).toContain("**[redskilled](./redskilled/SKILL.md)**");
    expect(askRed).toContain("/redskilled");
  });

  it("covers status, provisioning, home policy, restart, and origin confirmation", async () => {
    const entry = await readRepoFile(SKILL_PATH);
    // Released content keeps the procedure inline. The split catalog links it.
    const skill = entry.includes("(host.md)")
      ? await readRepoFile("plugins/dev/skills/engineering/redskilled/host.md")
      : entry;

    expect(entry).toContain("disable-model-invocation: true");
    expect(skill).toContain(`${CANONICAL} provision --check`);
    expect(skill).toContain(`${CANONICAL} host-state`);
    expect(skill).toContain(`${CANONICAL} provision --workspace host`);
    expect(skill).toContain(`${CANONICAL} stop\n`);
    expect(skill).toContain("plugins.dev.redskilled");
    expect(skill).toContain("worker_ceiling");
    expect(skill).toContain("memory_ceiling");
    expect(skill).toContain("validation_ceiling");
    // The idle knob is gone, and the skill has to say so: an operator copying an
    // old host config would otherwise set a key nothing reads (ADR 0150 §4).
    expect(skill).not.toContain("idle_ms");
    expect(skill).toContain("the daemon is always on");
    expect(skill).toContain("serve flag > environment > home config > derived default");
    expect(skill).toContain("home-config");
    expect(skill).toContain("restart, never an evacuation");
    expect(skill).toContain("/red-setup");
  });
});
