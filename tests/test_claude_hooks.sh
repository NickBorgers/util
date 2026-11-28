#!/bin/bash
# Tests for lib/claude-hooks.sh and claude-hooks/session-retro.
#
# Runs against a throwaway HOME with stubbed `claude` and `gh`, so nothing
# touches the real ~/.claude, calls a model, or opens a real issue.
#
# Run: ./tests/test_claude_hooks.sh   (or: make test)

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
HOOK="$REPO_DIR/claude-hooks/session-retro/session-retro.sh"

PASS=0
FAIL=0
SANDBOX=""

ok() { PASS=$((PASS + 1)); echo "  ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" = "1" ]; then ok "$1"; else no "$1"; fi; }
contains() { grep -qF -- "$2" <<<"$1" && echo 1 || echo 0; }
lacks() { grep -qF -- "$2" <<<"$1" && echo 0 || echo 1; }
eq() { [ "$1" = "$2" ] && echo 1 || echo 0; }

teardown() {
    [ -n "$SANDBOX" ] && rm -rf "$SANDBOX"
    SANDBOX=""
}
trap teardown EXIT

# --- installer ----------------------------------------------------------------

setup_install() {
    SANDBOX="$(mktemp -d)"
    export HOME="$SANDBOX/home"
    mkdir -p "$HOME"
}

install_run() {
    (
        unset CLAUDE_CONFIG_DIR
        source "$REPO_DIR/lib/claude-hooks.sh"
        configure_session_retro_hook "$@"
    ) 2>&1
}

retro_cmds() { jq -r '[.hooks.SessionEnd[]?.hooks[]?.command | select(contains("session-retro.sh"))] | join("\n")' "$HOME/.claude/settings.json"; }

echo "== installer: a fresh install adds the SessionEnd hook =="
setup_install
OUT="$(install_run /repo/claude-hooks/session-retro/session-retro.sh)"
check "hook command points at the repo script" "$(eq "$(retro_cmds)" 'bash /repo/claude-hooks/session-retro/session-retro.sh')"
check "says so" "$(contains "$OUT" "SessionEnd hook configured")"
teardown

echo "== installer: re-running is a no-op =="
setup_install
install_run /repo/claude-hooks/session-retro/session-retro.sh >/dev/null
OUT="$(install_run /repo/claude-hooks/session-retro/session-retro.sh)"
check "one entry only" "$(eq "$(retro_cmds | wc -l | tr -d ' ')" 1)"
check "reports already configured" "$(contains "$OUT" "already configured")"
teardown

echo "== installer: a moved repo replaces the old path =="
setup_install
mkdir -p "$HOME/.claude"
# The quoted form is what the first version of this installer wrote.
echo '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash \"/old/claude-hooks/session-retro/session-retro.sh\""}]}]}}' >"$HOME/.claude/settings.json"
install_run /new/claude-hooks/session-retro/session-retro.sh >/dev/null
check "only the new path remains" "$(eq "$(retro_cmds)" 'bash /new/claude-hooks/session-retro/session-retro.sh')"
teardown

echo "== installer: a user's matcher and timeout survive a re-run and a move =="
setup_install
mkdir -p "$HOME/.claude"
echo '{"hooks":{"SessionEnd":[{"matcher":"clear","hooks":[{"type":"command","command":"bash /old/claude-hooks/session-retro/session-retro.sh","timeout":30}]}]}}' >"$HOME/.claude/settings.json"
install_run /new/claude-hooks/session-retro/session-retro.sh >/dev/null
S="$HOME/.claude/settings.json"
check "still one group" "$(eq "$(jq '.hooks.SessionEnd | length' "$S")" 1)"
check "matcher kept" "$(eq "$(jq -r '.hooks.SessionEnd[0].matcher' "$S")" clear)"
check "timeout kept" "$(eq "$(jq -r '.hooks.SessionEnd[0].hooks[0].timeout' "$S")" 30)"
check "command moved" "$(eq "$(retro_cmds)" 'bash /new/claude-hooks/session-retro/session-retro.sh')"
teardown

