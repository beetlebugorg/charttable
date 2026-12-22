# Security

charttable reads style and tile files that can come from a source that you do not trust. A fault in a reader of these files is a security problem.

## Scope

These parts of charttable are in scope:

- The readers of untrusted input: style JSON and its expressions, PMTiles, MVT, MLT, sprite sheets, glyph PBF ranges, PNG, and WebP.
- The C API (`include/charttable.h`) and the Zig API.

By default, a build compiles libwebp, libpng, and zlib from source, at the versions of `build.zig.zon`. Report a fault of one of these libraries to its project. Tell us too when charttable needs a newer version.

## Report a vulnerability

Send a private report through the GitHub **Security** tab of [beetlebugorg/charttable](https://github.com/beetlebugorg/charttable/security/advisories/new). Do not file a public issue.

Include these items:

- The smallest file that shows the problem, or the steps to make it.
- The string of `charttable_version()`, or the commit of your build, and the system.
- The backend: Metal, Vulkan, D3D12, or OpenGL ES.
- The exact API calls.
- What happened, and what you expected.
