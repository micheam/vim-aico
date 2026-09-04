vim9script

if !has('patch-9.1.1232')
    echohl ErrorMsg
    echomsg 'vim-aico requires Vim patch 9.1.1232 or later.'
    echohl None
    finish
endif

import './uiwidget.vim' as uiwidget

const default_chat_command = 'aico'
const default_split_position = 'below'  # 'above', 'below', 'left', 'right'
const default_split_size = 15  # lines for horizontal, columns for vertical
const default_persona = ''  # empty string means "not used"

# Option: g:ai_assistant_model
export def Model(): string
    return get(g:, 'ai_assistant_model', '')
enddef

export def SetModel(model_name: string): void
    g:ai_assistant_model = model_name
enddef

# Option: g:ai_assistant_bin
#
# The command to run the ai-assistant.
# Default: "aico"
# Example: "/path/to/bin/aico"
export def ChatCommand(): string
    if exists('g:ai_assistant_bin')
        return g:ai_assistant_bin
    endif
    return default_chat_command
enddef

# Option: g:ai_assistant_debug
# Debug mode for ai-assistant plugin.
# Default: false (no debug output)
export def Debug(): bool
    # if exists('g:ai_assistant_debug')
    #     return g:ai_assistant_debug
    # endif
    # return false
    return !!get(g:, 'ai_assistant_debug', false)
enddef

export def SetChatCommand(command: string): void
    g:ai_assistant_bin = command
enddef

# Option: g:ai_assistant_split_position
#
# The position of the output buffer split.
# Values: 'above', 'below', 'left', 'right'
# Default: 'below'
export def SplitPosition(): string
    return get(g:, 'ai_assistant_split_position', default_split_position)
enddef

export def SetSplitPosition(position: string): void
    g:ai_assistant_split_position = position
enddef

# Option: g:ai_assistant_split_size
#
# The size of the output buffer split.
# For horizontal splits (above/below): number of lines
# For vertical splits (left/right): number of columns
# Default: 15
export def SplitSize(): number
    return get(g:, 'ai_assistant_split_size', default_split_size)
enddef

export def SetSplitSize(size: number): void
    g:ai_assistant_split_size = size
enddef

# Option: g:ai_assistant_persona
#
# The persona to use for text generation.
# Empty string means persona is not used.
# Default: '' (not used)
export def Persona(): string
    return get(g:, 'ai_assistant_persona', default_persona)
enddef

export def SetPersona(persona_name: string): void
    g:ai_assistant_persona = persona_name
enddef

# OpenSplitBuffer opens a new buffer with configured position and size.
def OpenSplitBuffer(): void
    const pos = SplitPosition()
    const size = SplitSize()

    var cmd = ''
    if pos == 'above'
        cmd = $':topleft :{size}new'
    elseif pos == 'below'
        cmd = $':botright :{size}new'
    elseif pos == 'left'
        cmd = $':vertical topleft :{size}new'
    elseif pos == 'right'
        cmd = $':vertical botright :{size}new'
    else
        # Fallback to default
        cmd = $':botright :{size}new'
    endif

    execute cmd
enddef

# ShowModelSelector shows a popup menu to select an ai-assistant model.
#
# TODO: Show the description of the model.
#       Maybe map it to 'K' or something.
export def ShowModelSelector(): void
    var cmd = [ ChatCommand() ]
    if Debug()
        cmd->add('--debug')
    endif
    cmd->add("models")->add("--json")
    const output = system(cmd)
    if v:shell_error != 0
        echohl ErrorMsg
        echomsg $'Failed to run {ChatCommand()}: {output}'
        echohl None
        return
    endif
    const models = json_decode(output)
    if len(models) == 0
        echom "No models available."
        return
    endif

    const model_names = models->mapnew((_, model) => model["name"])
    const ui = uiwidget.Select.new(model_names, (selected: number) => {
        const selectedModel = models[selected]
        SetModel(selectedModel["name"])
        echom "Selected model: " .. selectedModel["name"]
        return true
    })
    const currentModelIndex = indexof(models, (_, model) => model["name"] == Model())
    if currentModelIndex != -1
        ui.SetSelectedIndex(currentModelIndex)
    endif
    ui.Render()
