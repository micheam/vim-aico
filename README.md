# AICO - AI Assistant Console (Vim Plugin)

Vim plugin for AI Assistant (aico) integration.

## Requirements

- Vim 9.1.1232 or higher
- `aico` CLI tool installed and available in PATH, built from a version that supports `--tool propose_edit` (client-side tool proposals)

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

## Configuration

```vim
" Set the AI model to use (default: 'claude-opus-4-5')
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

## License

This project is licensed under the MIT License.

## Contact

If you have any issues or suggestions, please feel free to contact [me on GitHub](https://github.com/micheam).
