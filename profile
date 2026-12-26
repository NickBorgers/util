function reduce_framerate() {
	docker run --rm -t --volume=$(pwd):/video/ --workdir=/video/ --network=none nickborgers/mov-to-gif ffmpeg -i "$1" -filter:v fps=15 "/video/low_framerate.$1"
}

function heic_to_jpeg() {
	docker run --rm -t --volume=$(pwd):/image/ --workdir=/image/ --network=none nickborgers/mov-to-gif magick "$1" -quality 90% "$1.jpeg"
}

function mov_to_gif() {
	docker run --rm -t --volume=$(pwd):/content/ --workdir=/content/ --network=none nickborgers/mov-to-gif mov-to-gif "$1"
}

function unrar() {
	docker run --rm -t --volume=$(pwd):/files/ --workdir=/files/ --network=none maxcnunes/unrar unrar e -r "$1"
}

function stabilize_video() {
	if [ -z "$2" ]; then
		ZOOM_PERCENTAGE=5
	else
		ZOOM_PERCENTAGE=$2
	fi
	docker run --rm -t --volume=$(pwd):/video/ --workdir=/video/ --network=none nickborgers/mov-to-gif ash -c "ffmpeg -i \"$1\" -vf vidstabdetect -f null - && ffmpeg -i \"$1\" -vf vidstabtransform=smoothing=30:zoom=50:input="transforms.trf" -c:v libx264 -crf 19 -preset slow -c:a copy \"/video/stabilized.$1\""
}

function smart_crop_video() {
	# Intelligent video cropping with motion and visual analysis
	# Usage: smart_crop_video input.mp4 [output.mp4] [aspect_ratio]
	# Examples:
	#   smart_crop_video video.mp4                          # Outputs: video_cropped.mp4, aspect: 9:16
	#   smart_crop_video video.mp4 output.mp4               # Custom output, aspect: 9:16
	#   smart_crop_video video.mp4 output.mp4 1:1           # Custom output and aspect
	#
	# Environment variables for configuration:
	# - PRESET: FFmpeg encoding preset (ultrafast/fast/medium/slow/veryslow, default: medium)
	# - ANALYSIS_FRAMES: Number of frames to analyze per position (default: 50)
	# - CROP_SCALE: Crop size scale factor 0.0-1.0 (default: 0.75)
	# - SCENE_THRESHOLD: Scene detection sensitivity 0.0-1.0 (default: 0.2, lower=more scenes)
	# - SEGMENT_DURATION: Time-based segment duration in seconds (default: 5.0)

	# Parse arguments with defaults
	local input="$1"
	if [ -z "$input" ]; then
		echo "Error: Input file required"
		echo "Usage: smart_crop_video input.mp4 [output.mp4] [aspect_ratio]"
		return 1
	fi

	local output="${2:-${input%.*}_cropped.mp4}"
	local aspect="${3:-9:16}"

	# Launch browser after delay (background job for bash/zsh)
	(
		sleep 3
		if [[ $(uname) == "Darwin" ]]; then
			open "http://localhost:8765" 2>/dev/null
		elif command -v xdg-open >/dev/null 2>&1; then
			xdg-open "http://localhost:8765" 2>/dev/null
		elif command -v wslview >/dev/null 2>&1; then
			wslview "http://localhost:8765" 2>/dev/null
		fi
	) &

	# Run the docker command (foreground, interactive)
	docker run --rm -it --volume=$(pwd):/content/ --workdir=/content/ -p 8765:8765 \
		-e PRESET="${PRESET:-medium}" \
		-e ANALYSIS_FRAMES="${ANALYSIS_FRAMES:-50}" \
		-e CROP_SCALE="${CROP_SCALE:-0.75}" \
		-e SCENE_THRESHOLD="${SCENE_THRESHOLD:-0.2}" \
		-e SEGMENT_DURATION="${SEGMENT_DURATION:-5.0}" \
		nickborgers/smart-crop-video "$input" "$output" "$aspect"
}

function update_pdf() {
	docker run --rm -t --volume=$(pwd):/content/ --workdir=/content/ --network=none nickborgers/update-pdf ash -c "gs -sDEVICE=pdfwrite -dCompatibilityLevel=1.4 -o /content/1_4.\"$1\" /content/\"$1\""
}

function md_to_pdf() {
	docker run --rm -t --volume=$(pwd):/data/ --workdir=/data/ --network=none ghcr.io/nickborgers/util/md-to-pdf:latest "$1" "${2:-${1%.md}.pdf}"
}

function get_docker_pids() {
	docker ps --format '{{.ID}} {{.Names}}' | while read cid cname; do \
	  for pid in $(docker inspect --format '{{.State.Pid}}' "$cid"); do \
	    uid=$(awk '/^Uid:/ {print $2}' /proc/$pid/status 2>/dev/null); \
	    user=$(getent passwd "$uid" | cut -d: -f1); \
	    [ -z "$user" ] && user="(unknown)"; \
	    echo "$cname $uid $user $pid"; \
	  done; \
	done
}

function network_blip() {
    LOGFILE="/tmp/network_blips.log"
    {
        set -x

        date

        # Determine OS
        if [[ $(uname) == "Darwin" ]]; then
            # macOS: get default gateway
            GATEWAY=$(route -n get default | awk '/gateway/ {print $2}')
            ifconfig
            netstat -rn
        else
            # Linux: get default gateway
            GATEWAY=$(ip route | awk '/^default/ {print $3}')
            ip addr
            ip route
        fi

        arp -a

        ping -c 2 -t 1 8.8.8.8
        ping -c 2 -t 1 $GATEWAY

        set +x
    } >>"$LOGFILE" 2>&1
}

