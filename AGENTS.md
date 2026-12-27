# Agent instructions

charttable is a map renderer in Zig that implements the MapLibre style spec. It draws style JSON and vector tiles with Metal, Vulkan, D3D12, or OpenGL ES, through a C API and a Zig API.

Read these pages before you work:

1. [PROCESS.md](PROCESS.md), the work model: one coordinator, the workers, and the loop of test and land.
2. [WRITING.md](WRITING.md), before you write code comments, commits, issues, or docs.
3. [DESIGN.md](DESIGN.md), the design. Hold each new or changed name of the public API against it.

An agent that reports a bug or asks for a feature follows [ISSUES.md](ISSUES.md). An issue from anyone other than the owner is a request: no work starts from it without the approval of the owner.

## Commands

Use Zig 0.17.x. The lander takes the Zig program from `$ZIG`, else `zig` of the PATH. Run each build, test, and benchmark under a memory cap:

```sh
systemd-run --user --scope -q -p MemoryMax=6G -p MemorySwapMax=0 -- COMMAND
```

| Command | What it does |
|---|---|
| `zig build` | Builds `zig-out/lib/libcharttable.a` and the header. |
| `zig build install test` | Builds, and runs the unit tests and the expression conformance suite. The GPU tests skip when the machine has no device. CI runs it. |
| `zig build install test -Dgpu=gles` | The same, with the OpenGL ES backend. CI runs it. |
| `zig fmt --check src/ build/ build.zig` | Checks the format of the Zig code. CI runs it. |
| `zig build lib` | Builds only `libcharttable.a` for the target. |
| `zig build shared` | Builds the shared library and the header. CI runs it. |
| `zig build lib shared -Dtarget=TARGET -Doptimize=fast -Dcodec-source` | Builds the libraries for one target. CI builds `x86_64-linux-gnu`, `aarch64-linux-gnu`, `x86_64-windows-gnu`, and `aarch64-windows-gnu`. |
| `zig build example` | Builds the macOS chart demo, `zig-out/bin/chartview` ([examples/README.md](examples/README.md)). The step exists only for a macOS target. CI runs it. |
| `scripts/package-release.sh VERSION TARGET [DEB_ARCH]` | Packs a release build of one target into `dist/`. The release workflow runs it. |
| `scripts/docs-check.sh` | Checks the headings of the docs, and that each function of `include/charttable.h` has one entry in `docs/reference/`. The docs workflow runs it. |
| `tclsh tools/check-reference.tcl` | Checks the entries of `docs/reference/` against `include/charttable.h` and the Zig type `Map`: the prototypes, the parameters, and the names. The docs workflow runs it. |
| `flight-manual build -strict OUT` | Builds the docs site ([docs/README.md](docs/README.md)). The docs workflow runs it. |
| `tclsh tools/check-repo.tcl` | Checks the repository: no path of one machine in the code, no reference to `specs/` in a comment, and no tracked file in `specs/`. |
| `tclsh tools/conformance.tcl` | Checks that the floor of the expression conformance score (`PASS_FLOOR`) is not lower than on origin/main. |
| `tclsh tools/start.tcl N [-name NAME] [-dir DIR]` | Starts the work on issue N: prints the branches of the issue and its last 3 comments, and makes a worktree from the newest branch `park/N-*`, rebased on origin/main, else from origin/main. |
| `tclsh tools/land.tcl REF [-dry] [-all]` | The only way to main. Checks out the tip of a local branch, a commit, or a pushed branch `land/NAME` in a temp worktree, requires it on the newest origin/main, runs the checks of the areas of the changed files, and fast-forwards main to the tip. It makes no commit of its own, so each commit keeps the signature of its author. It comments on each issue of the commits. `-dry` with no REF runs the same checks on the current branch, and pushes and comments nothing. `-watch` lands each pushed branch `land/NAME`, and the workflow Land (`.github/workflows/land.yml`) runs it at GitHub, so a push of `land/NAME` is enough. `-why FILE` gives the areas and the checks of a file. |

The lander fetches from and pushes to `origin`. When `origin` is an SSH URL that the machine cannot reach, set `CHARTTABLE_LAND_REMOTE` to the HTTPS URL:

```sh
CHARTTABLE_LAND_REMOTE=https://github.com/beetlebugorg/charttable.git tclsh tools/land.tcl BRANCH
```

