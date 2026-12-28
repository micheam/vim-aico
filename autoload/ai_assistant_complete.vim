vim9script

# Inline code completion (ghost text) backed by `aico serve`.
#
# The daemon listens on a Unix socket and speaks JSON-RPC 2.0 with LSP-style
# framing, which Vim's channel "lsp" mode encodes and decodes for us. This
# script owns everything on the Vim side: connecting to (or spawning) the
# daemon, collecting context from the current and other open buffers,
# rendering candidates as virtual text, and accepting them.
#
# Nothing here runs unless g:ai_assistant_complete_enable is true.

if !has('patch-9.1.1232')
    finish
endif

import './ai_assistant.vim' as aico
import './uiwidget.vim' as uiwidget

# -----------------------------------------------------------------------------
# Options
# -----------------------------------------------------------------------------

const protocol_version = 1
const client_version = '0.1.0'

# Option: g:ai_assistant_complete_enable
# Whether inline completion is active at all. Default: false. Nothing is
# spawned or connected until a completion is first requested.
export def Enabled(): bool
    return !!get(g:, 'ai_assistant_complete_enable', false)
enddef

export def SetEnabled(on: bool): void
    g:ai_assistant_complete_enable = on
    if on && serve_support == 'no'
        # aico may have been replaced since the last check.
        serve_support = 'unknown'
    endif
    if !on
        Dismiss()
    endif
enddef

# Option: g:ai_assistant_complete_profile
# The [complete.profiles.<name>] profile to use. Empty selects the daemon's
# default profile.
export def Profile(): string
    return get(g:, 'ai_assistant_complete_profile', '')
enddef

export def SetProfile(name: string): void
    g:ai_assistant_complete_profile = name
    # The profile is bound per connection, so reconnect on next use.
    Disconnect()
enddef

# Option: g:ai_assistant_complete_block_profile
# The profile TriggerBlock() uses. It is meant for a profile with a longer
# time budget and a higher token limit than the one used while typing, so
# that a whole block fits. Empty turns block completion off. Default: ''.
def BlockProfile(): string
    return get(g:, 'ai_assistant_complete_block_profile', '')
enddef

# Option: g:ai_assistant_complete_socket
# Socket path to connect to. Empty asks `aico serve path`.
def SocketOption(): string
    return get(g:, 'ai_assistant_complete_socket', '')
enddef

# Option: g:ai_assistant_complete_auto
# Request a completion automatically while typing. Default: true.
def AutoTrigger(): bool
    return !!get(g:, 'ai_assistant_complete_auto', true)
enddef

# Option: g:ai_assistant_complete_debounce_ms
# Delay between the last cursor movement and the request. Default: 100.
def DebounceMs(): number
    return get(g:, 'ai_assistant_complete_debounce_ms', 100)
enddef

# Option: g:ai_assistant_complete_max_line_suffix
# Do not auto-trigger when more than this many characters follow the cursor
# on the current line. Default: 8.
def MaxLineSuffix(): number
    return get(g:, 'ai_assistant_complete_max_line_suffix', 8)
enddef

# Option: g:ai_assistant_complete_filetypes
# Filetypes to complete in. An empty list means every filetype. Default: [].
def Filetypes(): list<string>
    return get(g:, 'ai_assistant_complete_filetypes', [])
enddef

# Option: g:ai_assistant_complete_show_info
# Show "[i/n] prompt+predict ms" at the end of the line with the ghost text.
# Default: true.
def ShowInfo(): bool
    return !!get(g:, 'ai_assistant_complete_show_info', true)
enddef

# -----------------------------------------------------------------------------
# State
# -----------------------------------------------------------------------------

const prop_hint = 'ai_assistant_complete_hint'
const prop_info = 'ai_assistant_complete_info'
const prop_wait = 'ai_assistant_complete_wait'

# NewConn returns the state of one daemon connection. A profile is bound per
# connection, so each tier has its own:
#
#   state         'disconnected' | 'connecting' | 'ready'
#   pending_id    id of the in-flight complete request, or -1
#   want_request  a trigger arrived while connecting
def NewConn(tier: string): dict<any>
    return {
        tier: tier,
        channel: null_channel,
        state: 'disconnected',
        profile_info: {},
        connect_attempts: 0,
        connect_timer: 0,
        reinit_after_shutdown: false,
        pending_id: -1,
        want_request: false,
    }
enddef

