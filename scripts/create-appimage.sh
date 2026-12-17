#!/bin/bash
# Script to create AppImage for CapacityTester with bundled dependencies.
# Designed to run inside the build container (qt-6.10.1-rocky8 based).

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$PROJECT_DIR/build/full}"
APPDIR="$PROJECT_DIR/AppDir"
BINARY="$BUILD_DIR/capacity-tester"
APP_BINARY="$APPDIR/usr/bin/capacity-tester"
APPIMAGE_OUTPUT="${APPIMAGE_OUTPUT:-$BUILD_DIR/CapacityTester-x86_64.AppImage}"

echo "Creating AppImage for CapacityTester..."
echo "Project directory: $PROJECT_DIR"
echo "Build directory:   $BUILD_DIR"
echo "AppDir:            $APPDIR"

if [ ! -f "$BINARY" ]; then
    echo "Error: Binary not found at $BINARY"
    echo "Please build the project first."
    exit 1
fi

# Clean up old AppDir
if [ -d "$APPDIR" ]; then
    rm -rf "$APPDIR" 2>/dev/null || {
        chmod -R u+w "$APPDIR" 2>/dev/null || true
        rm -rf "$APPDIR"
    }
fi
mkdir -p "$APPDIR"

# Create AppDir structure
mkdir -p "$APPDIR/usr/bin"
mkdir -p "$APPDIR/usr/lib"
mkdir -p "$APPDIR/usr/share/applications"
mkdir -p "$APPDIR/usr/share/icons/hicolor/256x256/apps"

# Copy binary
echo "Copying binary..."
cp -f "$BINARY" "$APPDIR/usr/bin/"
chmod +x "$APP_BINARY"

# ---------------------------------------------------------------------------
# Library filtering rules
# ---------------------------------------------------------------------------
# Return 0 with a reason string when a library must stay on the host side.
skip_reason_for_lib() {
    local libname=$1

    # Core C/C++ runtime - always host-side
    case "$libname" in
        libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libgcc_s.so*|libstdc++.so*|ld-linux*)
            echo "core runtime"
            return 0
            ;;
    esac

    # GPU driver stack - must use host drivers to match the GPU/kernel
    case "$libname" in
        libGLX.so*|libOpenGL.so*|libEGL.so*|libGLdispatch.so*)
            echo "host GPU driver"
            return 0
            ;;
    esac

    # libudev - device enumeration couples to the running udev/systemd instance;
    # bundling a different version can cause device detection to silently fail.
    case "$libname" in
        libudev.so*)
            echo "host udev coupling"
            return 0
            ;;
    esac

    # libdbus-1 - keep host-side for D-Bus session/system bus ABI consistency
    case "$libname" in
        libdbus-1.so*)
            echo "host D-Bus coupling"
            return 0
            ;;
    esac

    # libselinux - can be loaded by host coreutils before AppRun
    case "$libname" in
        libselinux.so*)
            echo "host coreutils/libselinux coupling"
            return 0
            ;;
    esac

    # libpcre2-8 - host GLib may load it; version/symbol conflicts observed
    case "$libname" in
        libpcre2-8.so*)
            echo "host GLib/PCRE2 coupling"
            return 0
            ;;
    esac

    # Kerberos libs link against OpenSSL and can require symbols unavailable on
    # older distros
    case "$libname" in
        libkrb5.so*|libk5crypto.so*|libcom_err.so*|libkrb5support.so*|libgssapi_krb5.so*)
            echo "host Kerberos coupling"
            return 0
            ;;
    esac

    return 1
}

# Recursively copy a library and its transitive dependencies into target_dir,
# applying skip_reason_for_lib at every level.
copy_deps() {
    local lib=$1
    local target_dir=$2
    local libname reason dep depname

    [ -f "$lib" ] || return

    libname=$(basename "$lib")
    if reason=$(skip_reason_for_lib "$libname"); then
        return
    fi

    [ -f "$target_dir/$libname" ] && return

    cp "$lib" "$target_dir/"

    ldd "$lib" 2>/dev/null | grep "=>" | awk '{print $3}' | while read -r dep; do
        if [ -n "$dep" ] && [ -f "$dep" ]; then
            depname=$(basename "$dep")
            if skip_reason_for_lib "$depname" > /dev/null; then
                continue
            fi
            copy_deps "$dep" "$target_dir"
        fi
    done
}