enddef

# ShowPersonaSelector shows a popup menu to select an ai-assistant persona.
export def ShowPersonaSelector(): void
    var cmd = [ChatCommand()]
    if Debug()
        cmd->add('--debug')
    endif
    cmd->add("--json")->add("personas")->add("list")
    const output = system(cmd)
    if v:shell_error != 0
        echohl ErrorMsg
        echomsg $'Failed to run {ChatCommand()}: {output}'
        echohl None
        return
    endif
    const personas = json_decode(output)
    if len(personas) == 0
        echom "No personas available."
        return
    endif

    const persona_names = personas->mapnew((_, p) => p["name"])
    # Add "None (not used)" option at the beginning
    const display_names = ["(None - not used)"] + persona_names
    const ui = uiwidget.Select.new(display_names, (selected: number) => {
        if selected == 0
            # "None" selected - clear persona
            SetPersona('')
            echom "Persona disabled"
        else
            const selectedPersona = personas[selected - 1]
            SetPersona(selectedPersona["name"])
            echom "Selected persona: " .. selectedPersona["name"]
        endif
        return true
    })
    # Set initial selection based on current persona
    const currentPersona = Persona()
    if currentPersona->empty()
        ui.SetSelectedIndex(0)  # "None" option
    else
        const currentIndex = indexof(personas, (_, p) => p["name"] == currentPersona)
        if currentIndex != -1
            ui.SetSelectedIndex(currentIndex + 1)  # +1 for "None" offset
        endif
    endif
    ui.Render()
enddef

# ShowSessionSelector shows a popup menu to pick a saved session and
# resumes it in a new conversation buffer.
export def ShowSessionSelector(): void
    const [sessions, err] = QueryJson(['session', 'list'])
    if !err->empty()
        ReportError(err)
        return
    endif
    if len(sessions) == 0
        echom "No sessions found."
        return
    endif

    const labels = sessions->mapnew((_, s) => {
        const updated = s['updated_at']
        const date = updated[5 : 9] .. ' ' .. updated[11 : 15]
        var preview = s['preview']
        if strchars(preview) > 40
            preview = preview[: 40] .. '…'
        endif
        return $"{date}  [{s['message_count']}]  {preview}"
    })
    const ui = uiwidget.Select.new(labels, (selected: number) => {
        # Called from inside the popup's key filter, before the popup is
        # closed. Defer to a timer so OpenSessionBuffer() (which opens a
        # split and runs another external command) does not run under
        # the popup's textlock.
        const session_id = sessions[selected]['id']
        timer_start(0, (_) => OpenSessionBuffer(session_id))
        return true
    })
    ui.SetSelectedIndex(0)
    ui.Render()
enddef

# OpenSessionBuffer fetches the given session's history via `aico session
# show` and renders it into a new conversation buffer, then sets
# b:ai_assistant_session_id so the buffer can be continued with :Assistant.
def OpenSessionBuffer(session_id: string): void
    var cmd = [ChatCommand()]
    if Debug()
        cmd->add('--debug')
    endif
    cmd->add('--json')->add('session')->add('show')->add(session_id)
    const output = system(cmd)
    if v:shell_error != 0
        echohl ErrorMsg
        echomsg $'Failed to run {ChatCommand()}: {output}'
        echohl None
        return
    endif
    const session = json_decode(output)
    const messages: list<dict<any>> = session['messages']

    # Build the buffer name from the first user message's first non-source
    # text content, matching ExecuteAssistant()'s naming.
    var title = ''
    for message in messages
        if message['author'] != 'user'
            continue
        endif
        for content in message['contents']
            const text = get(content, 'text', '')
            if text->empty() || text =~# '^<source>'
                continue
            endif
            title = get(split(text, "\n"), 0, '')
            break
        endfor
        if !title->empty()
            break
        endif
    endfor

    OpenSplitBuffer()
    setlocal buftype=nofile
    setlocal bufhidden=hide
    setlocal noswapfile
    setlocal filetype=markdown
    const bufname = 'Assistant(' .. localtime() .. '): ' .. title[: 30]
    execute 'file ' .. fnameescape(bufname)

    b:ai_assistant_session_id = session_id

    var lines: list<string> = []
    var first_user_message = true
    for message in messages
        var body_lines: list<string> = []
        for content in message['contents']
            const text = get(content, 'text', '')
            if text->empty()
                continue
            endif
            if message['author'] == 'user' && text =~# '^<source>'
                continue
            endif
            if !body_lines->empty()
                body_lines->add('')
            endif
            body_lines->extend(split(text, "\n", true))
        endfor
        if body_lines->empty()
            continue
        endif

        if message['author'] == 'user'
            if !first_user_message
                lines->extend(['', '---', ''])
            endif
            first_user_message = false
            lines->extend(body_lines->mapnew((_, l) => l->empty() ? '>' : '> ' .. l))
            lines->add('')
        else
            lines->extend(body_lines)
        endif
    endfor

    setline(1, lines)
    normal! G