echo "== installer: odd characters in the path stay literal =="
setup_install
install_run '/a b/$HOME`x`/claude-hooks/session-retro/session-retro.sh' >/dev/null
CMD="$(retro_cmds)"
check "escaped command parses back to the exact path" "$(eq "$(eval "set -- $CMD"; echo "$2")" '/a b/$HOME`x`/claude-hooks/session-retro/session-retro.sh')"
UTIL_SESSION_RETRO=0 install_run '/a b/$HOME`x`/claude-hooks/session-retro/session-retro.sh' >/dev/null
check "and is recognized for removal" "$(eq "$(jq -r 'has("hooks")' "$HOME/.claude/settings.json")" false)"
teardown

echo "== installer: other settings and hooks survive =="
setup_install
mkdir -p "$HOME/.claude"
cat >"$HOME/.claude/settings.json" <<'JSON'
{"outputStyle": "PlainTech",
 "hooks": {"SessionEnd": [{"hooks": [{"type": "command", "command": "mine.sh"},
                                       {"type": "command", "command": "my-wrapper.sh /x/session-retro.sh"}]}],
           "Stop": [{"hooks": [{"type": "command", "command": "stop.sh"}]}]}}
JSON
install_run /repo/claude-hooks/session-retro/session-retro.sh >/dev/null
S="$HOME/.claude/settings.json"
check "outputStyle kept" "$(eq "$(jq -r .outputStyle "$S")" PlainTech)"
check "user's SessionEnd hook kept" "$(eq "$(jq -r '[.hooks.SessionEnd[].hooks[].command] | index("mine.sh") != null' "$S")" true)"
check "Stop hook kept" "$(eq "$(jq -r '.hooks.Stop[0].hooks[0].command' "$S")" stop.sh)"
check "a user hook that mentions session-retro.sh is kept" "$(eq "$(jq -r '[.hooks.SessionEnd[].hooks[].command] | index("my-wrapper.sh /x/session-retro.sh") != null' "$S")" true)"
check "retro hook added" "$(eq "$(jq -r '[.hooks.SessionEnd[].hooks[].command] | index("bash /repo/claude-hooks/session-retro/session-retro.sh") != null' "$S")" true)"
teardown

echo "== installer: UTIL_SESSION_RETRO=0 removes it and tidies up =="
setup_install
install_run /repo/claude-hooks/session-retro/session-retro.sh >/dev/null
OUT="$(UTIL_SESSION_RETRO=0 install_run /repo/claude-hooks/session-retro/session-retro.sh)"
check "no hooks key left" "$(eq "$(jq -r 'has("hooks")' "$HOME/.claude/settings.json")" false)"
check "says so" "$(contains "$OUT" "Removed the session-retro hook")"
teardown

echo "== installer: a path with a double quote is re-recognized =="
setup_install
Q='/a"b/claude-hooks/session-retro/session-retro.sh'
install_run "$Q" >/dev/null
OUT="$(install_run "$Q")"
check "re-run is a no-op" "$(contains "$OUT" "already configured")"
UTIL_SESSION_RETRO=0 install_run "$Q" >/dev/null
check "opt-out removes it" "$(eq "$(jq -r 'has("hooks")' "$HOME/.claude/settings.json")" false)"
teardown

echo "== installer: an empty settings.json gets the hook =="
setup_install
mkdir -p "$HOME/.claude"
printf '  \n' >"$HOME/.claude/settings.json"
install_run /repo/claude-hooks/session-retro/session-retro.sh >/dev/null
check "hook added" "$(eq "$(retro_cmds)" 'bash /repo/claude-hooks/session-retro/session-retro.sh')"
teardown

