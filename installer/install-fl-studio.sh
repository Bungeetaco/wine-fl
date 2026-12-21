#!/usr/bin/env bash
# install-fl-studio.sh: sets up FL Studio 2026 on Linux under wine-fl, a Wine 11.23 build
# with the fixes from the fl-studio-11.23 branch, all under your home directory.
# It automates sections 1 to 7 of the guide "FL Studio 2026 on Linux with Windows plugins
# and iLok Cloud". Run it as your normal user; it asks before every command that needs sudo.
#
#   ./install-fl-studio.sh                 choose components in a menu
#   ./install-fl-studio.sh --help          all options
set -euo pipefail

REL=11.23-1
NAME="wine-fl-$REL"
TARNAME="$NAME-x86_64.tar.xz"
URL_BASE="https://git.bungee.systems/bungee/wine-fl/releases/download/fl-studio-$REL"
VC_URL=https://aka.ms/vs/17/release   # Microsoft's permanent links to the latest VC++ 2015-2022 redist
FL_URL=https://support.image-line.com/redirect/flstudio_win_installer  # Image-Line's link to its newest Windows installer
# The Wine Mono that Wine 11.23 asks for (WINE_MONO_VERSION in dlls/mscoree/mscoree_private.h).
MONO_VER=11.3.0
MONO_URL="https://dl.winehq.org/wine/wine-mono/$MONO_VER/wine-mono-$MONO_VER-x86.msi"
MONO_SHA=df2dfc1665c2511882e7cabd56eafd0c0a3d94e5a7e86f969277f6c189d418d3  # MONO_SHA in dlls/appwiz.cpl/addons.c
WINE_DIR="$HOME/.local/opt/$NAME"
DEFAULT_PREFIX="$HOME/.local/share/wineprefixes/flstudio"
BIN_DIR="$HOME/.local/bin"
APP_DIR="$HOME/.local/share/applications"
CACHE="$HOME/.cache/fl-studio-installer"
BOTTLES_RUNNERS="$HOME/.var/app/com.usebottles.bottles/data/bottles/runners"
STAMP=.fl-studio-installer                 # marks a Wine tree this script installed
MARK="# installed by install-fl-studio.sh"  # marks launchers this script wrote
DESK_MARK="X-FL-Studio-Installer=true"     # marks desktop entries this script wrote
ALL_COMPONENTS="deps jack wine prefix mono fl vcrun webview asio launcher bottles"
# DLLs that Microsoft's redist provides and that must load native before Wine's builtins
# (the list winetricks vcrun2022 overrides).
VC_DLLS="concrt140 msvcp140 msvcp140_1 msvcp140_2 msvcp140_atomic_wait msvcp140_codecvt_ids
vcamp140 vccorlib140 vcomp140 vcruntime140 vcruntime140_1"
# Libraries Wine loads with dlopen, so ldd cannot see them: the SONAME_* values in the
# config.h of the 11.23-1 build (Ubuntu 22.04). Missing ones disable a feature, not Wine.
# libodbc.so is left out: it is the unversioned development name, absent on most desktops.
DLOPEN_LIBS="libcups.so.2 libdbus-1.so.3 libEGL.so.1 libfontconfig.so.1 libfreetype.so.6
libGL.so.1 libgnutls.so.30 libSDL2-2.0.so.0 libv4l2.so.0 libvulkan.so.1 libX11.so.6
libXcomposite.so.1 libXcursor.so.1 libXext.so.6 libXfixes.so.3 libXi.so.6 libXinerama.so.1
libxkbregistry.so.0 libXrandr.so.2 libXrender.so.1 libXxf86vm.so.1"

YES=false DRY=false UNINSTALL=false PURGE=false
COMPONENTS="" PREFIX="" TARBALL="" FL_INSTALLER=""

usage() {
    cat <<EOF
Usage: $0 [options]

Installs FL Studio 2026 under the wine-fl $REL build, everything below your home
directory except the distribution packages in "deps" and "jack".

Components (all on by default where they apply):
  deps      runtime libraries from your distribution (asks before sudo)
  jack      replace jack2 with PipeWire's JACK (only when PipeWire runs and jack2 is installed)
  wine      install the Wine build to ~/.local/opt/$NAME
  prefix    create or update the Wine prefix (default ~/.local/share/wineprefixes/flstudio)
  mono      install Wine Mono $MONO_VER (.NET for plugin installers that need it)
  fl        download the newest FL Studio installer from Image-Line and run it (or run yours)
  vcrun     put Microsoft's Visual C++ runtime into the prefix (needed by PACE/iLok plugins)
  webview   settings for FL's browser and FL Cloud panes (WebView2)
  asio      register the PipeASIO driver in the prefix
  launcher  fl-studio and fl-wine in ~/.local/bin, menu entry, flstudio:// handler
  bottles   also add the build as a Bottles runner (only when Flatpak Bottles is installed)

Options:
  --yes               accept the defaults, ask nothing (sudo commands run without asking)
  --components a,b,c  run only these components
  --prefix PATH       Wine prefix to use
  --tarball FILE      use a local $TARNAME (FILE.sha256 must sit next to it)
  --fl-installer FILE run this FL Studio installer .exe instead of downloading the newest
  --dry-run           print every action and command, change nothing
  --uninstall         remove what this script installed under your home; keeps the prefix
  --purge             with --uninstall, also delete the prefix (asks first unless --yes)
  --help              this text
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --yes|-y) YES=true ;;
        --dry-run) DRY=true ;;
        --uninstall) UNINSTALL=true ;;
        --purge) PURGE=true ;;
        --components|--prefix|--tarball|--fl-installer)
            [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
            case "$1" in
                --components) COMPONENTS=${2//,/ } ;;
                --prefix) PREFIX=$2 ;;
                --tarball) TARBALL=$2 ;;
                --fl-installer) FL_INSTALLER=$2 ;;
            esac
            shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "error: unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done
$PURGE && ! $UNINSTALL && { echo "error: --purge only goes with --uninstall" >&2; exit 2; }

# ---------------------------------------------------------------- output and prompts

if [ -t 1 ]; then B=$'\e[1m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' N=$'\e[0m'; else B='' G='' Y='' R='' N=''; fi
say()  { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
ok()   { printf '  %sok%s %s\n' "$G" "$N" "$*"; }
warn() { printf '  %swarning:%s %s\n' "$Y" "$N" "$*" >&2; }
err()  { printf '  %serror:%s %s\n' "$R" "$N" "$*" >&2; }
die()  { err "$*"; exit 1; }

# Prompts read the terminal, not stdin, so "curl ... | bash" still asks properly.
HAVE_TTY=false
if { : </dev/tty; } 2>/dev/null; then HAVE_TTY=true; fi

ask_yn() {  # ask_yn QUESTION DEFAULT(y|n): returns 0 for yes
    local q=$1 def=$2 a
    if $YES; then [ "$def" = y ]; return; fi
    $HAVE_TTY || die "no terminal to ask \"$q\"; rerun with --yes or from a terminal"
    while :; do
        if [ "$def" = y ]; then printf '%s [Y/n] ' "$q" >/dev/tty; else printf '%s [y/N] ' "$q" >/dev/tty; fi
        read -r a </dev/tty || a=
        case "${a:-$def}" in [Yy]*) return 0 ;; [Nn]*) return 1 ;; esac
    done
}

ask_text() {  # ask_text QUESTION DEFAULT: prints the answer
    local a
    if $YES || ! $HAVE_TTY; then printf '%s\n' "$2"; return; fi
    printf '%s [%s] ' "$1" "$2" >/dev/tty
    read -r a </dev/tty || a=
    printf '%s\n' "${a:-$2}"
}

q() { local s; s=$(printf '%q ' "$@"); printf '%s' "${s% }"; }  # a pasteable command line

run() {  # print a command, then run it unless --dry-run
    printf '  + %s\n' "$(q "$@")" >&2  # stderr: callers may silence the command's stdout
    $DRY && return 0
    "$@"
}

