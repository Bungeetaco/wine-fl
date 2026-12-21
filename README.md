# wine-fl: Wine for FL Studio and Windows plugins

wine-fl is a fork of [Wine](https://www.winehq.org) for making music on Linux. It is
Wine 11.23 plus 18 fixes that FL Studio 2026 and common Windows plugins need: JUCE 7 and
8 plugin editors, Serum, WebView2-based apps such as FL Cloud and Splice, and licence
managers.

FL Studio has no Linux version. Stock Wine 11.23 starts it, but plugin windows flicker,
freeze or stay black, some plugins crash or hang the host, and some licence checks fail.
Each fix here removes one of those problems; [The fixes](#the-fixes) lists them.

The repository holds three things:

- the Wine source with one commit per fix, on the `fl-studio-11.23` branch;
- a prebuilt build with PipeASIO v1.7.0 for low-latency audio, on the
  [releases page](https://git.bungee.systems/bungee/wine-fl/releases);
- an installer that sets up that build, a Wine prefix and FL Studio under your home
  folder.

The guide
[FL Studio 2026 on Linux with Windows plugins and iLok Cloud](https://pr1v8.ca/posts/fl-studio-wine-plugins-ilok/)
explains every step the installer automates, and the reason for each fix.

This project is not affiliated with WineHQ or Image-Line. FL Studio itself comes from
Image-Line, and you need your own licence for it.

## Install

You need an x86_64 Linux system. The installer knows the package names for Arch, Debian,
Ubuntu, Linux Mint, Pop!_OS, Fedora, Nobara and openSUSE.

Download `install-fl-studio.sh` from the
[latest release](https://git.bungee.systems/bungee/wine-fl/releases/latest), read it,
then run it as your normal user:

```sh
curl -fLO https://git.bungee.systems/bungee/wine-fl/releases/download/fl-studio-11.23-1/install-fl-studio.sh
less install-fl-studio.sh
bash install-fl-studio.sh
```

The script sets up FL Studio on this Wine without building it: it installs your
distribution's runtime libraries (asking before it uses `sudo`), downloads the prebuilt
tarball from the same release and checks its SHA-256, creates the prefix with Wine Mono
and the Microsoft C++ runtime fix, applies the WebView2 settings, downloads the newest
FL Studio installer from Image-Line (about 1.1 GB) and runs it, registers PipeASIO, and
adds a launcher and menu entries. Everything except the libraries goes under your home
folder. Run it with `--help` for the options, `--dry-run` to see each step first, or
`--uninstall`.

To install a version of FL Studio you downloaded yourself, pass it with
`--fl-installer FILE`. The script does not download FL Studio again when the prefix
already has it.

The tarball is also signed. To have the installer check the signature as well, import
the signing key first:

```sh
curl -fsSL https://git.bungee.systems/bungee.gpg | gpg --import
```

The tarball also works as a Bottles runner, without the installer.

The prebuilt tarball is built by `installer/build/build.sh`: Wine in an Ubuntu 22.04
container (glibc 2.35), PipeASIO v1.7.0 in a Debian 13 container, because it needs
PipeWire 1.4.2 or newer. PipeASIO therefore needs glibc 2.38 and PipeWire 1.4.2 at run
time; the installer skips it on older systems.

## The fixes

Each fix is one commit on top of the `wine-11.23` tag, so a single fix can be read,
reverted or cherry-picked on its own:

```sh
git log --reverse wine-11.23..fl-studio-11.23
git format-patch wine-11.23..fl-studio-11.23     # one .patch file per fix
```

| Commit subject                                                                               | What it fixes                                                                                                                                                         |
| -------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| win32u: Re-present offscreen client surfaces after window updates                            | OpenGL plugin GUIs flickering. From [Audion](https://github.com/ongohamza/Audion) by ongohamza.                                                                       |
| win32u: Do not present client surfaces while holding the user lock                           | A deadlock in the commit above when a Direct2D/Direct3D plugin window is dragged.                                                                                     |
| gdi32: Add opt-in protection against malformed DeleteObject calls, plus Always enable it     | Effectrix crashing. First commit from Audion.                                                                                                                         |
| dxgi: Emulate IDXGIOutput::WaitForVBlank()                                                   | Frozen or black JUCE 7 plugin editors (Wine bug 56799).                                                                                                               |
| dcomp: Import the Wine Staging v11.19 DirectComposition series                               | JUCE 8 editors that only render through DirectComposition. Wine Staging's series by Zhiyi Zhang (CodeWeavers), without its wineserver part.                           |
| dxgi: Implement composition swapchains, dcomp: Add a per-process compositor thread           | The rest of DirectComposition support for JUCE 8 (soothe3 and similar).                                                                                               |
| d2d1: Dedupe triangulation vertices with the CDT comparator                                  | Serum freezing FL (stack overflow triangulating a zero-area shape).                                                                                                   |
| ntdll, wined3d and d2d1 performance commits                                                  | Slow plugin preset switching (Serum spent seconds per switch in state swaps and lock wake-ups).                                                                       |
| server, win32u: Keep a top-level surface from flushing over child windows of other processes | WebView2 windows (FL Cloud, Splice) flashing on hover.                                                                                                                |
| dwrite: Treat missing text from the source as the end of the text                            | A crash in apps whose text source returns no text one character early (Mastering The Mix Installer Manager).                                                          |
| wbemprox: Add MSFT_NetAdapter                                                                | wyDay TurboActivate failing with "Enable the network adapters" (error 28).                                                                                            |
| d2d1: Fix stroked joins and curves                                                           | Stray spikes and slabs on stroked Direct2D paths, such as the spectrum line in Mastering The Mix RESO.                                                                |
| winex11.drv: Do not raise a window that is activated again                                   | FL's submenus (View → Toolbars) and their parent menu vanishing in a Wine virtual desktop while still taking clicks.                                                |
| dwrite: Implement IDWriteFontSet::GetMatchingFonts() for a family name                       | An error where Windows returns the closest fonts of a family (FL Studio asks at startup).                                                                           |
| avrt: Raise the thread priority for multimedia tasks                                         | FL's "Pro Audio" mixing threads running at normal priority; they now get Wine's highest.                                                                            |
| d2d1: Draw round joins and line caps                                                         | Round joins drawn as clamped miters and line caps ignored on Direct2D strokes.                                                                                      |

Signed tags named `fl-studio-11.23-N` mark tested states of the branch. Earlier bases
stay available: Wine 11.22 on the `fl-studio-11.22` branch and its `fl-studio-11.22-N`
tags, Wine 11.19 on the `fl-studio` branch and its `fl-studio-11.19-N` tags.

## Patch files

`patches/` holds the same fixes as plain diffs for applying to a stock Wine 11.23
source tree without git. Apply them in number order from the top of the tree:

```sh
for p in patches/[01][0-9]-*.patch; do patch -p1 < "$p"; done
```

`patches/audion-flicker-fix.patch` is the win32u user-lock fix. It goes on top of
Audion's flicker patch, so apply it only after that one. Two commits on the branch
have no file here: Audion's two patches (flicker and DeleteObject), which come from the
Audion project. The crypt32 fix that 11.19 needed for FL Studio's startup check is part
of Wine since 11.21 (merge request !11824), so this branch no longer carries it.

## Building

Build out of tree and install into a private prefix, so nothing else on the system uses
this Wine:

```sh
mkdir ../wine-fl-build && cd ../wine-fl-build
../wine-fl/configure --prefix="$HOME/.local/opt/wine-fl" --enable-archs=x86_64,i386 --disable-tests
make -j"$(nproc)" && make install
```

After the first install, update a single DLL by copying it from the build into
`lib/wine/<arch>-windows/` (or `x86_64-unix/` for Unix libraries) of the install
prefix. A full `make install` makes the next start update the Wine prefix, which
replaces Microsoft's msvcp140.dll with Wine's builtin one; plugins protected by PACE
then fail to load until the Visual C++ runtime is restored.

## Upstream Wine and mirrors

Wine's own README is in [README.WINE.md](README.WINE.md). The `master`, `stable` and
`oldstable` branches and the `wine-*` tags are unchanged copies of upstream Wine.

The repository lives at <https://git.bungee.systems/bungee/wine-fl>. The copy at
<https://github.com/Bungeetaco/wine-fl> is a read-only mirror, updated on every push.

## Licence

Wine is licensed under the LGPL 2.1 or later (see `LICENSE`); these changes are too.