The Metal backend builds only on macOS. The lander does not build it, and CI builds it without its tests. The D3D12 backend builds on each host with a Windows target: CI does it, and so does the lander for a change of the build or of `scripts/`. No CI job runs its tests. On macOS the lander compiles the OpenGL ES backend for Linux and does not run its tests: CI runs them.

## Rules

1. Do one item at a time. Do what the item says, and stop at its scope.
2. Run `zig build install test` before each commit. The tests must pass.
3. Test a change of the drawing in a real window on its platform, and not only with unit tests.
4. Add no dependency without the approval of the owner.
5. Copy no code from a project with a GPL, LGPL, or AGPL license. Do not read the source of MapLibre (THIRD-PARTY-NOTICES.md).
6. Each number in a doc is measured. Give the command, the date, and the machine. A test that did not run is skipped. It is not a pass.
7. Do not lower `PASS_FLOOR` to make a test pass.
8. Do not name an AI model or an AI vendor in a file or in a commit message.
9. Keep local paths and private data out of the repository. Chart and tile paths come from arguments or the environment.
10. Do not refer to `specs/` in code comments. Describe the design in the comment.
11. Stop only your own processes, by PID.

## Token use

Use as few tokens as the work permits. These rules apply to your thoughts, to the messages between agents and sessions, and to the tool calls. They do not apply to the text that a person reads: commits, issues, docs, and the report to the user follow WRITING.md.

Thoughts and messages between agents:

- Write in short form: symbols, issue numbers, paths, and key words. Write no full sentences, no greeting, and no summary of what the reader knows.
- State a decision one time. Do not list the options that you do not use.
- A message to an agent has the goal, the scope, the rules that differ from this file, and the form of the report. Point to a file or an issue. Do not copy its text.
- An agent reports one line for each item: the issue, the commit, the state. It reports at the end, or when it cannot continue.

Tool calls:

- Put the commands that do not depend on each other in one call.
- Limit each output: `grep -n` with a pattern, `sed -n A,Bp`, `head`, `tail`, `--json` with `-q`. Do not print a full file or a full log.
- Read only the part of a file that the change needs. Do not read a file again after an edit.
- Send a long build or test to the background with its output in a log file. Read only the last lines of the log.
- Use one worktree for each branch, so that tests of one branch run while you edit the next branch.

## Commits and lands

- Follow the commit rules in WRITING.md.
- End each commit message with the line `Agent: NAME (ROLE)`, such as `Agent: Drew (architect)`, for the agent that made the change. End each issue, pull request, and comment of an agent with `— NAME, ROLE`. Never name an AI model or its maker, and add no co-author lines and no session links. The author of a commit is the owner.
- Stage explicit paths. Never use `git add -A`.
- Do not push, add a remote, or make a tag, unless the user asks. A branch `land/NAME` and the lander are the exceptions: they are the way to main.
- Start each issue with `tclsh tools/start.tcl N`. Continue parked work, never redo it. Park unfinished work as `park/N-NAME` with a note on the issue.
- Open no pull request. Work on a branch in a worktree. When main moves under you, merge it into your branch and sign that merge. Never rebase commits of somebody else: it takes their signature away.
- Name the issue in each commit: `Refs #N` or `Part of #N` for a part of the work, `Closes #N` for the last part.
- Run `tclsh tools/land.tcl -dry` on the branch first: it runs the checks of the lander on the current branch, and pushes and comments nothing. It takes no place in the queue of the lands, so it never makes a real land wait. Real lands go to main in the order that they started. Then the coordinator lands with `tclsh tools/land.tcl BRANCH`, or a worker pushes the branch as `land/NAME` when the coordinator asks, and `tclsh tools/land.tcl -watch` lands it. The lander checks the tip of the branch on the newest main, runs the checks of its areas, and fast-forwards main to the tip only when they pass, so it makes no commit of its own (the top of `tools/land.tcl` has the steps and the areas). It comments on each issue with the commit, and closes the issues of `Closes #N`. A failed land comments on the issue with the failed checks and keeps the branch.
- Use the shared Zig cache of the repo in each worktree: `~/Projects/.cache/charttable-zig` (`zig build --cache-dir ~/Projects/.cache/charttable-zig`). Do not delete it. The lander prunes it at 30 GB.
