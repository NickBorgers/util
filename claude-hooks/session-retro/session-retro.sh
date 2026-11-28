#!/bin/bash
# session-retro: a Claude Code SessionEnd hook.
#
# When a session ends, this asks Haiku whether the session shows one way to
# improve the agentic tooling this repo maintains (skills, hooks, agents,
# output styles, installers). If it does, it opens a GitHub issue on the util
# repo with the idea and why it would help.
#
# The util repo is PUBLIC, so the issue text must hold only a generic idea.
# Four gates stand between the transcript and a published issue:
#   1. The analysis prompt forbids any session detail and caps field lengths.
#   2. A deterministic filter rejects text with paths, URLs, emails, IPs,
#      tokens, code blocks, @mentions, or local names (user, host, project).
#   3. A second Haiku run, given the draft and the session, rejects anything
#      that hints at what the session was about. Any doubt means reject.
#   4. A daily cap limits how many issues can be filed.
#
# The hook returns at once. The work runs in a detached background process,
# so it never delays the end of a session and survives the terminal closing.
#
# See README.md beside this file for settings and how to test it.
#
# Written for bash 3.2 so it works with the /bin/bash that ships on macOS.

set -uo pipefail

SR_SELF="${BASH_SOURCE[0]}"
SR_DIR="$(cd "$(dirname "$SR_SELF")" && pwd)"
SR_REPO_DIR="$(cd "$SR_DIR/../.." && pwd)"

SR_REPO="${SESSION_RETRO_REPO:-NickBorgers/util}"
SR_MODEL="${SESSION_RETRO_MODEL:-haiku}"
SR_LABEL="${SESSION_RETRO_LABEL:-session-retro}"
SR_MAX_PER_DAY="${SESSION_RETRO_MAX_PER_DAY:-2}"
SR_MIN_TOOL_CALLS="${SESSION_RETRO_MIN_TOOL_CALLS:-10}"
SR_MIN_PROMPTS="${SESSION_RETRO_MIN_PROMPTS:-2}"
SR_DIGEST_MAX="${SESSION_RETRO_DIGEST_MAX_CHARS:-120000}"
SR_STATE="${SESSION_RETRO_STATE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/session-retro}"
SR_LOG="$SR_STATE/session-retro.log"

sr_log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$SR_LOG"; }

# --- hook entry -------------------------------------------------------------

# Reads the hook input from stdin, hands it to a detached worker, and returns.
sr_hook() {
    local payload

    # The Haiku runs below are Claude sessions too, and they end. This stops
    # them from starting a retro of their own.
    [ -n "${SESSION_RETRO_CHILD:-}" ] && return 0
    [ "${SESSION_RETRO_DISABLE:-0}" = 1 ] && return 0

    mkdir -p "$SR_STATE" && chmod 700 "$SR_STATE" 2>/dev/null
    payload="$(mktemp "$SR_STATE/pending.XXXXXX")" || return 0
    cat >"$payload"

    # Own session and process group, so neither the closing terminal (SIGHUP)
    # nor Claude Code cleaning up its process group can stop the worker.
    if command -v setsid >/dev/null 2>&1; then
        setsid nohup bash "$SR_SELF" --worker "$payload" </dev/null >>"$SR_LOG" 2>&1 &
    else
        set -m
        nohup bash "$SR_SELF" --worker "$payload" </dev/null >>"$SR_LOG" 2>&1 &
        set +m
    fi
    return 0
}

# --- transcript digest ------------------------------------------------------

