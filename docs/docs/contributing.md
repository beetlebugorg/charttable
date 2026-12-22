# Contributing

charttable is built with AI assistance. The most useful contribution is a clear requirement, or the smallest style and tile that show a fault.

Each change starts with an issue. An issue is a request: the owner of the project approves it before the work starts. [ISSUES.md](https://github.com/beetlebugorg/charttable/blob/main/ISSUES.md) has the rules for issues, for a person and for an AI agent.

## Report a bug

Search the [issues](https://github.com/beetlebugorg/charttable/issues) and [Known limitations](limitations.md) first. Then open an issue with the form **Bug**. The project must see the fault with your steps, so give these facts:

- **The version.** The text of `charttable_version()`, or the commit of your build, and where the library came from.
- **The system.** The OS, the CPU, the GPU, and the backend: Metal, Vulkan, D3D12, or OpenGL ES.
- **The style and the tiles.** The smallest style that shows the fault, and the source of the tiles. Do not attach tiles whose license forbids it.
- **The calls.** The API calls with their arguments.
- **The results.** What you expected, and what you got. Paste text as text. Use a picture only for a fault of the drawing.

Do these checks before you report a fault of the drawing:

- Read the text of `charttable_style_diagnostics`.
- Query the point with `charttable_query`. When the query gives the feature and the picture does not show it, say so in the issue.
- Look for the layer or the property in [Style spec support](style-support.md).

Report a security problem in private, as [SECURITY.md](https://github.com/beetlebugorg/charttable/blob/main/SECURITY.md) says. Do not open an issue for it.

## Ask for a feature

Open an issue with the form **Idea**. Give the problem first, then the result that you want, with an example of the style or the call. For a part of the style spec, link its section of the [MapLibre Style Specification](https://maplibre.org/maplibre-style-spec/).

The design has fixed rules. charttable follows the published spec and has no style syntax of its own. No part of it knows what kind of map it draws. [DESIGN.md](https://github.com/beetlebugorg/charttable/blob/main/DESIGN.md) has the design.

## Send code

Open an issue first, and wait for the approval. The project does its own work with no pull requests: a tool rebases a branch, tests it, and pushes it to `main` ([PROCESS.md](https://github.com/beetlebugorg/charttable/blob/main/PROCESS.md)). To show code, link a branch of your fork in the issue.

These rules apply to the code:

- Do not read or copy the source of MapLibre. charttable is written from the published spec ([THIRD-PARTY-NOTICES.md](https://github.com/beetlebugorg/charttable/blob/main/THIRD-PARTY-NOTICES.md)).
- Do not copy code with a GPL, LGPL, or AGPL license.
- Do not add a dependency without the approval of the owner.
- Follow [WRITING.md](https://github.com/beetlebugorg/charttable/blob/main/WRITING.md) for comments, commit messages, and docs.

## Build and test

Get Zig and a checkout as in [Installation](installation.md#build-from-source). Then run the checks:

```sh
zig fmt --check src/ build/ build.zig
zig build install test
zig build shared
```

- The tests include the expression fixtures of the style spec. The number of fixtures that pass must not go down.
- A test that needs a GPU skips when the machine has no device. A skipped test is not a pass.
- On Linux, `zig build install test -Dgpu=gles` tests the OpenGL ES backend. It needs libEGL at run time.
- Test a change of the drawing in a real window too.

To check the format before each commit, turn on the hook of the repository:

```sh
git config core.hooksPath .githooks
```

## Change the docs

The pages are in `docs/docs/`, and the reference is in `docs/reference/`. A new function of `include/charttable.h` needs an entry in the reference. These checks compare the reference with the code:

```sh
scripts/docs-check.sh
tclsh tools/check-reference.tcl
```

[docs/README.md](https://github.com/beetlebugorg/charttable/blob/main/docs/README.md) says how to build the site.

## Make a release

[PROCESS.md](https://github.com/beetlebugorg/charttable/blob/main/PROCESS.md#releases) has the steps of a release, and says who does them. The last step is a tag, such as `v0.5.0`, and the tag starts the workflow `.github/workflows/release.yml`. The library gets its version from the tag.

The workflow builds the libraries for macOS, Linux, and Windows, on x86-64 and arm64. It attaches the archives, the `.deb` packages, and `SHA256SUMS` to a GitHub release, and updates the [Homebrew tap](https://github.com/beetlebugorg/homebrew-tap). The tap needs the secret `HOMEBREW_TAP_TOKEN`: without it, the workflow skips this step. A tag with a suffix, such as `v0.5.0-rc1`, makes a prerelease and does not change the tap. Use such a tag to test the workflow.