echo "== installer: invalid settings.json is left alone =="
setup_install
mkdir -p "$HOME/.claude"
echo '{not json' >"$HOME/.claude/settings.json"
OUT="$(install_run /repo/session-retro.sh)"
check "warns" "$(contains "$OUT" "WARNING")"
check "file unchanged" "$(eq "$(cat "$HOME/.claude/settings.json")" '{not json')"
teardown

# --- session-retro: pure helpers ---------------------------------------------

lib() { ( source "$HOOK"; "$@" ) 2>&1; }

echo "== filter: generic text passes =="
SANDBOX="$(mktemp -d)"
: >"$SANDBOX/terms"
check "plain idea" "$(lib sr_text_is_clean "Run the review skill after tests pass. Add a hook to settings.json and update SKILL.md." "$SANDBOX/terms" >/dev/null && echo 1 || echo 0)"
for bad in \
    "email address|Mail jane.doe@example.org about it" \
    "URL|See https://example.test/x" \
    "domain name|The acme.io service" \
    "IP address|Host 10.1.2.3 was down" \
    "file path|Open /Users/someone/thing" \
    "file path|Open ~/notes" \
    "file name|Edit billing_service.py first" \
    "token-like string|key abcdefghijklmnopqrstuvwxyz0123456789" \
    "hex string|commit 0123456789abcdef01" \
    "code block|\`\`\`sh" \
    "@mention|ping @someone"; do
    reason="${bad%%|*}"
    text="${bad#*|}"
    got="$(lib sr_text_is_clean "$text" "$SANDBOX/terms")"
    check "rejects $reason: $text" "$(eq "$got" "$reason")"
done
echo "Zephyrcorp" >"$SANDBOX/terms"
check "rejects a local name, any case" "$(eq "$(lib sr_text_is_clean "work on ZEPHYRCORP stuff" "$SANDBOX/terms")" "local name")"
teardown

echo "== local terms: user, project folder and remote, not generic parts =="
SANDBOX="$(mktemp -d)"
mkdir -p "$SANDBOX/code/zephyr-billing"
git -C "$SANDBOX/code/zephyr-billing" init -q
git -C "$SANDBOX/code/zephyr-billing" remote add origin git@github.com:someorg/zephyr-billing.git
USER=alice lib sr_local_terms "$SANDBOX/code/zephyr-billing" "$SANDBOX/terms" >/dev/null
T="$(cat "$SANDBOX/terms")"
check "has the user" "$(contains "$T" alice)"
check "has the project folder" "$(contains "$T" zephyr-billing)"
check "has the remote owner" "$(contains "$T" someorg)"
check "skips generic 'code'" "$(eq "$(grep -cx code <<<"$T")" 0)"
teardown

echo "== digest: keeps text, tool names, errors; drops reminders and thinking =="
SANDBOX="$(mktemp -d)"
cat >"$SANDBOX/t.jsonl" <<'JSONL'
{"type":"user","message":{"content":"please fix it <system-reminder>secret context</system-reminder>"}}
{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"private thoughts"},{"type":"text","text":"On it."},{"type":"tool_use","name":"Bash","input":{"command":"rm -rf /x","description":"Remove build output"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"permission denied"}]}}
{"type":"user","message":{"content":[{"type":"tool_result","is_error":false,"content":"big file body"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"codex-review"}}]}}
{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"sidechain"}]}}
{"type":"system","content":"x"}
JSONL
D="$(lib sr_digest "$SANDBOX/t.jsonl")"
check "user text" "$(contains "$D" "USER: please fix it")"
check "reminder dropped" "$(lacks "$D" "secret context")"
check "thinking dropped" "$(lacks "$D" "private thoughts")"
check "bash shown by description" "$(contains "$D" "TOOL_CALL Bash (Remove build output)")"
check "bash command text dropped" "$(lacks "$D" "rm -rf")"
check "error kept" "$(contains "$D" "TOOL_ERROR: permission denied")"
check "successful output dropped" "$(lacks "$D" "big file body")"
check "skill name kept" "$(contains "$D" "TOOL_CALL Skill codex-review")"
check "sidechain dropped" "$(lacks "$D" "sidechain")"
teardown