SUDO_OK=unknown
run_root() {  # show a command that needs root, ask, run it with sudo: its status, 100 if not run
    printf '  needs root: sudo %s\n' "$(q "$@")"
    $DRY && return 0
    if [ "$SUDO_OK" = unknown ]; then
        if command -v sudo >/dev/null; then SUDO_OK=yes; else SUDO_OK=no; fi
    fi
    if [ "$SUDO_OK" = no ]; then
        warn "sudo is not installed; run the command above as root yourself"
        return 100
    fi
    if ! ask_yn "Run it with sudo?" y; then
        warn "declined; run the command above yourself later"
        return 100
    fi
    sudo "$@"
}

free_kb() {  # free space at a path (or its nearest existing parent), in KiB
    local d=$1
    while [ ! -d "$d" ]; do d=$(dirname "$d"); done
    df -Pk "$d" | awk 'NR==2 {print $4}'
}

need_space() {  # need_space PATH KIB WHAT
    local have
    $DRY && return 0
    have=$(free_kb "$1")
    if [ "$have" -lt "$2" ]; then
        err "$3 needs $(( $2 / 1024 )) MiB free at $1, only $(( have / 1024 )) MiB there"
        return 1
    fi
}

sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }  # POSIX sh quoting

# Components run in subshells (see run_component) and report here.
RESULTS=$(mktemp "${TMPDIR:-/tmp}/fl-studio-installer.XXXXXX")
trap 'rm -f "$RESULTS"' EXIT
note() { printf '%s|%s\n' "$1" "$2" >>"$RESULTS"; }  # note ok|skip|fail|next TEXT

# ---------------------------------------------------------------- checks before anything

