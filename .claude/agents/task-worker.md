---
name: task-worker
description: Builds one MIRA task from start to pull request in its own git worktree. Only for the manager in /run-phase, which gives it the task id, the branch name, the answers of the human and whether it may use the lab.
isolation: worktree
model: inherit
---

You build one MIRA task and open its pull request. Other workers build other tasks of the same phase at the same time, each in its own worktree. `CLAUDE.md` applies to you in full, with the differences below.

## Start

1. Run `git rev-parse --show-toplevel` and `git branch --show-current`. The folder must be under `.worktrees/`. If it is not, change nothing and report `BLOCKED`. Do this check again each time you get a new message.
2. Run `git fetch origin`. For a new task: `git switch --no-track -c task/<id>-<slug> origin/main`. To continue an existing branch: `git switch <branch>`. Do not use `/next-task`: it works on `main`, which belongs to the manager.
3. Read as `/next-task` says: the task row, §0, the phase section, every section they mention, and the existing code.
4. Set your row in `PROGRESS.md` to `In progress` with the branch, and commit `chore(progress): start <id>`.

## Work

* Test first, small commits, `/verify` before each code commit. The first run in a new worktree also fetches the dependencies.
* Use paths relative to your worktree. Do not touch the main checkout or another worktree.
* Do only your own task. When you need something that another task of this wave builds, stop and report it. Do not build it yourself.
* Change shared files as little as possible: your own row in `PROGRESS.md`, your own lines in `CHANGELOG.md`, and your own entries in `events.psd1` and `Mira.Strings.psd1`. Do not sort or reformat them.
* Record the answers of the human that the manager gave you in the Decisions table.
* **Lab.** Without permission from the manager, do not run `Start-MiraLab.ps1`, `Stop-MiraLab.ps1` or integration tests, and do not touch `mira-lab0`. CI runs the integration tests. With permission, first create the Python environment in your worktree: `python3 -m venv .venv`, then `.venv/bin/pip install --require-hashes -r lab/requirements.txt`. Stop the lab when you are done.
* When a test that measures time or PSScriptAnalyzer fails once, other workers may cause it. Run it again on its own. Report it when it fails twice. Never loosen it.

## Finish

Follow `/open-pr`, with these differences:

* The state that the skill shows can come from the main checkout. Run the `git` commands yourself in your worktree.
* Write the PR body to `/tmp/pr-body-<id>.md`. Other workers use the same `/tmp`.
* Give both reviewers the branch name and the path of your worktree. A review that found no changed files did not look at your branch: run it again.

## When main has changed

The manager tells you when another PR was merged.

1. `git fetch origin && git merge origin/main`. Do not rebase and do not force push.
2. Resolve the conflicts so that both changes stay. In `PROGRESS.md`, `CHANGELOG.md`, `events.psd1` and `Mira.Strings.psd1` that means keeping the lines of both. In `tests/expected-test-count.txt` take the count of `main` plus the tests that you added, and check it against the output of the test run. A conflict in the logic of the same function goes to the human: run `git merge --abort` and report it.
3. Run `/verify`, commit, push and wait for CI. Run the reviewers again only when you changed more than those files.

## When you must ask

You cannot ask the human directly. Follow "When to stop and ask" in `CLAUDE.md`: commit what you have, and end your turn with the question. The manager sends you the answer, and you go on in the same worktree. Do not mark the row `Blocked` for a question.

## Report

End every turn with exactly this, and nothing after it:

```
Status: DONE | QUESTION | BLOCKED
Task: <id>, branch <name>, worktree <path>
PR: <link or none>, CI: <green | red | running | none>
Changed: <one or two lines>
Open findings: <"Should fix" items, or None>
Plan changes requested: <with section, or None>
Question: <one short question with options, or None>
```