# Add mise shims to PATH if present (provides node/npm for devcontainer CLI).
# Using shims instead of `mise activate` so node resolves inside function bodies,
# not just after the next prompt fires (activate uses PROMPT_COMMAND hook).
if [ -d "$HOME/.local/share/mise/shims" ]; then
	case ":$PATH:" in
		*":$HOME/.local/share/mise/shims:"*) ;;
		*) export PATH="$HOME/.local/share/mise/shims:$PATH" ;;
	esac
fi

function _ensure_devcontainer_cli() {
	if command -v devcontainer &> /dev/null; then
		return 0
	fi
	echo "devcontainer CLI not found, installing..."
	if ! command -v mise &> /dev/null; then
		if [[ "$(uname)" == "Darwin" ]]; then
			brew install mise || { echo "Failed to install mise"; return 1; }
		else
			sudo apt-get update && sudo apt-get install -y gpg sudo wget curl && \
			sudo install -dm 755 /etc/apt/keyrings && \
			wget -qO - https://mise.jdx.dev/gpg-key.pub | gpg --dearmor | sudo tee /etc/apt/keyrings/mise-archive-keyring.gpg 1> /dev/null && \
			echo "deb [signed-by=/etc/apt/keyrings/mise-archive-keyring.gpg arch=amd64] https://mise.jdx.dev/deb stable main" | sudo tee /etc/apt/sources.list.d/mise.list && \
			sudo apt-get update && sudo apt-get install -y mise || { echo "Failed to install mise"; return 1; }
		fi
	fi
	mise use --global node@lts || { echo "Failed to install node via mise"; return 1; }
	# Ensure mise shims are on PATH for the rest of this shell so node/npm/devcontainer
	# resolve immediately (without waiting for PROMPT_COMMAND).
	if [ -d "$HOME/.local/share/mise/shims" ]; then
		case ":$PATH:" in
			*":$HOME/.local/share/mise/shims:"*) ;;
			*) export PATH="$HOME/.local/share/mise/shims:$PATH" ;;
		esac
	fi
	npm config set prefix ~/.local && \
	npm install -g @devcontainers/cli || { echo "Failed to install devcontainer CLI"; return 1; }
}

# Where this checkout lives. The rc file sources the profile by absolute path,
# so bash can locate itself; zsh has no BASH_SOURCE, hence the fallback. Set
# UTIL_DIR yourself if the checkout is somewhere else.
if [ -z "${UTIL_DIR:-}" ]; then
	if [ -n "${BASH_SOURCE:-}" ]; then
		UTIL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
	else
		UTIL_DIR="$HOME/code/util"
	fi
	export UTIL_DIR
fi

# The account a devcontainer runs as. Nearly every image built on the
# devcontainers base images uses `vscode`; override for one that does not.
: "${UTIL_DEVCONTAINER_USER:=vscode}"

# Where the container's sanitized copy of the host's Codex login lives. Not under
# ~/.codex, so it can be mounted without exposing the host login beside it.
function _codex_container_auth_file() {
	echo "${UTIL_CODEX_AUTH_FILE:-$HOME/.config/util/codex-auth.json}"
}

# Derive the container's Codex login from the host's, with no prompts.
#
# Codex has the same hazard as Claude: a ChatGPT login holds a refresh token
# that rotates on use, so a container refreshing from a shared copy can log the
# host out. A read-only mount does not help, as the refresh happens over the
# network before any write. So the container gets a copy whose refresh_token is
# an empty string: Codex still reads it as a login and uses the access token
# (valid about 10 days), but any attempt to refresh fails instead of rotating
# anything. The key must stay present - Codex rejects a file without it.
# An API-key login does not rotate, so that file is handed over unchanged.
#
# The file is rewritten in place (same inode) so running containers see it.
# Takes the host's token as it is, so run codex on the host if it has expired.
function _ensure_codex_container_auth() {
	local auth="$HOME/.codex/auth.json"
	local file mode out exp now
	file="$(_codex_container_auth_file)"
	[ -r "$auth" ] || return 0

	if command -v jq &>/dev/null; then
		mode="$(jq -r '.auth_mode // empty' "$auth" 2>/dev/null)"
	elif command -v python3 &>/dev/null; then
		mode="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("auth_mode") or "")' "$auth" 2>/dev/null)"
	else
		return 0
	fi

	if [ "$mode" = "chatgpt" ]; then
		exp="$(_codex_token_expiry "$auth")"
		now="$(date +%s)"
		if [ -n "$exp" ] && [ "$exp" -le "$now" ] 2>/dev/null; then
			echo "The host Codex token has expired; run codex on the host, then dcs again." >&2
			echo "  The container will need its own login until then." >&2
			return 0
		fi
		if command -v jq &>/dev/null; then
			out="$(jq '.tokens.refresh_token = ""' "$auth" 2>/dev/null)"
		else
			out="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d.setdefault("tokens",{})["refresh_token"]=""; print(json.dumps(d))' "$auth" 2>/dev/null)"
		fi
	else
		out="$(cat "$auth")"
	fi
	[ -n "$out" ] || return 0

	mkdir -p "$(dirname "$file")" && chmod 700 "$(dirname "$file")"
	( umask 077; printf '%s\n' "$out" >"$file" )
	if [ -n "${exp:-}" ]; then
		echo "Container Codex login refreshed from the host; valid for about $(( (exp - now) / 3600 ))h." >&2
	fi
}

