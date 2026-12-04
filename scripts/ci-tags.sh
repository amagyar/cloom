#!/usr/bin/env bash
# Print the Docker Hub tags for one image build, one per line.
#
#   refs/heads/main   ->  <repo>:<sdk>-edge
#   refs/tags/vX.Y.Z  ->  <repo>:<sdk>, <sdk>-X.Y.Z, <sdk>-X.Y.Z-<sha>; plus <repo>:latest
#                        when the SDK is the default one
#   anything else     ->  nothing
#
# Environment (all required except SHA, which may be empty): REPO, SDK, SDK_DEFAULT, EVENT, REF, SHA
set -euo pipefail

: "${REPO:?set REPO to the Docker Hub repository, for example user/cloom-runner}"
: "${SDK:?set SDK to the SDK version being built}"
: "${SDK_DEFAULT:?set SDK_DEFAULT to the default SDK version}"
: "${EVENT:?set EVENT to the GitHub event name}"
: "${REF:?set REF to the git ref being built}"

sha="${SHA:-}"
sha="${sha:0:10}"

if [ "$EVENT" != "push" ]; then
  echo "nothing to publish for a $EVENT event" >&2
  exit 0
elif [[ "$REF" == refs/tags/v* ]]; then
  version="${REF#refs/tags/v}"
  echo "$REPO:$SDK"
  echo "$REPO:$SDK-$version"
  if [ -n "$sha" ]; then
    echo "$REPO:$SDK-$version-$sha"
  fi
  if [ "$SDK" = "$SDK_DEFAULT" ]; then
    echo "$REPO:latest"
  fi
elif [ "$REF" = "refs/heads/main" ]; then
  echo "$REPO:$SDK-edge"
else
  echo "nothing to publish for $REF" >&2
fi