echo "== trim: long digests keep both ends =="
T="$(printf 'A%.0s' $(seq 1 50))$(printf 'B%.0s' $(seq 1 50))"
R="$(printf '%s' "$T" | lib sr_trim 30)"
check "starts with the head" "$(eq "${R:0:10}" AAAAAAAAAA)"
check "ends with the tail" "$(eq "${R: -10}" BBBBBBBBBB)"
check "marks the cut" "$(contains "$R" "middle of session omitted")"

# --- session-retro: worker, with stubbed claude and gh -------------------------

# Stub claude answers by which prompt it gets. Its replies come from files in
# $SANDBOX/replies, so each test sets the model's answers.
setup_worker() {
    SANDBOX="$(mktemp -d)"
    export HOME="$SANDBOX/home"
    mkdir -p "$HOME" "$SANDBOX/bin" "$SANDBOX/replies"
    cat >"$SANDBOX/bin/claude" <<'STUB'
#!/bin/bash
prompt="$(cat)"
dir="$(dirname "$0")/../replies"
echo "claude CHILD=${SESSION_RETRO_CHILD:-} PWD=$PWD $*" >>"$(dirname "$0")/../calls.log"
case "$prompt" in
    "A privacy check rejected"*) f=rewrite; printf '%s' "$prompt" >"$dir/.rewrite_prompt" ;;
    "You are a privacy gate"*) n=$(cat "$dir/.privacy_n" 2>/dev/null || echo 0); n=$((n+1)); echo $n >"$dir/.privacy_n"; f=privacy$n; [ -f "$dir/$f" ] || f=privacy ;;
    *) f=idea ;;
esac
[ -f "$dir/$f" ] || exit 1
jq -c '{structured_output: .}' "$dir/$f"
STUB
    cat >"$SANDBOX/bin/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >>"$(dirname "$0")/../calls.log"
case "$1 $2" in
    "issue list") cat "$(dirname "$0")/../replies/issues" 2>/dev/null ;;
    "issue create") echo "https://github.com/o/r/issues/99" ;;
esac
exit 0
STUB
    chmod +x "$SANDBOX/bin/claude" "$SANDBOX/bin/gh"
    # A transcript long enough to pass the size check.
    {
        for _ in 1 2 3; do echo '{"type":"user","message":{"content":"do the next step"}}'; done
        for _ in $(seq 1 12); do echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{}}]}}'; done
    } >"$SANDBOX/t.jsonl"
    GOOD_IDEA='{"found":true,"duplicate_of":0,"confidence":"medium","category":"new-hook","title":"Run tests before the review skill","observation":"The review ran before tests passed.","proposal":"Add a hook that runs tests first.","rationale":"Reviews then focus on design."}'
    echo "$GOOD_IDEA" >"$SANDBOX/replies/idea"
    echo '{"safe":true,"reason":"generic"}' >"$SANDBOX/replies/privacy"
}

worker() {
    local payload
    mkdir -p "$SANDBOX/state"
    payload="$(mktemp "$SANDBOX/state/pending.XXXXXX")"
    jq -n --arg t "${TRANSCRIPT:-$SANDBOX/t.jsonl}" --arg c "${CWD:-$SANDBOX}" \
        '{session_id:"s1", transcript_path:$t, cwd:$c}' >"$payload"
    (
        export PATH="$SANDBOX/bin:$PATH" SESSION_RETRO_STATE_DIR="$SANDBOX/state"
        unset SESSION_RETRO_CHILD SESSION_RETRO_DISABLE
        cd "$SANDBOX" || exit  # a hook runs in the session folder
        bash "$HOOK" --worker "$payload"
    ) 2>&1
}
calls() { cat "$SANDBOX/calls.log" 2>/dev/null; }
log() { cat "$SANDBOX/state/session-retro.log" 2>/dev/null; }