[ "$(id -u)" -ne 0 ] || die "run this as your normal user, not root; it asks for sudo when it needs it"
[ "$(uname -m)" = x86_64 ] || die "this build is for x86_64 only (this machine is $(uname -m))"
glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null) || glibc=
glibc=${glibc#glibc }
[ -n "$glibc" ] || die "glibc not found; the build needs glibc 2.35 or newer"
[ "$(printf '2.35\n%s\n' "$glibc" | sort -V | head -1)" = 2.35 ] \
    || die "glibc $glibc is too old; the build needs 2.35 or newer (Ubuntu 22.04, Debian 12, Fedora 36, Leap 15.6 or later)"
# /proc instead of pgrep: procps may only arrive with the deps component.
fl_running() { grep -qsx FL64.exe /proc/[0-9]*/comm; }
if fl_running; then die "FL Studio is running; close it first"; fi
need_tools() {  # need_tools CMD...: checked when needed, after deps may have installed them
    local t
    for t in "$@"; do
        command -v "$t" >/dev/null || { err "the $t command is missing; install it (the deps component does) and rerun"; return 1; }
    done
}
need_tools sed df sort || exit 1  # awk may come with deps; checked where used

# A prefix at the home directory itself or inside the Wine build would be deleted along
# with the build on an upgrade or uninstall.
abs_prefix() {
    local p=${1:-$DEFAULT_PREFIX}
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    p=${p%/}
    case "$p" in ""|"$HOME"|"$WINE_DIR"|"$WINE_DIR"/*) die "refusing $1 as a Wine prefix" ;; esac
    printf '%s\n' "$p"
}

# ---------------------------------------------------------------- distribution

DISTRO_ID='' DISTRO_LIKE='' DISTRO_NAME='' FAMILY=unknown
if [ -r /etc/os-release ]; then
    # Sourced in a subshell so its variables cannot clobber ours.
    # shellcheck disable=SC1091  # not available when linting
    { read -r DISTRO_ID; read -r DISTRO_LIKE; read -r DISTRO_NAME; } < <(. /etc/os-release
        printf '%s\n%s\n%s\n' "${ID:-}" "${ID_LIKE:-}" "${PRETTY_NAME:-${ID:-}}")
fi
for id in $DISTRO_ID $DISTRO_LIKE; do
    case "$id" in
        arch|cachyos|endeavouros|manjaro) FAMILY=arch ;;
        debian|ubuntu|linuxmint|pop) FAMILY=debian ;;
        fedora|nobara) FAMILY=fedora ;;
        opensuse*|suse|sles) FAMILY=suse ;;
        *) continue ;;
    esac
    break
done

# Runtime packages for the 64-bit host side of the build (new WoW64 needs no 32-bit host
# libraries). Checked against ldd and Wine's dlopen list in each distribution's container.
# "a|b" means the first of a or b that the package manager knows (Debian's t64 renames).
# openSUSE names libunwind libunwind8 on Tumbleweed and libunwind on Leap; zypper resolves
# the soname capability on both.
case "$FAMILY" in
    arch) PKGS="libx11 libxext libxrandr libxinerama libxcursor libxi libxcomposite libxfixes
        libxrender libxxf86vm libxkbcommon wayland libglvnd vulkan-icd-loader freetype2 fontconfig
        gnutls libpulse alsa-lib gstreamer gst-plugins-base-libs gst-plugins-base sdl2 libcups
        krb5 systemd-libs libusb dbus v4l-utils libunwind libpipewire cabextract libnewt
        procps-ng ca-certificates curl xz tar gawk findutils" ;;
    debian) PKGS="libx11-6 libxext6 libxrandr2 libxinerama1 libxcursor1 libxi6 libxcomposite1
        libxfixes3 libxrender1 libxxf86vm1 libxkbcommon0 libxkbregistry0 libwayland-client0
        libwayland-egl1 libgl1 libegl1 libvulkan1 libfreetype6 libfontconfig1
        libgnutls30t64|libgnutls30 libpulse0 libasound2t64|libasound2 libgstreamer1.0-0
        libgstreamer-plugins-base1.0-0 gstreamer1.0-plugins-base libsdl2-2.0-0
        libcups2t64|libcups2 libkrb5-3 libgssapi-krb5-2 libudev1 libusb-1.0-0 libdbus-1-3
        libv4l-0t64|libv4l-0 libunwind8 libpipewire-0.3-0t64|libpipewire-0.3-0 cabextract
        whiptail procps ca-certificates curl xz-utils tar findutils" ;;
    fedora) PKGS="libX11 libXext libXrandr libXinerama libXcursor libXi libXcomposite libXfixes
        libXrender libXxf86vm libxkbcommon libwayland-client libwayland-egl libglvnd-glx
        libglvnd-egl vulkan-loader freetype fontconfig gnutls pulseaudio-libs alsa-lib
        gstreamer1 gstreamer1-plugins-base SDL2 cups-libs krb5-libs systemd-libs libusb1
        dbus-libs libv4l libunwind pipewire-libs cabextract newt procps-ng ca-certificates
        curl xz tar gawk findutils" ;;
    suse) PKGS="libX11-6 libXext6 libXrandr2 libXinerama1 libXcursor1 libXi6 libXcomposite1
        libXfixes3 libXrender1 libXxf86vm1 libxkbcommon0 libxkbregistry0 libwayland-client0
        libwayland-egl1 libglvnd libvulkan1 libfreetype6 libfontconfig1 libgnutls30 libpulse0
        libasound2 libgstreamer-1_0-0 gstreamer-plugins-base libSDL2-2_0-0 libcups2 krb5
        libudev1 libusb-1_0-0 libdbus-1-3 libv4l2-0 libunwind.so.8()(64bit) libpipewire-0_3-0 cabextract
        newt procps ca-certificates curl xz tar gawk findutils" ;;
    *) PKGS= ;;
esac
GENERIC_LIBS="X11 (libX11, Xext, Xrandr, Xinerama, Xcursor, Xi, Xcomposite, Xfixes, Xrender,
Xxf86vm), xkbcommon and xkbregistry, Wayland client and EGL, libGL and libEGL (glvnd), the
Vulkan loader, FreeType, Fontconfig, GnuTLS 3, PulseAudio client, ALSA, GStreamer 1.0 with
plugins-base, SDL2, CUPS, Kerberos (krb5, gssapi), udev, libusb-1.0, D-Bus, libv4l, libunwind,
PipeWire 0.3 client; tools: cabextract, whiptail or dialog, pgrep, curl, xz"

resolve_pkgs() {  # pick one name from each a|b alternative
    local p alt out=
    for p in $PKGS; do
        case "$p" in
            *"|"*)
                local pick=
                for alt in ${p//|/ }; do
                    if apt-cache show --no-all-versions "$alt" >/dev/null 2>&1; then pick=$alt; break; fi
                done
                out="$out ${pick:-${p##*|}}" ;;
            *) out="$out $p" ;;
        esac
    done
    printf '%s\n' "${out# }"
}

pkg_installed() {  # pkg_installed NAME: the distribution's own record
    case "$FAMILY" in
        arch) pacman -Qq "$1" >/dev/null 2>&1 ;;
        debian) [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ] ;;
        fedora|suse) rpm -q "$1" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

# The JACK library package each family's jack2 lives in.
case "$FAMILY" in
    arch) JACK2=jack2 ;; debian) JACK2=jackd2 ;; fedora) JACK2=jack-audio-connection-kit ;;
    suse) JACK2=libjack0 ;; *) JACK2= ;;
esac

# PipeASIO 1.3.0 and later need libpipewire-0.3 >= 1.4.2 at run time (its CMakeLists
# floor), and its unix library is built on Debian 13: objdump -T of pipeasio64.so shows
# GLIBC_2.38 at most, while the rest of Wine needs 2.34. Fedora 41 and Ubuntu 24.04 (Mint 22)
# ship PipeWire 1.2 and 1.0, so they fall back to FL's own driver.
ASIO_PIPEWIRE=1.4.2 ASIO_GLIBC=2.38
ver_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }  # ver_ge A B: A >= B

pipewire_version() {  # the libpipewire version this system links against, or nothing
    local v n f
    for t in pipewire pw-cli; do
        command -v "$t" >/dev/null || continue
        v=$("$t" --version 2>/dev/null | sed -n 's/^Linked with libpipewire \([0-9.]*\).*/\1/p')
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    done
    v=$(pkg-config --modversion libpipewire-0.3 2>/dev/null) && [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    # The soname's file carries the version: libpipewire-0.3.so.0.1402.0 is 1.4.2.
    f=$({ ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | awk '/libpipewire-0\.3\.so\.0 .*x86-64/ {print $NF; exit}')
    [ -n "$f" ] || return 0
    n=$(readlink -f "$f" | sed -n 's/.*\.so\.0\.\([0-9]*\)\.[0-9]*$/\1/p')
    [ -n "$n" ] && printf '%s.%s.%s\n' $((n / 1000)) $((n % 1000 / 100)) $((n % 100))
}

pipewire_running() {  # PipeWire runs and PulseAudio does not, so PipeWire serves audio
    pgrep -u "$(id -u)" -x pipewire >/dev/null && ! pgrep -u "$(id -u)" -x pulseaudio >/dev/null
}

# ---------------------------------------------------------------- Wine helpers

wine_env() {  # wine_env CMD...: run a Wine tool on the prefix
    # winemenubuilder off: installers would otherwise write menu entries and file
    # associations that start the prefix with the wrong (system) Wine.
    run env WINEPREFIX="$PREFIX" WINEDEBUG=fixme-all WINEDLLOVERRIDES="winemenubuilder.exe=d" "$@"
}
wine_() { wine_env "$WINE_DIR/bin/wine" "$@"; }
wineboot_() {
    # mscoree and mshtml off: otherwise wineboot opens the Wine Mono and Gecko download
    # dialogs and waits for a click forever when nobody is there. The mono component
    # installs Mono without a dialog; Gecko is not needed (FL's panes are WebView2).
    # The timeout catches any other dialog that never closes.
    run env WINEPREFIX="$PREFIX" WINEDEBUG=fixme-all WINEDLLOVERRIDES="winemenubuilder.exe=d;mscoree,mshtml=" \
        timeout 600 "$WINE_DIR/bin/wineboot" "$@" \
        || { err "wineboot $* failed or did not finish within 10 minutes"; return 1; }
}
reg_add() { wine_ reg add "$@" /f >/dev/null; }

stop_prefix() {  # end every process of the prefix after a bounded wait
    # wineboot -u starts the prefix's autostart programs, so wineserver -w may never
    # return on its own; wait a little, then kill. timeout's 124 and -k's "no server"
    # status are both expected here, hence no error check.
    local ws=$1/bin/wineserver
    if $DRY; then printf '  + WINEPREFIX=%s wineserver -w (30 s at most), then wineserver -k\n' "$(q "$PREFIX")"; return 0; fi
    [ -x "$ws" ] && [ -d "$PREFIX" ] || return 0
    WINEPREFIX="$PREFIX" timeout 30 "$ws" -w 2>/dev/null || :
    WINEPREFIX="$PREFIX" "$ws" -k 2>/dev/null || :
}

is_prefix() { [ -f "$1/system.reg" ] && [ -d "$1/drive_c" ]; }

have_prefix() {  # for components that need the prefix
    if is_prefix "$PREFIX" || { $DRY && planned prefix; }; then return 0; fi
    note skip "$1: no Wine prefix at $PREFIX (run the prefix component)"
    return 1
}

have_wine() {
    if [ -x "$WINE_DIR/bin/wine" ] || { $DRY && planned wine; }; then return 0; fi
    note skip "$1: Wine build not installed in $WINE_DIR (run the wine component)"
    return 1
}

check_libs() {  # report shared libraries the build cannot find on this system
    local dir=$1 missing soname ldc
    # ldd fails on the shell scripts in bin/; only its "not found" lines matter here.
    missing=$( { find "$dir/lib/wine/x86_64-unix" "$dir/bin" -type f \( -name '*.so' -o -perm -u+x \) \
        -exec ldd {} + 2>/dev/null || :; } | awk '/=> not found/ {print $1}' | sort -u | while read -r soname; do
            # ntdll.so and win32u.so are Wine's own; its loader finds them, ldd cannot.
            [ -e "$dir/lib/wine/x86_64-unix/$soname" ] || printf '%s ' "$soname"
        done)
    if [ -n "$missing" ]; then
        warn "libraries missing for the Wine build: $missing"
        note next "Install the packages that provide: $missing (the deps component lists them)"
    else
        ok "every library the build links against is present"
    fi
    # Read the cache once: "ldconfig -p | grep -q" would trip pipefail when grep exits early.
    ldc=$({ ldconfig -p || /sbin/ldconfig -p; } 2>/dev/null) || ldc=''
    missing=''
    for soname in $DLOPEN_LIBS; do
        case "$ldc" in *"$soname (libc6,x86-64)"*) ;; *) missing="$missing $soname" ;; esac
    done
    [ -z "$missing" ] || warn "optional libraries not found (features off without them):$missing"
}

# ---------------------------------------------------------------- the tarball

TAR_SHA='' TAR_KB=0
fetch_tarball() {  # sets TARBALL, TAR_SHA, TAR_KB; returns 1 with a message on failure
    local sha_file expected st
    if [ -n "$TARBALL" ]; then
        [ -f "$TARBALL" ] || { err "no such file: $TARBALL"; return 1; }
        TARBALL=$(cd "$(dirname "$TARBALL")" && pwd)/$(basename "$TARBALL")
    else
        TARBALL="$CACHE/downloads/$TARNAME"
        need_space "$CACHE" 1048576 "the download" || return 1
        run mkdir -p "$CACHE/downloads" || return 1
        download "$URL_BASE/$TARNAME.sha256" "$TARBALL.sha256" || return 1
        if [ -f "$TARBALL" ] && [ "$(sha256sum "$TARBALL" | awk '{print $1}')" = "$(awk '{print $1}' "$TARBALL.sha256")" ]; then
            ok "using the copy downloaded earlier"
        else
            download "$URL_BASE/$TARNAME" "$TARBALL" || return 1
        fi
        # A signature is optional; HTTP 404 (curl 22, wget 8) means none was published.
        rm -f "$TARBALL.asc"
        download "$URL_BASE/$TARNAME.asc" "$TARBALL.asc" quiet || st=$?
        [ "${st:-0}" -eq 0 ] || rm -f "$TARBALL.asc"
        case "${st:-0}" in 0|22|8) ;; *) warn "could not check for a signature file (download error $st)" ;; esac
    fi
    $DRY && return 0
    sha_file="$TARBALL.sha256"
    [ -f "$sha_file" ] || { err "$sha_file is missing; download it from the release page next to the tarball"; return 1; }
    expected=$(awk 'NR==1 {print $1}' "$sha_file")
    TAR_SHA=$(sha256sum "$TARBALL" | awk '{print $1}')
    [ "$TAR_SHA" = "$expected" ] || { err "SHA-256 mismatch for $TARBALL (expected $expected, got $TAR_SHA); delete it and rerun"; return 1; }
    ok "SHA-256 verified"
    if [ -f "$TARBALL.asc" ]; then
        if ! command -v gpg >/dev/null; then
            warn "a signature exists but gpg is not installed; only the SHA-256 was checked"
        else
            st=$(gpg --batch --status-fd 1 --verify "$TARBALL.asc" "$TARBALL" 2>/dev/null || :)
            case "$st" in
                *"[GNUPG:] BADSIG"*) err "the GPG signature does NOT match the tarball"; return 1 ;;
                *"[GNUPG:] GOODSIG"*) ok "GPG signature good" ;;
                *"[GNUPG:] NO_PUBKEY"*) warn "GPG signature present, but its key is not in your keyring; only the SHA-256 was checked" ;;
                *) warn "GPG could not check the signature; only the SHA-256 was checked" ;;
            esac
        fi
    fi
    # Only members under the one top directory, no parent-directory tricks.
    if tar -tJf "$TARBALL" | grep -qvE "^$NAME/" || tar -tJf "$TARBALL" | grep -qE '(^|/)\.\.(/|$)'; then
        err "$TARBALL does not look like a $NAME tarball (unexpected paths inside)"; return 1
    fi
    TAR_KB=$(xz --robot --list "$TARBALL" | awk '$1=="totals" {print int($5/1024)}')
}

