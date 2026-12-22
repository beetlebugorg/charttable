# Installation

charttable is a library: a C header, a static library, and a shared library. Get it from Homebrew, from a release, or from source.

> [!NOTE]
> These pages describe the branch `main`. The release v0.4.0 is older: it does not have `charttable_query` and `charttable_add_sprite_sheet`. To use them, [build from source](#build-from-source).

## Homebrew

On macOS and Linux, install the library from the Homebrew tap of beetlebug:

```sh
brew install beetlebugorg/tap/charttable
```

Then compile a program with the paths of Homebrew:

```sh
cc -I"$(brew --prefix)/include" first.c -L"$(brew --prefix)/lib" -lcharttable -o first
```

On Linux, add `-lvulkan` ([Link your program](#link-your-program)).

## Download a release

Each [release](https://github.com/beetlebugorg/charttable/releases) has an archive for each platform, `charttable-VERSION-TARGET.tar.gz`, and a `.zip` for Windows:

| Platform | TARGET |
|---|---|
| macOS on Apple silicon | `aarch64-macos` |
| macOS on Intel | `x86_64-macos` |
| Linux on arm64 | `aarch64-linux-gnu` |
| Linux on x86-64 | `x86_64-linux-gnu` |
| Windows on arm64 | `aarch64-windows-gnu` |
| Windows on x86-64 | `x86_64-windows-gnu` |

Set `version` and `target`, and run these commands:

```sh
version=0.4.0
target=aarch64-macos
url=https://github.com/beetlebugorg/charttable/releases/download/v$version
curl -fsSLO $url/charttable-$version-$target.tar.gz
curl -fsSLO $url/SHA256SUMS
shasum -a 256 -c SHA256SUMS --ignore-missing
tar xzf charttable-$version-$target.tar.gz
```

Each archive has the header in `include/` and the libraries in `lib/`:

| Platform | Static library | Shared library |
|---|---|---|
| macOS | `lib/libcharttable.a` | `lib/libcharttable.dylib` |
| Linux | `lib/libcharttable.a` | `lib/libcharttable.so` |
| Windows | `lib/charttable.lib` | `bin/charttable.dll`, with the import library `lib/charttable.dll.lib` |

libwebp, libpng, and zlib are in the libraries. [`THIRD-PARTY-NOTICES.md`](https://github.com/beetlebugorg/charttable/blob/main/THIRD-PARTY-NOTICES.md) of the branch `main` has their license texts. The file in the archives of v0.4.0 does not have these texts.

## Debian and Ubuntu

Each release has the package `libcharttable-dev` for `amd64` and for `arm64`. It has the header and both libraries. There is no apt repository. To upgrade, download the package of the next release.

```sh
version=0.4.0
curl -fsSLO https://github.com/beetlebugorg/charttable/releases/download/v$version/libcharttable-dev_${version}_amd64.deb
sudo apt install ./libcharttable-dev_${version}_amd64.deb
```

## Build from source

The build needs Zig 0.17.0 or later. The CI of the project uses 0.17.1. Download it from [ziglang.org/download](https://ziglang.org/download/), and put it in a folder of the `PATH`. A build for macOS also needs the SDK of Xcode or of its command line tools.

```sh
git clone https://github.com/beetlebugorg/charttable.git
cd charttable
zig build
zig build shared
```

The first build downloads the sources of libwebp, libpng, and zlib, and compiles them. The commands write these files:

| Command | Files |
|---|---|
| `zig build` | The static library `zig-out/lib/libcharttable.a` and the header `zig-out/include/charttable.h`. |
| `zig build shared` | The shared library in `zig-out/lib/`, and the header. |

On Windows, `zig build` and `zig build shared` write two different files with the same name, `charttable.lib` ([issue 19](https://github.com/beetlebugorg/charttable/issues/19)). Give each command its own folder: `zig build -p out/static` and `zig build shared -p out/shared`.

To run the tests, use `zig build test`. On Linux, the tests need the Vulkan loader for the link: the package `libvulkan-dev` on Debian and Ubuntu.

### Options of the build

| Option | Default | What it does |
|---|---|---|
| `-Doptimize=MODE` | `debug` | `debug`, `safe`, `fast`, or `small`. The releases use `fast`. |
| `-Dtarget=TARGET` | The host | Builds for another platform, such as `aarch64-linux-gnu`. |
| `-Dgpu=BACKEND` | `auto` | `vk`, `d3d12`, or `gles`. `auto` is Metal for Apple targets, D3D12 for Windows, and Vulkan for all others. An Apple target always has Metal, and `gles` stops its build. |
| `-Dwebp=false` | `true` | Builds with no libwebp. WebP tiles then fail. |
| `-Dlibpng=false` | `true` | Builds with no libpng. The PNG reader of charttable then reads the tiles. It does not read interlaced images or images with 16 bits for each channel. |
| `-Dcodec-source=false` | `true` | Links libwebp and libpng of the platform. On macOS these are the static libraries of Homebrew in `/opt/homebrew`. |
| `-Dcodec-dir=DIR` | None | Links the static codec libraries of DIR, with `include/` and `lib/` in it. |
| `-Dversion=VERSION` | `0.0.0-dev` | The text of `charttable_version()`, and the version of the shared library. |
| `-Dsysroot=DIR` | None | The SDK for a build with `-Dtarget` of an Apple platform. Give `--sysroot DIR` too. |

This is the command of the release for macOS:

```sh
sdk=$(xcrun --show-sdk-path)
zig build shared -Dtarget=aarch64-macos -Doptimize=fast --sysroot "$sdk" -Dsysroot="$sdk"
```

A build for Linux or Windows from another system needs no SDK:

```sh
zig build shared -Dtarget=x86_64-linux-gnu -Doptimize=fast
```

## Link your program

| Platform | What to link |
|---|---|
| macOS | The shared library. The linker of Apple can reject the static one: v0.4.0 fails with `64-bit mach-o not 8-byte aligned` and undefined symbols ([issue 15](https://github.com/beetlebugorg/charttable/issues/15)). |
| Linux with Vulkan | `-lcharttable -lvulkan`. The library does not name the Vulkan loader itself ([issue 16](https://github.com/beetlebugorg/charttable/issues/16)). On Debian and Ubuntu, the loader for the link is in `libvulkan-dev`. |
| Linux with OpenGL ES | `-lcharttable`. The library loads the GL functions at run time. |
| Windows | The import library of the DLL. D3D12 needs no other library at link time. |

With the static library on macOS, also link the frameworks `Metal`, `QuartzCore`, and `Foundation`.

A program finds a shared library in a folder that is not a system folder with a run path:

```sh
cc -I include first.c -L lib -lcharttable -Wl,-rpath,"$PWD/lib" -o first
```

`charttable_version()` gives the version of the library that the program loaded. A build from source gives `0.0.0-dev`.

## Use the Zig package

charttable is also a Zig package with the module `charttable`. Add a commit of `main` to your project:

```sh
zig fetch --save https://github.com/beetlebugorg/charttable/archive/COMMIT.tar.gz
```

COMMIT is the full hash of the commit. The source of v0.4.0 is for Zig 0.16. [Use charttable in a Zig program](guides/zig.md) has the build file, and a workaround for a fault of the package with the Vulkan backend.

Next: [Getting started](getting-started.md) draws a first map.
