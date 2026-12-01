import { existsSync } from "node:fs";
import { join } from "node:path";

export const DEFAULT_IMPLEMENTER_DEV_SKILLS = [
  "code-review",
  "context",
  "diagnose",
  "ground-truth",
  "migrate-to-shoehorn",
  "prototype",
  "resolving-merge-conflicts",
  "setup-pre-commit",
  "tdd",
  "verify",
  "zoom-out",
] as const;

/** Older content releases used the public Claude manifest for Workers and operators. */
export function operatorSkillCatalogPath(devRoot: string): string {
  const legacy = join(devRoot, "redskilled-skills.json");
  return existsSync(legacy) ? legacy : join(devRoot, ".claude-plugin", "plugin.json");
}
