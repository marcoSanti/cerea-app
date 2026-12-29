#!/bin/bash
# Prepares the patch release that follows a Cerea release: the pin, the version and the notes.
# Nothing is committed. Needs git, jq and curl.
#
#   scripts/follow-cerea.sh v0.105.0
set -euo pipefail

die() { echo "follow-cerea: $*" >&2; exit 1; }

tag=${1:-}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: follow-cerea.sh vX.Y.Z"
cd "$(dirname "$0")/.."
[ -z "$(git status --porcelain)" ] || die "there are uncommitted changes"

# An annotated tag has its commit on a line of its own, which ends in ^{}.
commit=$(git ls-remote https://github.com/paoloviviani/Cerea "refs/tags/$tag" "refs/tags/$tag^{}" | tail -1 | cut -f1)
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "Cerea has no tag $tag"
[ "$commit" != "$(tr -d '[:space:]' <scripts/cerea-pin)" ] || die "the pin is $tag already"
says=$(curl -fsSL "https://raw.githubusercontent.com/paoloviviani/Cerea/$commit/package.json" | jq -r .version)
[ "v$says" = "$tag" ] || die "$tag says it is version $says"

version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)
build=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\(.*\)"$/\1/p' project.yml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]] || die "project.yml has no version that can be read"
next="${version%.*}.$((${version##*.} + 1))"
[ ! -e "docs/releases/$next.md" ] || die "docs/releases/$next.md is already there"

echo "$commit" >scripts/cerea-pin
sed -i.bak -e "s/MARKETING_VERSION: \"$version\"/MARKETING_VERSION: \"$next\"/" \
  -e "s/CURRENT_PROJECT_VERSION: \"$build\"/CURRENT_PROJECT_VERSION: \"$((build + 1))\"/" project.yml
rm project.yml.bak
cat >"docs/releases/$next.md" <<NOTES
Follows Cerea $says: the app has the galopin of that release. Nothing else changed.
NOTES
git add -N "docs/releases/$next.md"
git --no-pager diff --stat
echo "follow-cerea: $next ($((build + 1))) with Cerea $says"
