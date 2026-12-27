# tools: the scripts of the work model

These scripts run in `tclsh` 8.6 or later. [AGENTS.md](../AGENTS.md) has the command table, and [PROCESS.md](../PROCESS.md) says who runs them. The comment at the top of each file has its options.

| File | What it does |
|---|---|
| `start.tcl` | Starts the work on an issue: prints its branches and comments, and makes a worktree. |
| `land.tcl` | Checks a branch on the newest `main` with the checks of its changed files, and fast-forwards `main` to its signed tip. The workflow Land runs it at GitHub. |
| `check-repo.tcl` | Finds a path of one machine in the code, and a file or a comment of `specs/`. |
| `check-reference.tcl` | Compares `docs/reference/` with `charttable.h` and the Zig type `Map`. |
| `conformance.tcl` | Fails when `PASS_FLOOR` is lower than on `origin/main`. |

Read `land.tcl` first. The table at its start maps each path to an area, and each area to its checks.

```sh
tclsh tools/land.tcl -why src/map.zig
tclsh tools/land.tcl -dry
```

The first command prints the checks of one file. The second runs the checks of the current branch, and pushes nothing.

## Rules

- `land.tcl` is the only way to `main`.
- A check that CI runs also goes into the lander, when Linux can run it.
- Give a new folder of the repository an area in `land.tcl`. A path with no area makes all checks run.
- The scripts use no Tcl packages from outside. `start.tcl` and `land.tcl` need `git`, and use `gh` for the issues.

## Tests

The tests of `land.tcl` are `tools/test/land-*.tcl`, and the check `lander` runs them. They need `sh` and `git`, so they run on Linux and macOS. Run `land.tcl -dry` after a change of `land.tcl` too.

The scripts of a release and of the docs are in [`scripts/`](../scripts/).
