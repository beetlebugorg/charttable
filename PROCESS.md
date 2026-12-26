# Development process

This page is the work model of the project. One coordinator and one worker for each platform do the work. Each of them is an AI session. The owner sets the goals and makes the decisions.

There are no pull requests. In this page, a PR is a branch of one change, and a merge is a land: `tclsh tools/land.tcl BRANCH`, or a push of the branch as `land/NAME` for the lander of the host (AGENTS.md: Commits and lands).

The model has two aims: `main` stays correct, and the work goes in at a steady pace. Quality comes before the count of changes.

## Roles

| Role | Count | Model | Machine |
|---|---|---|---|
| Owner | 1 | a person | any |
| Coordinator | 1 | the most capable model | Linux |
| Worker | 1 for each platform | a cheaper model | Linux, macOS, Windows |

### The owner

- Gives the goals, the order of the work, and the release plan.
- Makes each decision that changes the design, the security rules, or the public text of the project.
- Approves each install, each use of a signing key, and each use of a real device.

### The coordinator

- Plans the work. It splits a goal into items that do not depend on each other, and gives each item to one worker.
- Owns the issues: it files them, labels them, removes duplicates, and closes them.
- Owns the review. It reads each PR, tests it, and asks for changes.
- Lands. No other role lands a PR.
- Owns the releases: the version change, the notes, the tag, and the checks after the tag.
- Fixes `main` first when a check of `main` fails.
- Writes a PR itself only when no PR waits for a test or a land. The land of the open PRs comes first.
- Gives each issue the milestone of a release. A milestone has the name of its tag, such as `v1.0.0-beta.7`.

### A worker

- Takes items from the coordinator, and continues with the next item without a wait.
- Tests each change before it reports: `tclsh tools/land.tcl -dry` on its branch. A change of the drawing also gets a test on its platform: a real window, an emulator, or a simulator.
- Makes one small PR for each item, and at most one PR in each hour. It stacks a PR on an open PR only when the code needs it.
- Uses the rest of the hour for tests, docs, pictures, and the review of the PRs of the other workers.
- Rebases its PRs when the coordinator asks.
- Does not push to `main`, does not land, and does not close an issue.

## The pace

- A worker makes at most one PR in each hour. With two workers and the coordinator, at most three new PRs arrive in an hour.
- The coordinator has no limit. In each hour it tests and lands each open PR that is ready.
- The limit keeps the queue short. After a release or a QA pass of one or two hours, the coordinator finds 4 to 6 PRs, not 100.
- The limit also keeps the cost of the work steady.
- A PR that is not ready stays open for the next hour. No land is done in a hurry.
- The plan of a day is about 8 hours of work: 24 PRs at most. The milestone of the day holds no more work than that.
- When the work of the day is done, the work stops until the QA pass at midnight. No session takes work from the next day.

## The loop

1. A worker commits a PR on its branch and sends one line to the coordinator.
2. The coordinator collects the open PRs that are ready.
3. The coordinator merges them into `main` in one test tree and runs `tclsh tools/land.tcl -dry` on that tree.
4. If a check fails, the coordinator finds the PR that causes the failure, removes it from the tree, and tells its worker.
5. The coordinator checks that the head of each PR did not move during the test.
6. Each change lands with `tclsh tools/land.tcl BRANCH`, or with a branch `land/NAME` for `tclsh tools/land.tcl -watch`. The lander checks out its tip, runs the checks, fetches `main` again, and fast-forwards `main` to the tip, so it makes no commit of its own and comments on its issues. A tip that is not on the newest main is refused: its author rebases or signs a merge of `main` into the branch, and pushes again.
7. Real lands wait in a queue and go to main in the order that they started. A dry run does not wait in the queue.
8. The workers continue to work during steps 2 to 7. A PR that arrives during a test goes into the next tree.
9. After the lands, the coordinator reads the CI of `main` on the new head. While it is red, no other PR lands, except the fix of the red.

One test tree for several PRs is the key step. The checks run one time for the set, and they also test the PRs together.

## Rules of the coordinator

- Test before each land. A check that CI runs must also be in the lander (`tools/land.tcl`). The macOS and Metal checks run only in CI and on a Mac.
- Show a visual change to the owner before the land.
- Compare the head of a PR before and after the test.
- State in the report what ran and what did not run, for example "No emulator ran here."
- Do not do an action for a worker that the permission check of that worker denied. Ask the owner.
- Keep an idea of the owner private until the owner asks for an issue or a page.
- Keep security findings private: local files and direct messages only, with plain commit messages.

## Messages

Messages between sessions and thoughts use the short form of the section "Token use" in AGENTS.md.

- A message to a worker has the goal, the scope, the rules that differ from AGENTS.md, and the form of the report.
- A report has one line for each item: the PR number, the state, and the checks that ran.
- Point to a file, an issue, or a PR. Do not copy its text.
- The text that a person reads follows WRITING.md: commits, issues, docs, and the report to the owner.

## Limits of a machine

- Start no subagent. The coordinator and the workers are the only agents.
- Keep scripts, logs, and worktrees out of the shared folders of the machine. Remove a worktree when its PR lands.
- Stop the other jobs before a benchmark. Record the load with each number.
- Stop only your own processes, by PID.

## Releases

A release comes out each morning, after the QA pass of the night.

1. At midnight the coordinator names the head of `main` as the release candidate. A PR that lands later goes into the next release.
2. The coordinator and each worker run the QA pass on the candidate, each on its platform: the tests, the release build, and the user paths of the notes. A worker reports pass or fail for each area, with the faults that stop the release first.
3. A fault that stops the release gets a fix PR, and the fix goes through the loop. Each other fault gets an issue with a milestone and a line in the known limits of the notes.
4. The coordinator makes the version PR with the notes and lands it.
5. The coordinator waits for a green CI run of `main`, and tells the owner. The owner tags. The release workflow builds each target and makes a draft release with `SHA256SUMS` and a build attestation for each file.
6. The owner runs `tclsh scripts/release-sign.tcl VERSION` on a computer of the owner. It checks that GitHub built each file of the draft from the tag, checks the sums, signs `SHA256SUMS` with the key of `scripts/release-key.txt`, and prints the address of the run. The owner approves the job publish there (the environment `release`). It checks the signature again, and makes the draft public. The workflow holds no key, so a release that the owner did not sign has no valid signature. A token that can write the repository can still publish a draft or push a tag, so the signature, and not the workflow, is the gate.
7. The coordinator checks the packages, and adds the highlights to the release notes.
8. The workers do not stop for a release.

Each open issue has the milestone of the release that plans to close it. When a release comes out, the coordinator closes its milestone and moves each issue that stays open to the next one.
