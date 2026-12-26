#!/bin/bash
# Tests for the devcontainer helpers in `profile` (dcs, dcr and the mount and
# bootstrap helpers behind them).
#
# `devcontainer` is stubbed and records its argv, so no container is ever built.
# The bootstrap script the helper sends into the container is captured as text
# and asserted on, rather than executed.
#
# Run: ./tests/test_devcontainer_bootstrap.sh   (or: make test)

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"

unset -f devcontainer 2>/dev/null || true
unset UTIL_DIR UTIL_DEVCONTAINER_USER UTIL_FORCE_BOOTSTRAP 2>/dev/null || true

PASS=0
FAIL=0
SANDBOX=""

setup() {
    export SANDBOX
    SANDBOX="$(mktemp -d)"
    export HOME="$SANDBOX/home"
    export PATH="$SANDBOX/bin:$PATH"
    export CALLS="$SANDBOX/calls.log"
    mkdir -p "$HOME" "$SANDBOX/bin"
    : >"$CALLS"

    # One line per invocation, arguments NUL-free and newline-separated inside
    # the line, so a multi-line bootstrap script stays greppable as one record.
    cat >"$SANDBOX/bin/devcontainer" <<'STUB'
#!/bin/bash
{ echo "=== devcontainer"; printf '%s\n' "$@"; } >> "$CALLS"
[ "${1:-}" = read-configuration ] && printf '%s\n' "${DC_CONFIG_STUB:-}"
exit 0
STUB
    chmod +x "$SANDBOX/bin/devcontainer"

    # gh stub, so a real host login can never leak into a case: `auth token`
    # prints $GH_STUB_TOKEN, and nothing at all when it is unset (logged out).
    cat >"$SANDBOX/bin/gh" <<'STUB'
#!/bin/bash
[ "${1:-} ${2:-}" = "auth token" ] && { [ -n "${GH_STUB_TOKEN:-}" ] && echo "$GH_STUB_TOKEN"; exit 0; }
exit 0
STUB
    chmod +x "$SANDBOX/bin/gh"
}

teardown() {
    [ -n "$SANDBOX" ] && rm -rf "$SANDBOX"
    SANDBOX=""
}
trap teardown EXIT

seed_credentials() {
    mkdir -p "$HOME/.claude" "$HOME/.codex"
    echo '{}' >"$HOME/.claude/.credentials.json"
    echo '{}' >"$HOME/.claude.json"
    seed_codex 864000
    mkdir -p "$HOME/.claude/agents" "$HOME/.claude/skills/synced"
    echo hi >"$HOME/.claude/CLAUDE.md"
    mkdir -p "$HOME/.config/util"
    # A fresh access token, far from expiry, and a refresh token that must never
    # reach the container.
    local exp=$(( ($(date +%s) + 7200) * 1000 ))
    printf '{"claudeAiOauth":{"accessToken":"sk-ant-oat01-ACCESS","refreshToken":"sk-ant-ort01-REFRESH","expiresAt":%s}}' "$exp" >"$HOME/.claude/.credentials.json"
}

# A Codex login as the host has it, with a JWT access token expiring in $1
# seconds (negative = already expired) and a refresh token that must never
# reach the container. $2 is the auth_mode.
seed_codex() {
    mkdir -p "$HOME/.codex"
    local exp=$(( $(date +%s) + $1 )) payload
    payload="$(printf '{"exp":%s}' "$exp" | base64 -w0 | tr '+/' '-_' | tr -d '=')"
    printf '{"OPENAI_API_KEY":null,"auth_mode":"%s","last_refresh":"x","tokens":{"access_token":"h.%s.s","account_id":"acct","id_token":"i","refresh_token":"rt_REAL_REFRESH"}}' \
        "${2:-chatgpt}" "$payload" >"$HOME/.codex/auth.json"
}

# Subshell so the sourced profile cannot leak functions or PATH between cases.
run() {
    (
        set -uo pipefail
        # The profile ends dcs/dcr with an interactive `devcontainer exec ... bash`;
        # the stub makes that a no-op, so nothing blocks on a terminal.
        source "$REPO_DIR/profile" >/dev/null 2>&1
        "$@"
    ) 2>&1
}

ok() { PASS=$((PASS + 1)); echo "  ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" = "1" ]; then ok "$1"; else no "$1"; fi; }

called() { grep -qF -- "$1" "$CALLS" && echo 1 || echo 0; }
not_called() { grep -qF -- "$1" "$CALLS" && echo 0 || echo 1; }
# The stub logs one argument per line, so this matches a whole argument rather
# than a substring of one - the difference between asserting an argument is "1"
# and matching every line that happens to contain a 1.
arg() { grep -qxF -- "$1" "$CALLS" && echo 1 || echo 0; }
# For the helpers' own stderr, which never reaches the devcontainer stub.
not_called_out() { grep -qF -- "$2" <<<"$1" && echo 0 || echo 1; }
contains() { grep -qF -- "$2" <<<"$1" && echo 1 || echo 0; }
count_of() { grep -cF -- "$1" "$CALLS"; }
eq() { [ "$1" = "$2" ] && echo 1 || echo 0; }

