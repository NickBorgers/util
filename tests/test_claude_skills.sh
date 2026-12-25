#!/bin/bash
# Tests for lib/claude-skills.sh.
#
# Runs the helpers against a throwaway HOME, a throwaway skills directory and a
# stubbed `claude`, so nothing touches the real ~/.claude.
#
# Run: ./tests/test_claude_skills.sh   (or: make test)

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"

PASS=0
FAIL=0
SANDBOX=""

setup() {
    SANDBOX="$(mktemp -d)"
    export HOME="$SANDBOX/home"
    mkdir -p "$HOME" "$SANDBOX/src/one" "$SANDBOX/bin"
    echo "skill one" >"$SANDBOX/src/one/SKILL.md"
    # Stub claude: logs "<cwd>: <args>" and applies `mcp remove` to the fake
    # ~/.claude.json the way the real CLI does.
    cat >"$SANDBOX/bin/claude" <<'STUB'
#!/bin/bash
echo "$PWD: $*" >>"$HOME/../claude.log"
cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
case "$*" in
    "mcp remove -s user codex") f='del(.mcpServers.codex)' ;;
    "mcp remove -s local codex") f='del(.projects[$p].mcpServers.codex)' ;;
    *) exit 0 ;;
esac
jq --arg p "$PWD" "$f" "$cfg" >"$cfg.tmp" && mv "$cfg.tmp" "$cfg"
STUB
    chmod +x "$SANDBOX/bin/claude"
}

teardown() {
    [ -n "$SANDBOX" ] && rm -rf "$SANDBOX"
    SANDBOX=""
}
trap teardown EXIT

run() {
    (
        set -euo pipefail
        PATH="$SANDBOX/bin:$PATH"
        unset CLAUDE_CONFIG_DIR
        if [ -n "${TEST_CONFIG_DIR:-}" ]; then export CLAUDE_CONFIG_DIR="$TEST_CONFIG_DIR"; fi
        source "$REPO_DIR/lib/claude-skills.sh"
        "$@"
    ) 2>&1
}

ok() { PASS=$((PASS + 1)); echo "  ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" = "1" ]; then ok "$1"; else no "$1"; fi; }

contains() { grep -qF -- "$2" <<<"$1" && echo 1 || echo 0; }
lacks() { grep -qF -- "$2" <<<"$1" && echo 0 || echo 1; }
eq() { [ "$1" = "$2" ] && echo 1 || echo 0; }
is_symlink_to() { [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ] && echo 1 || echo 0; }


echo "== a fresh install links each skill directory =="
setup
mkdir -p "$SANDBOX/src/not-a-skill"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "one is linked" "$(is_symlink_to "$HOME/.claude/skills/one" "$SANDBOX/src/one")"
check "a dir without SKILL.md is ignored" "$( [ -e "$HOME/.claude/skills/not-a-skill" ] && echo 0 || echo 1)"
check "says so" "$(contains "$OUT" "Linked one")"
teardown

echo "== re-running is a no-op =="
setup
run install_claude_skills "$SANDBOX/src" >/dev/null
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "still linked" "$(is_symlink_to "$HOME/.claude/skills/one" "$SANDBOX/src/one")"
check "reports already linked" "$(contains "$OUT" "one already linked")"
teardown

echo "== an existing directory is backed up outside the skills folder =="
setup
mkdir -p "$HOME/.claude/skills/one"
echo "user copy" >"$HOME/.claude/skills/one/SKILL.md"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "repo copy is linked" "$(is_symlink_to "$HOME/.claude/skills/one" "$SANDBOX/src/one")"
check "user copy survives in skills.bak" "$(eq "$(cat "$HOME/.claude/skills.bak/one/SKILL.md")" "user copy")"
check "no backup left in the skills folder" "$( [ -e "$HOME/.claude/skills/one.bak" ] && echo 0 || echo 1)"
teardown

echo "== an earlier backup is never overwritten =="
setup
mkdir -p "$HOME/.claude/skills/one" "$HOME/.claude/skills.bak/one"
echo "older backup" >"$HOME/.claude/skills.bak/one/SKILL.md"
echo "user copy" >"$HOME/.claude/skills/one/SKILL.md"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "repo copy is linked" "$(is_symlink_to "$HOME/.claude/skills/one" "$SANDBOX/src/one")"
check "older backup is untouched" "$(eq "$(cat "$HOME/.claude/skills.bak/one/SKILL.md")" "older backup")"
check "new backup gets its own name" "$(eq "$(cat "$HOME"/.claude/skills.bak/one.*/SKILL.md)" "user copy")"
teardown