# Prints the access token's expiry (epoch seconds) from its JWT payload, or
# nothing if it cannot be read. Decoded locally; no network.
function _codex_token_expiry() {
	local payload
	if command -v jq &>/dev/null; then
		payload="$(jq -r '.tokens.access_token // empty' "$1" 2>/dev/null | cut -d. -f2 | tr '_-' '/+')"
		[ -n "$payload" ] || return 0
		printf '%s==' "$payload" | base64 -d 2>/dev/null | jq -r '.exp // empty' 2>/dev/null
	elif command -v python3 &>/dev/null; then
		python3 -c 'import json,sys,base64
t=json.load(open(sys.argv[1])).get("tokens",{}).get("access_token","")
p=t.split(".")[1] if t.count(".")>=2 else ""
print(json.loads(base64.urlsafe_b64decode(p+"=="*2)).get("exp","") if p else "")' "$1" 2>/dev/null
	fi
}

# The folder name Claude Code gives a workspace under ~/.claude/projects: the
# absolute path with every non-alphanumeric character turned into a dash.
function _claude_project_key() {
	local abs
	abs="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
	printf '%s' "$abs" | sed 's/[^A-Za-z0-9]/-/g'
}

# The host folder mounted as a project's ~/.claude/projects in its container.
function _claude_session_store() {
	printf '%s' "$HOME/.claude-devcontainer/$1/projects"
}

# Copy the files under $1 into $2, except where $2 has one at least as new. $3,
# if set, is a subfolder to leave out. Fails if anything could not be copied.
function _merge_sessions() {
	local src="$1" dest="$2" omit="${3:-}" list file rc=0
	list="$(mktemp)" || return 1
	# Listed to a file first: a pipe would hide a failed find.
	find "$src" -type f >"$list" || rc=1
	while IFS= read -r file; do
		file="${file#"$src"/}"
		[ -n "$omit" ] && [ "${file#"$omit"/}" != "$file" ] && continue
		[ -e "$dest/$file" ] && [ ! "$src/$file" -nt "$dest/$file" ] && continue
		mkdir -p "$(dirname "$dest/$file")" && cp -p "$src/$file" "$dest/$file" || rc=1
	done <"$list"
	rm -f "$list"
	return $rc
}

# Show the host the worktree sessions in a project's store: link each folder into
# ~/.claude/projects. Where the host has a folder of its own, that one is mounted
# over the store's, so copy the store's sessions into it.
function _link_worktree_sessions() {
	local dir host
	while IFS= read -r dir; do
		host="$HOME/.claude/projects/${dir##*/}"
		if [ -L "$host" ]; then
			continue
		elif [ -d "$host" ]; then
			_merge_sessions "$dir" "$host" || echo "Some sessions in $dir could not be copied to $host." >&2
		elif [ ! -e "$host" ]; then
			ln -s "$dir" "$host"
		fi
	done < <(find "$(_claude_session_store "$1")" -mindepth 1 -maxdepth 1 -type d -name "$1--claude-worktrees-*" 2>/dev/null)
}

# Before dcr removes a container made without the session store, copy out the
# session folders that exist only inside it. Fails if they cannot be copied, so
# that dcr stops instead of deleting them. Files the host has a newer copy of
# are left alone.
function _rescue_container_sessions() {
	local workspace="$1" abs key store projects cid cids tmp dir dest err mounts config made omit
	local -a skip
	[ "${UTIL_SHARE_MEMORY:-rw}" != none ] && [ "${UTIL_SHARE_SESSIONS:-rw}" != none ] || return 0
	_devcontainer_isolated "$workspace" && return 0
	command -v docker &>/dev/null || return 0
	abs="$(cd "$workspace" 2>/dev/null && pwd -P)" || return 0
	key="$(_claude_project_key "$workspace")" || return 0
	store="$(_claude_session_store "$key")"
	projects="/home/$UTIL_DEVCONTAINER_USER/.claude/projects"
	cids="$(docker ps -aq --filter "label=devcontainer.local_folder=$abs")" || return 1
	config="$abs/.devcontainer/devcontainer.json"
	[ -f "$config" ] || config="$abs/.devcontainer.json"
	while IFS= read -r cid; do
		[ -n "$cid" ] || continue
		# One checkout can have several configurations, each with its own
		# container. dcr replaces only the default one's.
		made="$(docker inspect -f '{{index .Config.Labels "devcontainer.config_file"}}' "$cid")" || return 1
		case "$made" in "$config") ;; "$abs"/*) continue ;; esac
		mounts="$(docker inspect -f '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' "$cid")" || return 1
		grep -qxF -- "$projects" <<<"$mounts" && continue
		# The project's own folder is on the host already, unless this container
		# was made without that mount too.
		skip=()
		grep -qxF -- "$projects/$key" <<<"$mounts" \
			&& skip=(--exclude "projects/$key" --exclude "projects/$key/*")
		# Stopped first, so no session is still being written while it is copied.
		docker stop "$cid" >/dev/null || return 1
		mkdir -p "$store" && tmp="$(mktemp -d "${store%/*}/rescue.XXXXXX")" || return 1
		if ! (set -o pipefail; docker cp "$cid:$projects" - 2>"$tmp/err" \
			| tar -xf - -C "$tmp" ${skip[@]+"${skip[@]}"}); then
			err="$(cat "$tmp/err")"
			rm -rf "$tmp"
			case "$err" in *"Could not find the file"*|*"No such container:path"*) continue ;; esac
			echo "Could not copy the Claude sessions out of container $cid; not recreating it. $err" >&2
			echo "  dcs starts it again. To discard those sessions: docker rm -f $cid" >&2
			return 1
		fi
		if ! find "$tmp/projects" -mindepth 1 -maxdepth 1 -type d >"$tmp/dirs"; then
			echo "Could not list the sessions of container $cid; not recreating it. The copies are in $tmp" >&2
			return 1
		fi
		while IFS= read -r dir; do
			dest="$store/${dir##*/}"
			omit=""
			case "${dir##*/}" in
				"$key")
					dest="$HOME/.claude/projects/$key"
					[ "${UTIL_SHARE_MEMORY:-rw}" = ro ] && omit=memory ;;
				"$key--claude-worktrees-"*)
					[ -d "$HOME/.claude/projects/${dir##*/}" ] && dest="$HOME/.claude/projects/${dir##*/}" ;;
			esac
			if ! _merge_sessions "$dir" "$dest" "$omit"; then
				echo "Could not save Claude sessions to $dest; not recreating the container." >&2
				echo "  The copies are in $tmp" >&2
				return 1
			fi
			echo "Saved Claude sessions from the old container: ${dir##*/}" >&2
		done <"$tmp/dirs"
		rm -rf "$tmp"
	done <<<"$cids"
}

