# render-markdown-mermaid.nvim

Preview Mermaid diagrams as Unicode character art above their source in Neovim. Uses [lovely-mermaid](https://github.com/xl0/lovely-mermaid) for conversion and [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) for display.

The plugin ships a prebuilt bridge. Users need Node, but do not need npm, a build hook, a browser, an image protocol, or Mermaid CLI.

## Example

Source in Markdown:

````markdown
```mermaid
sequenceDiagram
    participant A as Client
    participant B as Server
    A->>B: Request
    B-->>A: Response
```
````

Preview rendered above the fence with semantic highlight groups:

```text
┌────────┐ ┌────────┐
│ Client │ │ Server │
└────┬───┘ └────┬───┘
     │          │
     │ Request  │
     ├─────────▶│
     │          │
     │ Response │
     │◄╌╌╌╌╌╌╌╌╌┤
     │          │
┌────┴───┐ ┌────┴───┐
│ Client │ │ Server │
└────────┘ └────────┘
```

## Requirements

- Neovim >= 0.11.5.
- Node >= 22, available as `node` or configured with an executable path.
- render-markdown.nvim >= 8.14.0 (8.15.0+ enables per-buffer `api.get(buf)` checks).
- A Markdown Tree-sitter parser. Install `markdown_inline` too for normal render-markdown functionality; this extension does not need a Mermaid parser.
- macOS or Linux. Glyph appearance and ambiguous-width characters depend on the terminal and font.

## Installation

Add the extension as a dependency of your existing render-markdown configuration. With lazy.nvim, merging via `opts` preserves your other render-markdown settings and any existing markdown custom handler:

```lua
{
    'MeanderingProgrammer/render-markdown.nvim',
    dependencies = {
        'weihyo/render-markdown-mermaid.nvim',
    },
    opts = function(_, opts)
        local mermaid = require('render_markdown_mermaid')
        mermaid.setup()
        opts.custom_handlers = opts.custom_handlers or {}
        local previous = opts.custom_handlers.markdown
        opts.custom_handlers.markdown = {
            extends = true,
            parse = function(ctx)
                local marks = previous and previous.parse(ctx) or {}
                vim.list_extend(marks, mermaid.parse(ctx))
                return marks
            end,
        }
    end,
}
```

If you configure render-markdown directly with `config = function()`, register `mermaid.setup()` and set `custom_handlers.markdown = { extends = true, parse = mermaid.parse }` inside your existing `require('render-markdown').setup(...)` call.

Do not create a second render-markdown setup that discards your other settings, and do not add an npm build hook. For local development, use `{ dir = vim.fn.expand('~/Projects/render-markdown-mermaid.nvim') }` as the dependency instead of the GitHub repository string.

If another plugin with the same repository tail name is installed, give this dependency an explicit, distinct plugin-manager name.

## Usage

Open a Markdown file containing an unindented, closed Mermaid fence (language matching is case-insensitive, e.g. `mermaid` or `Mermaid`):

````markdown
```mermaid
graph LR
    A[Host] --> B[Server]
```
````

The first parse keeps the source while a pooled Node worker converts it asynchronously. Later parses show the diagram above the fence with semantic highlight groups. The source remains editable and is never replaced.

Use render-markdown's own toggle, buffer toggle, and mode configuration. There is no second Mermaid enable state. The preview uses `conceal = false`, so entering the fence does not hide it; leaving render-markdown's configured render modes does. If an asynchronous conversion finishes while the buffer is hidden or in a non-rendering mode, returning to the buffer or rendering mode automatically triggers a refresh.

Only unindented top-level fences in a top-level Markdown tree are supported. Unclosed fences, indented fences (including list/quote fences and top-level 1–3 space indented fences), and Markdown fences nested inside another Markdown code block remain source-only. Top-level Markdown injections inside non-Markdown host filetypes (such as Quarto or chat buffers) are supported. Unsupported Mermaid syntax, errors, timeouts, and by default parsing warnings remain source-only.

A diagram wider than the narrowest non-floating window showing that buffer in the current tab is not displayed. The successful conversion stays cached, so widening, closing the narrow split, or switching to a wider tab displays it without another conversion. Images, browser previews, long-diagram navigation, and other rendering backends are outside this plugin's scope.

## Existing custom handlers

There is only one `custom_handlers.markdown` slot. `extends = true` preserves the built-in handler; it does not combine third-party handlers.

Explicitly combine your own parser with this extension:

```lua
local mermaid = require('render_markdown_mermaid')

local function parse(ctx)
    local marks = my_code_frame_parser(ctx)
    vim.list_extend(marks, mermaid.parse(ctx))
    return marks
end

require('render-markdown').setup({
    custom_handlers = {
        markdown = { extends = true, parse = parse },
    },
})
```

Here `my_code_frame_parser` is your existing function returning render-markdown marks. Pass `ctx` unchanged, including its `last` field when present. The extension does not invoke render-markdown setup or manage extmarks itself.

## Configuration

All options are optional:

```lua
require('render_markdown_mermaid').setup({
    node = 'node',
    timeout = 2000,
    cache_size = 128,
    max_concurrent = 2,
    allow_warnings = false,
    highlights = {
        border = 'RenderMarkdownMermaidBorder',
        text = 'RenderMarkdownMermaidText',
        edge = 'RenderMarkdownMermaidEdge',
        edgeLabel = 'RenderMarkdownMermaidEdgeLabel',
        title = 'RenderMarkdownMermaidTitle',
        none = 'RenderMarkdownMermaidNone',
    },
})
```

- `node`: executable name or path, passed directly without a shell. Use a path if your environment-manager shim is slow or needs a project context.
- `timeout`: milliseconds allowed for one conversion before terminating its worker and reporting a timeout.
- `cache_size`: maximum completed source results in the shared LRU cache. Live buffers also retain the results they currently reference.
- `max_concurrent`: maximum active conversions per buffer. Conversions prioritize fences visible in the current tab before off-screen fences and reuse pooled on-demand Node workers that exit automatically after an idle period. Duplicate fences in one buffer share a conversion; concurrent jobs across different buffers are independent.
- `allow_warnings`: when `false` (default), lovely-mermaid warnings reject partial output and fall back to source. When `true`, partial output is still displayed and warnings are recorded in `:MermaidPreviewInfo`.
- `highlights`: highlight group assigned to each semantic role from lovely-mermaid (`border`, `text`, `edge`, `edgeLabel`, `title`, `none`).

Default highlight groups are defined with `default = true` and refreshed on `ColorScheme`:

| Highlight group                  | Default link |
| -------------------------------- | ------------ |
| `RenderMarkdownMermaidBorder`    | `Comment`    |
| `RenderMarkdownMermaidText`      | `Normal`     |
| `RenderMarkdownMermaidEdge`      | `Operator`   |
| `RenderMarkdownMermaidEdgeLabel` | `Special`    |
| `RenderMarkdownMermaidTitle`     | `Title`      |
| `RenderMarkdownMermaidNone`      | `Normal`     |

Successes and failures are cached by source. Editing unrelated prose or moving a fence does not rerun conversion. Calling `setup()` again disposes active workers and clears cached results.

Asynchronous refresh uses bounded public-API retries until a subsequent handler parse acknowledges completion, and retries once when re-entering a buffer, window, or rendering mode if completion occurred while hidden or non-rendering. With render-markdown 8.14.0, use debounce <= 1500 ms (render-markdown >= 8.15.0 skips debounce on forced API refreshes).

## Diagnostics

- `:checkhealth render_markdown_mermaid`: check Neovim, Node version, prebuilt bridge presence and smoke execution, the public render-markdown API, and the Markdown parser.
- `:MermaidPreviewInfo`: show a formatted summary of fence line numbers, conversion states, diagram/window widths, warnings, errors, and refresh errors for the current buffer.
- `:MermaidPreviewRetry`: dispose current workers, clear the shared cache, and request refreshes for tracked buffers. Use this after fixing Node or restoring a missing bridge.

Commands are registered automatically through `plugin/render_markdown_mermaid.lua`, and `:help render-markdown-mermaid` provides full offline documentation.

The Lua equivalents are `require('render_markdown_mermaid').info(buf)` (returning structured data) and `require('render_markdown_mermaid').retry()`. The buffer argument is optional. Retry is global because the content cache is shared; it does not enable disabled rendering.

Errors are queryable rather than repeatedly shown as notifications while you edit.

## Prebuilt bridge and licenses

`dist/render.mjs` bundles lovely-mermaid 0.3.3 and runs without `node_modules`. It is platform-independent JavaScript, not a native executable. Plugin-manager downloads and source archives must include `dist/`.

Plugin code is MIT licensed. Bundled lovely-mermaid is Apache-2.0 licensed; its full license is shipped in [dist/THIRD_PARTY_LICENSES.txt](dist/THIRD_PARTY_LICENSES.txt). The dependency remains pinned to an official npm release. This version does not contain an unpublished arrowhead fix or replace glyphs globally.

## Development and verification

Contributor tools are Git, hk >= 2.16.0, uv, Python 3, and StyLua, in addition to Node. Prettier is installed from the npm lockfile; hk obtains pinned Python checkers through uv. These tools are not needed to use the prebuilt plugin.

In a Git checkout, install development dependencies and the local Git hook:

```sh
npm ci
hk install
```

Formatting and checks share the configuration in `hk.pkl`:

```sh
npm run format        # Fix eligible files without staging them.
npm run format:check # Read-only format and common file checks.
npm run build        # Regenerate the committed bridge after source changes.
npm run check        # Format checks, prebuilt verification, and tests.
```

Prettier formats JavaScript, JSON, Markdown, and YAML; StyLua formats Lua; Ruff checks and formats Python. Markdown prose is not hard-wrapped, and embedded code examples are preserved. Generated `dist/` files and `package-lock.json` are not formatted; their generating tools own them.

The pre-commit hook uses the same checks and can fix files. If it changes anything, the commit stops without staging the fixes. Review the diff and stage the changes manually before retrying. Hooks do not run the full Neovim test suite; run `npm run check` before committing behavior changes.

`npm run check` also verifies byte-for-byte prebuilt output, tests the bridge copied outside the project without module lookup (both one-shot and `--worker` modes), and runs Lua lifecycle and real-conversion tests. Node's built-in test runner is used; no JavaScript test framework is required. Neovim tests require a Markdown parser on runtimepath.

To run against a separate render-markdown checkout and parser installation:

```sh
export NVIM_TEST_RTP="/path/to/render-markdown.nvim:/path/to/parser-runtime"
npm run test:integration
npm run test:terminal
```

The integration suite verifies real extmarks, semantic highlights, built-in/custom handler composition, toggles, hidden-buffer refresh recovery, deletion, cache reuse, and asynchronous completion with a long debounce. The terminal suite additionally uses Python 3's standard library and a real PTY to verify Chinese sequence-diagram footers, screen cleanup, insert-mode behavior, and unchanged source. Set `NVIM` for these two suites to use a particular Neovim executable.

GitHub Actions (`.github/workflows/ci.yml`) runs formatting, linting, `check:dist`, and the full bridge/Lua/integration/terminal suites across Linux and macOS without `node_modules`, covering minimum supported runtimes (Neovim 0.11.5, Node 22, render-markdown.nvim 8.14.0) and current stable releases.

Before distributing a version:

1. Run `npm ci`, `npm run build`, and `npm run check`.
2. Run the integration and terminal suites, including the minimum supported runtimes and render-markdown 8.14.0.
3. Review the source, lockfile, generated bridge, and third-party license together.
4. Include the prebuilt files in the version commit before tagging or creating a source archive.

No release automation or network access is needed to use the plugin.