echo "== legacy adversarial skills are moved out of the skills folder =="
setup
for n in adversarial-code-review adversarial-design-review; do
    mkdir -p "$HOME/.claude/skills/$n"
    printf 'edited %s\nclaude mcp add codex -- codex mcp-server\n' "$n" >"$HOME/.claude/skills/$n/SKILL.md"
done
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "code review skill is gone" "$( [ -e "$HOME/.claude/skills/adversarial-code-review" ] && echo 0 || echo 1)"
check "design review skill is gone" "$( [ -e "$HOME/.claude/skills/adversarial-design-review" ] && echo 0 || echo 1)"
check "content kept in skills.bak" "$(contains "$(cat "$HOME/.claude/skills.bak/adversarial-code-review/SKILL.md")" "edited adversarial-code-review")"
check "says so" "$(contains "$OUT" "Removed obsolete adversarial-code-review")"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "re-run says nothing about them" "$(lacks "$OUT" "adversarial")"
teardown

echo "== a user's own skill with a legacy name is left alone =="
setup
mkdir -p "$HOME/.claude/skills/adversarial-code-review"
echo "my own review skill" >"$HOME/.claude/skills/adversarial-code-review/SKILL.md"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "it stays loaded" "$(eq "$(cat "$HOME/.claude/skills/adversarial-code-review/SKILL.md")" "my own review skill")"
check "nothing said about it" "$(lacks "$OUT" "adversarial")"
teardown

echo "== a skills folder linked to a read-only host mount is made local =="
setup
host="$SANDBOX/hostskills"
mkdir -p "$HOME/.claude" "$host/synced"
ln -s /nonexistent/util/one "$host/one"
ln -s /nonexistent/util/gone "$host/gone"
ln -s "$host" "$HOME/.claude/skills"
chmod 555 "$host"
if [ -w "$host" ]; then
    echo "  skip - running as root, cannot make a folder read-only"
else
    OUT="$(run install_claude_skills "$SANDBOX/src")"
    check "skills is a real folder" "$( [ -L "$HOME/.claude/skills" ] && echo 0 || echo 1)"
    check "repo copy is linked" "$(is_symlink_to "$HOME/.claude/skills/one" "$SANDBOX/src/one")"
    check "host skill that resolves is kept" "$( [ -d "$HOME/.claude/skills/synced" ] && echo 1 || echo 0)"
    check "dangling host link is dropped" "$( [ -L "$HOME/.claude/skills/gone" ] && echo 0 || echo 1)"
    check "host folder is untouched" "$(is_symlink_to "$host/one" /nonexistent/util/one)"
    check "no warning" "$(lacks "$OUT" "WARNING")"
    OUT="$(run install_claude_skills "$SANDBOX/src")"
    check "a second run changes nothing" "$(contains "$OUT" "one already linked")"
fi
chmod 755 "$host"
teardown

echo "== a writable linked skills folder stays linked =="
setup
mkdir -p "$HOME/.claude" "$SANDBOX/dotfiles"
ln -s "$SANDBOX/dotfiles" "$HOME/.claude/skills"
OUT="$(run install_claude_skills "$SANDBOX/src")"
check "still a symlink" "$(is_symlink_to "$HOME/.claude/skills" "$SANDBOX/dotfiles")"
check "skill linked through it" "$(is_symlink_to "$SANDBOX/dotfiles/one" "$SANDBOX/src/one")"
teardown

echo "== skills go to CLAUDE_CONFIG_DIR when it is set =="
setup
OUT="$(TEST_CONFIG_DIR="$SANDBOX/altconfig" run install_claude_skills "$SANDBOX/src")"
check "linked under the override" "$(is_symlink_to "$SANDBOX/altconfig/skills/one" "$SANDBOX/src/one")"
check "not linked under ~/.claude" "$( [ -e "$HOME/.claude/skills/one" ] && echo 0 || echo 1)"
teardown

LEGACY='{"type":"stdio","command":"codex","args":["mcp-server","-c","approval_policy=never"]}'
CUSTOM='{"type":"stdio","command":"/opt/my-codex-wrapper","args":[]}'
log() { cat "$SANDBOX/claude.log" 2>/dev/null; }
allow() { jq -c '.permissions.allow' "$HOME/.claude/settings.json"; }

echo "== remove_codex_mcp removes legacy registrations in every scope =="
setup
mkdir -p "$HOME/.claude" "$SANDBOX/projA" "$SANDBOX/projB"
projA="$(cd "$SANDBOX/projA" && pwd)"
projB="$(cd "$SANDBOX/projB" && pwd)"
jq -n --argjson l "$LEGACY" --arg a "$projA" --arg b "$projB" \
    '{mcpServers:{codex:$l}, projects:{($a):{mcpServers:{codex:$l}}, ($b):{mcpServers:{}}}}' >"$HOME/.claude.json"
