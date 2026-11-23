#!/bin/bash
# Runs inside the build containers (see build.sh): /src is the wine-fl tree (read-only),
# /work is scratch space, /out receives the tarball.
# usage: inside.sh wine|pipeasio|pack
set -euo pipefail
pipeasio_tag=v1.7.0
name="wine-fl-$RELEASE"
stage="/work/stage/$name"

case "$1" in
wine)
    # Ubuntu 22.04: glibc 2.35 keeps Wine itself portable.
    if [ -x "$stage/bin/wine" ]; then echo "wine already staged"; exit 0; fi
    for d in build stage; do [ -e "/work/$d" ] && find "/work/$d" -mindepth 0 -delete; done
    mkdir -p /work/build "$stage"
    cd /work/build
    /src/configure --prefix=/ --enable-archs=x86_64,i386 --disable-tests > configure.log
    grep -E '^configure: (WARNING|error)' configure.log || true
    make -j"$(nproc)" > make.log 2>&1 || { tail -40 make.log; exit 1; }
    make install DESTDIR="$stage" > install.log 2>&1
    ;;
pipeasio)
    # Debian 13: PipeASIO since v1.3.0 needs libpipewire-0.3 >= 1.4.2 to build and run.
    [ -e /work/pipeasio ] && find /work/pipeasio -mindepth 0 -delete
    W="$stage"
    git clone -q --depth 1 --branch "$pipeasio_tag" https://github.com/M0n7y5/pipeasio.git /work/pipeasio
    cd /work/pipeasio
    PATH="$W/bin:$PATH" cmake -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$W" \
        -DWINEBUILD="$W/bin/winebuild" -DWINEGCC="$W/bin/winegcc" \
        -DWINE_INCLUDE_DIRS="$W/include;$W/include/wine;$W/include/wine/windows" \
        -DBUILD_SETTINGS_PANEL=OFF -DBUILD_ARM64=OFF -DBUILD_TESTS=OFF > /work/pipeasio.log
    PATH="$W/bin:$PATH" cmake --build build -j"$(nproc)" >> /work/pipeasio.log 2>&1 \
        || { tail -30 /work/pipeasio.log; exit 1; }
    cmake --install build >> /work/pipeasio.log
    ;;
pack)
    # Headers and man pages are only needed to build against Wine.
    find "$stage/include" "$stage/share/man" -delete 2>/dev/null || true
    echo "$RELEASE" > "$stage/VERSION"
    cd /work/stage
    tar -cJf "/out/$name-x86_64.tar.xz" "$name"
    cd /out
    sha256sum "$name-x86_64.tar.xz" > "$name-x86_64.tar.xz.sha256"
    ls -la /out
    ;;
*)
    echo "usage: inside.sh wine|pipeasio|pack" >&2; exit 2 ;;
esac