echo "== worker: a clean idea becomes an issue =="
setup_worker
worker >/dev/null
check "issue created with label" "$(contains "$(calls)" "gh issue create -R NickBorgers/util --title Run tests before the review skill")"
check "label applied" "$(contains "$(calls)" "--label session-retro")"
check "Haiku runs with no hooks, no tools, unsaved" "$(contains "$(calls)" '--model haiku --settings {"disableAllHooks": true} --tools  --strict-mcp-config --no-session-persistence')"
check "Haiku runs outside the session folder" "$(lacks "$(calls)" "PWD=$SANDBOX ")"
check "Haiku runs are marked as children" "$(contains "$(calls)" "claude CHILD=1")"
check "logged" "$(contains "$(log)" "s1 filed: https://github.com/o/r/issues/99")"
check "counted against the cap" "$(eq "$(wc -l <"$SANDBOX/state/filed" | tr -d ' ')" 1)"
check "payload deleted" "$(eq "$(find "$SANDBOX/state" -name "pending.*" | wc -l | tr -d " ")" 0)"
check "lock released" "$( [ -d "$SANDBOX/state/lock" ] && echo 0 || echo 1)"
teardown

echo "== worker: no opportunity files nothing =="
setup_worker
echo '{"found":false,"duplicate_of":0,"confidence":"low","category":"other","title":"","observation":"","proposal":"","rationale":""}' >"$SANDBOX/replies/idea"
worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
check "no privacy run" "$(eq "$(grep -c 'claude ' <<<"$(calls)")" 1)"
teardown

echo "== worker: low confidence files nothing =="
setup_worker
jq '.confidence="low"' <<<"$GOOD_IDEA" >"$SANDBOX/replies/idea"
worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
teardown

echo "== worker: short sessions are skipped before any model call =="
setup_worker
head -2 "$SANDBOX/t.jsonl" >"$SANDBOX/short.jsonl"
TRANSCRIPT="$SANDBOX/short.jsonl" worker >/dev/null
check "no claude call" "$(lacks "$(calls)" "claude ")"
check "logged" "$(contains "$(log)" "short session")"
teardown

echo "== worker: the filter blocks a leak even if the privacy model says safe =="
setup_worker
jq '.observation="It failed on /Users/alice/secret-project."' <<<"$GOOD_IDEA" >"$SANDBOX/replies/idea"
echo '{"salvageable":true,"title":"t","observation":"see https://leak.test","proposal":"p","rationale":"r"}' >"$SANDBOX/replies/rewrite"
worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
check "both drafts rejected by the filter" "$(eq "$(grep -c 'rejected: filter found' <<<"$(log)")" 2)"
teardown

echo "== worker: a privacy rejection gets one rewrite, then files =="
setup_worker
echo '{"safe":false,"reason":"mentions SECRETWORD"}' >"$SANDBOX/replies/privacy1"
echo '{"safe":true,"reason":"ok"}' >"$SANDBOX/replies/privacy2"
echo '{"salvageable":true,"title":"Generic title","observation":"o","proposal":"p","rationale":"r"}' >"$SANDBOX/replies/rewrite"
worker >/dev/null
check "rewritten title filed" "$(contains "$(calls)" "--title Generic title")"
check "category survives the rewrite" "$(contains "$(calls)" "Category: new-hook")"
check "the privacy model's reason is not logged" "$(lacks "$(log)" "SECRETWORD")"
check "the rewrite got the reason" "$(contains "$(cat "$SANDBOX/replies/.rewrite_prompt")" "SECRETWORD")"
teardown

echo "== worker: two privacy rejections file nothing =="
setup_worker
echo '{"safe":false,"reason":"too specific"}' >"$SANDBOX/replies/privacy"
echo '{"salvageable":true,"title":"t","observation":"o","proposal":"p","rationale":"r"}' >"$SANDBOX/replies/rewrite"
worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
check "logged" "$(contains "$(log)" "no draft passed")"
teardown

