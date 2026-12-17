#!/bin/bash
# Simulates the GitHub Actions rocky-8 AppImage build locally in podman.
# Builds the action's Dockerfile, then runs it like a Docker container action
# on the current working tree (workspace mounted at /github/workspace, recipe
# passed via INPUT_RECIPE). The resulting AppImage is left in
# build/full/CapacityTester-x86_64.AppImage.
#
# Usage: ./scripts/test-gh-action.sh [ACTION_DIR]
#   ACTION_DIR: path to github-build-qt-appimage-action, default
#               $CAPACITYTESTER_ACTION_DIR or ../../Podman/github-build-qt-appimage-action

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ACTION_DIR="${1:-${CAPACITYTESTER_ACTION_DIR:-$PROJECT_DIR/../../Podman/github-build-qt-appimage-action}}"
ACTION_DIR="$(cd "$ACTION_DIR" && pwd)"

ACTION_BRANCH="$(git -C "$ACTION_DIR" branch --show-current 2>/dev/null || true)"
if [ "$ACTION_BRANCH" != "rocky-8" ]; then
    echo "ERROR: action repo is on branch '${ACTION_BRANCH:-unknown}', expected rocky-8" >&2
    exit 1
fi

OCI_ENGINE="${OCI_ENGINE:-podman}"
IMAGE="${CAPACITYTESTER_ACTION_TEST_IMAGE:-localhost/capacitytester-gh-action-test}"

echo "Building action image from $ACTION_DIR ..."
"$OCI_ENGINE" build -t "$IMAGE" "$ACTION_DIR"

rm -rf "$PROJECT_DIR/build/full" "$PROJECT_DIR/AppDir" "$PROJECT_DIR/build.tar"
mkdir -p "$PROJECT_DIR/build/full"

set +e
"$OCI_ENGINE" run --rm \
    -e CI=true \
    -e GITHUB_ACTIONS=true \
    -e GITHUB_WORKSPACE=/github/workspace \
    -e INPUT_RECIPE=.build_pipe_vars \
    -v "$PROJECT_DIR:/github/workspace:Z" \
    -w /github/workspace \
    "$IMAGE" "recipe=.build_pipe_vars"
rc=$?
set -e

APPIMAGE="$PROJECT_DIR/build/full/CapacityTester-x86_64.AppImage"
if [ "$rc" -ne 0 ] || [ ! -f "$APPIMAGE" ]; then
    echo "FAILED (exit $rc)" >&2
    echo "Build directory kept for inspection: $PROJECT_DIR/build/full" >&2
    exit 1
fi

rm -rf "$PROJECT_DIR/AppDir" "$PROJECT_DIR/build.tar"
echo "SUCCESS: $APPIMAGE"
