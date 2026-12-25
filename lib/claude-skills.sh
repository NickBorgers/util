#!/bin/bash
# Symlinks this repo's Claude Code skills into ~/.claude/skills/ (or the
# CLAUDE_CONFIG_DIR override), and removes the Codex MCP setup that older
# versions of the installers created.
#
# Sourced by linux_install.sh and mac_install.sh. Same idea as
# lib/claude-output-styles.sh: the repo copy is the single source of truth, so
# nothing is downloaded or checksummed.
#
# Written for bash 3.2 so it works with the /bin/bash that ships on macOS.

# shellcheck source=lib/claude-readonly-dir.sh
source "${BASH_SOURCE[0]%/*}/claude-readonly-dir.sh"

# The Claude Code config folder, honoring the CLI's CLAUDE_CONFIG_DIR override.
_claude_dir() { echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; }

# Skills that older installers downloaded from a third-party repo. They need
# the removed Codex MCP server, and codex-review replaces them. A folder with
# one of these names is moved only if its SKILL.md runs `codex mcp-server`, so
# an unrelated skill the user wrote under the same name is left alone.
LEGACY_SKILLS="adversarial-code-review adversarial-design-review"
LEGACY_MARKER="codex mcp-server"

# Moves $1 into skills.bak/ beside the skills folder and echoes where it went.
# Backups go outside skills/: Claude Code loads every folder in there that has
# a SKILL.md, so a backup left beside the skills would still load. Never
# overwrites an earlier backup: a name that is taken gets a timestamp suffix.
_backup_skill() {
    local backup_dir target
    backup_dir="$(_claude_dir)/skills.bak"
    target="$backup_dir/$(basename "$1")"
    mkdir -p "$backup_dir"
    if [ -e "$target" ] || [ -L "$target" ]; then
        target="$target.$(date +%Y%m%d%H%M%S).$$"
    fi
    mv "$1" "$target" && echo "$target"
}

# Symlinks every skill directory in $1 (the repo's claude-skills directory)
# into the Claude config folder's skills/, and moves the legacy skills out of
# the way. Safe to re-run: a correct symlink is left alone. Anything else at a
# destination is backed up with _backup_skill first, never deleted.
install_claude_skills() {
    local src_dir="$1" dest_dir src dest name moved
    dest_dir="$(_claude_dir)/skills"

    [ -d "$src_dir" ] || return 0
    if ! unshare_readonly_dir "$dest_dir"; then
        echo "  WARNING: could not replace read-only $dest_dir; skills not linked."
        return 0
    fi
    mkdir -p "$dest_dir"

    for src in "$src_dir"/*/; do
        [ -f "$src/SKILL.md" ] || continue
        src="${src%/}"
        name="$(basename "$src")"
        dest="$dest_dir/$name"

        if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src" ]; then
            echo "  $name already linked."
            continue
        fi
        if [ -e "$dest" ] || [ -L "$dest" ]; then
            if ! moved="$(_backup_skill "$dest")"; then
                echo "  WARNING: could not back up $dest; $name not linked."
                continue
            fi
            echo "  Backed up existing $name to $moved."
        fi
        ln -s "$src" "$dest"
        echo "  Linked $name."
    done

    for name in $LEGACY_SKILLS; do
        dest="$dest_dir/$name"
        grep -qF "$LEGACY_MARKER" "$dest/SKILL.md" 2>/dev/null || continue
        if moved="$(_backup_skill "$dest")"; then
            echo "  Removed obsolete $name skill (codex-review replaces it); backup at $moved."
        else
            echo "  WARNING: could not move obsolete $dest. Delete it: rm -rf \"$dest\""
        fi
    done
}

# Removes the Codex MCP server registrations that older installers created,
# and their "mcp__codex" permission. Codex no longer has an `mcp-server`
# subcommand, so those registrations fail to connect in every session.
#
# Only a registration that runs `codex mcp-server` is removed: a "codex" entry
# that runs anything else is the user's own and is left alone. Old installers
# also used local scope, which ties an entry to the folder they ran from, so
# every project folder in the config is checked, not just the current one.
#
# The permission is dropped only in a run that removed a legacy registration,
# and only if no "codex" registration remains in the config. A custom server
# can also live in a project's .mcp.json, which this does not read, so on an
# already-clean machine the permission is left alone: a stale allow rule is
# harmless, a missing one is not.
remove_codex_mcp() {
    # The same files the claude CLI uses, including its CLAUDE_CONFIG_DIR override.
    local config="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
    local settings="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
    local legacy='(.command == "codex") and (((.args // [])[0]) == "mcp-server")'
    local proj tmp removed=0

    command -v claude &>/dev/null || return 0
    [ -f "$config" ] || return 0
    if ! command -v jq &>/dev/null; then
        echo "  NOTE: jq not available; cannot check for the obsolete Codex MCP server."
        echo "    If 'claude mcp list' shows codex running 'codex mcp-server', run:"
        echo "    claude mcp remove -s user codex"
        return 0
    fi

    if jq -e ".mcpServers.codex // {} | $legacy" "$config" >/dev/null 2>&1; then
        if claude mcp remove -s user codex >/dev/null 2>&1; then
            echo "  Removed the obsolete Codex MCP server (user scope)."
            removed=1
        else
            echo "  WARNING: could not remove the Codex MCP server. Run: claude mcp remove -s user codex"
        fi
    fi

    while IFS= read -r proj; do
        if [ -d "$proj" ] && (cd "$proj" && claude mcp remove -s local codex >/dev/null 2>&1); then
            echo "  Removed the obsolete Codex MCP server from $proj."
            removed=1
        else
            echo "  WARNING: could not remove the obsolete Codex MCP server from $proj."
            echo "    Run there: claude mcp remove -s local codex"
        fi
    done < <(jq -r ".projects // {} | to_entries[] | select(.value.mcpServers.codex // {} | $legacy) | .key" \
        "$config" 2>/dev/null)

    [ "$removed" = 1 ] && [ -f "$settings" ] || return 0
    jq -e '(.permissions.allow // []) | index("mcp__codex")' "$settings" >/dev/null 2>&1 || return 0
    if jq -e '.mcpServers.codex != null or ([(.projects // {})[] | .mcpServers.codex] | any(. != null))' \
        "$config" >/dev/null 2>&1; then
        return 0  # a custom "codex" registration still uses the permission
    fi

    tmp="$(mktemp)"
    if jq '.permissions.allow -= ["mcp__codex"]' "$settings" >"$tmp" 2>/dev/null; then
        mv "$tmp" "$settings"
        echo "  Removed mcp__codex from $settings."
    else
        rm -f "$tmp"
        echo "  WARNING: could not update $settings (invalid JSON?). Remove mcp__codex by hand."
    fi
}