echo "== dcr mounts the checkout and the credentials =="
setup
seed_credentials
run dcr /work >/dev/null
check "mounts this checkout at /util" "$(called "type=bind,source=$REPO_DIR,target=/util")"
check "hands over no Claude token" "$(not_called "claude-oauth-token")"
check "never mounts the host Claude login (refresh token rotates)" "$(not_called ".claude/.credentials.json")"
check "mounts the host Claude config read-only" "$(called "target=/host-claude.json")"
check "mounts the sanitized Codex login" \
    "$(called "type=bind,source=$HOME/.config/util/codex-auth.json,target=/run/util/codex-auth.json")"
check "never mounts the host Codex login (refresh token rotates)" "$(not_called "source=$HOME/.codex")"
check "no read-write Codex mount in the home" "$(not_called ".codex/auth.json,")"
check "still recreates the container" "$(arg "--remove-existing-container")"
check "passes the workspace through" "$(arg "/work")"
teardown

echo "== dcs mounts the same, without recreating =="
setup
seed_credentials
run dcs /work >/dev/null
check "mounts this checkout at /util" "$(called "type=bind,source=$REPO_DIR,target=/util")"
check "does not recreate the container" "$(not_called "--remove-existing-container")"
teardown

echo "== credentials that do not exist are not mounted =="
setup
run dcr /work >/dev/null
check "mounts the checkout regardless" "$(called "target=/util")"
check "no Codex mount" "$(not_called "target=/run/util/codex-auth.json")"
teardown

echo "== each project gets its own writable Claude login file =="
setup
KEY="$(source "$REPO_DIR/profile"; _claude_project_key /)"
LCRED="$HOME/.claude-devcontainer/$KEY/.credentials.json"
run dcr / >/dev/null
# Mounted as the file Claude writes, not a dir behind a symlink: Claude saves by
# renaming over the path, which would replace the link and keep the login in the
# container. A rename onto a bind-mounted file fails, and Claude writes in place.
check "mounts the login file where Claude writes it" \
    "$(called "type=bind,source=$LCRED,target=/home/vscode/.claude/.credentials.json")"
check "no longer mounts the login dir" "$(not_called "target=/host-claude-login")"
check "creates the dir private on the host" "$(eq "$(stat -c %a "$HOME/.claude-devcontainer/$KEY")" 700)"
check "creates the file first, or docker would make it a directory" \
    "$([ -f "$LCRED" ] && [ ! -s "$LCRED" ] && echo 1 || echo 0)"
check "creates the file private" "$(eq "$(stat -c %a "$LCRED")" 600)"
check "outside /run/util, which the runtime wrapper makes read-only" \
    "$(not_called "target=/run/util/claude-login")"
REAL='{"claudeAiOauth":{"refreshToken":"kept"}}'
printf '%s' "$REAL" >"$LCRED"
: >"$CALLS"
run dcr / >/dev/null
check "a saved login survives dcr" "$(eq "$(cat "$LCRED")" "$REAL")"
: >"$CALLS"
UTIL_CLAUDE_LOGIN=none run dcr / >/dev/null
check "opt-out mounts nothing" "$(not_called ".claude/.credentials.json")"
teardown

echo "== the profile clears a stub in the mounted login file =="
setup
MI="$SANDBOX/mountinfo"
mlink() { ( export HOME; source "$REPO_DIR/profile"; sed "s#/proc/self/mountinfo#$MI#" <<<"$(declare -f _link_claude_login)" > "$SANDBOX/fn"; . "$SANDBOX/fn"; _link_claude_login ); }
CRED="$HOME/.claude/.credentials.json"; mkdir -p "$HOME/.claude"
printf '1 2 0:1 / %s rw - ext4 /dev/x rw\n' "$CRED" >"$MI"
printf '%s' '{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}' >"$CRED"
INODE="$(stat -c %i "$CRED")"
mlink
check "stub truncated so /login starts clean" "$([ -f "$CRED" ] && [ ! -s "$CRED" ] && echo 1 || echo 0)"
check "in place: a bind-mounted file cannot be replaced" "$(eq "$(stat -c %i "$CRED")" "$INODE")"
REAL='{"claudeAiOauth":{"refreshToken":"real"}}'
printf '%s' "$REAL" >"$CRED"
mlink
check "a real login is left alone" "$(eq "$(cat "$CRED")" "$REAL")"
check "and not turned into a link" "$([ -L "$CRED" ] && echo 0 || echo 1)"
teardown