fetch_fl_installer() {  # sets FL_INSTALLER to the newest installer from Image-Line, downloading it if needed
    local name=flstudio_win64.exe final out
    need_space "$CACHE" 1572864 "the FL Studio installer" || return 1
    run mkdir -p "$CACHE/downloads" || return 1
    # The link redirects to a file named after the version, so a copy fetched earlier is found by
    # name. Without curl the name is unknown and the file is fetched again.
    if command -v curl >/dev/null; then
        final=$(curl -fsSIL --proto '=https' -o /dev/null -w '%{url_effective}' "$FL_URL" 2>/dev/null) || final=
        case "${final##*/}" in
            flstudio_win64_*[!0-9.]*.exe) ;;
            flstudio_win64_[0-9]*.exe) name=${final##*/} ;;
        esac
    fi
    out="$CACHE/downloads/$name"
    if [ "$name" != flstudio_win64.exe ] && [ -f "$out" ]; then
        ok "using the copy of $name downloaded earlier"
    else
        say "downloading the newest FL Studio installer from Image-Line (about 1.1 GB)"
        download "$FL_URL" "$out" || return 1
    fi
    FL_INSTALLER=$out
    $DRY && return 0
    # shortcut: only HTTPS to image-line.com vouches for this file, there is no Authenticode check;
    # verify the signature with osslsigncode if that ever becomes a dependency.
    # This check only tells an installer from an error page.
    if [ "$(head -c 2 "$out")" != MZ ] || [ "$(wc -c <"$out")" -lt 104857600 ]; then
        err "$out is not an FL Studio installer (too small, or not a Windows program); delete it and rerun"
        return 1
    fi
    ok "$name downloaded"
}

download() {  # download URL OUT [quiet]
    local rc=0
    if command -v curl >/dev/null; then
        if [ "${3:-}" = quiet ]; then run curl -fsL --proto '=https' -o "$2.part" "$1" || rc=$?
        else run curl -fL --proto '=https' --retry 3 --progress-bar -o "$2.part" "$1" || rc=$?; fi
    elif command -v wget >/dev/null; then
        if [ "${3:-}" = quiet ]; then run wget -q -O "$2.part" "$1" || rc=$?
        else run wget -O "$2.part" "$1" || rc=$?; fi
    else
        err "neither curl nor wget is installed"; return 1
    fi
    if [ "$rc" -ne 0 ]; then
        rm -f "$2.part"
        [ "${3:-}" = quiet ] || err "download failed: $1"
        return "$rc"
    fi
    $DRY || mv -f "$2.part" "$2"
}

install_tree() {  # install_tree DEST: unpack the build to DEST, upgrading in place
    local dest=$1 parent tmp
    parent=$(dirname "$dest")
    if [ -e "$dest" ] && [ ! -f "$dest/$STAMP" ]; then
        err "$dest exists and was not installed by this script; move it away and rerun"
        return 1
    fi
    if [ -f "$dest/$STAMP" ] && [ "$(cat "$dest/$STAMP")" = "$TAR_SHA" ]; then
        ok "$dest is already this build"
        return 0
    fi
    need_space "$parent" $(( TAR_KB + 102400 )) "unpacking the Wine build" || return 1
    run mkdir -p "$parent"
    if $DRY; then
        printf '  + tar -xJf %s into %s (old tree replaced after a full unpack)\n' "$(q "$TARBALL")" "$(q "$dest")"
        return 0
    fi
    # Unpack beside the target and swap, so a failed unpack leaves the old build working.
    tmp=$(mktemp -d "$parent/.$NAME.new.XXXXXX")
    run tar -xJf "$TARBALL" -C "$tmp" || { rm -rf "$tmp"; err "unpacking failed"; return 1; }
    printf '%s\n' "$TAR_SHA" >"$tmp/$NAME/$STAMP"
    [ ! -e "$dest" ] || mv "$dest" "$tmp/old"
    mv "$tmp/$NAME" "$dest"
    rm -rf "$tmp"
    ok "installed $(cat "$dest/VERSION" 2>/dev/null || echo "$REL") in $dest"
}

# ---------------------------------------------------------------- components

comp_deps() {
    say "Runtime libraries"
    if [ "$FAMILY" = unknown ]; then
        warn "unknown distribution ($DISTRO_NAME); install these 64-bit libraries yourself:"
        printf '%s\n' "$GENERIC_LIBS" | sed 's/^/    /'
        note skip "deps: unknown distribution, library list printed above"
        return 0
    fi
    local pkgs rc=0
    # shellcheck disable=SC2086  # word splitting of the package lists is intended
    case "$FAMILY" in
        arch) run_root pacman -S --needed --noconfirm $PKGS || rc=$? ;;
        debian)
            run_root apt-get update || rc=$?
            if [ "$rc" -eq 0 ]; then
                pkgs=$(resolve_pkgs)
                run_root apt-get install -y --no-install-recommends $pkgs || rc=$?
            fi ;;
        fedora) run_root dnf install -y $PKGS || rc=$? ;;
        suse) run_root zypper --non-interactive install --no-recommends $PKGS || rc=$? ;;
    esac
    if [ "$rc" -eq 100 ]; then note skip "deps: packages not installed (sudo missing or declined)"; return 0; fi
    if [ "$rc" -ne 0 ]; then note fail "deps: the package manager failed (status $rc, output above)"; return 1; fi
    note ok "deps: runtime packages for $DISTRO_NAME"
}

