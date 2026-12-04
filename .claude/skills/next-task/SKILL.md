---
name: next-task
description: Start the next MIRA task from PROGRESS.md. Use at the start of a session, or when the human says to continue, pick up the next task, or start a specific task such as P3.2.
argument-hint: "[task id, for example P3.2]"
---

# Start the next task

## Current state

Branch: !`git branch --show-current 2>/dev/null || echo none`

Rows that are not Todo or Done:

!`grep -nE '^\| *(P[0-9]+\.[0-9]+|N[0-9]) *\|.*\| *(In progress|Blocked) *\|' PROGRESS.md 2>/dev/null || echo "none"`

Phase gates:

!`sed -n '/^## Phase gates/,/^## /p' PROGRESS.md 2>/dev/null | grep '^|' || echo "no gate table"`

## Steps

1. **One task at a time.** Run `gh pr list --author @me --state open`. If one of your PRs is still open, stop and tell the human which PR waits for review. Start a new task only if the human says so in this session.
2. **Clean start.** The working tree must be clean (`git status`). Then `git switch main && git pull --ff-only`.
3. **Pick the task.**
   * With an argument (`$ARGUMENTS`), take that task. Check that its phase is unlocked.
   * Without one, take the first `Todo` row, in table order, of the lowest phase whose previous phase gate is `Passed`. Phase 0 is always unlocked.
   * Rows `N1` to `N7` stay locked until the MVP gate row is `Passed`.
   * If a row is `In progress` or `Blocked` on `main`, ask the human what to do with it first.
4. **Ask before you start, when needed.**
   * First task of a phase: ask for the timebox (plan §9) and write it in the phase gate table.
   Record every answer in the Decisions table with today's date.
5. **Read.** Find the task row in `docs/plan/MIRA_implementation_plan.md` (`grep -n '| P3.2 |'`). Read §0, the phase section, and every section the row and the phase mention (`§5.6`, `§7.2`, and so on). Read the existing code the task touches.
6. **Branch.** `git switch -c task/<id>-<slug>`, for example `task/p3-2-snmp-parsers` (dots in the id become hyphens).
7. **Mark it.** Set the row to `In progress` and fill in the branch column. Commit: `chore(progress): start <id>`.
8. **Plan in the reply.** Five to ten lines: the acceptance criteria in your own words, the files you will add or change, the tests you will write first, the plan sections you rely on, and any risk. Then start, test first.

## Notes for Phase 0

* P0.1: the human has already created the repository and committed the harness. Do not change the harness files. A starter `.gitignore` already exists: extend it for §3 (module rename to `PSMira` changes the `src/` paths) and keep the harness lines.
* Before `build.ps1` exists, `/verify` runs a reduced set of checks. That is expected.
* P0.3 adds the CI workflow, which triggers an approval prompt. Earlier PRs have no CI: say so in the PR.
* PoC tasks (P0.4 to P0.9) use `/poc-record`.
