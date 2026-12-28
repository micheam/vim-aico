#!/usr/bin/env bash
# Headless end-to-end check of inline completion: a fake /infill server
# (babashka), a real `aico serve` daemon, and Vim driven with feedkeys.
#
# Requires: vim (9.1.1232+), bb, and an aico binary built with `aico serve`
# (AICO_BIN, default: aico in PATH). Run from anywhere:
#
#   AICO_BIN=../ai-assistant-console/dist/aico test/complete_test.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
plugin_root=$(dirname "$here")
aico=${AICO_BIN:-aico}
port=${FAKE_PORT:-18012}

work=$(mktemp -d /tmp/vim-aico-test.XXXX)
cleanup() {
    vim -Nu NONE -i NONE -es -c "silent! let ch = ch_open('unix:$work/s.sock', {'mode':'lsp'})" \
        -c "silent! call ch_evalexpr(ch, {'method':'shutdown'}, {'timeout':2000})" -c 'qa!' || true
    [ -n "${fake_pid:-}" ] && kill "$fake_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { # expect FILE PATTERN DESCRIPTION
    grep -qF -- "$2" "$1" || { echo "--- $1"; cat "$1"; fail "$3"; }
}

bb "$here/fake_infill.clj" "$port" "$work/requests.log" &
fake_pid=$!
for _ in $(seq 1 50); do
    curl -s -o /dev/null -X POST "http://127.0.0.1:$port/infill" -d '{}' && break
    sleep 0.1
done

cat > "$work/config.toml" <<TOML
[complete]
default_profile = "one"
[complete.profiles.one]
endpoint = "http://127.0.0.1:$port/infill"
model = "fake"
[complete.profiles.two]
endpoint = "http://127.0.0.1:$port/infill"
candidates = 2
extra_lines = 1
[complete.profiles.three]
endpoint = "http://127.0.0.1:$port/infill"
candidates = 3
extra_lines = 1
[complete.profiles.four]
endpoint = "http://127.0.0.1:$port/infill"
candidates = 4
[complete.profiles.five]
endpoint = "http://127.0.0.1:$port/infill"
candidates = 5
[complete.profiles.block]
endpoint = "http://127.0.0.1:$port/infill"
n_predict = 512
t_max_predict_ms = 15000
TOML
export AI_ASSISTANT_CONFIG_PATH=$work/config.toml
printf 'package util\n\nfunc Helper() {}\n' > "$work/util.go"
printf 'func f() {\n\treturn \n}\n' > "$work/main.go"

# run_vim PROFILE OUTFILE [OPEN [SETUP]]: open util.go, then main.go with OPEN
# (default edit, where hidden keeps util.go loaded as extra context; vsplit keeps
# util.go shown in another window), run the SETUP Ex command, enter insert at the
# end of line 2, request a completion, record the ghost text, cycle once, accept,
# record the buffer.
run_vim() {
    local open=${3:-edit} setup=${4:-}
    vim -Nu NONE -i NONE -es --cmd "set rtp^=$plugin_root hidden" -c 'runtime plugin/ai_assistant.vim' \
        -c "let g:ai_assistant_bin='$aico' | let g:ai_assistant_complete_enable=1 | let g:ai_assistant_complete_socket='$work/s.sock' | let g:ai_assistant_complete_debounce_ms=10 | let g:ai_assistant_complete_profile='$1'" \
        -c "edit $work/util.go" -c "$open $work/main.go" -c "$setup" -c '2' \
        -c "call feedkeys(\"A\\<Cmd>call ai_assistant_complete#Trigger()\\<CR>\\<Cmd>sleep 1500m\\<CR>\\<Cmd>call writefile(['visible: ' . ai_assistant_complete#Visible(), 'props: ' . json_encode(prop_list(2))], '$2', 'a')\\<CR>\\<Cmd>call ai_assistant_complete#Next()\\<CR>\\<Cmd>call writefile(['after next: ' . json_encode(prop_list(2))], '$2', 'a')\\<CR>\\<Cmd>call ai_assistant_complete#Accept()\\<CR>\\<Cmd>call writefile(['lines: ' . json_encode(getline(1, '\$')), 'cursor: ' . json_encode(getcurpos()[1:2]), 'props after accept: ' . json_encode(prop_list(2)), 'messages: ' . trim(execute('messages'))], '$2', 'a')\\<CR>\\<Esc>\", 'x')" \
        -c 'qa!' >/dev/null 2>&1 || true
}

