#!/bin/bash
# Build script for CapacityTester using container with Qt 6 -> AppImage
# Full build: all auto-detected features enabled, produces an AppImage.
# Output directory: build/full/
#
# Usage: ./scripts/build.sh [--rebuild-container] [--cleanup] [--cleanup-only] [--copy-to-container]
#   --rebuild-container  Force rebuild of the build container image
#   --cleanup            Remove build/full and AppDir before build
#   --cleanup-only       Remove build/full and AppDir, then exit
#   --copy-to-container  Copy source into container-local workspace before build

set -e

OCI_ENGINE="${OCI_ENGINE:-podman}"
CREATE_APPIMAGE="${CREATE_APPIMAGE:-true}"
BASE_IMAGE="${BASE_IMAGE:-qt-6.10.1-rocky8}"
BUILD_IMAGE="capacity-tester-build"

REBUILD_CONTAINER=false
CLEANUP=false
CLEANUP_ONLY=false
COPY_TO_CONTAINER=false
for arg in "$@"; do
    case $arg in
        --rebuild-container)
            REBUILD_CONTAINER=true
            shift
            ;;
        --cleanup)
            CLEANUP=true
            shift
            ;;
        --cleanup-only)
            CLEANUP=true
            CLEANUP_ONLY=true
            shift
            ;;
        --copy-to-container)
            COPY_TO_CONTAINER=true
                        chmod 0755 /workspace/build/full/capacity-tester && \
            shift
            ;;
    esac
done

PROJECT_DIR=$(pwd)
BUILD_DIR="$PROJECT_DIR/build/full"

if [ "$CLEANUP" = true ]; then
    echo "Cleaning build artifacts: $BUILD_DIR and $PROJECT_DIR/AppDir"
    if ! rm -rf "$BUILD_DIR" "$PROJECT_DIR/AppDir"; then
        if [ "$COPY_TO_CONTAINER" = true ]; then
            echo "Warning: cleanup failed on host mount, continuing due to --copy-to-container"
        else
            echo "Error: cleanup failed"
            exit 1
        fi
    fi
fi

if [ "$CLEANUP_ONLY" = true ]; then
    echo "Cleanup complete"
    exit 0
fi

if ! command -v "$OCI_ENGINE" &> /dev/null; then
    echo "Error: $OCI_ENGINE is not installed"
    exit 1
fi

if [ "$REBUILD_CONTAINER" = true ]; then
    echo "Forcing rebuild of container image '$BUILD_IMAGE'..."
    "$OCI_ENGINE" rmi -f "$BUILD_IMAGE" 2>/dev/null || true
fi

if ! "$OCI_ENGINE" image exists "$BUILD_IMAGE"; then
    echo "Build image '$BUILD_IMAGE' not found. Creating it from '$BASE_IMAGE'..."

    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

    "$OCI_ENGINE" build \
        --build-arg BASE_IMAGE="$BASE_IMAGE" \
        -t "$BUILD_IMAGE" \
        -f "$SCRIPT_DIR/Dockerfile" \
        --cgroup-manager=cgroupfs \
        "$PROJECT_DIR"
    if [ $? -ne 0 ]; then
        echo "Error: Failed to create build image"
        exit 1
    fi
    echo "Build image '$BUILD_IMAGE' created successfully!"
fi

echo "Building CapacityTester in container: $BUILD_IMAGE"

if [ "$COPY_TO_CONTAINER" = true ]; then
    mkdir -p "$BUILD_DIR"
    "$OCI_ENGINE" run --rm \
        -v "$PROJECT_DIR:/src:ro" \
        -v "$BUILD_DIR:/out:Z" \
        -w / \
        "$BUILD_IMAGE" \
        bash -c "
            rm -rf /workspace && \
            mkdir -p /workspace && \
            cp -a /src/CMakeLists.txt /workspace/ && \
            for dir in src inc res languages; do \
                if [ -d /src/\$dir ]; then cp -a /src/\$dir /workspace/\$dir; fi; \
            done && \
            rm -rf /workspace/build/full && \
            mkdir -p /workspace/build/full && \
            cd /workspace/build/full && \
            cmake ../.. && \
            make -j\$(nproc) && \
            cp -a /workspace/build/full/. /out/
        "
else
    mkdir -p "$BUILD_DIR"
    "$OCI_ENGINE" run --rm \
        -v "$PROJECT_DIR:/workspace:Z" \
        -w /workspace \
        "$BUILD_IMAGE" \
        bash -c "
            rm -rf build/full && \
            mkdir -p build/full && \
            cd build/full && \
            cmake ../.. && \
            make -j\$(nproc) && \
            chmod 0755 capacity-tester
        "
fi

if [ $? -eq 0 ]; then
    echo "Build successful!"
    echo "Binary is in: $BUILD_DIR/capacity-tester"

    if [ "$CREATE_APPIMAGE" = "true" ]; then
        echo ""
        echo "========================================"
        echo "Creating AppImage with bundled libraries"
        echo "========================================"

        if [ "$COPY_TO_CONTAINER" = true ]; then
            mkdir -p "$BUILD_DIR"
            "$OCI_ENGINE" run --rm \
                -v "$PROJECT_DIR:/src:ro" \
                -v "$BUILD_DIR:/out:Z" \
                -w / \
                "$BUILD_IMAGE" \
                bash -c "
                    rm -rf /workspace && \
                    mkdir -p /workspace && \
                    cp -a /src/CMakeLists.txt /workspace/ && \
                    for dir in src inc res languages scripts; do \
                        if [ -d /src/\$dir ]; then cp -a /src/\$dir /workspace/\$dir; fi; \
                    done && \
                    if [ -d /src/build/full ]; then mkdir -p /workspace/build && cp -a /src/build/full /workspace/build/full; fi && \
                    BUILD_DIR=/workspace/build/full bash /workspace/scripts/create-appimage.sh && \
                    chmod 0755 /workspace/build/full/CapacityTester-x86_64.AppImage && \
                    cp -a /workspace/build/full/CapacityTester-x86_64.AppImage /out/CapacityTester-x86_64.AppImage
                "
        else
            "$OCI_ENGINE" run --rm \
                -v "$PROJECT_DIR:/workspace:Z" \
                -w /workspace \
                "$BUILD_IMAGE" \
                bash -c "BUILD_DIR=/workspace/build/full bash /workspace/scripts/create-appimage.sh"
        fi

        if [ $? -eq 0 ]; then
            echo ""
            echo "========================================"
            echo "AppImage created successfully!"
            echo "========================================"
            ls -lh "$BUILD_DIR"/CapacityTester-x86_64.AppImage 2>/dev/null || \
                echo "AppImage not found in expected location"
        else
            echo "Warning: AppImage creation failed"
        fi
    fi
else
    echo "Build failed"
    exit 1
fi