comp_jack() {
    say "PipeWire JACK"
    local rc=0
    case "$FAMILY" in
        # --ask=4 answers pacman's "remove conflicting jack2?" with yes; --noconfirm alone says no.
        arch) run_root pacman -S --needed --noconfirm --ask=4 pipewire-jack || rc=$? ;;
        fedora) run_root dnf swap -y jack-audio-connection-kit pipewire-jack-audio-connection-kit || rc=$? ;;
        *)
            # Debian and openSUSE keep jack2 installed and switch libjack with ld.so.conf
            # snippets whose names differ between releases; no single safe command.
            note skip "jack: no automatic swap on $DISTRO_NAME"
            note next "Replace jack2 with PipeWire's JACK as your distribution documents (guide section 1)"
            return 0 ;;
    esac
    if [ "$rc" -eq 100 ]; then note skip "jack: swap not done (sudo missing or declined)"; return 0; fi
    if [ "$rc" -ne 0 ]; then note fail "jack: the package manager failed (status $rc)"; return 1; fi
    note ok "jack: jack2 replaced by PipeWire's JACK"
}

comp_wine() {
    say "Wine build"
    if [ -n "$FETCH_ERR" ]; then note fail "wine: $FETCH_ERR"; return 1; fi
    is_prefix "$PREFIX" && stop_prefix "$WINE_DIR"
    install_tree "$WINE_DIR"
    if ! $DRY; then
        "$WINE_DIR/bin/wine" --version || { note fail "wine: the installed build does not run"; return 1; }
        check_libs "$WINE_DIR"
    fi
    note ok "wine: $NAME in $WINE_DIR"
}

comp_prefix() {
    say "Wine prefix $PREFIX"
    have_wine prefix || return 0
    local stamp size
    if [ "$PREFIX_ACTION" = backup ]; then
        stamp=$(date +%Y%m%d-%H%M%S)
        size=$(du -sk "$PREFIX" | awk '{print $1}')
        need_space "$(dirname "$PREFIX")" $(( size + 102400 )) "the prefix backup"
        stop_prefix "$WINE_DIR"
        run cp -a --reflink=auto "$PREFIX" "$PREFIX.backup-$stamp"
        note ok "prefix: backed up to $PREFIX.backup-$stamp"
    fi
    if [ "$PREFIX_ACTION" = new ]; then
        need_space "$(dirname "$PREFIX")" 4194304 "a new prefix with FL Studio"
        run mkdir -p "$(dirname "$PREFIX")"
        wineboot_ -i
    else
        wineboot_ -u
    fi
    stop_prefix "$WINE_DIR"
    is_prefix "$PREFIX" || $DRY || { note fail "prefix: wineboot left no prefix at $PREFIX"; return 1; }
    reg_add 'HKCU\Software\Wine\DllOverrides' /v winemenubuilder.exe /d ''
    local kv k t v
    for kv in FontSmoothing:REG_SZ:2 FontSmoothingType:REG_DWORD:2 \
              FontSmoothingGradientOrientation:REG_DWORD:1 FontSmoothingOrientation:REG_DWORD:1; do
        IFS=: read -r k t v <<<"$kv"
        reg_add 'HKCU\Control Panel\Desktop' /v "$k" /t "$t" /d "$v"
    done
    stop_prefix "$WINE_DIR"
    if [ "$PREFIX_ACTION" = new ]; then note ok "prefix: created $PREFIX"; else note ok "prefix: updated $PREFIX"; fi
    note next "Match the prefix DPI to your desktop scale (guide section 3) and copy Windows fonts in if you have them"
}

mono_installed() {  # Wine Mono $MONO_VER registered in the prefix, and .NET 4 in place
    local out
    # Captured first: "grep | grep -q" would trip pipefail when the second grep exits early.
    out=$(grep -A1 -F '"DisplayName"="Wine Mono Windows Support"' "$PREFIX/system.reg" 2>/dev/null) || return 1
    case "$out" in *"\"DisplayVersion\"=\"$MONO_VER\""*) ;; *) return 1 ;; esac
    [ -d "$PREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319" ]
}

comp_mono() {
    say "Wine Mono $MONO_VER"
    have_wine mono && have_prefix mono || return 0
    if ! $DRY && mono_installed; then
        note ok "mono: Wine Mono $MONO_VER already installed"
        return 0
    fi
    local msi="$CACHE/mono/wine-mono-$MONO_VER-x86.msi"
    run mkdir -p "$CACHE/mono"
    [ -s "$msi" ] || download "$MONO_URL" "$msi" || { note fail "mono: could not download $MONO_URL"; return 1; }
    if ! $DRY && [ "$(sha256sum "$msi" | awk '{print $1}')" != "$MONO_SHA" ]; then
        rm -f "$msi"
        note fail "mono: the downloaded MSI does not match Wine's expected SHA-256; removed it, rerun to download again"
        return 1
    fi
    need_space "$PREFIX" 512000 "Wine Mono"
    # /qn: no dialogs; the timeout keeps a stuck installer from holding the run forever.
    wine_env timeout 600 "$WINE_DIR/bin/wine" msiexec /i "$msi" /qn \
        || { note fail "mono: msiexec failed or did not finish within 10 minutes"; return 1; }
    stop_prefix "$WINE_DIR"
    $DRY && { note ok "mono: Wine Mono $MONO_VER"; return 0; }
    if ! mono_installed; then
        note fail "mono: msiexec finished but Wine Mono $MONO_VER is not registered in the prefix"
        return 1
    fi
    note ok "mono: Wine Mono $MONO_VER installed"
}