# True when a project must get nothing from this host: no logins, no tokens, no
# Claude/Codex state, and no /util, which is writable and which host shells source.
# The project asks for it in its devcontainer.json:
#   "customizations": { "util": { "isolated": true } }
# Such a project must also mount its own .devcontainer read-only, or code in the
# container could remove the setting. The devcontainer CLI does the parsing, because
# the file allows comments. It is only asked when the word appears, and a file that
# cannot be read counts as isolated: withholding logins is the safe mistake.
function _devcontainer_isolated() {
	local workspace="$1" json
	grep -qs '"isolated"' "$workspace/.devcontainer/devcontainer.json" \
		"$workspace/.devcontainer.json" || return 1
	json="$(devcontainer read-configuration --workspace-folder "$workspace" 2>/dev/null)"
	[ "$(jq -r '.configuration | if type == "object" then .customizations.util.isolated == true else "unreadable" end' \
		<<<"$json" 2>/dev/null)" != false ]
}

# Sets _DC_MOUNTS to the bind mounts every container should get.
#
# A devcontainer is otherwise whatever its base image shipped: no profile, no
# tmux config, and none of the agent CLIs - a project's devcontainer.json
# describes that project, not this machine, and should not have to know about
# either. So mount this checkout and let its bootstrap run inside.
#
# Credentials are never mounted from ~/.claude or ~/.codex: the container
# installs its own plugins and settings, and those must not write back over the
# host's. Both CLIs rotate refresh tokens, so containers get derived files with
# no usable refresh token instead (see the _ensure_*_container_* helpers).
function _devcontainer_util_mounts() {
	local workspace="${1:-.}"
	_DC_MOUNTS=()
	local home="/home/$UTIL_DEVCONTAINER_USER" rel

	# The devcontainer CLI has no runtime or DNS flag, so route its docker calls
	# through a wrapper that adds them: Kata microVM isolation when Docker has it
	# registered, Tailscale DNS when this host has Tailscale. Both auto-detect and
	# pass through untouched otherwise; see lib/docker-runtime.sh.
	if [ -x "$UTIL_DIR/lib/docker-runtime.sh" ]; then
		_DC_MOUNTS+=(--docker-path "$UTIL_DIR/lib/docker-runtime.sh")
	fi

	# The runtime wrapper above still applies; everything below is host data.
	if _devcontainer_isolated "$workspace"; then
		echo "Isolated project: no host credentials, agent state or /util are mounted." >&2
		return 0
	fi

	# Only mount a real checkout. Docker creates a missing bind source as a
	# root-owned directory on the host, so a wrong UTIL_DIR - the zsh fallback
	# on a machine that keeps the checkout elsewhere, say - would silently
	# litter one and mount an empty /util. The bootstrap tolerates the absence;
	# a root-owned ~/code/util that later blocks a clone is worse.
	if [ -x "$UTIL_DIR/linux_install.sh" ]; then
		_DC_MOUNTS+=(--mount "type=bind,source=$UTIL_DIR,target=/util")
	else
		echo "util checkout not found at $UTIL_DIR; container gets no profile or agent CLIs." >&2
		echo "  Set UTIL_DIR to the checkout to change that." >&2
	fi

	# Mounts that must be read-only are named in lib/docker-runtime.sh, which adds
	# the flag on the docker side: the devcontainer CLI's --mount rejects it.
	#
	# Claude and gh get nothing of the host's login: each project logs in for
	# itself, once, in the persistent mounts below. Never hand a container a secret
	# as an environment variable: the devcontainer CLI probes the container's shell
	# environment and repeats it as `docker exec -e NAME=value`, where every
	# process listing on the host shows it.
	#
	# Codex gets a sanitized copy (see _ensure_codex_container_auth),
	# not ~/.codex/auth.json: the bootstrap links ~/.codex/auth.json to it.
	local codex_file
	codex_file="$(_codex_container_auth_file)"
	if [ -s "$codex_file" ]; then
		_DC_MOUNTS+=(--mount "type=bind,source=$codex_file,target=/run/util/codex-auth.json")
	fi

	# Firecrawl MCP token for this project (firecrawl-mcp on dockergeneric, see
	# host-config-as-code services/applications/firecrawl-mcp). Per project, not
	# per machine: only a project with a host file named after its folder gets
	# one, so each project has its own revocable token. Read-only like every
	# /run/util mount (lib/docker-runtime.sh).
	local fc_proj fc_token
	fc_proj="$workspace"
	[ "$fc_proj" = "." ] && fc_proj="$PWD"
	fc_proj="${fc_proj%/}"
	fc_proj="${fc_proj##*/}"
	fc_token="${UTIL_FIRECRAWL_TOKEN_DIR:-$HOME/.config/util}/firecrawl-mcp-token-$fc_proj"
	if [ -n "$fc_proj" ] && [ -s "$fc_token" ]; then
		_DC_MOUNTS+=(--mount "type=bind,source=$fc_token,target=/run/util/firecrawl-mcp-token")
	fi

	# Host-authored Claude config the bootstrap cannot recreate: global
	# CLAUDE.md, hand-written agents, synced skills. Mounted read-only under a
	# staging path and symlinked into ~/.claude by the bootstrap, rather than over
	# ~/.claude itself - that keeps the container's own installs writable, avoids
	# docker creating root-owned mount points in its home, and never exposes
	# .credentials.json (a readable refresh token is one the container can rotate).
	for rel in "CLAUDE.md" "agents" "skills/synced"; do
		[ -e "$HOME/.claude/$rel" ] || continue
		_DC_MOUNTS+=(--mount "type=bind,source=$HOME/.claude/$rel,target=/host-claude-config/$rel")
	done

	# This project's Claude state: its sessions and its memory. Both are mounted
	# at the path Claude looks in, not symlinked from a staging path: Claude
	# resolves links and then treats the target as outside its memory directory,
	# so every read would need a permission prompt. Docker creates the missing
	# parents as root; the bootstrap hands them back. Only this project's
	# directory is shared, never another project's or the credentials.
	#
	# Sessions: the whole ~/.claude/projects/<key>, read-write. Without it the
	# transcripts live in the container's own filesystem, so dcr - which removes
	# the container - throws away every session, and `claude --resume` on the
	# host cannot see what ran in the container (nor the reverse). The cost: the
	# container, which runs repo code, can write transcripts the host may later
	# resume. Opt out with UTIL_SHARE_SESSIONS=none, which leaves only memory.
	#
	# Worktrees: Claude keys a session by its working directory, so one started in
	# .claude/worktrees/<name> gets a folder of its own beside <key>. Worktrees
	# come and go while the container runs and mounts cannot, so the parent,
	# ~/.claude/projects, is a per-project host folder too (the store). It catches
	# every session folder without showing the container other projects' ones.
	# Worktree folders already in the host's ~/.claude/projects are mounted on
	# top; those in the store are linked from there, so the host can resume them.
	#
	# Memory: knowledge a project depends on (how to read its logs, say) lives
	# there, and a container that cannot see it cannot do the work. Read-write on
	# purpose: it is plain markdown, and what the agent learns in the container
	# should outlive it. Still mounted on its own, inside the sessions mount, so
	# UTIL_SHARE_MEMORY=ro can make just it read-only (applied in
	# lib/docker-runtime.sh, like the other read-only mounts). The memory lives
	# inside the project directory, so UTIL_SHARE_MEMORY=none shares neither.
	local key projdir memdir store wt
	if [ "${UTIL_SHARE_MEMORY:-rw}" != none ] && key="$(_claude_project_key "$workspace")"; then
		projdir="$HOME/.claude/projects/$key"
		memdir="$projdir/memory"
		# Created here if Claude has not run in this project on the host yet:
		# docker would otherwise create the bind source root-owned.
		if [ "${UTIL_SHARE_SESSIONS:-rw}" != none ] \
			&& { [ -d "$projdir" ] || { mkdir -p "$projdir" && chmod 700 "$projdir"; }; }; then
			store="$(_claude_session_store "$key")"
			# The folders mounted inside the store must exist in it first, or
			# docker creates them there root-owned.
			if mkdir -p "$store/$key" && chmod 700 "${store%/*}" "$store"; then
				_link_worktree_sessions "$key"
				_DC_MOUNTS+=(--mount "type=bind,source=$store,target=$home/.claude/projects")
				while IFS= read -r wt; do
					mkdir -p "$store/${wt##*/}" || continue
					_DC_MOUNTS+=(--mount "type=bind,source=$wt,target=$home/.claude/projects/${wt##*/}")
				done < <(find "$HOME/.claude/projects" -mindepth 1 -maxdepth 1 -type d -name "$key--claude-worktrees-*" | sort)
			fi
			_DC_MOUNTS+=(--mount "type=bind,source=$projdir,target=$home/.claude/projects/$key")
		fi
		if [ -d "$memdir" ]; then
			_DC_MOUNTS+=(--mount "type=bind,source=$memdir,target=$home/.claude/projects/$key/memory")
		fi
	fi

	# This project's own Claude login. The container does its own /login, once per
	# project: a separate login has its own refresh-token family, so the container
	# refreshes it without disturbing the host's, and a full-scope login is what
	# /remote-control needs. It lives here, per project on the host, so it survives
	# dcr. Opt out with UTIL_CLAUDE_LOGIN=none.
	#
	# The file itself is mounted at ~/.claude/.credentials.json, not a directory
	# with a symlink pointing into it. Claude saves credentials by writing a temp
	# file and renaming it over the path, which replaces a symlink with a regular
	# file in the container, so the login and every refresh after it never reach
	# the host, and dcr throws them away. Renaming onto a bind-mounted file fails
	# with EBUSY, and Claude falls back to writing it in place, which does reach
	# the host. The file must exist first: docker would create a missing bind
	# source as a directory. Empty means "no login": Claude reports not logged in.
	local loginkey logindir logincred
	if [ "${UTIL_CLAUDE_LOGIN:-persist}" != none ] && loginkey="$(_claude_project_key "$workspace")"; then
		logindir="$HOME/.claude-devcontainer/$loginkey"
		logincred="$logindir/.credentials.json"
		mkdir -p "$logindir" && chmod 700 "$HOME/.claude-devcontainer" "$logindir" \
			&& { [ -f "$logincred" ] || ( umask 077; : >"$logincred" ); } \
			&& _DC_MOUNTS+=(--mount "type=bind,source=$logincred,target=$home/.claude/.credentials.json")
	fi

	# This project's own Codex home, the same idea: the container runs `codex login`
	# once per project and refreshes its own token family, so it never rotates the
	# host's. Kept per project on the host so it survives dcr. Until it holds a
	# real login, the profile seeds it from the read-only sanitized host copy
	# (_link_codex_login). Opt out with UTIL_CODEX_LOGIN=none.
	#
	# Mounted as the whole ~/.codex, not a dir behind an auth.json symlink: a
	# ChatGPT login (and its refreshes) saves by renaming a temp file over
	# auth.json, which replaced the link and kept the login in the container. A
	# rename inside a bind-mounted directory lands on the host. Nothing else
	# writes ~/.codex at bootstrap, so the cost is only that this project's Codex
	# sessions and history persist too.
	local cxkey cxdir
	if [ "${UTIL_CODEX_LOGIN:-persist}" != none ] && cxkey="$(_claude_project_key "$workspace")"; then
		cxdir="$HOME/.codex-devcontainer/$cxkey"
		mkdir -p "$cxdir" && chmod 700 "$HOME/.codex-devcontainer" "$cxdir" \
			&& _DC_MOUNTS+=(--mount "type=bind,source=$cxdir,target=$home/.codex")
	fi

	# This project's own GitHub login, the same idea: run `gh auth login` in the
	# container once per project. gh reads it from its config file, so the token is
	# never in the environment, and git uses it through gh (lib/gh-cli.sh). Kept per
	# project on the host so it survives dcr. Opt out with UTIL_GH_LOGIN=none.
	local ghkey ghdir
	if [ "${UTIL_GH_LOGIN:-persist}" != none ] && ghkey="$(_claude_project_key "$workspace")"; then
		ghdir="$HOME/.gh-devcontainer/$ghkey"
		if mkdir -p "$ghdir" && chmod 700 "$HOME/.gh-devcontainer" "$ghdir"; then
			_DC_MOUNTS+=(--mount "type=bind,source=$ghdir,target=$home/.config/gh")
			if [ ! -s "$ghdir/hosts.yml" ]; then
				echo "This project has no GitHub login yet. Inside the container, once: gh auth login" >&2
			fi
		fi
	fi

	# A login alone does not spare you onboarding: that state lives in
	# ~/.claude.json. That file also holds per-path project history and the
	# container's own MCP config, so it is mounted aside rather than over the
	# container's copy, and the bootstrap lifts only the identity keys out.
	if [ -f "$HOME/.claude.json" ]; then
		_DC_MOUNTS+=(--mount "type=bind,source=$HOME/.claude.json,target=/host-claude.json")
	fi
}

