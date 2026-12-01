---
"@reddb-io/dev": minor
---

Support separate daily and operator skill catalogs in Dev. Workers retain their existing skill IDs, helpers and custom allowlists. The Redcode installer projects the selected public profile. Use `prepare-skills.mjs --legacy-dev` to materialize the operator profile in a separate checkout.

Move Dev guards to the worker and operator profiles. The optional `red-skills-claude-statusline` command displays the model, current folder and context use from Claude’s session payload.

Native ACP Workers install the project’s selected Dev skills in their disposable checkout before starting the child Agent. Project-owned skills take precedence.