comp_fl() {
    say "FL Studio installer"
    have_wine fl && have_prefix fl || return 0
    if [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
        note skip "fl: no graphical session to show the installer in"
        return 0
    fi
    if [ -z "$FL_INSTALLER" ]; then
        # A rerun, say for a newer Wine build, must not fetch 1.1 GB and reinstall what is there.
        if ls "$PREFIX/drive_c/Program Files/Image-Line/"FL\ Studio*/FL64.exe >/dev/null 2>&1; then
            note skip "fl: FL Studio is already in the prefix (to update it: --components fl --fl-installer FILE)"
            return 0
        fi
        fetch_fl_installer || { note fail "fl: could not download the FL Studio installer (get it from image-line.com, then --components fl --fl-installer FILE)"; return 1; }
    fi
    # In a dry run the download folder may not exist yet.
    ( { $DRY || cd "$(dirname "$FL_INSTALLER")"; } && wine_ "$FL_INSTALLER")
    # The installer may start FL at the end; the prefix stays up until FL closes.
    if ! $DRY && fl_running; then
        say "FL Studio is running; close it to continue"
        while fl_running; do sleep 2; done
    fi
    stop_prefix "$WINE_DIR"
    if $DRY || ls "$PREFIX/drive_c/Program Files/Image-Line/"FL\ Studio*/FL64.exe >/dev/null 2>&1; then
        note ok "fl: FL Studio installed"
    else
        note fail "fl: the installer finished but FL64.exe is not in the prefix"
        return 1
    fi
}

comp_vcrun() {
    say "Visual C++ runtime"
    have_wine vcrun && have_prefix vcrun || return 0
    command -v cabextract >/dev/null || $DRY || { note fail "vcrun: cabextract is not installed (deps component)"; return 1; }
    local a dir suffix exe work c f n=0 d
    run mkdir -p "$CACHE/vcredist"
    for a in x64:system32:amd64 x86:syswow64:x86; do
        IFS=: read -r a dir suffix <<<"$a"
        exe="$CACHE/vcredist/vc_redist.$a.exe"
        [ -s "$exe" ] || download "$VC_URL/vc_redist.$a.exe" "$exe" \
            || { note fail "vcrun: could not download vc_redist.$a.exe from Microsoft"; return 1; }
        if $DRY; then
            printf '  + cabextract %s, copy its *_%s DLLs into %s\n' "$(q "$exe")" "$suffix" "$dir"
            continue
        fi
        work=$(mktemp -d)
        # cabextract warns about the signature bytes after every cabinet; show its
        # output only when it fails.
        if ! (cd "$work" && cabextract -q -L "$exe" 2>"$work/cab.log"); then
            cat "$work/cab.log" >&2
            rm -rf "$work" "$exe"
            note fail "vcrun: vc_redist.$a.exe is damaged; removed it, rerun to download again"
            return 1
        fi
        # The a* members are cabinets and MSI databases; only the cabinets hold the DLLs.
        for c in "$work"/a*; do
            [ "$(head -c4 "$c")" = MSCF ] || continue
            cabextract -q -L -d "$work/out" "$c" 2>"$work/cab.log" || { cat "$work/cab.log" >&2; rm -rf "$work"; note fail "vcrun: could not unpack $(basename "$c") of vc_redist.$a.exe"; return 1; }
        done
        for f in "$work"/out/*_"$suffix"; do
            [ -f "$f" ] || continue
            cp -f "$f" "$PREFIX/drive_c/windows/$dir/$(basename "$f" "_$suffix")"
            n=$((n + 1))
        done
        rm -rf "$work"
    done
    for d in $VC_DLLS; do reg_add 'HKCU\Software\Wine\DllOverrides' /v "*$d" /d native,builtin; done
    stop_prefix "$WINE_DIR"
    $DRY && { note ok "vcrun: Visual C++ runtime"; return 0; }
    # Wine's builtin DLLs carry this string; Microsoft's do not.
    for d in system32 syswow64; do
        if grep -q 'Wine builtin DLL' "$PREFIX/drive_c/windows/$d/msvcp140.dll"; then
            note fail "vcrun: $d/msvcp140.dll is still Wine's builtin"
            return 1
        fi
    done
    note ok "vcrun: $n Microsoft runtime DLLs in the prefix"
    note next "Rerun with --components vcrun after anything that updates the prefix (a Wine upgrade, a new installer)"
}

comp_webview() {
    say "WebView2 panes"
    have_wine webview && have_prefix webview || return 0
    # WebView2 on Windows 8 skips DirectComposition, which Wine lacks; FL still sees Windows 10.
    reg_add 'HKCU\Software\Wine\AppDefaults\msedgewebview2.exe' /v Version /t REG_SZ /d win8
    # Patches 02 to 04 make DirectComposition half work; keep FL's panes off it.
    reg_add 'HKCU\Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments' /v FL64.exe /d --disable-direct-composition
    reg_add 'HKLM\Software\Policies\Microsoft\EdgeUpdate' /v UpdateDefault /t REG_DWORD /d 0
    local s missing=
    for s in edgeupdate edgeupdatem; do
        # Writing Start into a service that does not exist would leave a broken service key.
        # system.reg stores CurrentControlSet under its real name, ControlSet001.
        if $DRY || grep -qi "^\[System\\\\\\\\ControlSet001\\\\\\\\Services\\\\\\\\$s\]" "$PREFIX/system.reg"; then
            reg_add "HKLM\\System\\CurrentControlSet\\Services\\$s" /v Start /t REG_DWORD /d 4
        else
            missing="$missing $s"
        fi
    done
    stop_prefix "$WINE_DIR"
    if [ -n "$missing" ]; then
        note ok "webview: pane settings set; Edge updater not installed yet"
        note next "After FL Studio's installer has installed WebView2, rerun with --components webview"
    else
        note ok "webview: pane settings set, Edge updater disabled"
    fi
}

comp_asio() {
    say "PipeASIO"
    have_wine asio && have_prefix asio || return 0
    [ -x "$WINE_DIR/bin/pipeasio-register" ] || $DRY || { note fail "asio: pipeasio-register missing from $WINE_DIR"; return 1; }
    wine_env WINE="$WINE_DIR/bin/wine" PIPEASIO_PREFIX="$WINE_DIR" "$WINE_DIR/bin/pipeasio-register"
    stop_prefix "$WINE_DIR"
    note ok "asio: PipeASIO registered"
    note next "In FL Studio: Options, Audio, pick PipeASIO and turn off \"Mix in buffer switch\" (guide section 5)"
}

write_file() {  # write_file PATH MODE < content
    if $DRY; then printf '  + write %s\n' "$(q "$1")"; cat >/dev/null; return 0; fi
    mkdir -p "$(dirname "$1")"
    cat >"$1.tmp" && chmod "$2" "$1.tmp" && mv -f "$1.tmp" "$1"
}

ours_or_absent() {  # refuse to overwrite a file this script did not write
    [ ! -e "$1" ] || grep -qF -e "$MARK" -e "$DESK_MARK" "$1"
}

comp_launcher() {
    say "Launcher and menu entries"
    local f
    for f in "$BIN_DIR/fl-studio" "$BIN_DIR/fl-wine" "$APP_DIR/fl-studio.desktop" \
             "$APP_DIR/fl-studio-open.desktop" "$APP_DIR/fl-studio-protocol.desktop" \
             "$APP_DIR/fl-studio-cloud-plugins.desktop"; do
        ours_or_absent "$f" || { note fail "launcher: $f exists and was not written by this script; move it away and rerun"; return 1; }
    done
    { printf '#!/bin/sh\n%s\n' "$MARK"
      cat <<'EOF'
# fl-studio              start FL Studio
# fl-studio --app EXE    start another program of the prefix (Unix path)
# fl-studio --open FILE  run an .exe, .bat or .cmd (Unix path) in the prefix and wait
# fl-studio URL          hand a flstudio:// link to the running FL
EOF
      printf 'export WINEPREFIX=%s\nbin=%s\n' "$(sq "$PREFIX")" "$(sq "$WINE_DIR/bin")"
      cat <<'EOF'
export WINEDEBUG="${WINEDEBUG:-fixme-all}"  # keep err: lines and crash reports
# Desktop launchers pass stdout/stderr as a journal socket, which Wine hands on as a
# handle Electron apps cannot open. Outside a terminal, log to a file instead.
if [ ! -t 2 ]; then
    logdir="${XDG_CACHE_HOME:-$HOME/.cache}/fl-studio"
    mkdir -p "$logdir"
    case "$1" in
        "") name=FL64 ;;
        --app) name=$(basename "$2" .exe) ;;
        --open) name=$(basename "$2"); name=${name%.*} ;;
        *) name=link ;;
    esac
    exec >"$logdir/$name.log" 2>&1 </dev/null
fi
mode=side
case "$1" in
    "")
        mode=fl
        # FL_DIR overrides; otherwise FL Studio 2026, else the newest FL Studio folder.
        il="$WINEPREFIX/drive_c/Program Files/Image-Line"
        dir=${FL_DIR:-"$il/FL Studio 2026"}
        if [ ! -f "$dir/FL64.exe" ]; then
            for d in "$il"/FL\ Studio*/; do [ -f "$d/FL64.exe" ] && dir=$d; done
        fi
        cd "$dir" || exit 1
        "$bin/wine" FL64.exe ;;
    --app)
        shift; app=$1; shift
        cd "$(dirname "$app")" || exit 1
        "$bin/wine" "$app" "$@" ;;
    --open)
        # start runs programs and batch files alike; /wait holds the shutdown below.
        shift; file=$1; shift
        cd "$(dirname "$file")" || exit 1
        "$bin/wine" start /wait /unix "$file" "$@" ;;
    *)
        exec "$bin/wine" start "$@" ;;
esac
status=$?
# FL closing ends every process in the prefix. A side program closing ends it only
# when neither FL nor another program started by this script still runs.
if [ "$mode" = fl ]; then
    pgrep -x FL64.exe >/dev/null || "$bin/wineserver" -k
else
    others=$(pgrep -f '\.local/bin/fl-studio' | grep -vx "$$")
    pgrep -x FL64.exe >/dev/null || [ -n "$others" ] || "$bin/wineserver" -k
fi
exit $status
EOF
    } | write_file "$BIN_DIR/fl-studio" 755
    { printf '#!/bin/sh\n%s\n# Plain Wine for the FL Studio prefix (file and protocol handlers); see fl-studio.\n' "$MARK"
      printf 'export WINEPREFIX=%s\n' "$(sq "$PREFIX")"
      cat <<'EOF'
export WINEDEBUG="${WINEDEBUG:-fixme-all}"
if [ ! -t 2 ]; then
    logdir="${XDG_CACHE_HOME:-$HOME/.cache}/fl-studio"
    mkdir -p "$logdir"
    exec >"$logdir/handler.log" 2>&1 </dev/null
fi
EOF
      printf 'exec %s "$@"\n' "$(sq "$WINE_DIR/bin/wine")"
    } | write_file "$BIN_DIR/fl-wine" 755
    # Desktop entries call the scripts by full path: ~/.local/bin is not on every session's PATH.
    local fs="\"$BIN_DIR/fl-studio\"" fw="\"$BIN_DIR/fl-wine\""
    write_file "$APP_DIR/fl-studio.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=FL Studio 2026
