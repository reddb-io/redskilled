#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

command -v jq >/dev/null || fail "jq is required"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bash -n scripts/install.sh || fail "scripts/install.sh has invalid bash syntax"
bash -n scripts/install-opencode.sh || fail "scripts/install-opencode.sh has invalid bash syntax"
bash scripts/test-install-redcode-host.sh \
  || fail "RedCode host install regression test failed"
bash -n scripts/install-pi.sh || fail "scripts/install-pi.sh has invalid bash syntax"
node scripts/generate-pi-manifests.mjs --root "$REPO" --check \
  || fail "plugins/<name>/package.json Pi manifests are stale; run pnpm pi:manifests"
node scripts/build-pi-packages.mjs --root "$REPO" --check \
  || fail "packaging/pi/<name>/ staged Pi packages are stale; run pnpm pi:packages:build"

# Validate one plugin's install metadata: Claude skill list matches the SKILL.md
# tree on disk, Claude/Codex versions agree, and the Codex plugin exposes the
# whole skills/ tree under the right name.
validate_plugin() {
  local plugin="$1"
  local dir="plugins/$plugin"

  find "$dir/skills" -name SKILL.md \
    -not -path '*/node_modules/*' \
    -not -path '*/deprecated/*' \
    -not -path '*/in-progress/*' \
    -print \
    | sed 's#/SKILL.md$##' \
    | sed "s#^$dir/#./#" \
    | sort > "$tmp/published-skills"

  jq -r '.skills[]' "$dir/.claude-plugin/plugin.json" \
    | sort > "$tmp/claude-skills"

  if [[ -f "$dir/redskilled-skills.json" ]]; then
    jq -r '.skills[]' "$dir/redskilled-skills.json" | sort > "$tmp/operator-skills"
    grep -vF './skills/core/' "$tmp/published-skills" > "$tmp/operator-on-disk"
    diff -u "$tmp/operator-on-disk" "$tmp/operator-skills" || fail "$plugin: incomplete operator catalog"
    if jq -e '.version | endswith("-legacy") or endswith(".legacy")' "$dir/.claude-plugin/plugin.json" >/dev/null; then
      cp "$tmp/operator-skills" "$tmp/published-skills"
    else
      grep -F './skills/core/' "$tmp/published-skills" > "$tmp/daily-skills"
      cp "$tmp/daily-skills" "$tmp/published-skills"
    fi
  fi

  diff -u "$tmp/published-skills" "$tmp/claude-skills" \
    || fail "$plugin: Claude plugin skill list is out of sync"

  jq -e --slurp '.[0].version == .[1].version and .[1].version == .[2].version' \
    "$dir/.claude-plugin/plugin.json" \
    "$dir/.codex-plugin/plugin.json" \
    "$dir/.gemini-plugin/plugin.json" >/dev/null \
    || fail "$plugin: Claude, Codex and Gemini plugin versions must match"

  jq -e --arg n "$plugin" '.name == $n' "$dir/.codex-plugin/plugin.json" >/dev/null \
    || fail "$plugin: Codex plugin name must be $plugin"

  jq -e --arg n "$plugin" '.name == $n' "$dir/.gemini-plugin/plugin.json" >/dev/null \
    || fail "$plugin: Gemini plugin name must be $plugin"

  # Codex `skills` is either the legacy whole-tree string ("./skills/") or, since
  # #610, an array of published bucket paths (excluding in-progress/). Accept both;
  # every array entry must be a ./skills/<bucket>/ path that exists on disk.
  jq -e '
    (.skills == "./skills/")
    or ((.skills | type) == "array"
        and (.skills | length) > 0
        and ([.skills[] | type == "string" and startswith("./skills/") and endswith("/")] | all))
  ' "$dir/.codex-plugin/plugin.json" >/dev/null \
    || fail "$plugin: Codex plugin must expose ./skills/ or an array of ./skills/<bucket>/ paths"
  if jq -e '(.skills | type) == "array"' "$dir/.codex-plugin/plugin.json" >/dev/null; then
    local bucket
    while IFS= read -r bucket; do
      [[ -d "$dir/${bucket#./}" ]] \
        || fail "$plugin: Codex skills bucket not found on disk: $bucket"
    done < <(jq -r '.skills[]' "$dir/.codex-plugin/plugin.json")
  fi

  local claude_mcp_path codex_mcp_path gemini_mcp_path
  claude_mcp_path="$(jq -r '.mcpServers // empty' "$dir/.claude-plugin/plugin.json")"
  codex_mcp_path="$(jq -r '.mcpServers // empty' "$dir/.codex-plugin/plugin.json")"
  gemini_mcp_path="$(jq -r '.mcpServers // empty' "$dir/.gemini-plugin/plugin.json")"
  if [[ -n "$claude_mcp_path" ]]; then
    [[ -n "$codex_mcp_path" ]] \
      || fail "$plugin: Codex plugin must expose mcpServers when Claude does"
    [[ -n "$gemini_mcp_path" ]] \
      || fail "$plugin: Gemini plugin must expose mcpServers when Claude does"
    [[ "$claude_mcp_path" == ./* && "$codex_mcp_path" == ./* && "$gemini_mcp_path" == ./* ]] \
      || fail "$plugin: MCP manifest paths must be relative"
    [[ -f "$dir/${claude_mcp_path#./}" ]] \
      || fail "$plugin: Claude MCP manifest not found: $claude_mcp_path"
    [[ -f "$dir/${codex_mcp_path#./}" ]] \
      || fail "$plugin: Codex MCP manifest not found: $codex_mcp_path"
    [[ -f "$dir/${gemini_mcp_path#./}" ]] \
      || fail "$plugin: Gemini MCP manifest not found: $gemini_mcp_path"
    jq -e '.mcpServers | type == "object"' "$dir/${claude_mcp_path#./}" >/dev/null \
      || fail "$plugin: Claude MCP manifest must contain an mcpServers object"
    jq -e '.mcpServers | type == "object"' "$dir/${codex_mcp_path#./}" >/dev/null \
      || fail "$plugin: Codex MCP manifest must contain an mcpServers object"
    jq -e '.mcpServers | type == "object"' "$dir/${gemini_mcp_path#./}" >/dev/null \
      || fail "$plugin: Gemini MCP manifest must contain an mcpServers object"
    if [[ "$plugin" == "dev" ]]; then
      [[ -x "$dir/hooks/code-nav-mcp.sh" ]] \
        || fail "$plugin: navigator MCP launcher must exist and be executable"
      # ADR 0147 §4 switched `navigator` off at the DECLARATION while its code
      # stays, so the entry is optional and its absence is the shipped state.
      # Present-but-wrong is still a failure: a manifest that names the server
      # must reach it through the on-demand launcher, never a bare command.
      if jq -e '.mcpServers | has("navigator")' "$dir/${codex_mcp_path#./}" >/dev/null; then
        jq -e '.mcpServers["navigator"].args[]? | contains("code-nav-mcp.sh")' "$dir/${codex_mcp_path#./}" >/dev/null \
          || fail "$plugin: navigator MCP manifest must use the on-demand launcher"
      fi
      [[ -x "$dir/hooks/redskilled-mcp.sh" ]] \
        || fail "$plugin: rs_dev MCP launcher must exist and be executable"
      # ADR 0147 §2 renamed the dev plugin's adapter `redskilled` -> `rs_dev`
      # (#4023). The LAUNCHER keeps its own filename — it is the same on-demand
      # entry — so only the server name moved, and the assertion follows it.
      jq -e '.mcpServers["rs_dev"].command == "red-skills-redskilled-mcp" and (.mcpServers["rs_dev"].args | length == 0)' "$dir/${codex_mcp_path#./}" >/dev/null \
        || fail "$plugin: rs_dev MCP manifest must invoke the preinstalled runtime command"
    fi
  fi

  local hooks_path
  hooks_path="$(jq -r '.hooks // empty' "$dir/.codex-plugin/plugin.json")"
  if [[ -n "$hooks_path" ]]; then
    [[ "$hooks_path" == ./* ]] \
      || fail "$plugin: Codex hooks path must be relative"
    [[ -f "$dir/${hooks_path#./}" ]] \
      || fail "$plugin: Codex hooks manifest not found: $hooks_path"
    jq -e '.hooks | type == "object"' "$dir/${hooks_path#./}" >/dev/null \
      || fail "$plugin: Codex hooks manifest must contain a hooks object"
  fi

  jq -e --arg p "./$dir" '.plugins[] | select(.source.path == $p)' \
    .agents/plugins/marketplace.json >/dev/null \
    || fail "$plugin: Codex marketplace must expose ./$dir"

  jq -e --arg p "./$dir" '.plugins[] | select(.source.path == $p)' \
    .gemini-plugin/marketplace.json >/dev/null \
    || fail "$plugin: Gemini marketplace must expose ./$dir"

  jq -e --arg p "./$dir" '.plugins[] | select(.source == $p)' \
    .claude-plugin/marketplace.json >/dev/null \
    || fail "$plugin: Claude marketplace must expose ./$dir"

  # Pi package manifest: must exist, declare the pi-package keyword, carry the
  # same version as the Claude/Codex manifests, and enumerate only concrete
  # SKILL.md globs that resolve on disk under ./skills/.
  local pi_pkg="$dir/package.json"
  [ -f "$pi_pkg" ] \
    || fail "$plugin: Pi package.json missing: $pi_pkg"
  jq -e '.keywords | index("pi-package")' "$pi_pkg" >/dev/null \
    || fail "$plugin: $pi_pkg must declare the pi-package keyword"
  jq -e --arg plugin "$plugin" \
    '(.name | startswith("@reddb-io/red-skills-" + $plugin))' "$pi_pkg" >/dev/null \
    || fail "$plugin: $pi_pkg name must be @reddb-io/red-skills-$plugin"
  jq -e --slurp '.[0].version == .[1].version' \
    "$dir/.claude-plugin/plugin.json" "$pi_pkg" >/dev/null \
    || fail "$plugin: $pi_pkg version must match Claude/Codex manifests"
  jq -e '.pi.skills | type == "array" and length > 0' "$pi_pkg" >/dev/null \
    || fail "$plugin: $pi_pkg pi.skills must be a non-empty array"
  local skill_glob
  while IFS= read -r skill_glob; do
    [[ "$skill_glob" == ./skills/*/SKILL.md ]] \
      || fail "$plugin: Pi skill entry must be a SKILL.md glob: $skill_glob"
    compgen -G "$dir/${skill_glob#./}" >/dev/null \
      || fail "$plugin: Pi skill glob matched no files on disk: $skill_glob"
  done < <(jq -r '.pi.skills[]' "$pi_pkg")

  # Staged npm package (ADR 0110): packaging/pi/<name>/package.json must mirror
  # the local-path manifest with the publishConfig + files fields added.
  local npm_pkg="packaging/pi/$plugin/package.json"
  [ -f "$npm_pkg" ] \
    || fail "$plugin: staged Pi npm package missing: $npm_pkg"
  jq -e --slurp '.[0].version == .[1].version' \
    package.json "$npm_pkg" >/dev/null \
    || fail "$plugin: $npm_pkg version must match the runtime distribution"
  jq -e '.publishConfig.access == "public"' "$npm_pkg" >/dev/null \
    || fail "$plugin: $npm_pkg publishConfig.access must be public"
  jq -e --arg plugin "$plugin" \
    '.name == "@reddb-io/red-skills-" + $plugin' "$npm_pkg" >/dev/null \
    || fail "$plugin: $npm_pkg name must be @reddb-io/red-skills-$plugin"
  jq -e '.files | index("skills/**/*") and index("package.json") and index("README.md")' \
    "$npm_pkg" >/dev/null \
    || fail "$plugin: $npm_pkg files must include skills/**/*, package.json, README.md"

  # Stage tree integrity: every SKILL.md under plugins/<name>/skills/<bucket>/
  # (skipping in-progress/ and deprecated/) must exist byte-for-byte under
  # packaging/pi/<name>/skills/<bucket>/. The build script enforces this on
  # --check; here we just ensure the staged tree is non-empty so a missed
  # regeneration cannot ship a silent zero-skill package.
  local staged_skill_count
  staged_skill_count="$(find "packaging/pi/$plugin/skills" -name SKILL.md -print 2>/dev/null | wc -l)"
  [ "$staged_skill_count" -gt 0 ] \
    || fail "$plugin: staged packaging/pi/$plugin/skills has zero SKILL.md files"
}

