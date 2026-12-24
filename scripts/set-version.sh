#!/bin/bash
# Sets demo it's version everywhere: scripts/set-version.sh 0.2 2
# The first number is what people see. The second is the build, which must go up by at least one each release.
set -euo pipefail
version="${1:-}"; build="${2:-}"
if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ || ! "$build" =~ ^[0-9]+$ ]]; then
    echo "usage: scripts/set-version.sh <version, like 0.2> <build, like 2>" >&2; exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
perl -pi -e 's/(MARKETING_VERSION: )"[^"]*"/$1"'"$version"'"/; s/(CURRENT_PROJECT_VERSION: )"[^"]*"/$1"'"$build"'"/' "$root/app/project.yml"
perl -pi -e 's/(MARKETING_VERSION = )[^;]+;/${1}'"$version"';/; s/(CURRENT_PROJECT_VERSION = )[^;]+;/${1}'"$build"';/' "$root/app/DemoIt.xcodeproj/project.pbxproj"
perl -pi -e 's|(\$\(MARKETING_VERSION\)/)[^/]+/|${1}'"$version"'/|; s|(\$\(CURRENT_PROJECT_VERSION\)/)[^/]+/|${1}'"$build"'/|' "$root/app/build.sh"
echo "demo it is now $version ($build)."