# The 'auto' tier serves requests made while typing and by Trigger(); the
# 'block' tier serves TriggerBlock(). The daemon runs one request per
# profile, so the tiers do not cancel each other there.
var conns = {auto: NewConn('auto'), block: NewConn('block')}

# Whether Bin() has the serve subcommand: 'unknown', 'checking', 'yes' or 'no'.
# An aico without it takes `serve` for a prompt and sends it to the model, so
# nothing may run `aico serve` or `aico complete` before this is 'yes'.
var serve_support = 'unknown'

var socket_path = ''
var spawn_count = 0

var debounce_timer = 0
var suppress_next_move = false

# The visible suggestion, or empty.
var current: dict<any> = {}

# Where the "waiting for a block" mark is shown, or empty.
var waiting: dict<any> = {}

# The last successful completion: its timings, how many candidates the
# daemon returned, and the distinct texts kept for cycling.
g:ai_assistant_complete_last = {}

# -----------------------------------------------------------------------------
# Connection
# -----------------------------------------------------------------------------

def Bin(): string
    return aico.ChatCommand()
enddef

def ListsServe(help: list<string>): bool
    return help->match('^\s\+serve\>') >= 0
enddef

def ReportNoServe(): void
    Report($'Inline completion is unavailable: {Bin()} has no serve command. Run :AssistantCompleteEnable after replacing it.')
enddef

# SupportsServe is the blocking check, for commands the user runs explicitly.
# A check already running in the background keeps ownership of serve_support.
def SupportsServe(): bool
    if serve_support == 'yes' || serve_support == 'no'
        return serve_support == 'yes'
    endif
    const found = ListsServe(systemlist([Bin(), '--help']))
    if serve_support == 'unknown'
        serve_support = found ? 'yes' : 'no'
    endif
    return found
enddef

# CheckServe runs the check in the background, so that typing is not blocked,
# and then resumes the connections waiting for it.
def CheckServe(): void
    serve_support = 'checking'
    var help: list<string> = []
    job_start([Bin(), '--help'], {
        in_io: 'null',
        err_io: 'null',
        out_cb: (_, line) => {
            help->add(line)
        },
        close_cb: (_) => OnServeChecked(ListsServe(help)),
    })
enddef

def OnServeChecked(found: bool): void
    serve_support = found ? 'yes' : 'no'
    if !found
        ReportNoServe()
    endif
    for c in [conns.auto, conns.block]
        if c.state == 'connecting'
            Open(c)
        endif
    endfor
enddef

def SocketPath(): string
    if !SocketOption()->empty()
        return SocketOption()
    endif
    if socket_path->empty()
        const out = system([Bin(), 'serve', 'path'])
        if v:shell_error != 0
            Report($'Failed to run {Bin()} serve path: {out}')
            return ''
        endif
        socket_path = trim(out)
    endif
    return socket_path
enddef

export def Status(): string
    if !SupportsServe()
        return $'state: unavailable ({Bin()} has no serve command)'
    endif
    const sock = SocketPath()
    const auto = conns.auto
    var s = $'state: {auto.state}'
    if auto.state == 'ready'
        s ..= $' profile: {auto.profile_info.name} model: {auto.profile_info.model} endpoint: {auto.profile_info.endpoint}'
    endif
    if !BlockProfile()->empty()
        const block = conns.block
        s ..= $' block: {block.state}'
        if block.state == 'ready'
            s ..= $' profile: {block.profile_info.name} model: {block.profile_info.model}'
        endif
    endif
    const last = g:ai_assistant_complete_last
    if !last->empty()
        s ..= $' last: {last.returned} returned, {len(last.candidates)} distinct, {printf("%.0f", last.timings.prompt_ms)}+{printf("%.0f", last.timings.predicted_ms)}ms'
    endif
    return s .. $' socket: {sock}'
enddef

# Connect opens the socket for c, spawning the daemon when nothing listens,
# and sends initialize. It is asynchronous; c.state becomes 'ready' on
# success. The first call checks that aico has the serve command.
def Connect(c: dict<any>): void
    if c.state != 'disconnected'
        return
    endif
    c.state = 'connecting'
    if serve_support == 'unknown'
        CheckServe()
    elseif serve_support != 'checking'
        Open(c)
    endif
enddef