echo "== legacy containers: the profile links the login dir into ~/.claude =="
setup
LOGIN="$SANDBOX/login"; mkdir -p "$LOGIN"
link() { ( export HOME; source "$REPO_DIR/profile"; sed "s#/host-claude-login#$LOGIN#" <<<"$(declare -f _link_claude_login)" > "$SANDBOX/fn"; . "$SANDBOX/fn"; _link_claude_login ); }
link
CRED="$HOME/.claude/.credentials.json"
check "symlinks credentials into the login dir" "$(eq "$(readlink "$CRED")" "$LOGIN/.credentials.json")"
ONE='{"claudeAiOauth":{"refreshToken":"one"}}'; TWO='{"claudeAiOauth":{"refreshToken":"two"}}'
printf '%s' "$ONE" >"$CRED"
check "a login written through the link reaches the host dir" "$(eq "$(cat "$LOGIN/.credentials.json")" "$ONE")"
rm "$CRED"; printf '%s' "$TWO" >"$CRED"
link
check "a replaced file is moved into the host dir" "$(eq "$(cat "$LOGIN/.credentials.json")" "$TWO")"
check "and the link restored" "$([ -L "$CRED" ] && echo 1 || echo 0)"
rm -rf "$LOGIN"
rm "$CRED"; printf 'kept' >"$CRED"
link
check "no login dir mounted: leaves credentials alone" "$(eq "$(cat "$CRED")" kept)"
teardown

echo "== legacy containers: a stub login (empty tokens) is discarded =="
setup
LOGIN="$SANDBOX/login"; mkdir -p "$LOGIN"
printf '%s' '{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}' >"$LOGIN/.credentials.json"
link
check "stub removed so /login starts clean" "$([ -e "$LOGIN/.credentials.json" ] && echo 0 || echo 1)"
teardown

echo "== legacy containers: the profile links the Codex login dir into ~/.codex =="
setup
CXL="$SANDBOX/cxlogin"; SEED="$SANDBOX/seed.json"; mkdir -p "$CXL"
printf '%s' '{"auth_mode":"chatgpt","tokens":{"access_token":"a","refresh_token":""}}' >"$SEED"
cxlink() { ( export HOME; source "$REPO_DIR/profile"; sed "s#/host-codex-login#$CXL#;s#/run/util/codex-auth.json#$SEED#" <<<"$(declare -f _link_codex_login)" > "$SANDBOX/fn"; . "$SANDBOX/fn"; _link_codex_login ); }
CXA="$HOME/.codex/auth.json"
cxlink
check "seeds from the sanitized host copy" "$(eq "$(cat "$CXL/auth.json")" "$(cat "$SEED")")"
check "links auth.json into the login dir" "$(eq "$(readlink "$CXA")" "$CXL/auth.json")"
REAL='{"auth_mode":"chatgpt","tokens":{"access_token":"b","refresh_token":"rt_real"}}'
rm "$CXA"; printf '%s' "$REAL" >"$CXA"
cxlink
check "a codex login written in the container is moved into the host dir" "$(eq "$(cat "$CXL/auth.json")" "$REAL")"
cxlink
check "a real login is never overwritten by the seed" "$(eq "$(cat "$CXL/auth.json")" "$REAL")"
teardown

echo "== each project gets its own writable Codex home =="
setup
KEY="$(source "$REPO_DIR/profile"; _claude_project_key /)"
run dcr / >/dev/null
# The whole ~/.codex, not a dir behind an auth.json link: a ChatGPT login saves
# by renaming over auth.json, which would replace the link and strand the login
# in the container. A rename inside a mounted directory reaches the host.
check "mounts the per-project dir as ~/.codex" \
    "$(called "type=bind,source=$HOME/.codex-devcontainer/$KEY,target=/home/vscode/.codex")"
check "no longer mounts the login dir aside" "$(not_called "target=/host-codex-login")"
check "creates it private on the host" "$(eq "$(stat -c %a "$HOME/.codex-devcontainer/$KEY")" 700)"
: >"$CALLS"
UTIL_CODEX_LOGIN=none run dcr / >/dev/null
check "opt-out mounts nothing" "$(not_called "target=/home/vscode/.codex")"
teardown

echo "== the profile seeds a mounted Codex home until it has a real login =="
setup
MI="$SANDBOX/mountinfo"; SEED="$SANDBOX/seed.json"
printf '%s' '{"auth_mode":"chatgpt","tokens":{"access_token":"a","refresh_token":""}}' >"$SEED"
mcx() { ( export HOME; source "$REPO_DIR/profile"; sed "s#/proc/self/mountinfo#$MI#;s#/run/util/codex-auth.json#$SEED#" <<<"$(declare -f _link_codex_login)" > "$SANDBOX/fn"; . "$SANDBOX/fn"; _link_codex_login ); }
mkdir -p "$HOME/.codex"; CXA="$HOME/.codex/auth.json"
printf '1 2 0:1 / %s rw - ext4 /dev/x rw\n' "$HOME/.codex" >"$MI"
mcx
check "seeds from the sanitized host copy" "$(eq "$(cat "$CXA")" "$(cat "$SEED")")"
check "as a file, not a link" "$([ -L "$CXA" ] && echo 0 || echo 1)"
check "private" "$(eq "$(stat -c %a "$CXA")" 600)"
ln -sfn /nonexistent/stale "$CXA"
mcx
check "replaces a stale link left from the old layout" "$([ -f "$CXA" ] && [ ! -L "$CXA" ] && echo 1 || echo 0)"
REAL='{"auth_mode":"chatgpt","tokens":{"access_token":"b","refresh_token":"rt_real"}}'
printf '%s' "$REAL" >"$CXA"
mcx
check "a real login is never overwritten by the seed" "$(eq "$(cat "$CXA")" "$REAL")"
teardown