# Run the bootstrap inside the container, once per container. Stamped because
# `dcs` reuses a running container, and re-running plugin installs on every
# attach would put a network round trip in front of every shell.
# UTIL_FORCE_BOOTSTRAP=1 re-runs it anyway.
function _devcontainer_util_bootstrap() {
	local workspace="$1" key
	# No /util to bootstrap from, on purpose.
	_devcontainer_isolated "$workspace" && return 0
	key="$(_claude_project_key "$workspace")"
	devcontainer exec --workspace-folder "$workspace" bash -lc '
		stamp="$HOME/.util-bootstrapped"
		if [ -e "$stamp" ] && [ -z "$1" ]; then exit 0; fi
		if [ ! -x /util/linux_install.sh ]; then
			# Mounts are fixed when a container is created, so a container that
			# something else brought up - an editor, a plain devcontainer up -
			# can never gain /util. Recreating is the only fix, so say so
			# rather than leaving a shell with no claude and no explanation.
			echo "util is not mounted at /util; skipping bootstrap." >&2
			echo "  This container was not created by dcs/dcr. Run dcr to recreate it." >&2
			exit 0
		fi
		# Bind-mounting a credential file makes the daemon create its parent
		# directory as root. Hand those back before anything tries to write a
		# settings file into them. Non-recursive on purpose: the mounted files
		# belong to the host, and chowning through a bind mount would retitle
		# them there too.
		sudo chown "$(id -u):$(id -g)" "$HOME/.claude" 2>/dev/null || true
		# ~/.codex may itself be the per-project mount, so only when docker made it.
		if [ "$(stat -c %u "$HOME/.codex" 2>/dev/null)" = 0 ]; then
			sudo chown "$(id -u):$(id -g)" "$HOME/.codex" 2>/dev/null || true
		fi
		# Likewise ~/.config, the parent of the mounted gh login.
		if [ "$(stat -c %u "$HOME/.config" 2>/dev/null)" = 0 ]; then
			sudo chown "$(id -u):$(id -g)" "$HOME/.config" 2>/dev/null || true
		fi
		# Codex reads its login through a link to the read-only sanitized copy
		# (empty refresh token), so it can use the access token but never rotate.
		# With a per-project login mounted, the profile manages the login instead;
		# linking there would replace the host copy of a real login with a link.
		if [ -e /run/util/codex-auth.json ] && [ ! -d /host-codex-login ] \
			&& ! grep -qF " $HOME/.codex " /proc/self/mountinfo 2>/dev/null; then
			mkdir -p "$HOME/.codex"
			ln -sf /run/util/codex-auth.json "$HOME/.codex/auth.json"
		fi
		# Link the read-only host Claude config (see _devcontainer_util_mounts)
		# into place. Never replaces anything the container already has.
		if [ -d /host-claude-config ]; then
			for rel in CLAUDE.md agents skills/synced; do
				[ -e "/host-claude-config/$rel" ] || continue
				[ -e "$HOME/.claude/$rel" ] || [ -L "$HOME/.claude/$rel" ] && continue
				mkdir -p "$HOME/.claude/$(dirname "$rel")"
				ln -s "/host-claude-config/$rel" "$HOME/.claude/$rel"
			done
		fi
		# The shared project state is mounted into ~/.claude/projects/<key>, so
		# docker created the parents as root. Hand them back, non-recursively, or
		# Claude cannot write its own files there. <key> itself is chowned only
		# when docker made it (memory shared, sessions not): when it is the host
		# directory, chowning would retitle it on the host too.
		if [ -n "$2" ] && [ -d "$HOME/.claude/projects/$2" ]; then
			sudo chown "$(id -u):$(id -g)" "$HOME/.claude/projects" 2>/dev/null || true
			if [ "$(stat -c %u "$HOME/.claude/projects/$2" 2>/dev/null)" = 0 ]; then
				sudo chown "$(id -u):$(id -g)" "$HOME/.claude/projects/$2" 2>/dev/null || true
			fi
		fi
		UTIL_SKIP_PACKAGES=1 /util/linux_install.sh && touch "$stamp"
	' util-bootstrap "${UTIL_FORCE_BOOTSTRAP:-}" "$key"
}