def Open(c: dict<any>): void
    const sock = serve_support == 'yes' ? SocketPath() : ''
    if sock->empty()
        Failed(c, '')
        return
    endif
    c.connect_attempts = 0
    TryOpen(c, sock)
enddef

# Failed puts c back to 'disconnected' after a connection attempt that did
# not get to 'ready', and reports msg unless it is empty.
def Failed(c: dict<any>, msg: string): void
    c.state = 'disconnected'
    c.want_request = false
    if c.tier == 'block'
        ClearWaiting()
    endif
    if !msg->empty()
        Report(msg)
    endif
enddef

def TryOpen(c: dict<any>, sock: string): void
    c.connect_attempts += 1
    var ch: channel
    silent! ch = ch_open($'unix:{sock}', {
        mode: 'lsp',
        callback: OnNotification,
        close_cb: (_) => OnClose(c),
    })
    if ch_status(ch) == 'open'
        c.channel = ch
        SendInitialize(c)
        return
    endif
    # Spawn on the first try and again every second while waiting: a spawn
    # that ran while an old daemon was still shutting down exits at once
    # on its lock, so one spawn is not always enough.
    if c.connect_attempts % 10 == 1
        Spawn(sock)
    endif
    if c.connect_attempts >= 30
        Failed(c, $'aico serve did not come up on {sock}')
        return
    endif
    c.connect_timer = timer_start(100, (_) => TryOpen(c, sock))
enddef

# Spawn starts the daemon detached from this Vim: it must outlive us, and
# it must not share our stdio. If another daemon already holds the socket
# the new process exits quietly.
def Spawn(sock: string): void
    spawn_count += 1
    var cmd = [Bin(), 'serve']
    if !SocketOption()->empty()
        cmd->extend(['--socket', sock])
    endif
    if aico.Debug()
        cmd->add('--debug')
    endif
    job_start(cmd, {stoponexit: '', in_io: 'null', out_io: 'null', err_io: 'null'})
enddef

def SendInitialize(c: dict<any>): void
    const req = {
        method: 'initialize',
        params: {
            protocol_version: protocol_version,
            client: {name: 'vim-aico', version: client_version},
            profile: c.tier == 'block' ? BlockProfile() : Profile(),
        },
    }
    ch_sendexpr(c.channel, req, {callback: (ch, msg) => OnInitialize(c, ch, msg)})
enddef

def OnInitialize(c: dict<any>, ch: channel, msg: dict<any>): void
    if has_key(msg, 'error')
        const err = msg.error
        if err.code == 1001 && !c.reinit_after_shutdown
            # Old daemon: ask it to quit, then come back with a fresh one.
            c.reinit_after_shutdown = true
            ch_sendexpr(ch, {method: 'shutdown'}, {callback: (_, _) => {
                c.state = 'disconnected'
                Connect(c)
            }})
            return
        endif
        Failed(c, $'aico serve initialize failed: {err.message} ({err.code})')
        return
    endif
    c.reinit_after_shutdown = false
    c.profile_info = msg.result.profile
    c.state = 'ready'
    if c.want_request
        c.want_request = false
        if CanComplete()
            Request(c)
        elseif c.tier == 'block'
            ClearWaiting()
        endif
    endif
enddef

def OnNotification(ch: channel, msg: any): void
    # The daemon sends no notifications in protocol version 1.
enddef

def OnClose(c: dict<any>): void
    c.state = 'disconnected'
    c.pending_id = -1
    if c.tier == 'block'
        ClearWaiting()
    endif
    Hide()
enddef

def DisconnectConn(c: dict<any>): void
    if c.connect_timer != 0
        timer_stop(c.connect_timer)
        c.connect_timer = 0
    endif
    if c.state != 'disconnected'
        silent! ch_close(c.channel)
    endif
    c.state = 'disconnected'
    c.pending_id = -1
    c.want_request = false
enddef

# Disconnect closes both connections; the next request reconnects.
export def Disconnect(): void
    DisconnectConn(conns.auto)
    DisconnectConn(conns.block)
    ClearWaiting()
    Hide()
enddef

# -----------------------------------------------------------------------------
# Triggering
# -----------------------------------------------------------------------------

def Report(msg: string): void
    echohl WarningMsg
    echomsg msg
    echohl None
enddef

def CanComplete(): bool
    if !Enabled() || mode() !=# 'i' || &buftype != '' || pumvisible()
        return false
    endif
    const fts = Filetypes()
    return fts->empty() || fts->index(&filetype) >= 0