echo "== host-authored Claude config is shared read-only, never the login =="
setup
seed_credentials
run dcr /work >/dev/null
check "mounts CLAUDE.md read-only" "$(called "source=$HOME/.claude/CLAUDE.md,target=/host-claude-config/CLAUDE.md")"
check "mounts agents read-only" "$(called "target=/host-claude-config/agents")"
check "mounts synced skills read-only" "$(called "target=/host-claude-config/skills/synced")"
check "does not mount the whole ~/.claude" "$(not_called "target=/home/vscode/.claude,")"
check "bootstrap links it into place" "$(called 'ln -s "/host-claude-config/$rel"')"
teardown

echo "== host-authored Claude config that does not exist is not mounted =="
setup
run dcr /work >/dev/null
check "no host-claude-config mounts" "$(not_called "target=/host-claude-config")"
teardown

echo "== the docker wrapper is handed to the devcontainer CLI =="
setup
run dcr /work >/dev/null
check "passes --docker-path" "$(arg "--docker-path")"
check "pointing at lib/docker-runtime.sh" "$(arg "$REPO_DIR/lib/docker-runtime.sh")"
teardown

echo "== this project's memory is shared, and only this project's =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$HOME/.claude/projects/$KEY/memory" "$HOME/.claude/projects/-other-project/memory"
echo note >"$HOME/.claude/projects/$KEY/memory/logs.md"
run dcr "$SANDBOX/proj" >/dev/null
check "mounts the project memory where Claude looks" "$(called "source=$HOME/.claude/projects/$KEY/memory,target=/home/vscode/.claude/projects/$KEY/memory")"
check "mounts the project sessions where Claude looks" "$(arg "type=bind,source=$HOME/.claude/projects/$KEY,target=/home/vscode/.claude/projects/$KEY")"
check "sessions mount comes before the memory mount nested in it" \
    "$(eq "$(grep -nF "target=/home/vscode/.claude/projects/$KEY" "$CALLS" | head -1 | grep -c "/memory")" 0)"
check "does not mount other projects" "$(not_called "-other-project")"
check "bootstrap hands back the mount-created parents" "$(called 'sudo chown "$(id -u):$(id -g)" "$HOME/.claude/projects"')"
check "bootstrap chowns the project dir only when docker made it" "$(called 'stat -c %u "$HOME/.claude/projects/$2"')"
check "passes the project key to the bootstrap" "$(arg "$KEY")"
teardown

echo "== memory sharing can be turned off =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$HOME/.claude/projects/$KEY/memory"
UTIL_SHARE_MEMORY=none run dcr "$SANDBOX/proj" >/dev/null
check "no memory mount" "$(not_called "target=/home/vscode/.claude/projects/")"
teardown

echo "== session sharing can be turned off, leaving memory =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$HOME/.claude/projects/$KEY/memory"
UTIL_SHARE_SESSIONS=none run dcr "$SANDBOX/proj" >/dev/null
check "still mounts the memory" "$(called "target=/home/vscode/.claude/projects/$KEY/memory")"
check "no sessions mount" "$(eq "$(arg "type=bind,source=$HOME/.claude/projects/$KEY,target=/home/vscode/.claude/projects/$KEY")" 0)"
teardown

echo "== worktree sessions are kept on the host =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
STORE="$HOME/.claude-devcontainer/$KEY/projects"
OLD="$KEY--claude-worktrees-old"; NEW="$KEY--claude-worktrees-new"
mkdir -p "$HOME/.claude/projects/$OLD" "$HOME/.claude/projects/$KEY-sibling" "$STORE/$NEW" "$STORE/-tmp-x"
run dcr "$SANDBOX/proj" >/dev/null
check "mounts the project's session store as the parent" "$(arg "type=bind,source=$STORE,target=/home/vscode/.claude/projects")"
check "parent mount comes before the ones inside it" \
    "$(eq "$(grep -F "target=/home/vscode/.claude/projects" "$CALLS" | head -1)" "type=bind,source=$STORE,target=/home/vscode/.claude/projects")"
