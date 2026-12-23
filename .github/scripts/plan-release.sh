#!/bin/bash
# Decides whether a commit needs a release, and which version it gets.
# Usage: plan-release.sh <commit>
# Prints publish=true|false, and with publish=true also tag, version, build, and previous (empty for the first release).
set -euo pipefail

project=Quetzal.xcodeproj/project.pbxproj
app_paths=(
  Quetzal
  ':(exclude)Quetzal/UIFixture.swift'
  "$project"
  Quetzal.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
)

release_tags() {
  git tag "$@" | awk '/^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/'
}

skip() {
  echo "$1" >&2
  echo 'publish=false'
  exit 0
}

commit=$(git rev-parse --verify "$1^{commit}")

containing=$(release_tags --contains "$commit")
if [[ -n "$containing" ]]; then
  skip "$commit is already released in ${containing//$'\n'/, }."
fi

previous=''
merged=$(release_tags --merged "$commit")
if [[ -n "$merged" ]]; then
  match=()
  while IFS= read -r tag; do
    match+=(--match "$tag")
  done <<< "$merged"
  previous=$(git describe --tags --abbrev=0 "${match[@]}" "$commit")

  diff_status=0
  git diff --quiet "$previous" "$commit" -- "${app_paths[@]}" || diff_status=$?
  case "$diff_status" in
    0) skip "The app has not changed since $previous." ;;
    1) ;;
    *) exit "$diff_status" ;;
  esac
fi

base=$(git show "$commit:$project" | sed -n 's/^[[:space:]]*MARKETING_VERSION = \(.*\);$/\1/p' | sort -u)
if [[ ! "$base" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "::error::MARKETING_VERSION must be the same <major>.<minor> in every configuration, but it is '${base//$'\n'/, }'." >&2
  exit 1
fi

patch=$(release_tags --list "v$base.*" | awk -F. '$3 >= next_patch { next_patch = $3 + 1 } END { print next_patch + 0 }')
version="$base.$patch"

echo 'publish=true'
echo "tag=v$version"
echo "version=$version"
echo "build=$(git rev-list --count "$commit")"
echo "previous=$previous"
