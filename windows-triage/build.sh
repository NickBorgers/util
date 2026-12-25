#!/bin/bash
# Build dist/site: a download page plus one ready-to-run kit per Windows CPU type.
# The model address is written into the kit here, so it never enters this repo.
#
# Usage: ./build.sh <site-url> [model-api-url]     (API default: <site-url>/v1)
set -euo pipefail
cd "$(dirname "$0")"
[ $# -ge 1 ] || { sed -n '2,5s/^# \{0,1\}//p' "$0"; exit 1; }
site="${1%/}"; api="${2:-$site/v1}"

PI_VERSION=1.11.0
PI_SHA_x64=551ef784e8cb1e9ad72fe0ba266302072517794e695db2463c1b6f5a39115811
PI_SHA_arm64=83f550a7f79a390394ece85068c71aae527a70c9282040db0af3253eac846464

fetch() { curl -fsSL --retry 5 --retry-all-errors -C - -o "$1" "$2"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p dist/cache "$work/site"

# Not pinned: Microsoft replaces this file in place. collect.ps1 checks its Microsoft
# signature on the PC before it runs it.
fetch "$work/autoruns.zip" https://download.sysinternals.com/files/Autoruns.zip

for arch in x64 arm64; do
    want="PI_SHA_$arch"; want="${!want}"
    pi="dist/cache/pi-$PI_VERSION-$arch.zip"
    if [ ! -f "$pi" ] || [ "$(sha "$pi")" != "$want" ]; then
        echo "Fetching Pi $PI_VERSION for Windows $arch"
        fetch "$work/pi-$arch.zip" \
            "https://github.com/earendil-works/pi/releases/download/v$PI_VERSION/pi-windows-$arch.zip"
        [ "$(sha "$work/pi-$arch.zip")" = "$want" ] || { echo "Pi $arch checksum mismatch" >&2; exit 1; }
        mv "$work/pi-$arch.zip" "$pi"
    fi
    kit="$work/$arch"
    mkdir -p "$kit/pi" "$kit/sysinternals"
    unzip -q "$pi" -d "$kit/pi"
    [ -f "$kit/pi/pi.exe" ] || { echo "pi.exe is not where the kit expects it" >&2; exit 1; }
    case $arch in x64) exe=autorunsc64.exe ;; arm64) exe=autorunsc64a.exe ;; esac
    unzip -q "$work/autoruns.zip" "$exe" Eula.txt -d "$kit/sysinternals"
    cp -R kit/. "$kit/"
    perl -pi -e "s|__BASE_URL__|$api|g; s|__SITE__|$site|g" "$kit/agent/models.json" \
        "$kit/agent/APPEND_SYSTEM.md" "$kit/collect.ps1" "$kit/start.cmd" "$kit/report.ps1"
    # cmd.exe misreads batch files with Unix line endings.
    perl -pi -e 's/\r?\n/\r\n/' "$kit"/*.cmd "$kit"/*.ps1
    (cd "$kit" && zip -qrX "$work/site/pc-triage-$arch.zip" . -x '*.DS_Store')
done

fill() {
    sed -e "s|__SITE__|$site|g" -e "s|__BASE_URL__|$api|g" \
        -e "s|__SHA_X64__|$(sha "$work/site/pc-triage-x64.zip")|g" \
        -e "s|__SHA_ARM64__|$(sha "$work/site/pc-triage-arm64.zip")|g" "$1"
}
fill web/index.html > "$work/site/index.html"
fill web/install.ps1 > "$work/site/install.txt"   # .txt so PowerShell receives it as text
rm -rf dist/site && mv "$work/site" dist/site
ls -lh dist/site
