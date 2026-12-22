# build: parts of the build script

[`build.zig`](../build.zig) at the top of the repository is the build script: the options, the backend, the libraries, and the tests. This folder has one part of it.

`codecs.zig` compiles libwebp, libpng, and zlib from source into charttable. The sources are packages of [`build.zig.zon`](../build.zig.zon), with a version and a hash, and Zig downloads them for the first build. This is the default. `-Dcodec-source=false` and `-Dcodec-dir=DIR` link other copies.

## Rules

- Only the files that decode are in the lists of `codecs.zig`. The writer of libpng is there too, because it shares files with the reader.
- The C files compile with `-O2` in each mode.
- A new version of a package changes `build.zig.zon` and [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md), with its license text.
- Do not add a package without the approval of the owner.
- `build.zig` makes two modules with the same settings. The module of the tests links the Vulkan loader, and the module of the library does not.

## Tests

There are no tests of the build itself. `zig build install test` compiles the codecs for the host. The job `cross` of [CI](../.github/workflows/ci.yml) compiles them for Linux and Windows, on x86_64 and aarch64. A change here makes the lander run each check.