# Mounts are fixed when a container is created, so `dcs` reusing a container that
# predates a mount - an older profile in an open shell, an editor that brought it
# up - gives a shell that silently lacks it (project memory, the Claude token).
# Say so, and what to do. Warns only: recreating loses the container's own state.
function _devcontainer_util_warn_stale() {
	local workspace="$1" abs cid have want missing="" i arg
	abs="$(cd "$workspace" 2>/dev/null && pwd -P)" || return 0
	command -v docker &>/dev/null || return 0
	cid="$(docker ps -q --filter "label=devcontainer.local_folder=$abs" 2>/dev/null | head -1)"
	[ -n "$cid" ] || return 0
	have="$(docker inspect -f '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' "$cid" 2>/dev/null)"
	[ -n "$have" ] || return 0
	for i in "${!_DC_MOUNTS[@]}"; do
		[ "${_DC_MOUNTS[$i]}" = "--mount" ] || continue
		arg="${_DC_MOUNTS[$((i + 1))]}"
		want="$(printf '%s' "$arg" | sed -n 's/.*target=\([^,]*\).*/\1/p')"
		[ -n "$want" ] || continue
		grep -qxF -- "$want" <<<"$have" || missing="$missing $want"
	done
	if [ -n "$missing" ]; then
		echo "This container was created without:$missing" >&2
		echo "  Mounts are fixed at creation, so dcs cannot add them. Run dcr to recreate it." >&2
		echo "  (If you just updated util, run: source $UTIL_DIR/profile)" >&2
	fi
}

