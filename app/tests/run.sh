#!/bin/bash
# Builds the app's code with the tests in this folder and runs them. Nothing here touches your projects or settings:
# everything goes to a temporary folder, which is also the tests' home folder.
#   app/tests/run.sh [scratch folder] [names of tests…]
# DEMOIT_RELEASE=1 builds with the Release optimizations, for measuring. Give it a scratch folder of its own.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; app="$(dirname "$here")"
work="${1:-$(mktemp -d)}"; shift || true
mkdir -p "$work/src" "$work/obj" "$work/Contents/Helpers"
# The app's own FFmpeg, where the code looks for it first. Without one, Homebrew's is used.
[[ -x "$app/ffmpeg/bin/ffmpeg" ]] && ln -sf "$app/ffmpeg/bin/ffmpeg" "$work/Contents/Helpers/ffmpeg"
for f in "$app"/*.swift "$here"/*.swift; do
    n="$work/src/$(basename "$f")"
    sed 's/^@main$//; s/^@main struct/struct/' "$f" > "$n.new"
    # Unchanged files keep their dates, so only what changed is compiled again.
    if cmp -s "$n.new" "$n"; then rm "$n.new"; else mv "$n.new" "$n"; fi
done
( cd "$work" && python3 -I - <<'P'
import json,glob,os
json.dump({**{f:{"object":"obj/"+os.path.basename(f)[:-6]+".o","swift-dependencies":"obj/"+os.path.basename(f)[:-6]+".swiftdeps"} for f in sorted(glob.glob("src/*.swift"))},"":{"swift-dependencies":"obj/all.swiftdeps"}},open("map.json","w"))
P
xcrun swiftc -swift-version 5 -module-name DemoItTests "$([[ -n "${DEMOIT_RELEASE:-}" ]] && echo -O || echo -Onone)" -incremental -j "$(sysctl -n hw.ncpu)" -suppress-warnings \
    -target arm64-apple-macos26.0 -output-file-map map.json src/*.swift -o tests )
export DEMOIT_FIXTURE="$work/fixture"
run() { mkdir -p "$work/home-$1/Movies"; CFFIXED_USER_HOME="$work/home-$1" "$work/tests" "$@"; }
groups=("$@"); [[ $# -gt 0 ]] || groups=(cuts sync together sound transcript export pictures)
# The spoken recording is made once, then the groups run side by side, each with a home folder of its own.
run prepare > "$work/prepare.log" 2>&1 || { cat "$work/prepare.log"; exit 1; }
# Stopped early, it takes the tests with it: one left running holds on to the Mac's video decoders.
trap 'for p in "${pids[@]}"; do pkill -P "$p" || true; done' EXIT; trap 'exit 130' INT TERM HUP
pids=(); for g in "${groups[@]}"; do run "$g" > "$work/$g.log" 2>&1 & pids+=($!); done
bad=0; for i in "${!groups[@]}"; do wait "${pids[$i]}" || bad=1; cat "$work/${groups[$i]}.log"; done
exit $bad