enddef

# OnCursorMovedI schedules an automatic request after the debounce delay.
export def OnCursorMovedI(): void
    if suppress_next_move
        suppress_next_move = false
        return
    endif
    Hide()
    CancelPending()
    if !AutoTrigger() || !CanComplete()
        return
    endif
    if strchars(strpart(getline('.'), col('.') - 1)) > MaxLineSuffix()
        return
    endif
    if debounce_timer != 0
        timer_stop(debounce_timer)
    endif
    debounce_timer = timer_start(DebounceMs(), (_) => {
        debounce_timer = 0
        Request(conns.auto)
    })
enddef

# Trigger requests a completion now (manual trigger or re-roll).
export def Trigger(): void
    Hide()
    CancelPending()
    if !CanComplete()
        return
    endif
    Request(conns.auto)
enddef

# TriggerBlock requests a completion with the block profile, which may take
# several seconds. A mark at the end of the line shows that it is running;
# typing or moving the cursor cancels it.
export def TriggerBlock(): void
    Hide()
    CancelPending()
    if !CanComplete()
        return
    endif
    if BlockProfile()->empty()
        Report('Block completion is off: set g:ai_assistant_complete_block_profile')
        return
    endif
    const c = conns.block
    # The option may have changed since this connection bound its profile.
    if c.state == 'ready' && c.profile_info.name != BlockProfile()
        DisconnectConn(c)
    endif
    ShowWaiting()
    Request(c)
enddef

# CancelPending cancels the request in flight on either tier, and a block
# request still waiting for its connection.
def CancelPending(): void
    if debounce_timer != 0
        timer_stop(debounce_timer)
        debounce_timer = 0
    endif
    for c in [conns.auto, conns.block]
        if c.pending_id >= 0 && c.state == 'ready'
            ch_sendexpr(c.channel, {method: '$/cancelRequest', params: {id: c.pending_id}})
        endif
        c.pending_id = -1
    endfor
    conns.block.want_request = false
    ClearWaiting()
enddef

# Context collects the request params for the cursor position, within the
# limits of the profile described by profile_info.
def Context(profile_info: dict<any>): dict<any>
    const lnum = line('.')
    const col = col('.')
    const line = getline('.')
    const prefix_lines = get(profile_info, 'prefix_lines', 256)
    const suffix_lines = get(profile_info, 'suffix_lines', 64)

    var before = getline(max([1, lnum - prefix_lines]), lnum - 1)
    before->add(strpart(line, 0, col - 1))
    var after = [strpart(line, col - 1)]
    after->extend(getline(lnum + 1, min([line('$'), lnum + suffix_lines])))

    return {
        prefix: before->join("\n"),
        suffix: after->join("\n"),
        indent: strlen(matchstr(line, '^\s*')),
        extra: ExtraBuffers(profile_info),
    }
enddef

# CursorLine returns the line to center a buffer's excerpt on, given its
# getbufinfo() entry. A buffer shown in a window uses that window's live
# cursor: lnum is only a saved position, which does not follow a cursor moving
# in a window and is 0 if the buffer was never left there. A hidden buffer has
# no live cursor, so lnum is all there is, and it may lag behind the last
# position when a closed window held a newer one.
def CursorLine(info: dict<any>): number
    const wins = win_findbuf(info.bufnr)
    return wins->empty() ? info.lnum : line('.', wins[0])
enddef

# IsContext reports whether a loaded buffer can be sent as context: a listed
# file buffer, or a scratch buffer while a window shows it, such as documentation
# opened beside the code. Closing that window takes it out of the context.
def IsContext(b: dict<any>): bool
    const buftype = getbufvar(b.bufnr, '&buftype')
    if buftype == ''
        return !!b.listed
    endif
    return buftype == 'nofile' && !b.windows->empty()
enddef