echo "== worker: an unsalvageable draft files nothing =="
setup_worker
echo '{"safe":false,"reason":"too specific"}' >"$SANDBOX/replies/privacy"
echo '{"salvageable":false,"title":"","observation":"","proposal":"","rationale":""}' >"$SANDBOX/replies/rewrite"
worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
teardown

echo "== worker: a repeat gets a fixed comment, not a new issue =="
setup_worker
echo '#7: Run tests before the review skill' >"$SANDBOX/replies/issues"
jq '.duplicate_of=7' <<<"$GOOD_IDEA" >"$SANDBOX/replies/idea"
worker >/dev/null
check "commented on #7" "$(contains "$(calls)" "gh issue comment 7 -R NickBorgers/util --body Seen again in another session")"
check "no issue" "$(lacks "$(calls)" "issue create")"
teardown

echo "== worker: a duplicate number that is not an open retro issue is ignored =="
setup_worker
jq '.duplicate_of=12345' <<<"$GOOD_IDEA" >"$SANDBOX/replies/idea"
worker >/dev/null
check "no comment" "$(lacks "$(calls)" "issue comment")"
check "files a new issue" "$(contains "$(calls)" "issue create")"
teardown

echo "== worker: the daily cap stops filing =="
setup_worker
mkdir -p "$SANDBOX/state"
date +%s >"$SANDBOX/state/filed"
date +%s >>"$SANDBOX/state/filed"
worker >/dev/null
check "no claude call" "$(lacks "$(calls)" "claude ")"
check "logged" "$(contains "$(log)" "daily cap")"
teardown

echo "== worker: dry run saves the draft instead =="
setup_worker
SESSION_RETRO_DRY_RUN=1 worker >/dev/null
check "no issue" "$(lacks "$(calls)" "issue create")"
check "draft saved" "$(eq "$(ls "$SANDBOX/state/dry-run" | wc -l | tr -d ' ')" 1)"
teardown

echo "== worker: a held lock means skip =="
setup_worker
mkdir -p "$SANDBOX/state/lock"
worker >/dev/null
check "no claude call" "$(lacks "$(calls)" "claude ")"
check "lock left for its owner" "$( [ -d "$SANDBOX/state/lock" ] && echo 1 || echo 0)"
teardown

# --- session-retro: hook entry -------------------------------------------------

echo "== hook: Haiku child sessions and opt-out start nothing =="
setup_worker
for env in SESSION_RETRO_CHILD=1 SESSION_RETRO_DISABLE=1; do
    echo '{}' | env "$env" SESSION_RETRO_STATE_DIR="$SANDBOX/state" bash "$HOOK"
    check "$env: no payload written" "$( [ -d "$SANDBOX/state" ] && echo 0 || echo 1)"
done
teardown

echo "== hook: returns at once and the worker finishes in the background =="
setup_worker
# A slow claude proves the hook does not wait for the worker.
mv "$SANDBOX/bin/claude" "$SANDBOX/bin/claude-real"
printf '#!/bin/bash\nsleep 2\nexec "%s" "$@"\n' "$SANDBOX/bin/claude-real" >"$SANDBOX/bin/claude"
chmod +x "$SANDBOX/bin/claude"
start=$(date +%s)
jq -n --arg t "$SANDBOX/t.jsonl" '{session_id:"bg", transcript_path:$t, cwd:"/"}' |
    PATH="$SANDBOX/bin:$PATH" SESSION_RETRO_STATE_DIR="$SANDBOX/state" bash "$HOOK"
check "hook returned in under 2s" "$( [ $(( $(date +%s) - start )) -lt 2 ] && echo 1 || echo 0)"
for _ in $(seq 1 30); do
    grep -q "bg filed" "$SANDBOX/state/session-retro.log" 2>/dev/null && break
    sleep 0.5
done
check "worker filed in the background" "$(contains "$(log)" "bg filed")"
teardown

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
