#!/usr/bin/env node
// Claude supplies a JSON document on stdin each time it refreshes the footer.
import { readFileSync } from "node:fs";

function label(value) {
  return typeof value === "string"
    ? value.replace(/[\p{Cc}\u2028\u2029]/gu, " ").trim().slice(0, 64)
    : "";
}

if (!process.stdin.isTTY) {
  try {
    const payload = JSON.parse(readFileSync(0, "utf8"));
    const model = label(payload?.model?.display_name);
    const directory = label((payload?.workspace?.current_dir ?? payload?.cwd)?.split(/[\\/]/).filter(Boolean).at(-1));
    const used = payload?.context_window?.used_percentage;
    const context = Number.isFinite(used) && used >= 0 && used <= 100 ? `ctx ${Math.round(used)}%` : "";
    const line = [model, directory, context].filter(Boolean).join(" · ");
    if (line) process.stdout.write(line + "\n");
  } catch {
    // A partial or absent host payload leaves the footer empty.
  }
}