check "mounts a worktree folder the host already has" "$(arg "type=bind,source=$HOME/.claude/projects/$OLD,target=/home/vscode/.claude/projects/$OLD")"
check "creates the mount points itself" "$([ -d "$STORE/$OLD" ] && [ -d "$STORE/$KEY" ] && echo 1 || echo 0)"
check "links a stored worktree folder into the host's projects" "$(eq "$(readlink "$HOME/.claude/projects/$NEW")" "$STORE/$NEW")"
check "leaves the host's own folder alone" "$([ ! -L "$HOME/.claude/projects/$OLD" ] && echo 1 || echo 0)"
check "links only worktrees" "$([ ! -e "$HOME/.claude/projects/-tmp-x" ] && echo 1 || echo 0)"
check "does not share a project whose name merely starts the same" "$(not_called "$KEY-sibling")"
: >"$CALLS"
run dcr "$SANDBOX/proj" >/dev/null
check "a linked folder is not mounted again" "$(not_called "$NEW")"
echo s >"$STORE/$OLD/stored.jsonl"
run dcr "$SANDBOX/proj" >/dev/null
check "stored sessions a host folder would hide are copied into it" "$(eq "$(cat "$HOME/.claude/projects/$OLD/stored.jsonl" 2>/dev/null)" s)"
teardown

echo "== dcr saves sessions that exist only in the old container =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
STORE="$HOME/.claude-devcontainer/$KEY/projects"
A="$KEY--claude-worktrees-a"; B="$KEY--claude-worktrees-b"
C="$SANDBOX/ctr/projects"
mkdir -p "$C/$A/sub" "$C/$B" "$C/$KEY/memory" "$HOME/.claude/projects/$B"
echo mem >"$C/$KEY/memory/m.md"
echo a >"$C/$A/sub/a.jsonl"; echo main >"$C/$KEY/main.jsonl"
echo longer >"$C/$B/grown.jsonl"; echo short >"$HOME/.claude/projects/$B/grown.jsonl"
echo stale >"$C/$B/kept.jsonl"; echo host >"$HOME/.claude/projects/$B/kept.jsonl"
touch -d '2020-01-01' "$HOME/.claude/projects/$B/grown.jsonl" "$C/$B/kept.jsonl"
cat >"$SANDBOX/bin/docker" <<'STUB'
#!/bin/bash
echo "docker $*" >>"$CALLS"
case "${1:-}" in
    ps) echo abc123 ;;
    inspect) case "$*" in *config_file*) echo "${MADE_BY:-}" ;; *) printf '%s\n' $HAVE_MOUNTS ;; esac ;;
    cp) [ -n "${CP_ERR:-}" ] && { echo "$CP_ERR" >&2; exit 1; }
        tar -C "$SANDBOX/ctr" -cf - projects ;;
esac
STUB
chmod +x "$SANDBOX/bin/docker"
OUT="$(HAVE_MOUNTS=/util CP_ERR="disk on fire" run dcr "$SANDBOX/proj")"
check "a failed copy stops dcr" "$(not_called "--remove-existing-container")"
check "and says why" "$(contains "$OUT" "disk on fire")"
: >"$CALLS"
# An unreadable folder in the copy: find reports it, and dcr must not go on.
cat >"$SANDBOX/bin/find" <<'STUB'
#!/bin/bash
case "$1" in */rescue.*) /usr/bin/find "$@"; exit 1 ;; esac
exec /usr/bin/find "$@"
STUB
chmod +x "$SANDBOX/bin/find"
HAVE_MOUNTS=/util run dcr "$SANDBOX/proj" >/dev/null
check "a partial listing stops dcr" "$(not_called "--remove-existing-container")"
rm -rf "$SANDBOX/bin/find" "$HOME/.claude-devcontainer/$KEY"/rescue.*
: >"$CALLS"
HAVE_MOUNTS=/util CP_ERR="Could not find the file /x in container" run dcr "$SANDBOX/proj" >/dev/null
check "a container without sessions is no failure" "$(called "--remove-existing-container")"
: >"$CALLS"
HAVE_MOUNTS="/util /home/vscode/.claude/projects/$KEY" run dcr "$SANDBOX/proj" >/dev/null
check "saves a container-only session" "$(eq "$(cat "$STORE/$A/sub/a.jsonl" 2>/dev/null)" a)"
check "updates an older host copy" "$(eq "$(cat "$HOME/.claude/projects/$B/grown.jsonl")" longer)"
check "never overwrites a newer host copy" "$(eq "$(cat "$HOME/.claude/projects/$B/kept.jsonl")" host)"
check "skips the project folder, which is mounted already" "$([ ! -e "$STORE/$KEY/main.jsonl" ] && echo 1 || echo 0)"
check "saves before the container is removed" \
    "$([ "$(grep -n '^docker cp' "$CALLS" | head -1 | cut -d: -f1)" -lt "$(grep -n -- '--remove-existing-container' "$CALLS" | cut -d: -f1)" ] && echo 1 || echo 0)"
