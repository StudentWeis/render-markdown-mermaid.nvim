# render-markdown-mermaid.nvim

## Scope

This standalone Neovim plugin connects render-markdown.nvim custom handlers to lovely-mermaid. It returns marks; render-markdown owns extmark creation, cleanup, modes, and toggles. Do not call render-markdown.setup from plugin code or import its private modules.

## Runtime contract

- Require Neovim >= 0.11.5, Node >= 22, render-markdown.nvim >= 8.14.0, and the Markdown Tree-sitter parser.
- Render unindented, closed, top-level Mermaid fences (case-insensitive info string) in top-level Markdown trees, including top-level Markdown injections inside non-Markdown host filetypes. Keep source text unchanged.
- Errors, timeouts, diagrams wider than the narrowest non-floating window in the current tab, and (unless `allow_warnings = true`) warnings fall back to source. Map semantic roles from lovely-mermaid `styled` spans onto configurable highlight groups. Query reasons through info/health; do not notify on every parse.
- Cache conversions by source, not buffer changedtick or fence position. Configuration changes dispose active workers and invalidate cached results.
- Deduplicate jobs per buffer/source, prioritize visible viewport fences, bound per-buffer concurrency, reuse pooled on-demand `--worker` Node processes with idle shutdown and per-request timeouts, and reject callbacks after removal, detach, or setup.
- Use public render requests (`api.get(buf)` and `api.render({ buf = buf })`) with bounded retries until parse acknowledges asynchronous completion, and recover on `BufWinEnter`/`WinEnter`/`ModeChanged` when completion happens while hidden, in a non-rendering mode, or across tabs of different width. Do not patch upstream debounce state.
- No network access or dependency installation during rendering.

## Distribution

Commit bridge source, exact dependency lockfile, prebuilt `dist/render.mjs`, and `dist/THIRD_PARTY_LICENSES.txt` together. End users do not need npm or a build hook. Build with esbuild, not tooling from a personal configuration repository. Do not apply output-wide arrow replacements: lovely-mermaid owns structural glyphs.

## Checks

Contributor setup requires hk >= 2.16.0, uv, Python 3, and StyLua in addition to Node. Run `npm ci` and `hk install`. Formatting and common file checks are declared in `hk.pkl`: Prettier handles JavaScript/JSON/Markdown/YAML, StyLua handles Lua, and pinned Ruff handles Python linting and formatting. Preserve Markdown prose wrapping and embedded code examples; do not format generated `dist/` or the npm lockfile.

Use `npm run format` to fix eligible tracked and untracked files without staging, and `npm run format:check` for read-only checks. `npm run check` includes these checks, prebuilt verification, and tests. The pre-commit hook fixes files but stops after changes; review the diff and stage it manually. Tests require a Markdown parser on runtimepath. Extra dependency directories can be supplied through colon-separated `NVIM_TEST_RTP`.

Run `npm run test:integration` with render-markdown on runtimepath. The suite separates asynchronous refresh under a long debounce from toggle tests with debounce zero, because upstream can drop native toggle requests inside its throttle window. Run `npm run test:terminal` on macOS/Linux for real terminal cells, Chinese footer, toggles, insert mode, and unchanged source. This uses Python 3's standard library, not a personal test harness.

GitHub Actions (`.github/workflows/ci.yml`) runs formatting, linting, `check:dist`, and the bridge/Lua/integration/terminal suites across Linux and macOS without `node_modules`. Before distribution, verify the minimum supported Neovim/Node versions, the exact render-markdown minimum release, an installation without node_modules, and reproducible prebuilt output. Do not claim Linux or terminal/font coverage from macOS-only tests.

## Contribution Workflow

Follow [contribution-flow](.agents/skills/contribution-flow/SKILL.md) for branches, commits, PRs, pre-merge squash-rebase, and merge authorization.