enddef

# RunAssistant runs the ai-assistant with the given prompt.
#
# This function takes the content of the current buffer as input
# and displays the AI response in a new scratch buffer.
#
# Usage:
#   :Assistant                        " Opens prompt buffer
#   :Assistant 'explain this code'
#   :Assistant summarize the following
export def RunAssistant(prompt: string, line1: number, line2: number, range_count: number): void
    const session_id: string = getbufvar(bufnr(), 'ai_assistant_session_id', '')
    if !session_id->empty()
        # 返答ビューでの継続: 範囲指定があれば選択行をブロッククォートで引用
        var quote_text = ''
        if range_count > 0
            const selected_lines = getline(line1, line2)
            const quoted = selected_lines->mapnew((_, l) => l->empty() ? '>' : '> ' .. l)
            quote_text = quoted->join("\n")
        endif

        if prompt->empty()
            # 範囲のみ → 引用を pre-fill してプロンプトバッファを開く
            OpenPromptBuffer('', quote_text, session_id)
            return
        endif

        # 範囲 + プロンプト → 引用 + プロンプトで即継続
        const full_prompt = quote_text->empty()
            ? prompt
            : quote_text .. "\n\n" .. prompt
        ContinueConversation(full_prompt, session_id, bufnr(), win_getid())
        return
    endif

    # バッファ全体をコンテキストとして取得（範囲指定の有無に関わらず）
    const bufcontent = getline(1, '$')
    const input_text = bufcontent->join("\n")

    if range_count > 0
        # 範囲指定あり: 選択行をコードブロックに変換
        const selected_lines = getline(line1, line2)
        const code_block = ['```'] + selected_lines + ['```']
        const code_block_text = code_block->join("\n")

        # 範囲のみ → コードブロックを pre-fill してプロンプトバッファを開く
        if prompt->empty()
            OpenPromptBuffer(input_text, code_block_text)
            return
        endif

        # 範囲 + プロンプト → コードブロック + プロンプトで即実行
        const full_prompt = code_block_text .. "\n\n" .. prompt
        ExecuteAssistant(full_prompt, input_text)
        return
    endif

    if prompt->empty()
        OpenPromptBuffer(input_text)
        return
    endif

    ExecuteAssistant(prompt, input_text)
enddef

# ContinueConversation sends a follow-up prompt to an existing session
# and streams the response into the conversation buffer.
def ContinueConversation(prompt: string, session_id: string, output_bufnr: number, output_winid: number): void
    if !bufexists(output_bufnr)
        ReportError('Conversation buffer no longer exists.')
    endif

    # Echo the user's message into the conversation buffer
    appendbufline(output_bufnr, '$', ['', '---', '', '> ' .. prompt, ''])
    const start_lnum = getbufinfo(output_bufnr)[0].linecount + 1

    const cmd = BuildCommand(['--session', session_id, prompt])

    StreamIntoBuffer(cmd, '', output_bufnr, output_winid, start_lnum)
enddef

