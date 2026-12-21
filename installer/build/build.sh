#!/bin/bash
# Builds wine-fl (Ubuntu 22.04 container) and PipeASIO (Debian 13 container) and packs a
# relocatable tarball.
# usage: installer/build/build.sh [release]   (needs docker; run from anywhere)
# Output: installer/build/out/wine-fl-<release>-x86_64.tar.xz and its .sha256
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "$here/../.." && pwd)
release=${1:-11.23-1}
mkdir -p "$here/out" "$here/work"

run() {
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/work -e RELEASE="$release" \
        -v "$src:/src:ro" -v "$here/work:/work" -v "$here/out:/out" \
        "$1" bash /src/installer/build/inside.sh "$2"
}

docker build -q -t wine-fl-build:ubuntu22.04 -f "$here/Dockerfile" "$here"
docker build -q -t wine-fl-build:pipeasio -f "$here/Dockerfile.pipeasio" "$here"
run wine-fl-build:ubuntu22.04 wine
run wine-fl-build:pipeasio pipeasio
run wine-fl-build:ubuntu22.04 pack