validate_plugin dev
validate_plugin memory
validate_plugin internal

awk '
  /^  internal:[[:space:]]*$/ { in_internal = 1; next }
  /^  [^[:space:]][^:]*:/ { in_internal = 0 }
  in_internal && /^    enabled: true([[:space:]]+#.*)?$/ { found = 1 }
  END { exit found ? 0 : 1 }
' .red/config.yaml \
  || fail "internal: this repo must explicitly enable plugins.internal.enabled"

jq -e '.plugins[] | select(.name == "internal" and (.description | test("maintainer-only"; "i")))' \
  .agents/plugins/marketplace.json >/dev/null \
  || fail "internal: Codex marketplace description must mark it maintainer-only"

jq -e '.plugins[] | select(.name == "internal" and (.description | test("maintainer-only"; "i")))' \
  .claude-plugin/marketplace.json >/dev/null \
  || fail "internal: Claude marketplace description must mark it maintainer-only"

validate_dev_installed_hooks() {
  local root="$tmp/installed-runtime"
  mkdir -p "$root/bin" "$root/runtime" "$root/dist"
  cp packaging/npm/bin/*.mjs "$root/bin/"
  cp packages/build-info/index.mjs "$root/bin/build-info.mjs"
  cp packaging/npm/package.json "$root/package.json"
  cp runtime/hook-routes.json "$root/runtime/"
  touch "$root/dist/redskilled.bundle.min.mjs"

  local payload='{"hook_event_name":"SessionStart"}'
  local host cmd route out
  for host in claude codex; do
    cmd="$(jq -r '.hooks.SessionStart[0].hooks[0].command // empty' "plugins/dev/hooks/$host.hooks.json")"
    route="dev/$host/SessionStart/0"
    if [[ -d plugins/dev/worker-hooks ]]; then
      [[ -z "$cmd" ]] || fail "dev: unexpected $host SessionStart in the new profile"
      jq -e '.hooks | keys == ["PreToolUse"]' "plugins/dev/worker-hooks/$host.hooks.json" >/dev/null \
        || fail "dev: missing $host Worker pre-tool guards"
    else
      [[ "$cmd" == "red-skills-hook $route" ]] || fail "dev: missing legacy $host readiness hook"
    fi
    out="$(CLAUDE_PLUGIN_ROOT="$REPO/plugins/dev" CODEX_PLUGIN_ROOT="$REPO/plugins/dev" node "$root/bin/red-skills-hook.mjs" "$route" <<<"$payload")"
    [[ "$out" == "{}" ]] \
      || fail "dev: $host SessionStart readiness must print exactly {}"
  done
  rm "$root/dist/redskilled.bundle.min.mjs"
  if node "$root/bin/red-skills-hook.mjs" "$route" <<<"$payload" >"$tmp/missing.out" 2>"$tmp/missing.err"; then
    fail "dev: incomplete installed runtime must fail readiness"
  fi
  [[ ! -s "$tmp/missing.out" ]] || fail "dev: missing runtime must not emit success"
}

validate_dev_installed_hooks

# Packaged Claude Code agents (plugins/<plugin>/agents/) — only Claude loads
# them, so we validate frontmatter and ensure the Codex side does not
# advertise them. The script no-ops when no plugin ships an agents/ dir.
"$REPO/scripts/validate-agent-metadata.sh"

# memory hard-depends on dev, in both plugin manifests and both marketplaces.
for f in \
  plugins/memory/.claude-plugin/plugin.json \
  plugins/memory/.codex-plugin/plugin.json \
  plugins/memory/.gemini-plugin/plugin.json; do
  jq -e '.dependencies | index("dev")' "$f" >/dev/null \
    || fail "memory: $f must declare a dependency on dev"
done

echo "install metadata ok"