echo '{"permissions":{"allow":["Bash","mcp__codex"]}}' >"$HOME/.claude/settings.json"
OUT="$(run remove_codex_mcp)"
check "user entry removed" "$(eq "$(jq -c '.mcpServers' "$HOME/.claude.json")" '{}')"
check "removed from the project it lives in" "$(contains "$(log)" "$projA: mcp remove -s local codex")"
check "project entry removed" "$(eq "$(jq -c --arg a "$projA" '.projects[$a].mcpServers' "$HOME/.claude.json")" '{}')"
check "other projects untouched" "$(lacks "$(log)" "$projB:")"
check "drops mcp__codex" "$(eq "$(allow)" '["Bash"]')"
check "says so" "$(contains "$OUT" "Removed mcp__codex")"
teardown

echo "== a custom codex registration is kept, with its permission =="
setup
mkdir -p "$HOME/.claude"
jq -n --argjson c "$CUSTOM" '{mcpServers:{codex:$c}}' >"$HOME/.claude.json"
echo '{"permissions":{"allow":["Bash","mcp__codex"]}}' >"$HOME/.claude/settings.json"
OUT="$(run remove_codex_mcp)"
check "claude mcp remove not called" "$(eq "$(log)" "")"
check "custom entry kept" "$(eq "$(jq -r '.mcpServers.codex.command' "$HOME/.claude.json")" "/opt/my-codex-wrapper")"
check "permission kept" "$(eq "$(allow)" '["Bash","mcp__codex"]')"
teardown

echo "== a legacy entry for a folder that is gone is reported =="
setup
mkdir -p "$HOME/.claude"
jq -n --argjson l "$LEGACY" --arg g "$SANDBOX/gone" '{projects:{($g):{mcpServers:{codex:$l}}}}' >"$HOME/.claude.json"
OUT="$(run remove_codex_mcp)"
check "warns with the folder" "$(contains "$OUT" "from $SANDBOX/gone")"
teardown

echo "== the permission stays when this run removed nothing =="
setup
mkdir -p "$HOME/.claude"
echo '{"mcpServers":{}}' >"$HOME/.claude.json"
echo '{"permissions":{"allow":["Bash","mcp__codex"]}}' >"$HOME/.claude/settings.json"
OUT="$(run remove_codex_mcp)"
check "permission kept (it may serve a .mcp.json server)" "$(eq "$(allow)" '["Bash","mcp__codex"]')"
teardown

echo "== CLAUDE_CONFIG_DIR is honored, like the claude CLI =="
setup
cdir="$SANDBOX/altconfig"
mkdir -p "$cdir" "$HOME/.claude"
jq -n --argjson c "$CUSTOM" '{mcpServers:{codex:$c}}' >"$HOME/.claude.json"
jq -n --argjson l "$LEGACY" '{mcpServers:{codex:$l}}' >"$cdir/.claude.json"
echo '{"permissions":{"allow":["mcp__codex"]}}' >"$cdir/settings.json"
OUT="$(TEST_CONFIG_DIR="$cdir" run remove_codex_mcp)"
check "legacy entry removed from the override config" "$(eq "$(jq -c '.mcpServers' "$cdir/.claude.json")" '{}')"
check "default config untouched" "$(eq "$(jq -r '.mcpServers.codex.command' "$HOME/.claude.json")" "/opt/my-codex-wrapper")"
check "permission dropped from the override settings" "$(eq "$(jq -c '.permissions.allow' "$cdir/settings.json")" '[]')"
teardown

echo "== nothing to clean leaves both files alone =="
setup
mkdir -p "$HOME/.claude"
echo '{"mcpServers":{}}' >"$HOME/.claude.json"
echo '{"permissions":{"allow":["Bash"]}}' >"$HOME/.claude/settings.json"
OUT="$(run remove_codex_mcp)"
check "no output" "$(eq "$OUT" "")"
check "settings unchanged" "$(eq "$(allow)" '["Bash"]')"
check "claude mcp remove not called" "$(eq "$(log)" "")"
teardown

echo "== the repo's own skills all have SKILL.md frontmatter =="
for f in "$REPO_DIR"/claude-skills/*/SKILL.md; do
    name="$(basename "$(dirname "$f")")"
    check "$name has a matching name: field" "$(contains "$(head -5 "$f")" "name: $name")"
done

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
