# AICO - AI Assistant Console (Vim Plugin)

Vim plugin for AI Assistant (aico) integration.

## Requirements

- Vim 9.1.1232 or higher
- `aico` CLI tool installed and available in PATH, built from a version that supports `--tool propose_edit` (client-side tool proposals)
- For [inline code completion](#inline-code-completion) only: an `aico` built with `aico serve`, which is not in a released version yet

## Installation

### 1. Install the aico CLI

The Vim plugin requires the `aico` CLI tool to be installed separately.
Please refer to the [Install section in the aico repository](https://github.com/micheam/ai-assistant-console#install) for installation instructions.

### 2. Install the Vim plugin

If you are using `vim-plug`, add the following configuration to your `.vimrc`:

```vim
Plug 'micheam/vim-aico'
```

Then run the following command in Vim:

```vim
:PlugInstall
```

> **Note**: The plugin installation does not include the `aico` binary. Make sure to complete step 1 first.

## Commands

| Command | Description |
|---------|-------------|
| `:Assistant [prompt]` | Generate text using the current buffer as input |
| `:AssistantModel` | Select an AI model interactively |
| `:AssistantPersona` | Select a persona interactively |
| `:AssistantSession` | Resume a saved session interactively |
| `:AssistantApply [N]` | Apply a proposed edit from the response buffer to its source buffer |
| `:AssistantCompleteEnable` / `Disable` / `Toggle` | Turn inline code completion (ghost text) on or off |
| `:AssistantCompleteProfile` | Select a completion profile interactively |
| `:AssistantCompleteStatus` | Show the completion daemon connection state |

## Usage

### Basic Usage

```vim
" Open prompt buffer to enter your prompt
:Assistant

" Or provide prompt directly
:Assistant explain this code
```

The plugin takes the content of the current buffer as input and displays the AI response in a new scratch buffer.

### Model Selection

```vim
:AssistantModel
```

Opens an interactive popup to select the AI model to use.

### Persona Selection

```vim
:AssistantPersona
```

Opens an interactive popup to select a persona. You can also select "(None - not used)" to disable persona.

### Resuming a Saved Session

```vim
:AssistantSession
```

Opens an interactive popup listing your saved sessions (most recently updated
first). Selecting one opens a new buffer with the conversation history
rendered, ready to continue with `:Assistant [prompt]`.

### Applying Proposed Edits

When `aico` calls its `propose_edit` tool, the response buffer shows each proposal as a heading followed by a diff-style block, e.g.:

````
#### Proposal 1 [pending]: rename x to y
```diff
-x = 1
+y = 1
```
````

A proposal is **never applied automatically**. Review it, then apply the one(s) you want:

```vim
" Opens a popup listing all proposals in the current buffer
:AssistantApply

" Applies proposal 2 directly, without the popup
:AssistantApply 2
```

Applying a proposal replaces its `old_string` with `new_string` in the source buffer — the buffer whose content was sent as input for that turn, or (after `:AssistantSession`) the buffer that was active when you ran the command. The exact text is matched byte-for-byte; if it no longer occurs exactly once in the source buffer (it was already applied, or the buffer changed since), applying fails with an error and nothing is changed. A proposal already marked `[applied]` cannot be applied again.

Enable or disable which tools are requested with `g:ai_assistant_tools` (see Configuration below); it only takes effect on a new conversation, not when continuing an existing session.

## Inline Code Completion

> **Note**: Inline completion needs `aico serve`, which is not part of an `aico`
> release yet. To try it, build `aico` from the
> [`feature/fim-serve`](https://github.com/micheam/ai-assistant-console/tree/feature/fim-serve)
> branch. The other commands in this plugin work without it.
> With an `aico` that lacks `serve`, the plugin says so once and requests nothing;
> after replacing `aico`, run `:AssistantCompleteEnable` to check again.

vim-aico can show inline completions (ghost text) from a local model served
by [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server`. The
plugin talks to `aico serve`, a daemon that `aico` provides and that the plugin
starts on demand; one daemon is shared by every Vim you run.

### Setup

1. Start `llama-server` with a FIM-capable model, e.g.
   `llama-server --fim-qwen-7b-default`.
2. Add a completion profile to the aico config (`aico config path`):

   ```toml
   [complete.profiles.local]
   endpoint = "http://127.0.0.1:8012/infill"
   model = "qwen2.5-coder-7b"
   ```

   Run `aico complete profiles` to check it.
3. Enable completion in your `.vimrc`:

   ```vim
   let g:ai_assistant_complete_enable = 1
   ```

While you type in insert mode, the plugin requests a completion after a short
pause and shows it as ghost text after the cursor. The current buffer around
the cursor and other loaded buffers are sent as context: listed file buffers,
and `buftype=nofile` scratch buffers (documentation in a preview window,
`:Capture` output, `:Assistant` answers) while a window shows them. The
profile's `extra_buffers` most recently used ones (default 8) are sent,
`extra_lines` lines each (default 128) around that buffer's cursor, or where it
was when you left the buffer if no window shows it. With Vim's default
`nohidden`, a buffer stays loaded only while a window shows it; set `hidden` to
keep file buffers you have left as context.

### Keys

No keys are mapped by default, and the mappings below are only examples
(pick keys that do not clash with your setup). The functions are meant for
insert-mode mappings; `ai_assistant_complete#Visible()` lets a mapping fall back to its
normal key when nothing is shown:

```vim
" Accept the whole suggestion with <Tab>, or insert a tab when there is none
inoremap <expr> <Tab> ai_assistant_complete#Visible() ? "\<Cmd>call ai_assistant_complete#Accept()\<CR>" : "\<Tab>"
" Accept only the first line / the first word
inoremap <C-L> <Cmd>call ai_assistant_complete#AcceptLine()<CR>
inoremap <C-Right> <Cmd>call ai_assistant_complete#AcceptWord()<CR>
" Cycle through the candidates of the last request
inoremap <M-]> <Cmd>call ai_assistant_complete#Next()<CR>
inoremap <M-[> <Cmd>call ai_assistant_complete#Prev()<CR>
" Ask again for a fresh set of candidates (re-roll), or trigger manually
inoremap <M-\> <Cmd>call ai_assistant_complete#Trigger()<CR>
" Ask for a whole block (see Block Completion below)
inoremap <M-CR> <Cmd>call ai_assistant_complete#TriggerBlock()<CR>
" Hide the suggestion
inoremap <C-E> <Cmd>call ai_assistant_complete#Dismiss()<CR>
```

Each request can return several candidates when the profile sets
`candidates` (default 1); `Next`/`Prev` move between them without another
round trip, while `Trigger` asks the model again with the same context.

A profile is bound when the plugin connects to the daemon. After editing the
config, reconnect with `:AssistantCompleteProfile` (or restart Vim); the
daemon itself re-reads the config on every connection.

### Block Completion

Completions requested while typing are cut by the profile's time budget
(`t_max_predict_ms`, default 1000), which keeps them quick but usually ends
them in the middle of a block. `TriggerBlock()` asks once with a second
profile that has room for a whole block:

```toml
[complete.profiles.block]
endpoint = "http://127.0.0.1:8012/infill"
model = "qwen2.5-coder-7b"
n_predict = 512
t_max_predict_ms = 15000
```

```vim
let g:ai_assistant_complete_block_profile = 'block'
```

A block takes as long as the model needs to generate it, typically a few
seconds. `...` at the end of the line shows that the request is running, and
typing or moving the cursor cancels it. The suggestion is shown, cycled and
accepted like any other. Completion while typing keeps using
`g:ai_assistant_complete_profile`. Once the config defines more than one
profile, set `default_profile` under `[complete]`.

### Completion Options

```vim
" Turn inline completion on (default: 0)
let g:ai_assistant_complete_enable = 1

" Completion profile; empty uses the config's default_profile (default: '')
let g:ai_assistant_complete_profile = 'local'

" Profile for TriggerBlock(); empty turns block completion off (default: '')
let g:ai_assistant_complete_block_profile = 'block'

" Request automatically while typing (default: 1). With 0, use Trigger().
let g:ai_assistant_complete_auto = 1

" Pause after the last cursor movement before requesting, in ms (default: 100)
let g:ai_assistant_complete_debounce_ms = 100

" Do not auto-request when more than this many characters follow the cursor (default: 8)
let g:ai_assistant_complete_max_line_suffix = 8

" Only complete in these filetypes; empty means all (default: [])
let g:ai_assistant_complete_filetypes = ['go', 'python']

" Show "[i/n] prompt+predict ms" at the end of the line (default: 1)
let g:ai_assistant_complete_show_info = 1

" Socket path; empty asks `aico serve path` (default: '')
let g:ai_assistant_complete_socket = ''
```

The last completion is kept in `g:ai_assistant_complete_last` (its `timings`,
how many candidates were `returned`, and the distinct `candidates` texts) for
use in a status line; `:AssistantCompleteStatus` summarizes it. Highlight groups: `AicoCompleteHint` (ghost text,
linked to `Comment`) and `AicoCompleteInfo` (linked to `NonText`).

## Configuration

```vim
" Set the AI model to use (default: '' - use the model configured in aico)
let g:ai_assistant_model = 'gpt-4o'

" Set the path to aico binary (default: 'aico')
let g:ai_assistant_bin = '/path/to/aico'

" Set the split position: 'above', 'below', 'left', 'right' (default: 'below')
let g:ai_assistant_split_position = 'below'

" Set the split size in lines/columns (default: 15)
let g:ai_assistant_split_size = 20

" Set the persona to use (default: '' - not used)
let g:ai_assistant_persona = 'default'

" Client-side tools to request on a new conversation (default: ['propose_edit'])
" Set to [] to disable proposed edits entirely.
let g:ai_assistant_tools = ['propose_edit']
```

### Key Mappings

The plugin does not provide default key mappings. You can define your own mappings in your `.vimrc`:

```vim
" Map <Leader>ai to :Assistant command (allows you to type prompt after)
nnoremap <Leader>ai :Assistant<Space>

" Map <Leader>a to open prompt buffer
nnoremap <Leader>a :Assistant<CR>
```

## Testing

`test/complete_test.sh` checks inline completion end to end without a model:
it runs a fake `/infill` server with [babashka](https://babashka.org), starts a
real `aico serve`, and drives Vim headlessly. It needs `vim`, `bb`, and an
`aico` binary with `aico serve`:

```sh
AICO_BIN=/path/to/aico test/complete_test.sh
```

## License

This project is licensed under the MIT License.

## Contact

If you have any issues or suggestions, please feel free to contact [me on GitHub](https://github.com/micheam).
