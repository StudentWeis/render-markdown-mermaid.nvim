# render-markdown-mermaid.nvim

Preview Mermaid diagrams as Unicode character art above their source in Neovim. Uses [lovely-mermaid](https://github.com/xl0/lovely-mermaid) for conversion and [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) for display.

The plugin ships a prebuilt bridge. Users need Node, but do not need npm, a build hook, a browser, an image protocol, or Mermaid CLI.

## Requirements

- Neovim >= 0.11.5.
- Node >= 22, available as `node` or configured with an executable path.
- render-markdown.nvim >= 8.14.0.
- A Markdown Tree-sitter parser. Install `markdown_inline` too for normal render-markdown functionality; this extension does not need a Mermaid parser.
- macOS or Linux. Glyph appearance and ambiguous-width characters depend on the terminal and font.

## Installation

Add the extension as a dependency of your existing render-markdown configuration. For example, with lazy.nvim:

```lua
{
    'MeanderingProgrammer/render-markdown.nvim',
    dependencies = {
        'StudentWeis/render-markdown-mermaid.nvim',
    },
    config = function()
        local mermaid = require('render_markdown_mermaid')
        mermaid.setup()
        require('render-markdown').setup({
            custom_handlers = {
                markdown = {
                    extends = true,
                    parse = mermaid.parse,
                },
            },
        })
    end,
}
```

Merge this into your existing setup; do not create a second render-markdown setup that discards your other settings. Do not add an npm build hook. For local development, use `{ dir = vim.fn.expand('~/Projects/render-markdown-mermaid.nvim') }` as the dependency instead of the GitHub repository string.

If another plugin with the same repository tail name is installed, give this dependency an explicit, distinct plugin-manager name.

## Usage

Open a Markdown file containing an unindented, closed Mermaid fence:

````markdown
```mermaid
graph LR
    A[Host] --> B[Server]
```
````

The first parse keeps the source while Node converts it asynchronously. Later parses show the diagram above the fence. The source remains editable and is never replaced.

Use render-markdown's own toggle, buffer toggle, and mode configuration. There is no second Mermaid enable state. The preview uses `conceal = false`, so entering the fence does not hide it; leaving render-markdown's configured render modes does.

Only unindented top-level fences in the main Markdown tree are supported. Unclosed fences, list/quote fences, and Markdown injected inside another code block remain source-only. Unsupported Mermaid syntax, parsing warnings, errors, and timeouts also remain source-only.

A diagram wider than the narrowest window showing that buffer in the current tab is not displayed. The successful conversion stays cached, so widening or closing the narrow split can display it without another conversion. Images, browser previews, long-diagram navigation, and other rendering backends are outside this plugin's scope.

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

Here `my_code_frame_parser` is your existing function returning render-markdown marks. Pass `ctx` unchanged, including its `last` field. The extension does not invoke render-markdown setup or manage extmarks itself.

## Configuration

All options are optional:

```lua
require('render_markdown_mermaid').setup({
    node = 'node',
    timeout = 2000,
    cache_size = 128,
    max_concurrent = 2,
})
```

- `node`: executable name or path, passed directly without a shell. Use a path if your environment-manager shim is slow or needs a project context.
- `timeout`: milliseconds allowed for one conversion.
- `cache_size`: maximum completed source results in the shared LRU cache. Live buffers also retain the results they currently reference.
- `max_concurrent`: maximum active conversions per buffer. Duplicate fences in one buffer share a conversion; concurrent jobs across different buffers are independent.

Successes and failures are cached by source. Editing unrelated prose or moving a fence does not rerun conversion. Calling `setup()` again cancels the old renderer and clears its state. There are no output-affecting backend options in this version.

Asynchronous refresh uses bounded public-API retries until a subsequent handler parse acknowledges completion. Use render-markdown debounce <= 1500 ms. The extension does not change upstream throttling: native toggle requests issued inside that window may themselves be dropped by render-markdown.

## Diagnostics

- `:checkhealth render_markdown_mermaid`: check Neovim, Node, the bridge, the public render-markdown API, and the Markdown parser.
- `:MermaidPreviewInfo`: show fence line numbers, conversion states, errors, width fallback, and refresh errors for the current buffer.
- `:MermaidPreviewRetry`: cancel current work, clear the shared cache, and request refreshes for tracked buffers. Use this after fixing Node or restoring a missing bridge.

The Lua equivalents are `require('render_markdown_mermaid').info(buf)` and `require('render_markdown_mermaid').retry()`. The buffer argument is optional. Retry is global because the content cache is shared; it does not enable disabled rendering.

Warnings intentionally reject partial output in this version. Errors are queryable rather than repeatedly shown as notifications while you edit.

## Prebuilt bridge and licenses

`dist/render.mjs` bundles lovely-mermaid 0.3.3 and runs without `node_modules`. It is platform-independent JavaScript, not a native executable. Plugin-manager downloads and source archives must include `dist/`.

Plugin code is MIT licensed. Bundled lovely-mermaid is Apache-2.0 licensed; its full license is shipped in [dist/THIRD_PARTY_LICENSES.txt](dist/THIRD_PARTY_LICENSES.txt). The dependency remains pinned to an official npm release. This version does not contain an unpublished arrowhead fix or replace glyphs globally.

## Development and verification

Contributor tools are Git, hk >= 2.15.0, uv, Python 3, and StyLua, in addition to Node. Prettier is installed from the npm lockfile; hk obtains pinned Python checkers through uv. These tools are not needed to use the prebuilt plugin.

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

`npm run check` also verifies byte-for-byte prebuilt output, tests the bridge copied outside the project without module lookup, and runs Lua lifecycle and real-conversion tests. Node's built-in test runner is used; no JavaScript test framework is required. Neovim tests require a Markdown parser on runtimepath.

To run against a separate render-markdown checkout and parser installation:

```sh
export NVIM_TEST_RTP="/path/to/render-markdown.nvim:/path/to/parser-runtime"
npm run test:integration
npm run test:terminal
```

The integration suite verifies real extmarks, built-in/custom handler composition, toggles, deletion, cache reuse, and asynchronous completion with a long debounce. The terminal suite additionally uses Python 3's standard library and a real PTY to verify Chinese sequence-diagram footers, screen cleanup, insert-mode behavior, and unchanged source. Set `NVIM` for these two suites to use a particular Neovim executable.

Before distributing a version:

1. Run `npm ci`, `npm run build`, and `npm run check`.
2. Run the integration and terminal suites, including the minimum supported runtimes and render-markdown 8.14.0.
3. Review the source, lockfile, generated bridge, and third-party license together.
4. Include the prebuilt files in the version commit before tagging or creating a source archive.

No release automation or network access is needed to use the plugin.
