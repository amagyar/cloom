#!/usr/bin/env bash
# Build the cloom-runner image, one tag per SDK version, from the one Dockerfile,
# and check that each tag carries the SDK version it claims.
#
#   scripts/build.sh [SDK_VERSION ...]      default: 0.2.0 0.3.0
#
# Environment
#   IMAGE     image name (cloom-runner)
#   PLATFORM  target platform (linux/amd64: the SDK ships x86-64 wheels only)
#   DOCKER    container tool (docker; podman works too)
#   VCS_REF   commit to record in the image label
set -euo pipefail

IMAGE="${IMAGE:-cloom-runner}"
PLATFORM="${PLATFORM:-linux/amd64}"
DOCKER="${DOCKER:-docker}"
here="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -gt 0 ]; then
  versions=("$@")
else
  versions=(0.2.0 0.3.0)
fi

for version in "${versions[@]}"; do
  echo "==> building $IMAGE:$version"
  "$DOCKER" build \
    --platform "$PLATFORM" \
    --build-arg "SDK_VERSION=$version" \
    --build-arg "VCS_REF=${VCS_REF:-}" \
    --tag "$IMAGE:$version" \
    --file "$here/Dockerfile" \
    "$here"
  installed="$("$DOCKER" run --rm --platform "$PLATFORM" "$IMAGE:$version" version)"
  if [ "$installed" != "$version" ]; then
    echo "image $IMAGE:$version reports hrx-loom $installed, which does not match its tag" >&2
    exit 1
  fi
  echo "    hrx-loom $version installed, tag matches"
done