HAVE_MOUNTS=/util UTIL_SHARE_MEMORY=ro run dcr "$SANDBOX/proj" >/dev/null
check "read-only memory is not written by the copy" "$([ -e "$HOME/.claude/projects/$KEY/memory/m.md" ] && echo 0 || echo 1)"
HAVE_MOUNTS=/util run dcr "$SANDBOX/proj" >/dev/null
check "saves the project folder too when it was not mounted" "$(eq "$(cat "$HOME/.claude/projects/$KEY/main.jsonl" 2>/dev/null)" main)"
: >"$CALLS"
HAVE_MOUNTS=/util MADE_BY="$SANDBOX/proj/.devcontainer/other/devcontainer.json" run dcr "$SANDBOX/proj" >/dev/null
check "leaves another configuration's container alone" "$(not_called "docker stop")"
HAVE_MOUNTS=/util MADE_BY="$SANDBOX/proj/.devcontainer.json" run dcr "$SANDBOX/proj" >/dev/null
check "copies from the default configuration's container" "$(called "docker stop")"
check "leaves no temporary copy" "$(eq "$(find "$HOME/.claude-devcontainer/$KEY" -name 'rescue.*' | wc -l | tr -d ' ')" 0)"
: >"$CALLS"
HAVE_MOUNTS="/util /home/vscode/.claude/projects" run dcr "$SANDBOX/proj" >/dev/null
check "nothing to save once the store is mounted" "$(not_called "docker cp")"
teardown

echo "== a project Claude has not run in still shares sessions, without memory =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
run dcr "$SANDBOX/proj" >/dev/null
check "creates the host project dir" "$(eq "$(stat -c %a "$HOME/.claude/projects/$KEY" 2>/dev/null)" 700)"
check "mounts it" "$(arg "type=bind,source=$HOME/.claude/projects/$KEY,target=/home/vscode/.claude/projects/$KEY")"
check "no memory mount" "$(not_called "/memory")"
teardown

echo "== dcs says so when the running container lacks a mount =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$HOME/.claude/projects/$KEY/memory"
# docker stub: `ps` finds a container; `inspect` lists the destinations in
# $HAVE_MOUNTS, one per line.
cat >"$SANDBOX/bin/docker" <<'STUB'
#!/bin/bash
case "${1:-}" in
    ps) echo abc123 ;;
    inspect) printf '%s\n' $HAVE_MOUNTS ;;
esac
STUB
chmod +x "$SANDBOX/bin/docker"
OUT="$(HAVE_MOUNTS="/util /run/util/codex-auth.json" run dcs "$SANDBOX/proj")"
check "names the missing project memory" "$(contains "$OUT" "/home/vscode/.claude/projects/$KEY/memory")"
check "names a missing host config mount" "$(contains "$OUT" "/host-claude-config/CLAUDE.md")"
check "does not name a mount it has" "$(not_called_out "$OUT" "created without: /util")"
check "says to run dcr" "$(contains "$OUT" "Run dcr to recreate it")"
check "still brings the container up" "$(called "up")"
: >"$CALLS"
ALL="$(printf '%s ' /util /run/util/codex-auth.json /host-claude.json /home/vscode/.claude/.credentials.json /home/vscode/.codex /home/vscode/.config/gh /host-claude-config/CLAUDE.md /host-claude-config/agents /host-claude-config/skills/synced /home/vscode/.claude/projects "/home/vscode/.claude/projects/$KEY" "/home/vscode/.claude/projects/$KEY/memory")"
OUT="$(HAVE_MOUNTS="$ALL" run dcs "$SANDBOX/proj")"
check "silent when nothing is missing" "$(not_called_out "$OUT" "created without")"
teardown

echo "== dcs is quiet when there is no running container =="
setup
seed_credentials
cat >"$SANDBOX/bin/docker" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$SANDBOX/bin/docker"
OUT="$(run dcs /work)"
check "no warning" "$(not_called_out "$OUT" "created without")"
teardown

echo "== the container Codex login is the host login minus its refresh token =="
setup
seed_credentials
OUT="$(run dcr /work)"
CX="$HOME/.config/util/codex-auth.json"
check "refresh_token is an empty string" "$(eq "$(jq -c '.tokens.refresh_token' "$CX" 2>/dev/null)" '""')"
check "keeps the other tokens" "$(eq "$(jq -r '.tokens.account_id' "$CX" 2>/dev/null)" "acct")"
check "keeps the access token" "$(eq "$(jq -r '.tokens.access_token|startswith("h.")' "$CX" 2>/dev/null)" "true")"
check "never contains the real refresh token" "$(grep -q REAL_REFRESH "$CX" && echo 0 || echo 1)"
check "leaves the host file alone" "$(grep -q rt_REAL_REFRESH "$HOME/.codex/auth.json" && echo 1 || echo 0)"
check "keeps the file private" "$(eq "$(stat -c %a "$CX" 2>/dev/null)" "600")"
check "says how long it lasts" "$(grep -qE "Container Codex login refreshed from the host; valid for about 2(39|40)h" <<<"$OUT" && echo 1 || echo 0)"
INODE="$(stat -c %i "$CX")"
run dcs /work >/dev/null
check "rewritten in place on the next run (same inode)" "$(eq "$(stat -c %i "$CX")" "$INODE")"
teardown

echo "== an expired host Codex token is not handed over =="
setup
seed_credentials
seed_codex -60
OUT="$(run dcr /work)"
check "says to run codex on the host" "$(contains "$OUT" "host Codex token has expired; run codex on the host")"
check "writes no file" "$([ -e "$HOME/.config/util/codex-auth.json" ] && echo 0 || echo 1)"
check "mounts nothing" "$(not_called "target=/run/util/codex-auth.json")"
teardown

