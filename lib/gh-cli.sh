#!/bin/bash
# Installs the GitHub CLI where it is missing - which is every devcontainer built
# from a stock base image - and wires git to use it.
#
# Credentials are not handled here: dcs/dcr mount a per-project gh config at
# ~/.config/gh, where `gh auth login`, run once in the container, saves its login.
# The git credential helper below asks gh for it.
#
# Written for bash 3.2.

GH_RELEASES_URL="${GH_RELEASES_URL:-https://github.com/cli/cli/releases}"

# A release tarball under ~/.local: no sudo, no apt repo, works on any distro.
install_gh() {
    if command -v gh &>/dev/null; then
        echo "  gh already installed."
        _configure_gh_git
        return 0
    fi
    [ "$(uname)" = "Linux" ] || { echo "  gh not found; install it with your package manager."; return 0; }

    local arch tag ver tmp
    case "$(uname -m)" in
        x86_64 | amd64) arch=amd64 ;;
        aarch64 | arm64) arch=arm64 ;;
        *) echo "  WARNING: no gh release for $(uname -m); skipping."; return 0 ;;
    esac

    # The redirect from /latest names the tag without touching the rate-limited API.
    tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$GH_RELEASES_URL/latest" 2>/dev/null | sed 's|.*/tag/||')"
    case "$tag" in
        v[0-9]*) ver="${tag#v}" ;;
        *) echo "  WARNING: could not work out the latest gh release; skipping."; return 0 ;;
    esac

    echo "  Installing gh $ver ($arch)..."
    tmp="$(mktemp -d)"
    if curl -fsSL -o "$tmp/gh.tar.gz" "$GH_RELEASES_URL/download/$tag/gh_${ver}_linux_${arch}.tar.gz" \
        && tar -xzf "$tmp/gh.tar.gz" -C "$tmp"; then
        mkdir -p "$HOME/.local/bin"
        install -m 755 "$tmp/gh_${ver}_linux_${arch}/bin/gh" "$HOME/.local/bin/gh"
        PATH="$HOME/.local/bin:$PATH"; export PATH
        echo "  gh installed."
        _configure_gh_git
    else
        echo "  WARNING: gh download failed; skipping."
    fi
    rm -rf "$tmp"
}

# Let git push and pull over https with gh's login. Only inside a container that
# was given the per-project gh config: on a host, the user's own git config stands.
# Written directly rather than with `gh auth setup-git`, which refuses until gh is
# logged in, and the bootstrap runs before the first `gh auth login`.
_configure_gh_git() {
    grep -qF " $HOME/.config/gh " "${GH_MOUNTINFO:-/proc/self/mountinfo}" 2>/dev/null || return 0
    command -v git &>/dev/null || return 0
    local host key
    for host in github.com gist.github.com; do
        key="credential.https://$host.helper"
        # The empty entry clears helpers inherited from the system config.
        git config --global --replace-all "$key" "" \
            && git config --global --add "$key" "!$(command -v gh) auth git-credential" || return 0
    done
    echo "  git credential helper set to gh."
}
