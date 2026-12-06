#!/usr/bin/env bash
# Build the takserver .deb inside Docker.
#
# Needs on the host: git, Docker, about 6 GB of free disk, and a full clone of
# this repository (not a shallow one). Nothing else is installed on the host.
# The first run takes 10 to 15 minutes; later runs take a few minutes.
#
# Usage: ubuntu-fork/build-deb.sh
set -euo pipefail

RELEASE_TAG=5.7-RELEASE-14
RELEASE_COMMIT=5187abd46d827d37cfc5708805eced197a837e49   # upstream's 5.7-RELEASE-14

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/takserver-build"
IMAGE=takserver-build:17

cd "$ROOT"

# The build reads its version from `git describe`, which only sees annotated
# tags. Upstream's release tags are lightweight and a GitHub fork may carry no
# tags at all, so make a local annotated tag on the upstream release commit.
if ! git cat-file -e "$RELEASE_COMMIT^{commit}" 2>/dev/null; then
  echo "ERROR: commit $RELEASE_COMMIT is not in this clone." >&2
  echo "The build needs full history. Run: git fetch --unshallow" >&2
  exit 1
fi
if [ "$(git cat-file -t "refs/tags/$RELEASE_TAG" 2>/dev/null || true)" != tag ]; then
  echo "Creating a local annotated tag $RELEASE_TAG for the build."
  git -c user.name=build -c user.email=build@localhost \
    tag -f -a "$RELEASE_TAG" -m "local annotated copy of the upstream release tag, for the build" "$RELEASE_COMMIT"
fi
echo "Version from git: $(git describe)"

# Java 17 plus the `patch` tool, which the protobuf step calls and the stock
# Temurin image does not include.
docker build -q -t "$IMAGE" - <<'EOF'
FROM eclipse-temurin:17-jdk-jammy
RUN apt-get update -qq && apt-get install -y -qq patch git unzip zip >/dev/null && apt-get clean
EOF

mkdir -p "$CACHE"

# DISABLE_ESLINT_PLUGIN: the web admin page's lint step fails on a dependency
# that has drifted since the release. The page itself builds and works.
docker run --rm \
  --user "$(id -u):$(id -g)" \
  -e HOME=/cache -e GRADLE_USER_HOME=/cache/gradle \
  -e DISABLE_ESLINT_PLUGIN=true \
  -v "$CACHE:/cache" -v "$ROOT:/work" -w /work/src \
  "$IMAGE" ./gradlew --no-daemon :takserver-package:takserver:buildDeb -x test

echo
echo "Built:"
ls -l "$ROOT"/src/takserver-package/takserver/build/distributions/*.deb
