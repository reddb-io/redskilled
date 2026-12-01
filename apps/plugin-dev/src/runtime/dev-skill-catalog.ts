import { existsSync } from "node:fs";
import { join } from "node:path";

/** Older content releases used the public Claude manifest for Workers and operators. */
export function operatorSkillCatalogPath(devRoot: string): string {
  const legacy = join(devRoot, "redskilled-skills.json");
  return existsSync(legacy) ? legacy : join(devRoot, ".claude-plugin", "plugin.json");
}