# ---------------------------------------------------------------------------
# Bundle binary dependencies
# ---------------------------------------------------------------------------
echo "Bundling dependencies..."
echo "  - Analyzing binary dependencies..."
ldd "$BINARY" | grep "=>" | awk '{print $3}' | while read -r lib; do
    if [ -n "$lib" ] && [ -f "$lib" ]; then
        libname=$(basename "$lib")
        if reason=$(skip_reason_for_lib "$libname"); then
            echo "    Skipping ($reason): $libname"
            continue
        fi
        echo "    Bundling: $libname"
        copy_deps "$lib" "$APPDIR/usr/lib"
    fi
done

# ---------------------------------------------------------------------------
# Bundle Qt plugins
# ---------------------------------------------------------------------------
echo "  - Looking for Qt plugins..."
QT_PLUGIN_PATHS="/usr/local/plugins /usr/lib64/qt6/plugins /usr/lib/x86_64-linux-gnu/qt6/plugins /usr/local/lib/qt6/plugins"

for qt_path in $QT_PLUGIN_PATHS; do
    if [ -d "$qt_path" ]; then
        echo "    Found Qt plugins at: $qt_path"
        mkdir -p "$APPDIR/usr/plugins"
        cp -r "$qt_path/platforms"         "$APPDIR/usr/plugins/" 2>/dev/null || true
        cp -r "$qt_path/imageformats"      "$APPDIR/usr/plugins/" 2>/dev/null || true
        cp -r "$qt_path/iconengines"       "$APPDIR/usr/plugins/" 2>/dev/null || true
        cp -r "$qt_path/xcbglintegrations" "$APPDIR/usr/plugins/" 2>/dev/null || true

        # Bundle dependencies of all copied plugins (they are dlopen()-ed at runtime
        # and therefore not visible in the main binary's ldd output)
        echo "    Bundling Qt plugin dependencies..."
        for plugin_src in \
            "$qt_path/platforms"/*.so \
            "$qt_path/xcbglintegrations"/*.so \
            "$qt_path/iconengines"/*.so \
            "$qt_path/imageformats"/*.so; do
            [ -f "$plugin_src" ] || continue
            ldd "$plugin_src" 2>/dev/null | grep "=>" | awk '{print $3}' | while read -r dep; do
                if [ -n "$dep" ] && [ -f "$dep" ]; then
                    depname=$(basename "$dep")
                    if skip_reason_for_lib "$depname" > /dev/null; then
                        continue
                    fi
                    if [ ! -f "$APPDIR/usr/lib/$depname" ]; then
                        echo "      Bundling plugin dep: $depname"
                        copy_deps "$dep" "$APPDIR/usr/lib"
                    fi
                fi
            done
        done
        break
    fi
done

# ---------------------------------------------------------------------------
# Bundle font rendering stack (fontconfig/freetype/harfbuzz)
# fontconfig is dlopen()-ed by Qt and won't show in ldd output
# ---------------------------------------------------------------------------
echo "  - Bundling font stack (fontconfig/freetype/harfbuzz)..."
FONT_LIB_CANDIDATES=(
    /usr/lib64/libfontconfig.so*
    /usr/lib/x86_64-linux-gnu/libfontconfig.so*
    /usr/lib64/libfreetype.so*
    /usr/lib/x86_64-linux-gnu/libfreetype.so*
    /usr/lib64/libharfbuzz.so*
    /usr/lib/x86_64-linux-gnu/libharfbuzz.so*
)
for font_lib in "${FONT_LIB_CANDIDATES[@]}"; do
    for candidate in $font_lib; do
        [ -f "$candidate" ] && copy_deps "$candidate" "$APPDIR/usr/lib"
    done
done

# Bundle fonts from the project resources
echo "  - Copying resource fonts..."
mkdir -p "$APPDIR/usr/lib/fonts"
for font in res/Roboto-Regular.ttf res/Inconsolata.ttf res/VT323-Regular.ttf \
            res/RobotoMono-Italic.ttf; do
    if [ -f "$PROJECT_DIR/$font" ]; then
        cp -f "$PROJECT_DIR/$font" "$APPDIR/usr/lib/fonts/"
    fi
done

# ---------------------------------------------------------------------------
# Hard fail-safes: remove libs that must always stay host-side
# (belt-and-suspenders in case any copy path above missed the filter)
# ---------------------------------------------------------------------------
rm -f "$APPDIR/usr/lib/libudev.so"*      2>/dev/null || true
rm -f "$APPDIR/usr/lib/libdbus-1.so"*    2>/dev/null || true
rm -f "$APPDIR/usr/lib/libselinux.so"*   2>/dev/null || true
rm -f "$APPDIR/usr/lib/libpcre2-8.so"*   2>/dev/null || true
rm -f "$APPDIR/usr/lib/libkrb5.so"*      2>/dev/null || true
rm -f "$APPDIR/usr/lib/libk5crypto.so"*  2>/dev/null || true
rm -f "$APPDIR/usr/lib/libkrb5support.so"* 2>/dev/null || true
rm -f "$APPDIR/usr/lib/libgssapi_krb5.so"* 2>/dev/null || true

# ---------------------------------------------------------------------------
# Desktop entry, icon, and AppRun
# ---------------------------------------------------------------------------
echo "Creating desktop entry..."
DESKTOP_SRC="$PROJECT_DIR/res/capacity-tester.desktop"
if [ -f "$DESKTOP_SRC" ]; then
    cp -f "$DESKTOP_SRC" "$APPDIR/usr/share/applications/"
    cp -f "$DESKTOP_SRC" "$APPDIR/"
else
    cat > "$APPDIR/capacity-tester.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Capacity Tester
Comment=Verify the actual capacity of a USB flash drive
Exec=capacity-tester
Icon=capacity-tester
Categories=System;
Terminal=false
EOF
    cp -f "$APPDIR/capacity-tester.desktop" "$APPDIR/usr/share/applications/"
fi

echo "Copying icon..."
ICON_SRC=""
for candidate in \
    "$PROJECT_DIR/res/capacity-tester.png" \
    "$PROJECT_DIR/res/USB_flash_drive.png"; do
    if [ -f "$candidate" ]; then
        ICON_SRC="$candidate"
        break
    fi
done

if [ -n "$ICON_SRC" ]; then
    cp -f "$ICON_SRC" "$APPDIR/usr/share/icons/hicolor/256x256/apps/capacity-tester.png"
    cp -f "$ICON_SRC" "$APPDIR/capacity-tester.png"
    cp -f "$ICON_SRC" "$APPDIR/.DirIcon"
else
    # Minimal fallback: 1×1 transparent PNG
    printf '\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\x0a\x49\x44\x41\x54\x78\x9c\x63\x00\x01\x00\x00\x05\x00\x01\x0d\x0a\x2d\xb4\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82' \
        > "$APPDIR/usr/share/icons/hicolor/256x256/apps/capacity-tester.png"
    cp -f "$APPDIR/usr/share/icons/hicolor/256x256/apps/capacity-tester.png" "$APPDIR/capacity-tester.png"
    cp -f "$APPDIR/capacity-tester.png" "$APPDIR/.DirIcon"
fi

echo "Creating AppRun launcher..."
cat > "$APPDIR/AppRun" << 'EOF'
#!/bin/bash
APPDIR=$(dirname "$(readlink -f "${0}")")
export APPDIR

export LD_LIBRARY_PATH="$APPDIR/usr/lib:${LD_LIBRARY_PATH}"
export QT_PLUGIN_PATH="$APPDIR/usr/plugins:${QT_PLUGIN_PATH}"

if [ -z "${XDG_DATA_DIRS+x}" ]; then
    export XDG_DATA_DIRS="$APPDIR/usr/share:/usr/local/share:/usr/share"
else
    export XDG_DATA_DIRS="$APPDIR/usr/share:$XDG_DATA_DIRS"
fi

# Use bundled fonts if the system has none (prevents blank/tofu text)
if [ -d "$APPDIR/usr/lib/fonts" ] && [ "${CT_FORCE_BUNDLED_FONTS:-0}" = "1" ]; then
    export QT_QPA_FONTDIR="$APPDIR/usr/lib/fonts"
fi

export QT_AUTO_SCREEN_SCALE_FACTOR=0

exec "$APPDIR/usr/bin/capacity-tester" "$@"
EOF
chmod +x "$APPDIR/AppRun"

echo ""
echo "AppDir structure:"
ls -lR "$APPDIR" | head -60

# ---------------------------------------------------------------------------
# Pack into AppImage
# ---------------------------------------------------------------------------
echo ""
echo "Creating AppImage with appimagetool..."
export ARCH=x86_64

if command -v appimagetool &> /dev/null; then
    appimagetool "$APPDIR" "$APPIMAGE_OUTPUT"
elif [ -f "/opt/appimagetool/AppRun" ]; then
    /opt/appimagetool/AppRun "$APPDIR" "$APPIMAGE_OUTPUT"
else
    echo "Error: appimagetool not found. AppDir is ready at: $APPDIR"
    exit 1
fi

if [ -f "$APPIMAGE_OUTPUT" ]; then
    chmod +x "$APPIMAGE_OUTPUT"
    echo ""
    echo "========================================"
    echo "AppImage created successfully!"
    echo "Location: $APPIMAGE_OUTPUT"
    echo "Size:     $(du -h "$APPIMAGE_OUTPUT" | cut -f1)"
    echo "========================================"
else
    echo "Error: AppImage was not created"
    exit 1
fi
