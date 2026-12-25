#!/bin/bash
# Sourced by lib/claude-skills.sh and lib/claude-output-styles.sh.
#
# Written for bash 3.2 so it works with the /bin/bash that ships on macOS.

# Makes the Claude config folder $1 a real, writable folder if it is a symlink
# to one we cannot write to. Some devcontainers link folders such as
# ~/.claude/skills to a read-only mount of the host's copy. The host's links
# into its util checkout dangle in there, and nothing can be linked beside
# them. Only the symlink is replaced; each entry that still resolves is linked
# into the new folder.
unshare_readonly_dir() {
    local dir="$1" target entry
    [ -L "$dir" ] && [ -d "$dir" ] && [ ! -w "$dir" ] || return 0
    target="$(cd -P "$dir" && pwd)" || return 1
    rm "$dir" && mkdir "$dir" || return 1
    for entry in "$target"/*; do
        [ -e "$entry" ] || continue  # dangling, or nothing matched
        ln -s "$entry" "$dir/$(basename "$entry")" || return 1
    done
    echo "  $dir pointed to read-only $target; replaced the link with a local folder."
}