# Prints a condensed view of transcript $1: user and assistant text, the name
# of each tool call, and the start of each failed tool result. Thinking,
# successful tool output and file contents are left out.
sr_digest() {
    jq -r '
      def clip($n): if length > $n then .[0:$n] + "..." else . end;
      def clean: gsub("<system-reminder>[\\s\\S]*?</system-reminder>"; "") | gsub("\\s+"; " ");
      def text_of: if type == "string" then . else (map(.text? // "") | join(" ")) end;
      select((.type == "user" or .type == "assistant") and (.isSidechain != true))
      | (.type | ascii_upcase) as $who
      | .message.content
      | if type == "string" then
          (clean | select(length > 0) | "\($who): \(clip(600))")
        else .[] |
          if .type == "text" then
            (.text | clean | select(length > 0) | "\($who): \(clip(600))")
          elif .type == "tool_use" then
            "TOOL_CALL \(.name)" + (
              if .name == "Skill" then " " + (.input.skill // "")
              elif .name == "Agent" or .name == "Task" then " " + (.input.subagent_type // "general")
              elif .name == "Bash" then " (" + ((.input.description // "") | clip(100)) + ")"
              else "" end)
          elif .type == "tool_result" and .is_error == true then
            "TOOL_ERROR: " + (.content | text_of | clean | clip(300))
          else empty end
        end
    ' "$1" 2>/dev/null
}

# Keeps the start and the end of a digest that is longer than $1 characters.
# The end matters more: that is where corrections and failures pile up.
sr_trim() {
    local max="$1" text head_n tail_n
    text="$(cat)"
    if [ "${#text}" -le "$max" ]; then
        printf '%s\n' "$text"
        return
    fi
    head_n=$((max / 3))
    tail_n=$((max - head_n))
    printf '%s\n[... middle of session omitted ...]\n%s\n' \
        "${text:0:$head_n}" "${text:$((${#text} - tail_n))}"
}

# --- tooling inventory ------------------------------------------------------

# Lists the tooling this repo maintains, by name only. Only the repo's own
# tooling is listed, never the user's other skills or plugins: anything named
# here may appear in a public issue.
sr_inventory() {
    local f name desc
    for f in "$SR_REPO_DIR"/claude-skills/*/SKILL.md; do
        [ -f "$f" ] || continue
        name="$(basename "$(dirname "$f")")"
        desc="$(sed -n 's/^description: *//p' "$f" | head -1)"
        echo "- skill $name: $desc"
    done
    for f in "$SR_REPO_DIR"/claude-hooks/*/; do
        [ -d "$f" ] || continue
        echo "- hook $(basename "$f")"
    done
    for f in "$SR_REPO_DIR"/.claude/agents/*.md; do
        [ -f "$f" ] || continue
        echo "- subagent $(basename "$f" .md)"
    done
    for f in "$SR_REPO_DIR"/claude-output-styles/*.md; do
        [ -f "$f" ] || continue
        echo "- output style $(basename "$f" .md)"
    done
    echo "- plugins the installers add: caveman, playground"
    echo "- installers: mac_install.sh, linux_install.sh (they set up the tooling above)"
    echo "- devcontainer helpers in the shell profile (dcs, dcr)"
}

# --- privacy filter ---------------------------------------------------------

# Writes the local words that must never appear in an issue to file $2, one
# per line: user name, host name, git identity, and the parts of the session's
# working folder $1 and its git remote that name a project.
sr_local_terms() {
    local cwd="$1" out="$2" part remote
    {
        echo "${USER:-}"
        id -un 2>/dev/null
        hostname -s 2>/dev/null
        hostname 2>/dev/null
        git config --global user.name 2>/dev/null
        git config --global user.email 2>/dev/null
        echo "${SR_REPO%%/*}"
        if [ -n "$cwd" ]; then
            echo "$cwd" | tr '/' '\n'
            remote="$(git -C "$cwd" remote get-url origin 2>/dev/null || true)"
            [ -n "$remote" ] && echo "$remote" | tr '/:.' '\n'
        fi
    } | while IFS= read -r part; do
        # Short and generic path parts would reject every issue.
        [ "${#part}" -ge 3 ] || continue
        case "$(echo "$part" | tr '[:upper:]' '[:lower:]')" in
            users | home | root | code | src | source | repos | projects | workspace \
                | workspaces | private | tmp | var | opt | util | git | github | com | www \
                | dev | work | documents | desktop | ssh | https | http | git@github) continue ;;
        esac
        echo "$part"
    done | sort -u >"$out"
}

# Succeeds if text $1 is free of anything that looks like a session detail.
# Prints the reason to stdout when it fails. Terms come from file $2.
sr_text_is_clean() {
    local text="$1" terms="$2"
    local -a checks=(
        'email address|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
        'URL|[A-Za-z][A-Za-z0-9+.-]*://'
        'domain name|(^|[^A-Za-z0-9_-])[A-Za-z0-9-]+\.(com|org|net|io|dev|app|ai|co|gov|edu|internal|local|lan)([^A-Za-z0-9]|$)'
        'IP address|(^|[^0-9.])[0-9]{1,3}(\.[0-9]{1,3}){3}([^0-9.]|$)'
        'file path|(/Users/|/home/|/root/|/var/|/etc/|/opt/|/tmp/|/private/|~/|[A-Za-z]:\\)'
        'file name|[A-Za-z0-9_-]+\.(py|js|ts|tsx|jsx|go|rs|rb|java|kt|swift|c|h|cpp|cs|php|sql|yaml|yml|toml|ini|env|json|lock|tf|csv|xlsx|pdf|log)([^A-Za-z0-9]|$)'
        'token-like string|[A-Za-z0-9_+/=-]{32,}'
        'hex string|[0-9a-fA-F]{16,}'
        'code block|```'
        '@mention|(^|[^A-Za-z0-9_])@[A-Za-z0-9][A-Za-z0-9-]*'
    )
    local entry
    # Claude Code's own config files may be named; a proposal often needs to.
    text="$(printf '%s' "$text" | sed -E 's/(SKILL|CLAUDE|AGENTS)\.md|settings(\.local)?\.json|\.mcp\.json|config\.toml|keybindings\.json//g')"
    for entry in "${checks[@]}"; do
        if printf '%s' "$text" | grep -Eq -- "${entry#*|}"; then
            echo "${entry%%|*}"
            return 1
        fi
    done
    if [ -s "$terms" ] && printf '%s' "$text" | grep -qiwF -f "$terms"; then
        echo "local name"
        return 1
    fi
    return 0
}

# --- Haiku ------------------------------------------------------------------

# Runs Haiku on the prompt in stdin with JSON schema $1 and prints the
# structured output. No saved session, a hard spending cap, and no tools:
# --tools "" removes the built-in ones, --strict-mcp-config every MCP server
# (user, project, plugin and claude.ai connectors).
#
# No hooks either: the prompt holds the digest, and any UserPromptSubmit or
# SessionEnd hook from the user, a plugin or a project would receive it.
# disableAllHooks turns them all off. The run starts in an empty folder, so
# the session project's own settings and CLAUDE.md do not load.
sr_haiku() {
    local schema="$1" out
    out="$(cd "${work:-/}" && SESSION_RETRO_CHILD=1 claude -p \
        --model "$SR_MODEL" \
        --settings '{"disableAllHooks": true}' \
        --tools "" \
        --strict-mcp-config \
        --no-session-persistence \
        --max-budget-usd 0.50 \
        --output-format json \
        --json-schema "$schema" 2>/dev/null)" || return 1
    printf '%s' "$out" | jq -ec '.structured_output // empty' 2>/dev/null
}

SR_IDEA_SCHEMA='{
  "type": "object",
  "properties": {
    "found": {"type": "boolean"},
    "duplicate_of": {"type": "integer", "description": "Open issue number this repeats, or 0"},
    "confidence": {"type": "string", "enum": ["low", "medium", "high"]},
    "category": {"type": "string", "enum": ["skill-change", "new-skill", "hook-change", "new-hook", "subagent", "output-style", "installer", "other"]},
    "title": {"type": "string", "maxLength": 90},
    "observation": {"type": "string", "maxLength": 600},
    "proposal": {"type": "string", "maxLength": 1200},
    "rationale": {"type": "string", "maxLength": 800}
  },
  "required": ["found", "duplicate_of", "confidence", "category", "title", "observation", "proposal", "rationale"]
}'

SR_PRIVACY_SCHEMA='{
  "type": "object",
  "properties": {
    "safe": {"type": "boolean"},
    "reason": {"type": "string", "maxLength": 300}
  },
  "required": ["safe", "reason"]
}'

SR_REWRITE_SCHEMA='{
  "type": "object",
  "properties": {
    "salvageable": {"type": "boolean"},
    "title": {"type": "string", "maxLength": 90},
    "observation": {"type": "string", "maxLength": 600},
    "proposal": {"type": "string", "maxLength": 1200},
    "rationale": {"type": "string", "maxLength": 800}
  },
  "required": ["salvageable", "title", "observation", "proposal", "rationale"]
}'

# Prints the issue body for idea JSON $1.
sr_body() {
    printf '%s' "$1" | jq -r '"## Observation\n\n\(.observation)\n\n## Proposal\n\n\(.proposal)\n\n## Why\n\n\(.rationale)"'
}

# Succeeds if draft title $1 and body $2 pass both privacy gates. On failure,
# prints the reason. Reads the digest, inventory and terms from folder $3.
sr_gate() {
    local title="$1" body="$2" work="$3" why verdict

    # Gate 2: deterministic filter.
    if ! why="$(sr_text_is_clean "$title"$'\n'"$body" "$work/terms")"; then
        echo "filter found a $why"
        return 1
    fi

    # Gate 3: a second model reads the draft beside the session.
    verdict="$({
        cat "$SR_DIR/privacy-prompt.md"
        printf '\n## Tooling names allowed in the draft\n\n'
        cat "$work/inventory"
        printf '\n## Draft issue\n\n<draft>\nTitle: %s\n\n%s\n</draft>\n' "$title" "$body"
        printf '\n## Private session the draft came from\n\n<transcript>\n'
        cat "$work/digest"
        printf '</transcript>\n'
    } | sr_haiku "$SR_PRIVACY_SCHEMA")" || { echo "privacy check did not run"; return 1; }
    if [ "$(printf '%s' "$verdict" | jq -r '.safe')" != true ]; then
        # The reason goes to the rewrite only, never to the log: it may quote
        # the very detail that failed the check.
        echo "privacy check: $(printf '%s' "$verdict" | jq -r '.reason' | tr '\n' ' ')"
        return 1
    fi
    return 0
}

# --- worker -----------------------------------------------------------------

# Counts issues filed in the last 24 hours.
sr_filed_today() {
    local now cutoff
    now="$(date +%s)"
    cutoff=$((now - 86400))
    [ -f "$SR_STATE/filed" ] || { echo 0; return; }
    awk -v c="$cutoff" '$1 >= c' "$SR_STATE/filed" | wc -l | tr -d ' '
}

sr_worker() {
    local payload="$1" input session transcript cwd digest tools prompts
    local idea dup title body terms why verdict url issues

    input="$(cat "$payload" 2>/dev/null)"
    rm -f "$payload"
    session="$(printf '%s' "$input" | jq -r '.session_id // "unknown"' 2>/dev/null)"
    transcript="$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)"
    cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"

    local tool
    for tool in jq claude gh; do
        command -v "$tool" >/dev/null 2>&1 || { sr_log "$session skip: $tool not found"; return 0; }
    done
    [ -f "$transcript" ] || { sr_log "$session skip: no transcript"; return 0; }

    # One worker at a time, so two sessions ending together cannot both pass
    # the daily cap or file the same idea twice.
    if ! mkdir "$SR_STATE/lock" 2>/dev/null; then
        # A lock older than an hour belongs to a worker that died.
        if [ -n "$(find "$SR_STATE/lock" -maxdepth 0 -mmin +60 2>/dev/null)" ]; then
            rmdir "$SR_STATE/lock" 2>/dev/null
            mkdir "$SR_STATE/lock" 2>/dev/null || { sr_log "$session skip: busy"; return 0; }
        else
            sr_log "$session skip: another retro is running"
            return 0
        fi
    fi
    # Global, not local: the EXIT trap runs after this function has returned.
    work="$(mktemp -d)"
    trap 'rm -rf "$work"; rmdir "$SR_STATE/lock" 2>/dev/null' EXIT

    if [ "$(sr_filed_today)" -ge "$SR_MAX_PER_DAY" ]; then
        sr_log "$session skip: daily cap of $SR_MAX_PER_DAY reached"
        return 0
    fi

    digest="$(sr_digest "$transcript")"
    tools="$(printf '%s\n' "$digest" | grep -c '^TOOL_CALL ' || true)"
    prompts="$(printf '%s\n' "$digest" | grep -c '^USER: ' || true)"
    if [ "$tools" -lt "$SR_MIN_TOOL_CALLS" ] || [ "$prompts" -lt "$SR_MIN_PROMPTS" ]; then
        sr_log "$session skip: short session ($prompts prompts, $tools tool calls)"
        return 0
    fi
    printf '%s\n' "$digest" | sr_trim "$SR_DIGEST_MAX" >"$work/digest"
    sr_inventory >"$work/inventory"

    if [ "${SESSION_RETRO_DRY_RUN:-0}" != 1 ]; then
        gh auth status >/dev/null 2>&1 || { sr_log "$session skip: gh not logged in"; return 0; }
    fi
    issues="$(gh issue list -R "$SR_REPO" --label "$SR_LABEL" --state open --limit 100 \
        --json number,title --jq '.[] | "#\(.number): \(.title)"' 2>/dev/null || true)"

    idea="$({
        cat "$SR_DIR/analyze-prompt.md"
        printf '\n## Tooling the util repository maintains\n\n'
        cat "$work/inventory"
        printf '\n## Open issues from earlier runs\n\n%s\n' "${issues:-(none)}"
        printf '\n## Session digest\n\n<transcript>\n'
        cat "$work/digest"
        printf '</transcript>\n'
    } | sr_haiku "$SR_IDEA_SCHEMA")" || { sr_log "$session skip: analysis failed"; return 0; }

    if [ "$(printf '%s' "$idea" | jq -r '.found')" != true ]; then
        sr_log "$session done: no opportunity"
        return 0
    fi
    if [ "$(printf '%s' "$idea" | jq -r '.confidence')" = low ]; then
        sr_log "$session done: low-confidence idea dropped"
        return 0
    fi

    # A repeat gets a fixed comment, never model text, so it needs no gate.
    dup="$(printf '%s' "$idea" | jq -r '.duplicate_of // 0')"
    if [ "$dup" -gt 0 ] 2>/dev/null && printf '%s\n' "$issues" | grep -q "^#$dup: "; then
        if [ "${SESSION_RETRO_DRY_RUN:-0}" = 1 ]; then
            sr_log "$session dry run: would comment on #$dup"
        elif gh issue comment "$dup" -R "$SR_REPO" \
            --body "Seen again in another session (session-retro)." >/dev/null 2>&1; then
            sr_log "$session done: repeat of #$dup, commented"
        else
            sr_log "$session error: could not comment on #$dup"
        fi
        return 0
    fi

    title="$(printf '%s' "$idea" | jq -r '.title')"
    body="$(sr_body "$idea")"

    # Gates 2 and 3. A draft that fails gets one rewrite, then faces both
    # gates again. The rewrite never sees the session, only the draft and the
    # reason it failed, so it can remove detail but cannot add any.
    sr_local_terms "$cwd" "$work/terms"
    local attempt=1 rewritten
    while :; do
        if why="$(sr_gate "$title" "$body" "$work")"; then
            break
        fi
        case "$why" in
            "filter found"*) sr_log "$session draft $attempt rejected: $why" ;;
            *) sr_log "$session draft $attempt rejected by the privacy check" ;;
        esac
        if [ "$attempt" -ge 2 ]; then
            sr_log "$session done: no draft passed the privacy gates"
            return 0
        fi
        attempt=$((attempt + 1))
        rewritten="$({
            cat "$SR_DIR/rewrite-prompt.md"
            printf '\n## Why the draft was rejected\n\n%s\n' "$why"
            printf '\n## Draft\n\n<draft>\n%s\n</draft>\n' \
                "$(printf '%s' "$idea" | jq -r '"Title: \(.title)\n\nObservation: \(.observation)\n\nProposal: \(.proposal)\n\nWhy: \(.rationale)"')"
        } | sr_haiku "$SR_REWRITE_SCHEMA")" || { sr_log "$session skip: rewrite failed"; return 0; }
        if [ "$(printf '%s' "$rewritten" | jq -r '.salvageable')" != true ]; then
            sr_log "$session done: draft could not be made generic"
            return 0
        fi
        idea="$(jq -c -n --argjson a "$idea" --argjson b "$rewritten" '$a + ($b | del(.salvageable))')"
        title="$(printf '%s' "$idea" | jq -r '.title')"
        body="$(sr_body "$idea")"
    done

    body="$body

---
$(printf '%s' "$idea" | jq -r '"Category: \(.category) · Confidence: \(.confidence)"')

_Filed automatically by the \`session-retro\` SessionEnd hook (claude-hooks/session-retro). Haiku read one session and wrote this generic idea; separate checks confirmed it holds no session details. Close it if it is not useful._"

    if [ "${SESSION_RETRO_DRY_RUN:-0}" = 1 ]; then
        mkdir -p "$SR_STATE/dry-run"
        printf '# %s\n\n%s\n' "$title" "$body" >"$SR_STATE/dry-run/$(date +%Y%m%d-%H%M%S)-$$.md"
        sr_log "$session dry run: draft saved in $SR_STATE/dry-run"
        return 0
    fi

    gh label create "$SR_LABEL" -R "$SR_REPO" --color 5319e7 \
        --description "Tooling idea from the session-retro hook" >/dev/null 2>&1 || true
    if url="$(gh issue create -R "$SR_REPO" --title "$title" --body "$body" --label "$SR_LABEL" 2>/dev/null)"; then
        date +%s >>"$SR_STATE/filed"
        sr_log "$session filed: $url"
    else
        sr_log "$session error: gh issue create failed"
    fi
}

# --- main -------------------------------------------------------------------

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    if [ "${1:-}" = "--worker" ]; then
        mkdir -p "$SR_STATE"
        sr_worker "$2"
    else
        sr_hook
    fi
    exit 0
fi