# OpenPromptBuffer opens a buffer for entering the prompt.
#
# The buffer uses buftype=acwrite so :w triggers submission.
# When session_id is given, the submitted prompt continues that
# conversation instead of starting a new one.
def OpenPromptBuffer(input_text: string, prefill: string = '', session_id: string = ''): void
    # Remember the conversation buffer/window before leaving it
    const conv_bufnr = bufnr()
    const conv_winid = win_getid()

    # Create prompt buffer
    OpenSplitBuffer()
    setlocal buftype=acwrite
    setlocal bufhidden=wipe
    setlocal noswapfile
    setlocal filetype=markdown
    const bufname = 'Assistant(prompt:' .. localtime() .. ')'
    execute 'file ' .. fnameescape(bufname)

    # Keep submission state on the prompt buffer itself so that
    # multiple prompt buffers can coexist safely.
    b:pending_input_text = input_text
    b:pending_session_id = session_id
    b:pending_conv_bufnr = conv_bufnr
    b:pending_conv_winid = conv_winid

    # Set up autocmd for :w
    const prompt_bufnr = bufnr()
    execute 'autocmd BufWriteCmd <buffer=' .. prompt_bufnr .. '> call ai_assistant#SubmitPrompt()'

    # Add placeholder text
    if !prefill->empty()
        const prefill_lines = split(prefill, "\n", true)
        setline(1, ['#| Enter your prompt here', '#| :w to submit, :q to cancel', ''] + prefill_lines + ['', ''])
        cursor(len(prefill_lines) + 5, 1)
        return
    endif

    setline(1, ['#| Enter your prompt here', '#| :w to submit, :q to cancel', ''])
    cursor(3, 1)
enddef