# ExtraBuffers returns context from other loaded, named buffers that pass
# IsContext: the extra_buffers most recently used ones, extra_lines lines each
# around the buffer's cursor line, in buffer-number order so the order is stable between requests
# (and so the server's prompt cache keeps matching while the other buffers are not edited).
def ExtraBuffers(profile_info: dict<any>): list<dict<string>>
    const max_buffers = get(profile_info, 'extra_buffers', 8)
    const max_lines = get(profile_info, 'extra_lines', 128)
    if max_buffers <= 0 || max_lines <= 0
        return []
    endif
    const cur = bufnr()
    var infos = getbufinfo({bufloaded: 1})
        ->filter((_, b) => b.bufnr != cur && !b.name->empty() && IsContext(b))
    if len(infos) > max_buffers
        infos->sort((a, b) => b.lastused - a.lastused)
        infos = infos[: max_buffers - 1]
        infos->sort((a, b) => a.bufnr - b.bufnr)
    endif
    var extra: list<dict<string>> = []
    for info in infos
        const last = getbufinfo(info.bufnr)[0].linecount
        const center = max([1, min([CursorLine(info), last])])
        const first = max([1, center - max_lines / 2])
        const final = min([last, first + max_lines - 1])
        extra->add({
            file: fnamemodify(info.name, ':.'),
            text: getbufline(info.bufnr, first, final)->join("\n"),
        })
    endfor
    return extra
enddef

def Request(c: dict<any>): void
    if c.state != 'ready'
        c.want_request = true
        Connect(c)
        return
    endif
    const ctx = Context(c.profile_info)
    const at = {bufnr: bufnr(), lnum: line('.'), col: col('.'), changedtick: b:changedtick}
    const sent = ch_sendexpr(c.channel, {method: 'complete', params: ctx},
        {callback: (ch, msg) => OnComplete(c, msg, at)})
    c.pending_id = get(sent, 'id', -1)
enddef

def OnComplete(c: dict<any>, msg: dict<any>, at: dict<any>): void
    if get(msg, 'id', -2) != c.pending_id
        return   # superseded or cancelled
    endif
    c.pending_id = -1
    if c.tier == 'block'
        ClearWaiting()
    endif
    if has_key(msg, 'error')
        if msg.error.code != -32800
            Report($'aico complete: {msg.error.message}')
        endif
        return
    endif
    # Only show if the cursor is still where the request was made.
    if mode() !=# 'i' || bufnr() != at.bufnr || line('.') != at.lnum || col('.') != at.col || b:changedtick != at.changedtick
        return
    endif
    const res = msg.result
    var candidates: list<string> = []
    for cand in res.candidates
        if !cand.text->empty() && candidates->index(cand.text) < 0
            candidates->add(cand.text)
        endif
    endfor
    g:ai_assistant_complete_last = {timings: res.timings, returned: len(res.candidates), candidates: candidates}
    if candidates->empty()
        return
    endif
    current = {bufnr: at.bufnr, lnum: at.lnum, col: at.col, candidates: candidates, index: 0, timings: res.timings}
    Show()
enddef

# -----------------------------------------------------------------------------
# Ghost text
# -----------------------------------------------------------------------------

def EnsurePropTypes(): void
    if prop_type_get(prop_hint)->empty()
        hi default link AicoCompleteHint Comment
        prop_type_add(prop_hint, {highlight: 'AicoCompleteHint'})
    endif
    if prop_type_get(prop_info)->empty()
        hi default link AicoCompleteInfo NonText
        prop_type_add(prop_info, {highlight: 'AicoCompleteInfo'})
    endif
    if prop_type_get(prop_wait)->empty()
        prop_type_add(prop_wait, {highlight: 'AicoCompleteInfo'})
    endif
enddef

# ShowWaiting marks the cursor line while a block request is running.
def ShowWaiting(): void
    EnsurePropTypes()
    ClearWaiting()
    waiting = {bufnr: bufnr(), lnum: line('.')}
    prop_add(waiting.lnum, 0, {type: prop_wait, text: '...', text_align: 'right', bufnr: waiting.bufnr})
enddef

def ClearWaiting(): void
    if waiting->empty()
        return
    endif
    const b = waiting.bufnr
    waiting = {}
    if bufexists(b)
        prop_remove({type: prop_wait, bufnr: b, all: true})
    endif
enddef

export def Visible(): bool
    return !current->empty()
enddef

def Show(): void
    EnsurePropTypes()
    ClearProps(current.bufnr)
    if current->empty()
        return
    endif
    # Virtual text does not expand tabs, so draw them as spaces; the text
    # inserted on accept keeps the real tabs.
    const lines = split(current.candidates[current.index], "\n", true)
        ->map((_, l) => substitute(l, "\t", repeat(' ', &tabstop), 'g'))
    if !lines[0]->empty()
        prop_add(current.lnum, current.col, {type: prop_hint, text: lines[0], bufnr: current.bufnr})
    endif
    for l in lines[1 :]
        prop_add(current.lnum, 0, {type: prop_hint, text: l, text_align: 'below', bufnr: current.bufnr})
    endfor
    if ShowInfo()
        const t = current.timings
        const info = printf('[%d/%d] %.0f+%.0fms', current.index + 1, len(current.candidates),
            get(t, 'prompt_ms', 0.0), get(t, 'predicted_ms', 0.0))
        prop_add(current.lnum, 0, {type: prop_info, text: info, text_align: 'right', bufnr: current.bufnr})
    endif