echo "== an API-key Codex login is copied unchanged =="
setup
seed_credentials
seed_codex 864000 apikey
run dcr /work >/dev/null
check "identical to the host file" "$(eq "$(jq -cS . "$HOME/.config/util/codex-auth.json")" "$(jq -cS . "$HOME/.codex/auth.json")")"
check "still mounted" "$(called "target=/run/util/codex-auth.json")"
teardown

echo "== no host Codex login: nothing happens =="
setup
seed_credentials
rm "$HOME/.codex/auth.json"
OUT="$(run dcr /work)"
check "no file" "$([ -e "$HOME/.config/util/codex-auth.json" ] && echo 0 || echo 1)"
check "no mount" "$(not_called "target=/run/util/codex-auth.json")"
check "no mention of Codex" "$(not_called_out "$OUT" "Codex")"
teardown

echo "== the Codex file location is overridable =="
setup
seed_credentials
UTIL_CODEX_AUTH_FILE="$SANDBOX/elsewhere.json" run dcr /work >/dev/null
check "writes there" "$([ -s "$SANDBOX/elsewhere.json" ] && echo 1 || echo 0)"
check "mounts from there" "$(called "source=$SANDBOX/elsewhere.json,target=/run/util/codex-auth.json")"
teardown

echo "== each project gets its own GitHub login, never the host's =="
setup
seed_credentials
KEY="$(source "$REPO_DIR/profile"; _claude_project_key /)"
GHD="$HOME/.gh-devcontainer/$KEY"
OUT="$(GH_STUB_TOKEN=gho_TESTGH run dcr /)"
check "mounts the per-project dir where gh looks" "$(called "type=bind,source=$GHD,target=/home/vscode/.config/gh")"
check "creates it private on the host" "$(eq "$(stat -c %a "$GHD")" 700)"
check "never mounts the host's gh config" "$(not_called "source=$HOME/.config/gh")"
check "the host token is written nowhere" "$(grep -rqF gho_TESTGH "$HOME" "$CALLS" && echo 0 || echo 1)"
check "says to log in once" "$(contains "$OUT" "no GitHub login yet")"
check "bootstrap reclaims a ~/.config docker made" "$(called 'if [ "$(stat -c %u "$HOME/.config" 2>/dev/null)" = 0 ]; then')"
echo "github.com:" >"$GHD/hosts.yml"
OUT="$(run dcr /)"
check "a saved login survives dcr" "$(eq "$(cat "$GHD/hosts.yml")" "github.com:")"
check "and stops the reminder" "$(not_called_out "$OUT" "no GitHub login yet")"
: >"$CALLS"
UTIL_GH_LOGIN=none run dcr / >/dev/null
check "opt-out mounts nothing" "$(not_called ".config/gh")"
teardown

# The devcontainer CLI repeats the container's shell environment as
# `docker exec -e NAME=value`, which any process listing on the host shows.
echo "== the profile exports no mounted secret =="
setup
SEC="$SANDBOX/secrets"; mkdir -p "$SEC"
for f in gh-token claude-oauth-token codex-auth.json firecrawl-mcp-token; do echo "SECRET_$f" >"$SEC/$f"; done
sed "s#/run/util/#$SEC/#g" "$REPO_DIR/profile" >"$SANDBOX/profile"
ENVOUT="$(UTIL_DIR="$REPO_DIR" bash -c '. "$1" >/dev/null 2>&1; echo sourced; env' _ "$SANDBOX/profile")"
check "the profile was sourced" "$(contains "$ENVOUT" "sourced")"
check "no secret value in the environment" "$(not_called_out "$ENVOUT" "SECRET_")"
teardown

echo "== a project marked isolated in devcontainer.json gets nothing from the host =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj/.devcontainer"
echo '{"customizations":{"util":{"isolated":true}}}' >"$SANDBOX/proj/.devcontainer/devcontainer.json"
printf tok >"$HOME/.config/util/firecrawl-mcp-token-proj"
OUT="$(DC_CONFIG_STUB='{"configuration":{"customizations":{"util":{"isolated":true}}}}' GH_STUB_TOKEN=gho_TESTGH run dcr "$SANDBOX/proj")"
check "brings the container up" "$(arg "up")"
check "keeps the runtime wrapper" "$(called "docker-runtime.sh")"
check "passes no mounts at all" "$(not_called "type=bind")"
check "runs no bootstrap" "$(not_called "/util/linux_install.sh")"
check "says so" "$(contains "$OUT" "Isolated project")"
teardown

echo "== an unreadable config that mentions isolation fails closed =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj/.devcontainer"
echo '{"isolated" broken' >"$SANDBOX/proj/.devcontainer/devcontainer.json"
GH_STUB_TOKEN=gho_TESTGH run dcr "$SANDBOX/proj" >/dev/null
check "passes no mounts" "$(not_called "type=bind")"
teardown