# run_vim_block OUTFILE: with profile one while typing and profile block for
# TriggerBlock, request a completion with Trigger and record the ghost text,
# then request a block, record the waiting mark and the ghost text, accept,
# record the buffer.
run_vim_block() {
    vim -Nu NONE -i NONE -es --cmd "set rtp^=$plugin_root hidden" -c 'runtime plugin/ai_assistant.vim' \
        -c "let g:ai_assistant_bin='$aico' | let g:ai_assistant_complete_enable=1 | let g:ai_assistant_complete_socket='$work/s.sock' | let g:ai_assistant_complete_debounce_ms=10 | let g:ai_assistant_complete_profile='one' | let g:ai_assistant_complete_block_profile='block'" \
        -c "edit $work/main.go" -c '2' \
        -c "call feedkeys(\"A\\<Cmd>call ai_assistant_complete#Trigger()\\<CR>\\<Cmd>sleep 1500m\\<CR>\\<Cmd>call writefile(['typing: ' . json_encode(prop_list(2))], '$1', 'a')\\<CR>\\<Cmd>call ai_assistant_complete#TriggerBlock()\\<CR>\\<Cmd>call writefile(['waiting: ' . json_encode(prop_list(2))], '$1', 'a')\\<CR>\\<Cmd>sleep 1500m\\<CR>\\<Cmd>call writefile(['block: ' . json_encode(prop_list(2)), 'status: ' . ai_assistant_complete#Status()], '$1', 'a')\\<CR>\\<Cmd>call ai_assistant_complete#Accept()\\<CR>\\<Cmd>call writefile(['lines: ' . json_encode(getline(1, '\$')), 'props after accept: ' . json_encode(prop_list(2)), 'messages: ' . trim(execute('messages'))], '$1', 'a')\\<CR>\\<Esc>\", 'x')" \
        -c 'qa!' >/dev/null 2>&1 || true
}

run_vim one "$work/one.txt"
expect "$work/one.txt" 'visible: v:true' 'one candidate: ghost text shown'
expect "$work/one.txt" '"text":"a + b"' 'one candidate: hint text'
expect "$work/one.txt" '"text":"[1/1] 12+30ms"' 'one candidate: info text with timings'
expect "$work/one.txt" 'lines: ["func f() {","\treturn a + b","}"]' 'one candidate: accepted into the buffer'
expect "$work/one.txt" 'cursor: [2,14]' 'one candidate: cursor after the inserted text'
expect "$work/one.txt" 'props after accept: []' 'one candidate: ghost removed after accept'

run_vim two "$work/two.txt"
run_vim three "$work/three.txt" vsplit
run_vim four "$work/four.txt" edit "new __Doc__ | setlocal buftype=nofile nobuflisted | call setline(1, 'shown doc') | wincmd p"
run_vim five "$work/five.txt" edit "new __Doc__ | setlocal buftype=nofile bufhidden=hide | call setline(1, 'hidden doc') | close"
expect "$work/two.txt" '"text":"[1/2] 12+30ms"' 'two candidates: info shows 1/2'
expect "$work/two.txt" 'after next: [{"col":9,"type_bufnr":0,"end":1,"type":"ai_assistant_complete_hint","text":"a - b"' 'two candidates: Next shows the second'
expect "$work/two.txt" '"text":"        // second line","start":1,"text_align":"below"' 'two candidates: second line rendered below with the tab expanded'
expect "$work/two.txt" 'lines: ["func f() {","\treturn a - b","\t// second line","}"]' 'two candidates: multi-line accept'
expect "$work/two.txt" 'cursor: [3,16]' 'two candidates: cursor at end of last inserted line'

expect "$work/requests.log" '"n_cmpl":1' 'request: n_cmpl 1 sent'
expect "$work/requests.log" '"n_cmpl":2' 'request: n_cmpl 2 sent'
expect "$work/requests.log" '"input_extra":[{"filename":"' 'request: other buffer sent as input_extra'
expect "$work/requests.log" 'func Helper() {}' 'request: other buffer content'
grep -F '"n_cmpl":2' "$work/requests.log" > "$work/two.req"
expect "$work/two.req" '"input_extra":[{"filename":"' 'request (extra_lines 1): other buffer still sent'
expect "$work/two.req" '"text":"func Helper() {}"}' 'request (extra_lines 1): only the line around the cursor (Ex mode leaves it on the last line)'
grep -F '"n_cmpl":3' "$work/requests.log" > "$work/three.req"
expect "$work/three.req" '"text":"func Helper() {}"}' 'request (buffer shown in another window): the line under its live cursor'
grep -F '"n_cmpl":4' "$work/requests.log" > "$work/four.req"
expect "$work/four.req" '"text":"shown doc"' 'request: unlisted scratch buffer shown in a window sent'
grep -F '"n_cmpl":5' "$work/requests.log" > "$work/five.req"
expect "$work/five.req" 'func Helper() {}' 'request (scratch buffer without a window): file buffer still sent'
if grep -qF 'hidden doc' "$work/five.req"; then
    fail 'request: scratch buffer without a window must not be sent'
fi

