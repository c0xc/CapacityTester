ARG BASE_IMAGE
FROM ${BASE_IMAGE}

# Install build dependencies for CapacityTester
# - systemd-devel: provides libudev headers (required on Linux for USB disk detection)
# - libusb1-devel: provides libusb-1.0 headers (optional, for USB device enumeration)
# - AppImage tooling: wget/patchelf/fuse etc. for building distributable AppImages
RUN dnf install -y \
    systemd-devel \
    libusb1-devel \
    wget \
    file \
    patchelf \
    desktop-file-utils \
    fuse \
    fuse-libs \
    && dnf clean all

# Download appimagetool and extract it (FUSE is not available inside containers,
# so we extract the AppImage and run the AppRun directly)
RUN cd /tmp && \
    wget -q https://github.com/AppImage/AppImageKit/releases/download/continuous/appimagetool-x86_64.AppImage -O appimagetool.AppImage && \
    chmod +x appimagetool.AppImage && \
    ./appimagetool.AppImage --appimage-extract && \
    mv squashfs-root /opt/appimagetool && \
    ln -s /opt/appimagetool/AppRun /usr/local/bin/appimagetool && \
    rm appimagetool.AppImage