enddef

# ClearProps removes the ghost text from buffer b without forgetting the
# candidates, so Show can redraw.
def ClearProps(b: number): void
    if bufexists(b)
        prop_remove({type: prop_hint, bufnr: b, all: true})
        prop_remove({type: prop_info, bufnr: b, all: true})
    endif
enddef

# Hide removes the ghost text and forgets the candidates.
def Hide(): void
    if current->empty()
        return
    endif
    const b = current.bufnr
    current = {}
    ClearProps(b)
enddef

# Dismiss hides the suggestion and cancels any request in flight.
export def Dismiss(): void
    CancelPending()
    Hide()
enddef

# -----------------------------------------------------------------------------
# Candidates: cycling and accepting
# -----------------------------------------------------------------------------

export def Next(): void
    Cycle(1)
enddef

export def Prev(): void
    Cycle(-1)
enddef

def Cycle(step: number): void
    if current->empty()
        return
    endif
    const n = len(current.candidates)
    current.index = (current.index + step + n) % n
    Show()
enddef

# Accept inserts the whole current candidate.
export def Accept(): void
    if current->empty()
        return
    endif
    Insert(current.candidates[current.index])
enddef

# AcceptLine inserts only the first line of the current candidate.
export def AcceptLine(): void
    if current->empty()
        return
    endif
    Insert(split(current.candidates[current.index], "\n", true)[0])
enddef

# AcceptWord inserts the first word of the current candidate.
export def AcceptWord(): void
    if current->empty()
        return
    endif
    const first = split(current.candidates[current.index], "\n", true)[0]
    const word = matchstr(first, '^\s*\S\+')
    Insert(word->empty() ? first : word)
enddef

def Insert(text: string): void
    if current->empty() || bufnr() != current.bufnr || line('.') != current.lnum || col('.') != current.col
        Hide()
        return
    endif
    Hide()
    if text->empty()
        return
    endif
    const lines = split(text, "\n", true)
    const lnum = line('.')
    const col = col('.')
    const line = getline('.')
    const before = strpart(line, 0, col - 1)
    const after = strpart(line, col - 1)
    if len(lines) == 1
        setline(lnum, before .. lines[0] .. after)
        cursor(lnum, col + strlen(lines[0]))
    else
        setline(lnum, before .. lines[0])
        append(lnum, lines[1 :])
        const last = lnum + len(lines) - 1
        setline(last, lines[-1] .. after)
        cursor(last, strlen(lines[-1]) + 1)
    endif
    suppress_next_move = true
enddef

# -----------------------------------------------------------------------------
# Profile selection
# -----------------------------------------------------------------------------

export def ShowProfileSelector(): void
    if !SupportsServe()
        ReportNoServe()
        return
    endif
    var cmd = [Bin(), '--json']
    if aico.Debug()
        cmd->add('--debug')
    endif
    cmd->extend(['complete', 'profiles'])
    const output = system(cmd)
    if v:shell_error != 0
        Report($'Failed to run {Bin()}: {output}')
        return
    endif
    const profiles = json_decode(output)
    if len(profiles) == 0
        echom 'No completion profiles configured. See [complete.profiles] in the aico config.'
        return
    endif
    const labels = profiles->mapnew((_, p) => {
        var s = p.name
        if !p.model->empty()
            s ..= $' ({p.model})'
        endif
        return s .. $'  {p.endpoint}' .. (p.default ? '  *' : '')
    })
    const ui = uiwidget.Select.new(labels, (selected: number) => {
        SetProfile(profiles[selected].name)
        echom $'Selected completion profile: {profiles[selected].name}'
        return true
    })
    const cur = Profile()
    var idx = indexof(profiles, (_, p) => cur->empty() ? p.default : p.name == cur)
    ui.SetSelectedIndex(idx < 0 ? 0 : idx)
    ui.Render()
enddef