# SubmitPrompt is called when user writes the prompt buffer.
export def SubmitPrompt(): void
    # Get prompt from current buffer (skip comment lines)
    const lines = getline(1, '$')
    const prompt_lines = lines->copy()->filter((_, line) => line !~# '^#|')
    const prompt = prompt_lines->join("\n")->trim()

    if prompt->empty()
        echohl WarningMsg
        echo "Prompt is empty. Write your prompt and :w again, or :q to cancel."
        echohl None
        return
    endif

    # Read submission state before the buffer is wiped
    const input_text: string = get(b:, 'pending_input_text', '')
    const session_id: string = get(b:, 'pending_session_id', '')
    const conv_bufnr: number = get(b:, 'pending_conv_bufnr', -1)
    const conv_winid: number = get(b:, 'pending_conv_winid', -1)

    # Close prompt buffer (defer wipe to allow :wq to complete)
    setlocal nomodified
    const bufnr_to_wipe = bufnr()
    timer_start(0, (_) => {
        if bufexists(bufnr_to_wipe)
            execute 'bwipeout ' .. bufnr_to_wipe
        endif
    })

    if !session_id->empty()
        ContinueConversation(prompt, session_id, conv_bufnr, conv_winid)
        return
    endif

    ExecuteAssistant(prompt, input_text)
enddef

# ExecuteAssistant runs the ai-assistant command and displays results.
def ExecuteAssistant(prompt: string, input_text: string): void
    # Build command
    var args: list<string> = []
    if !Model()->empty()
        args->extend(['--model', Model()])
    endif
    if !Persona()->empty()
        args->extend(['--persona', Persona()])
    endif
    args->add(prompt)
    const cmd = BuildCommand(args)

    # Save current window to return to it later
    const original_winid = win_getid()

    # Create a new scratch buffer for output
    OpenSplitBuffer()
    setlocal buftype=nofile
    setlocal bufhidden=hide
    setlocal noswapfile
    setlocal filetype=markdown
    const bufname = 'Assistant(' .. localtime() .. '): ' .. prompt[: 30]
    execute 'file ' .. fnameescape(bufname)

    const output_bufnr = bufnr()
    const output_winid = win_getid()

    # Return to original window
    win_gotoid(original_winid)
    redraw

    StreamIntoBuffer(cmd, input_text, output_bufnr, output_winid, 1)
enddef

# StreamIntoBuffer starts the ai-assistant job and streams its JSONL
# output into the given buffer, rendering from start_lnum onward.
# Lines above start_lnum are left untouched, so a conversation buffer
# can grow by appending each exchange.
def StreamIntoBuffer(cmd: list<string>, input_text: string, output_bufnr: number, output_winid: number, start_lnum: number): void
    # Show progress while waiting for the external command.
    const spinner = uiwidget.Spinner.new('Waiting for aico...')
    spinner.Start()

    # Accumulated response text. Lines from start_lnum onward are re-rendered
    # from this on each chunk, so callbacks need no "first vs. subsequent
    # line" special-casing.
    var accumulated = ''

    # IsFollowing reports whether the user's cursor is on the last line of
    # the output buffer, i.e. they are following the streamed output.
    const IsFollowing = (): bool => {
        if win_id2win(output_winid) == 0 || winbufnr(output_winid) != output_bufnr
            return false
        endif
        return line('.', output_winid) == line('$', output_winid)
    }

    # Render reflects the accumulated text into the output buffer.
    const Render = (): void => {
        if !bufexists(output_bufnr)
            return
        endif

        # Follow the output only when the cursor is already on the last line.
        const following = IsFollowing()

        const last_lnum = getbufinfo(output_bufnr)[0].linecount
        if last_lnum >= start_lnum
            silent deletebufline(output_bufnr, start_lnum, last_lnum)
        endif

        appendbufline(output_bufnr, start_lnum - 1, split(accumulated, "\n", true))
        if following
            win_execute(output_winid, 'normal! G')
        endif
        redraw
    }

    # Exit status is recorded here and consumed by close_cb, because
    # exit_cb may fire before the last output callbacks. Only close_cb
    # is guaranteed to run after all output has been consumed.
    var exit_status = 0

    # Start async job
    const job = job_start(cmd, {
        in_io: 'pipe',
        out_io: 'pipe',
        err_io: 'pipe',
        out_cb: (ch, msg) => {
            if !bufexists(output_bufnr)
                return
            endif
            spinner.Stop()

            var jsonl: dict<any>
            try
                jsonl = json_decode(msg)
            catch
                # Malformed JSON — display raw for diagnostics
                accumulated ..= '[ERROR] Malformed JSON: ' .. msg .. "\n"
                Render()
                return
            endtry

            if !jsonl->has_key('content')
                accumulated ..= '[ERROR] ' .. msg .. "\n"
                Render()
                return
            endif

            if jsonl->has_key('session')
                setbufvar(output_bufnr, 'ai_assistant_session_id', jsonl.session)
            endif

            const content = jsonl.content
            if content->empty()
                return
            endif

            accumulated ..= content
            Render()
        },
        err_cb: (ch, msg) => {
            if !bufexists(output_bufnr)
                return
            endif
            spinner.Stop()
            accumulated ..= '[ERROR] ' .. msg .. "\n"
            Render()
        },
        exit_cb: (job, status) => {
            exit_status = status
        },
        close_cb: (ch) => {
            spinner.Stop()
            if !bufexists(output_bufnr)
                return
            endif
            if accumulated->empty()
                # No output received at all
                appendbufline(output_bufnr, start_lnum - 1, '(No response)')
            endif
            if exit_status != 0
                appendbufline(output_bufnr, '$',
                    $'[ERROR] {ChatCommand()} exited with status {exit_status}')
            endif
        },
    })

    # Send input to the job
    const channel = job_getchannel(job)
    if !input_text->empty()
        ch_sendraw(channel, input_text)
    endif
    ch_close_in(channel)
enddef

# =============================================================================
# Utility
# =============================================================================

# ReportError shows an error message in the command line.
def ReportError(msg: string): void
    echohl ErrorMsg
    echomsg msg
    echohl None
enddef

# BuildCommand returns the aico command line for the given args.
# prepending the global flags, --json and --debug if enabled.
def BuildCommand(args: list<string>): list<string>
    var cmd = [ChatCommand(), '--json']
    if Debug()
        cmd->add('--debug')
    endif
    return cmd->extend(args)
enddef

# QueryJson runs aico **synchronously** with the given arguments and returns
# a (data, error) tuple. On success, error is an empty string. On failure,
# data is null and error holds a message suitable for showing to the user.
def QueryJson(args: list<string>): tuple<any, string>
    const output = system(BuildCommand(args))
    if v:shell_error != 0
        return (null, $'Failed to run {ChatCommand()}: {output}')
    endif
    try
        return (json_decode(output), '')
    catch
        return (null, $'Invalid JSON from {ChatCommand()}: {v:exception}')
    endtry
enddef

defcompile
