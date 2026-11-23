# Build environment for the portable wine-fl tarball. Ubuntu 22.04 has glibc 2.35, so the
# result runs on Debian 12+, Ubuntu 22.04+, Fedora, openSUSE, Arch and in Bottles.
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential gcc-mingw-w64 flex bison gettext perl pkg-config git cmake \
        ca-certificates xz-utils \
        libx11-dev libxext-dev libxrandr-dev libxinerama-dev libxcursor-dev libxi-dev \
        libxcomposite-dev libxfixes-dev libxrender-dev libxxf86vm-dev libxkbcommon-dev \
        libxkbregistry-dev libwayland-dev wayland-protocols libegl-dev libgl-dev \
        libosmesa6-dev libvulkan-dev libfreetype-dev libfontconfig-dev libgnutls28-dev \
        libpulse-dev libasound2-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
        libudev-dev libusb-1.0-0-dev libdbus-1-dev libsdl2-dev libcups2-dev libkrb5-dev \
        libunwind-dev libv4l-dev libpipewire-0.3-dev libspa-0.2-dev \
    && rm -rf /var/lib/apt/lists/*