echo "== isolated: false, or the word used elsewhere, changes nothing =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj/.devcontainer"
echo '{"customizations":{"util":{"isolated":false}}}' >"$SANDBOX/proj/.devcontainer/devcontainer.json"
DC_CONFIG_STUB='{"configuration":{"customizations":{"util":{"isolated":false}}}}' GH_STUB_TOKEN=gho_TESTGH run dcr "$SANDBOX/proj" >/dev/null
check "still mounts the logins" "$(called "target=/home/vscode/.config/gh")"
: >"$CALLS"
DC_CONFIG_STUB='{"configuration":{"name":"x"}}' GH_STUB_TOKEN=gho_TESTGH run dcr "$SANDBOX/proj" >/dev/null
check "still mounts them with no util block" "$(called "target=/home/vscode/.config/gh")"
teardown

echo "== a project with a Firecrawl token file gets it at /run/util/firecrawl-mcp-token =="
setup
seed_credentials
FC_FILE="$HOME/.config/util/firecrawl-mcp-token-work"
mkdir -p "${FC_FILE%/*}"; printf tok > "$FC_FILE"
run dcr /work >/dev/null
check "mounts the project token" "$(called "source=$FC_FILE,target=/run/util/firecrawl-mcp-token")"
teardown

echo "== a project without a Firecrawl token file gets no mount =="
setup
seed_credentials
mkdir -p "$HOME/.config/util"; printf tok > "$HOME/.config/util/firecrawl-mcp-token-other"
run dcr /work >/dev/null
check "mounts no Firecrawl token" "$(not_called "firecrawl-mcp-token")"
teardown

echo "== a UTIL_DIR that is not a checkout is not mounted =="
setup
seed_credentials
# Docker would create the missing source as a root-owned directory on the host
# and mount an empty /util, so the mount has to be withheld, not merely survived.
OUT="$(UTIL_DIR="$SANDBOX/not-a-checkout" run dcr /work)"
check "no /util mount" "$(not_called "target=/util")"
check "says what is missing" "$(contains "$OUT" "util checkout not found")"
check "names the path it looked at" "$(contains "$OUT" "$SANDBOX/not-a-checkout")"
check "still brings up the container" "$(called "up")"
check "still mounts the credentials" "$(called "target=/run/util/codex-auth.json")"
check "bootstrap degrades inside the container" "$(called "util is not mounted at /util")"
teardown

echo "== the container user is overridable =="
setup
seed_credentials
mkdir -p "$SANDBOX/proj"
KEY="$(printf '%s' "$(cd "$SANDBOX/proj" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$HOME/.claude/projects/$KEY/memory"
UTIL_DEVCONTAINER_USER=node run dcr "$SANDBOX/proj" >/dev/null
check "targets that user's home" "$(called "target=/home/node/.claude/projects/$KEY/memory")"
check "and not the default" "$(not_called "/home/vscode/")"
teardown

echo "== the bootstrap sent into the container =="
setup
run dcr /work >/dev/null
check "runs the Linux bootstrap from the mount" "$(called "/util/linux_install.sh")"
check "skips the apt step inside a container" "$(called "UTIL_SKIP_PACKAGES=1")"
check "stamps the container so it runs once" "$(called 'touch "$stamp"')"
check "reclaims the mount-created config dirs" "$(called "sudo chown")"
check "links the Codex login to the read-only copy" "$(called 'ln -sf /run/util/codex-auth.json "$HOME/.codex/auth.json"')"
check "but never into a mounted Codex home" "$(called '! grep -qF " $HOME/.codex " /proc/self/mountinfo')"
check "chowns ~/.codex only when docker made it" "$(called 'if [ "$(stat -c %u "$HOME/.codex" 2>/dev/null)" = 0 ]; then')"
check "degrades if the mount is missing" "$(called "util is not mounted at /util")"
check "says how to fix it" "$(called "Run dcr to recreate it")"
teardown

echo "== bootstrap force flag is passed through =="
setup
UTIL_FORCE_BOOTSTRAP=1 run dcr /work >/dev/null
check "forwards the flag as an argument" "$(arg "util-bootstrap")"
# Argument order matters: $0 is the script name, $1 is the force flag the
# in-container script tests. A missing flag must still occupy the slot.
check "sends the flag itself" "$(arg "1")"
teardown

echo "== defaults to the current directory =="
setup
run dcr >/dev/null
check "uses . as the workspace" "$(arg ".")"
teardown

echo "== a failed 'up' stops before the shell =="
setup
cat >"$SANDBOX/bin/devcontainer" <<'STUB'
#!/bin/bash
{ echo "=== devcontainer"; printf '%s\n' "$@"; } >> "$CALLS"
case "${1:-}" in up) exit 1 ;; esac
STUB
chmod +x "$SANDBOX/bin/devcontainer"
run dcr /work >/dev/null
check "does not bootstrap a container that never came up" "$(not_called "linux_install.sh")"
check "only the failed up was attempted" "$(eq "$(count_of "=== devcontainer")" "1")"
teardown

echo ""
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
