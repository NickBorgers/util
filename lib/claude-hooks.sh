#!/bin/bash
# Registers this repo's Claude Code hooks in settings.json.
#
# Sourced by linux_install.sh and mac_install.sh. The hook points at the
# script in this repo, so the repo copy stays the single source of truth: a
# git pull updates the hook on every machine.
#
# Written for bash 3.2 so it works with the /bin/bash that ships on macOS.

# Adds the session-retro SessionEnd hook that runs script $1, or removes it
# when UTIL_SESSION_RETRO=0. Safe to re-run: an existing entry keeps its
# matcher and timeout, and only its command moves to $1. Other hooks in
# settings.json are never touched.
configure_session_retro_hook() {
    local script="$1"
    local settings="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
    local cmd tmp filter
    # %q makes the path one literal shell word, even with $, ` or quotes in it.
    cmd="bash $(printf '%q' "$script")"

    if ! command -v jq &>/dev/null; then
        echo "  NOTE: jq not available; session-retro hook not configured."
        return 0
    fi

    mkdir -p "$(dirname "$settings")"
    # jq prints nothing for an empty file, which would read as "no change".
    if [ ! -f "$settings" ] || ! grep -q '[^[:space:]]' "$settings"; then
        echo '{}' >"$settings"
    fi

    # "ours" is the entry this installer wrote, at any checkout path. The
    # match is the whole command, so a user's own hook that merely mentions
    # session-retro.sh stays. The exact match covers paths the pattern cannot,
    # such as one with a quote in it.
    # shellcheck disable=SC2016  # $cmd is a jq variable
    filter='
      def ours: (.command // "") as $c
        | $c == $cmd or ($c | test("^bash \"?[^\"]*/claude-hooks/session-retro/session-retro\\.sh\"?$"));
      def has_ours: [(.hooks.SessionEnd // [])[].hooks[]? | select(ours)] | length > 0;'
    if [ "${UTIL_SESSION_RETRO:-1}" = 0 ]; then
        # Remove it, then tidy away groups and keys left empty.
        filter="$filter"'
          .hooks.SessionEnd = [ (.hooks.SessionEnd // [])[]
                                | .hooks |= map(select(ours | not))
                                | select(.hooks | length > 0) ]
          | if .hooks.SessionEnd == [] then del(.hooks.SessionEnd) else . end
          | if .hooks == {} then del(.hooks) else . end'
    else
        # Already there: point it at this checkout and keep any matcher or
        # timeout the user set. Not there: add it.
        # shellcheck disable=SC2016  # $cmd is a jq variable
        filter="$filter"'
          if has_ours then
            .hooks.SessionEnd |= map(.hooks |= map(if ours then .command = $cmd else . end))
          else
            .hooks.SessionEnd = (.hooks.SessionEnd // []) + [{hooks: [{type: "command", command: $cmd, timeout: 10}]}]
          end'
    fi

    tmp="$(mktemp)"
    if ! jq --arg cmd "$cmd" "$filter" "$settings" >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        echo "  WARNING: could not update $settings (invalid JSON?); session-retro hook not configured."
        return 0
    fi
    if [ "$(jq -S . "$tmp")" = "$(jq -S . "$settings")" ]; then
        rm -f "$tmp"
        if [ "${UTIL_SESSION_RETRO:-1}" = 0 ]; then
            echo "  session-retro hook not installed (UTIL_SESSION_RETRO=0)."
        else
            echo "  session-retro hook already configured."
        fi
        return 0
    fi
    cat "$tmp" >"$settings"
    rm -f "$tmp"
    if [ "${UTIL_SESSION_RETRO:-1}" = 0 ]; then
        echo "  Removed the session-retro hook from $settings (UTIL_SESSION_RETRO=0)."
    else
        echo "  session-retro SessionEnd hook configured in $settings."
    fi
}