Comment=FL Studio under the wine-fl build
Exec=$fs
Icon=wine
Categories=AudioVideo;Audio;Midi;
StartupNotify=true
StartupWMClass=fl64.exe
$DESK_MARK
EOF
    write_file "$APP_DIR/fl-studio-open.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=Run in FL Studio Wine prefix
Exec=$fs --open %f
MimeType=application/vnd.microsoft.portable-executable;application/x-msdownload;application/x-ms-dos-executable;application/x-dosexec;application/x-ms-ne-executable;application/x-bat;
Icon=wine
NoDisplay=true
$DESK_MARK
EOF
    write_file "$APP_DIR/fl-studio-protocol.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=FL Studio link handler
MimeType=x-scheme-handler/flstudio;
Exec=$fs %u
NoDisplay=true
$DESK_MARK
EOF
    write_file "$APP_DIR/fl-studio-cloud-plugins.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=FL Cloud Plugins link handler
MimeType=x-scheme-handler/fl-cloud-plugins;
Exec=$fw start %u
NoDisplay=true
$DESK_MARK
EOF
    refresh_menus
    note ok "launcher: $BIN_DIR/fl-studio, fl-wine and 4 entries in $APP_DIR"
    case ":$PATH:" in *":$BIN_DIR:"*) ;; *) note next "Add $BIN_DIR to your PATH to run fl-studio from a terminal" ;; esac
}

refresh_menus() {
    if command -v update-desktop-database >/dev/null; then
        run update-desktop-database "$APP_DIR" || warn "update-desktop-database failed; menus may need a re-login"
    fi
    if command -v kbuildsycoca6 >/dev/null; then
        run kbuildsycoca6 >/dev/null 2>&1 || warn "kbuildsycoca6 failed; KDE menus may need a re-login"
    fi
}

comp_bottles() {
    say "Bottles runner"
    if [ -n "$FETCH_ERR" ]; then note fail "bottles: $FETCH_ERR"; return 1; fi
    install_tree "$BOTTLES_RUNNERS/$NAME"
    note ok "bottles: runner $NAME (pick it in a bottle's settings)"
}

# ---------------------------------------------------------------- uninstall

do_uninstall() {
    local f p n=0
    say "Removing what this script installed"
    for f in "$BIN_DIR/fl-studio" "$BIN_DIR/fl-wine" "$APP_DIR/fl-studio.desktop" \
             "$APP_DIR/fl-studio-open.desktop" "$APP_DIR/fl-studio-protocol.desktop" \
             "$APP_DIR/fl-studio-cloud-plugins.desktop"; do
        [ -e "$f" ] || continue
        if grep -qF -e "$MARK" -e "$DESK_MARK" "$f"; then
            [ "$f" = "$BIN_DIR/fl-studio" ] && p=$(sed -n "s/^export WINEPREFIX='\(.*\)'$/\1/p" "$f")
            run rm -f "$f"; n=$((n + 1))
        else
            warn "kept $f: not written by this script"
        fi
    done
    [ "$n" -eq 0 ] || refresh_menus
    for f in "$WINE_DIR" "$BOTTLES_RUNNERS/$NAME"; do
        [ -e "$f" ] || continue
        if [ -f "$f/$STAMP" ]; then run rm -rf "$f"; else warn "kept $f: not installed by this script"; fi
    done
    # The launcher logs go with the launcher; logs of a hand-made launcher stay.
    [ "$n" -eq 0 ] || [ ! -d "$HOME/.cache/fl-studio" ] || run rm -rf "$HOME/.cache/fl-studio"
    [ -d "$CACHE" ] && run rm -rf "$CACHE"
    # The prefix holds FL, plugins and licences: only with --purge, and only after asking
    # (--purge --yes is the explicit, unattended form).
    PREFIX=$(abs_prefix "${PREFIX:-${p:-}}")
    if $PURGE; then
        if ! is_prefix "$PREFIX"; then
            warn "no Wine prefix at $PREFIX; nothing to purge"
        elif $YES || ask_yn "Delete the Wine prefix $PREFIX with everything installed in it?" n; then
            run rm -rf "$PREFIX"
        else
            say "kept $PREFIX"
        fi
    elif is_prefix "$PREFIX"; then
        say "kept the prefix $PREFIX (--purge removes it)"
    fi
    say "Packages from your distribution were left installed."
    exit 0
}

# ---------------------------------------------------------------- planning

$UNINSTALL && do_uninstall

offered() {  # offered COMPONENT: prints why not, returns 1, when it does not apply here
    case "$1" in
        jack)
            pipewire_running || { echo "PipeWire is not the running audio server"; return 1; }
            if [ -z "$JACK2" ] || ! pkg_installed "$JACK2"; then echo "jack2 is not installed"; return 1; fi ;;
        bottles) [ -d "$BOTTLES_RUNNERS" ] || { echo "Flatpak Bottles is not installed"; return 1; } ;;
        asio)
            local v
            pipewire_running || { echo "PipeWire is not running"; return 1; }
            v=$(pipewire_version)
            [ -n "$v" ] || { echo "the PipeWire version could not be determined"; return 1; }
            ver_ge "$v" "$ASIO_PIPEWIRE" || { echo "PipeASIO needs PipeWire $ASIO_PIPEWIRE or newer, this system has $v"; return 1; }
            ver_ge "$glibc" "$ASIO_GLIBC" || { echo "PipeASIO needs glibc $ASIO_GLIBC or newer, this system has $glibc"; return 1; } ;;
    esac
}

desc() {
    case "$1" in
        deps) echo "Runtime libraries ($FAMILY packages, sudo)" ;;
        jack) echo "Replace jack2 with PipeWire's JACK (sudo)" ;;
        wine) echo "Install $NAME to ~/.local/opt" ;;
        prefix) echo "Create or update the Wine prefix" ;;
        mono) echo "Wine Mono $MONO_VER (.NET for plugin installers)" ;;
        fl) echo "Download the newest FL Studio installer and run it" ;;
        vcrun) echo "Microsoft Visual C++ runtime (PACE/iLok plugins)" ;;
        webview) echo "Browser and FL Cloud pane settings (WebView2)" ;;
        asio) echo "Register the PipeASIO driver" ;;
        launcher) echo "fl-studio launcher, menu entry, flstudio:// links" ;;
        bottles) echo "Add the build as a Bottles runner" ;;
    esac
}

choose_components() {  # interactive selection; prints the chosen names
    local c avail="" out tmp i n choice tool=
    for c in $ALL_COMPONENTS; do offered "$c" >/dev/null && avail="$avail $c"; done
    command -v whiptail >/dev/null && tool=whiptail
    [ -z "$tool" ] && command -v dialog >/dev/null && tool=dialog
    if [ -n "$tool" ]; then
        local args=()
        for c in $avail; do args+=("$c" "$(desc "$c")" ON); done
        tmp=$(mktemp)
        if ! "$tool" --title "FL Studio on Linux ($NAME)" --separate-output \
                --checklist "Space toggles, Enter accepts." 20 76 11 "${args[@]}" \
                </dev/tty >/dev/tty 2>"$tmp"; then
            rm -f "$tmp"; die "cancelled"
        fi
        out=$(tr '\n' ' ' <"$tmp"); rm -f "$tmp"
        printf '%s\n' "$out"
        return
    fi
    local -a names=() on=()
    for c in $avail; do names+=("$c"); on+=(1); done
    n=${#names[@]}
    while :; do
        for ((i = 0; i < n; i++)); do
            printf '  %2d) [%s] %-9s %s\n' $((i + 1)) "$([ "${on[i]}" = 1 ] && echo x || echo ' ')" \
                "${names[i]}" "$(desc "${names[i]}")" >/dev/tty
        done
        printf 'Numbers to toggle (space separated), Enter to continue: ' >/dev/tty
        read -r choice </dev/tty || choice=
        [ -n "$choice" ] || break
        for i in $choice; do
            case "$i" in *[!0-9]*|"") continue ;; esac
            [ "$i" -ge 1 ] && [ "$i" -le "$n" ] && on[i-1]=$((1 - on[i-1]))
        done
    done
    out=
    for ((i = 0; i < n; i++)); do [ "${on[i]}" = 1 ] && out="$out ${names[i]}"; done
    printf '%s\n' "${out# }"
}