run_vim_block "$work/block.txt"
grep -aF 'typing: ' "$work/block.txt" > "$work/block.typing" || true
expect "$work/block.typing" '"text":"a + b"' 'block: Trigger still shows the one-line suggestion'
expect "$work/block.typing" '"text":"[1/1] 12+30ms"' 'block: Trigger uses the typing profile'
grep -aF 'waiting: ' "$work/block.txt" > "$work/block.waiting" || true
expect "$work/block.waiting" '"type":"ai_assistant_complete_wait"' 'block: waiting mark shown while the request runs'
if grep -qF 'ai_assistant_complete_hint' "$work/block.waiting"; then
    fail 'block: TriggerBlock must hide the previous suggestion'
fi
grep -aF 'block: ' "$work/block.txt" > "$work/block.shown" || true
expect "$work/block.shown" '"text":"func g() {","start":1,"text_align":"below"' 'block: multi-line suggestion shown'
if grep -qF 'ai_assistant_complete_wait' "$work/block.shown"; then
    fail 'block: waiting mark must be removed when the suggestion arrives'
fi
expect "$work/block.txt" ' block: ready profile: block' 'block: status reports the block connection'
expect "$work/block.txt" 'lines: ["func f() {","\treturn a + b","}","","func g() {","}"]' 'block: accepted into the buffer'
expect "$work/block.txt" 'props after accept: []' 'block: ghost removed after accept'
[ "$(grep -cF '"n_predict":512' "$work/requests.log")" = 1 ] || fail 'request: exactly one request with the block profile budget'
grep -F '"n_predict":512' "$work/requests.log" > "$work/block.req"
expect "$work/block.req" '"t_max_predict_ms":15000' 'request (block): time budget of the block profile'
expect "$work/block.req" '"prompt":"\treturn "' 'request (block): same cursor context'

expect "$work/requests.log" '"prompt":"\treturn "' 'request: current line before cursor as prompt'
expect "$work/requests.log" '"input_prefix":"func f() {\n"' 'request: lines above as input_prefix'
expect "$work/requests.log" '"input_suffix":"\n}"' 'request: rest as input_suffix'

# An aico without the serve command would send `serve` to the model as a prompt,
# so only --help may be run on it. The fake one is slow, to show that typing does
# not wait for the check. Replacing it and enabling again brings completion back.
cat > "$work/aico-noserve" <<SH
#!/usr/bin/env bash
echo "\$*" >> "$work/noserve.calls"
sleep 1
printf 'COMMANDS:\n   env      show environment information\n'
SH
chmod +x "$work/aico-noserve"
cat > "$work/noserve.vim" <<VIM
let g:ai_assistant_bin = '$work/aico-noserve'
let g:ai_assistant_complete_enable = 1
let g:ai_assistant_complete_profile = 'one'
func Log(s)
    call writefile([a:s], '$work/noserve.txt', 'a')
endfunc
func Request()
    let t = reltime()
    call ai_assistant_complete#Trigger()
    call Log('blocked: ' . (reltimefloat(reltime(t)) > 0.5 ? 'yes' : 'no'))
endfunc
func Replace()
    call Log('status: ' . ai_assistant_complete#Status())
    AssistantCompleteProfile
    call Log('messages: ' . execute('messages'))
    let g:ai_assistant_bin = '$aico'
    let g:ai_assistant_complete_socket = '$work/s.sock'
    AssistantCompleteEnable
endfunc
edit $work/main.go
2
call feedkeys("A\<Cmd>call Request()\<CR>\<Cmd>sleep 1500m\<CR>\<Cmd>call Log('messages after check: ' . execute('messages'))\<CR>\<Cmd>call Request()\<CR>\<Cmd>sleep 300m\<CR>\<Cmd>call Replace()\<CR>\<Cmd>call ai_assistant_complete#Trigger()\<CR>\<Cmd>sleep 1500m\<CR>\<Cmd>call Log('visible: ' . ai_assistant_complete#Visible())\<CR>\<Esc>", 'x')
qa!
VIM
vim -Nu NONE -i NONE -es --cmd "set rtp^=$plugin_root hidden" -c 'runtime plugin/ai_assistant.vim' \
    -S "$work/noserve.vim" >/dev/null 2>&1 || true
[ "$(cat "$work/noserve.calls")" = '--help' ] || { cat "$work/noserve.calls"; fail 'no serve: only one --help may be run'; }
if grep -qF 'blocked: yes' "$work/noserve.txt"; then
    fail 'no serve: a request must not block'
fi
expect "$work/noserve.txt" 'blocked: no' 'no serve: requests were made'
sed '/^status: /,$d' "$work/noserve.txt" > "$work/noserve.typing"
[ "$(grep -oF 'has no serve command' "$work/noserve.typing" | wc -l)" -eq 1 ] || { cat "$work/noserve.txt"; fail 'no serve: reported once while typing'; }
expect "$work/noserve.txt" 'status: state: unavailable' 'no serve: status'
expect "$work/noserve.txt" 'visible: v:true' 'no serve: completion works after replacing aico'

echo "PASS: inline completion end-to-end"