function dcs() {
	_ensure_devcontainer_cli || return 1
	local workspace="${1:-.}"
	_ensure_codex_container_auth
	_devcontainer_util_mounts "$workspace"
	_devcontainer_util_warn_stale "$workspace"
	devcontainer up --workspace-folder "$workspace" "${_DC_MOUNTS[@]}" && \
	_devcontainer_util_bootstrap "$workspace" && \
	devcontainer exec --workspace-folder "$workspace" bash
}

function dcr() {
	_ensure_devcontainer_cli || return 1
	local workspace="${1:-.}"
	_ensure_codex_container_auth
	_rescue_container_sessions "$workspace" || return 1
	_devcontainer_util_mounts "$workspace"
	devcontainer up --workspace-folder "$workspace" --remove-existing-container "${_DC_MOUNTS[@]}" && \
	_devcontainer_util_bootstrap "$workspace" && \
	devcontainer exec --workspace-folder "$workspace" bash
}

function mosht() {
	local host="$1"
	local session="${2:-main}"
	if [ -z "$host" ]; then
		echo "Usage: mosht <host> [session-name]"
		return 1
	fi
	ssh "$host" "pkill mosh-server; true"
	# Show "<host>" in the terminal tab. tmux runs on the remote,
	# so it can't know the alias we typed here; pass it in via set-titles-string.
	# Create the session detached first: set-option needs a running tmux server,
	# and on a fresh server it would fail before new-session ever started one.
	# mosh-client prefixes remote titles with "[mosh] " unless told not to.
	MOSH_TITLE_NOPREFIX=1 mosh "$host" -- bash -c "tmux new-session -d -s $session 2>/dev/null; tmux set-option -g set-titles on; tmux set-option -g set-titles-string '$host'; tmux attach -t $session"
}