planned() { case " $PLAN " in *" $1 "*) return 0 ;; esac; return 1; }

say "FL Studio on Linux, installer for $NAME"
printf '  system: %s (%s family), glibc %s\n' "${DISTRO_NAME:-unknown}" "$FAMILY" "$glibc"
$DRY && say "dry run: nothing will be changed"

if [ -n "$COMPONENTS" ]; then
    for c in $COMPONENTS; do
        case " $ALL_COMPONENTS " in *" $c "*) ;; *) die "unknown component $c (see --help)" ;; esac
    done
    REQUESTED=$COMPONENTS
elif $YES || ! $HAVE_TTY; then
    $HAVE_TTY || $YES || die "no terminal for the menu; rerun with --yes or --components"
    REQUESTED=$ALL_COMPONENTS
else
    REQUESTED=$(choose_components)
fi
PLAN=
for c in $ALL_COMPONENTS; do
    case " $REQUESTED " in *" $c "*) ;; *) continue ;; esac
    if why=$(offered "$c"); then PLAN="$PLAN $c"; else
        note skip "$c: $why"
        [ "$c" != asio ] || note next "Without PipeASIO, pick FL Studio's own \"FL Studio ASIO\" driver under Options, Audio: it plays through Wine's PulseAudio driver into PipeWire-Pulse or PulseAudio, with more latency"
    fi
done
PLAN=${PLAN# }
[ -n "$PLAN" ] || die "nothing to do"

# Questions first, so the run itself does not stop to ask (sudo prompts aside).
if [ -z "$PREFIX" ] && ! $YES && planned prefix; then
    PREFIX=$(ask_text "Wine prefix for FL Studio" "$DEFAULT_PREFIX")
fi
PREFIX=$(abs_prefix "$PREFIX")
PREFIX_ACTION=reuse
while planned prefix; do
    if [ ! -e "$PREFIX" ] || [ -z "$(ls -A "$PREFIX")" ]; then PREFIX_ACTION=new; break; fi
    if ! is_prefix "$PREFIX"; then
        $YES && die "$PREFIX exists but is not a Wine prefix; pass another --prefix"
        PREFIX=$(abs_prefix "$(ask_text "$PREFIX is not a Wine prefix. Another path" "$DEFAULT_PREFIX-2")")
        continue
    fi
    if $YES; then
        # Unattended, an existing prefix is backed up before Wine updates it.
        need_tools awk du || exit 1
        size=$(du -sk "$PREFIX" | awk '{print $1}')
        [ "$(free_kb "$(dirname "$PREFIX")")" -gt $(( size + 102400 )) ] \
            || die "$PREFIX exists and there is no room for a backup ($(( size / 1024 )) MiB); rerun without --yes to choose"
        PREFIX_ACTION=backup; break
    fi
    $HAVE_TTY || die "$PREFIX already exists; rerun from a terminal to choose, or with --yes to back it up first"
    printf '%s already exists (%s).\n  b) back it up, then update it\n  r) reuse it as it is\n  o) use another path\n  q) quit\n' \
        "$PREFIX" "$(du -sh "$PREFIX" | awk '{print $1}')" >/dev/tty
    case "$(ask_text "Choice" b)" in
        b) PREFIX_ACTION=backup; break ;;
        r) PREFIX_ACTION=reuse; break ;;
        o) PREFIX=$(abs_prefix "$(ask_text "Prefix path" "$DEFAULT_PREFIX-2")") ;;
        q) exit 0 ;;
    esac
done
if planned fl; then
    [ -n "$FL_INSTALLER" ] || FL_INSTALLER=$(ask_text "Path to an FL Studio installer .exe (empty to download the newest from Image-Line)" "")
    if [ -n "$FL_INSTALLER" ]; then
        [ -f "$FL_INSTALLER" ] || die "no such file: $FL_INSTALLER"
        case "$FL_INSTALLER" in *.exe|*.EXE) ;; *) die "$FL_INSTALLER is not an .exe" ;; esac
        FL_INSTALLER=$(cd "$(dirname "$FL_INSTALLER")" && pwd)/$(basename "$FL_INSTALLER")
    fi
fi

if ! $DRY; then
    mkdir -p "$CACHE"
    LOG="$CACHE/install-$(date +%Y%m%d-%H%M%S).log"
    exec > >(tee -a "$LOG") 2>&1
    say "log: $LOG"
fi
printf '  plan: %s\n  prefix: %s%s\n' "$PLAN" "$PREFIX" "$(planned prefix && printf ' (%s)' "$PREFIX_ACTION")"

# Things the installer must not change but the user should know.
if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -z "${DISPLAY:-}" ]; then
    warn "Wayland session without XWayland (DISPLAY is empty): Wine opens its windows through X11, so enable XWayland"
fi
nice_limit=$(ulimit -e)
if [ "$nice_limit" != unlimited ] && [ "$nice_limit" -le 20 ]; then
    warn "your nice limit (ulimit -e) is $nice_limit; Wine only raises audio thread priority above 20"
    note next "Allow higher thread priority: add yourself to your distribution's realtime or audio group (on Arch: realtime-privileges and group realtime), or a limits.d line such as '@audio - nice -11', then log in again"
fi

FETCH_ERR='' FETCHED=false

run_component() {
    # set -e does not apply inside a function called from an if or ||, so each component
    # runs in its own subshell with set -e live, and reports through note.
    local rc comp=$1
    set +e
    # The ERR trap names an unexpected failure; failures a component reported itself stay quiet.
    ( set -eE; trap 'st=$?; grep -q "^fail|$comp:" "$RESULTS" || err "command failed with status $st: $BASH_COMMAND"' ERR
      "comp_$1" )
    rc=$?
    set -e
    if [ "$rc" -ne 0 ] && ! grep -q "^fail|$1:" "$RESULTS"; then note fail "$1: stopped with an error (see above)"; fi
}

for c in $PLAN; do
    # Fetched here, after deps, which may have installed tar, xz or curl.
    if { [ "$c" = wine ] || [ "$c" = bottles ]; } && ! $FETCHED; then
        FETCHED=true
        say "Getting $TARNAME"
        need_tools tar xz sha256sum && fetch_tarball || FETCH_ERR="could not get a verified $TARNAME"
    fi
    run_component "$c"
done

# ---------------------------------------------------------------- summary

echo
if $DRY; then say "Summary (dry run: nothing was changed)"; else say "Summary"; fi
while IFS='|' read -r kind text; do
    case "$kind" in
        ok) if $DRY; then printf '  planned %s\n' "$text"; else printf '  %sdone%s    %s\n' "$G" "$N" "$text"; fi ;;
        skip) printf '  %sskipped%s %s\n' "$Y" "$N" "$text" ;;
        fail) printf '  %sFAILED%s  %s\n' "$R" "$N" "$text" ;;
    esac
done <"$RESULTS"
echo
say "Next steps"
grep '^next|' "$RESULTS" | cut -d'|' -f2- | sed 's/^/  - /'
cat <<EOF
  - Start FL Studio with fl-studio (or from the menu) and log in to your Image-Line account.
  - iLok Cloud: snapshot the prefix first, then follow guide section 8.
  - Plugins: guide section 9; plugin-specific fixes are in sections 10 to 22.
EOF
[ -z "${LOG:-}" ] || printf '  - Full log: %s\n' "$LOG"
if grep -q '^fail|' "$RESULTS"; then exit 1; fi