function ett() {
	local host="$1"
	local session="${2:-main}"
	if [ -z "$host" ]; then
		echo "Usage: ett <host> [session-name]"
		return 1
	fi
	et "$host" -c "tmux attach -t $session || tmux new-session -s $session"
}

function publish_report() {
	if [ -z "$1" ]; then
		echo "Usage: publish_report <file-or-dir> [remote-path]"
		echo "Examples:"
		echo "  publish_report report.html"
		echo "  publish_report report.html 2026-05/weekly.html"
		echo "  publish_report ./output-dir/ reports/q2"
		return 1
	fi
	local remote_dir="/opt/dockergeneric/reports/html"
	if [ -n "$2" ]; then
		ssh dockergeneric "mkdir -p '$remote_dir/$(dirname "$2")'" && \
		scp -r "$1" "dockergeneric:$remote_dir/$2"
	else
		scp -r "$1" "dockergeneric:$remote_dir/"
	fi
}

alias claude-yolo='claude --dangerously-skip-permissions'
alias codex-yolo='codex --dangerously-bypass-approvals-and-sandbox'

# Inside a devcontainer, look after the per-project Claude login dcs/dcr mounted
# (see _devcontainer_util_mounts). Runs in every shell, not just the bootstrap.
#
# Current containers have the login file bind-mounted at ~/.claude/.credentials.json,
# so Claude's own writes reach the host and there is nothing to link. The one job
# left is clearing a stub with empty tokens (left by a failed refresh), so /login
# starts clean. It is truncated,
# not removed: a bind-mounted file cannot be unlinked.
#
# Containers created before that mount have the login dir at /host-claude-login
# instead, linked from ~/.claude. Claude replaces that link with a regular file
# when it saves, so the file is moved into the mount and the link restored here.
# That only happens when a shell starts, so run dcr to move such a container to
# the file mount.
function _link_claude_login() {
	local dir=/host-claude-login cred="$HOME/.claude/.credentials.json"
	if grep -qF " $cred " /proc/self/mountinfo 2>/dev/null; then
		if [ -s "$cred" ] && ! grep -Eq '"refreshToken" *: *"[^"]+"' "$cred" 2>/dev/null; then
			: >"$cred"
		fi
		return 0
	fi
	[ -d "$dir" ] || return 0
	mkdir -p "$HOME/.claude" || return 0
	if [ -f "$cred" ] && [ ! -L "$cred" ]; then
		cp -f "$cred" "$dir/.credentials.json" && chmod 600 "$dir/.credentials.json" && rm -f "$cred"
	fi
	# A stub with empty tokens (left by a failed refresh) is no login. Drop it so
	# /login starts clean.
	if [ -f "$dir/.credentials.json" ] \
		&& ! grep -Eq '"refreshToken" *: *"[^"]+"' "$dir/.credentials.json" 2>/dev/null; then
		rm -f "$dir/.credentials.json"
	fi
	ln -sfn "$dir/.credentials.json" "$cred"
}
_link_claude_login

# Codex counterpart of _link_claude_login: ~/.codex is the per-project Codex home
# dcs/dcr mounted. A login with no refresh token and no API key (nothing yet, or
# the sanitized host copy, which cannot rotate) is replaced from the host copy on
# every shell, so a fresh host token flows in until the container does its own
# `codex login`; after that the container's login is left alone.
#
# Containers created before ~/.codex was mounted whole have the login dir at
# /host-codex-login instead, linked from ~/.codex/auth.json; Codex replaces that
# link when it saves, so the file is moved back here. Run dcr to leave that.
function _link_codex_login() {
	local dir=/host-codex-login auth="$HOME/.codex/auth.json" seed=/run/util/codex-auth.json
	if grep -qF " $HOME/.codex " /proc/self/mountinfo 2>/dev/null; then
		if [ -r "$seed" ] \
			&& ! grep -Eq '"(refresh_token|OPENAI_API_KEY)" *: *"[^"]+"' "$auth" 2>/dev/null; then
			rm -f "$auth" && cp -f "$seed" "$auth" && chmod 600 "$auth"
		fi
		return 0
	fi
	[ -d "$dir" ] || return 0
	mkdir -p "$HOME/.codex" || return 0
	if [ -f "$auth" ] && [ ! -L "$auth" ]; then
		cp -f "$auth" "$dir/auth.json" && chmod 600 "$dir/auth.json" && rm -f "$auth"
	fi
	if [ -r "$seed" ] \
		&& ! grep -Eq '"(refresh_token|OPENAI_API_KEY)" *: *"[^"]+"' "$dir/auth.json" 2>/dev/null; then
		cp -f "$seed" "$dir/auth.json" && chmod 600 "$dir/auth.json"
	fi
	ln -sfn "$dir/auth.json" "$auth"
}
_link_codex_login
