---
name: open-pr
description: Finish the current MIRA task and open its pull request. Runs verify, the plan and security reviewers, updates PROGRESS.md and CHANGELOG.md, pushes the task branch, opens the PR and stops. Use when the task's acceptance criteria are met.
disable-model-invocation: false
---

# Open the pull request for this task

## Current state

Branch: !`git branch --show-current`

Commits on this branch:

!`git log --oneline origin/main..HEAD 2>/dev/null || git log --oneline -10`

Files changed:

!`git diff --stat origin/main...HEAD 2>/dev/null || echo "no origin/main yet"`

## Steps

1. **Check the branch.** It must be `task/<id>-<slug>`, never `main`. Find the task id from the branch name.
2. **Check every acceptance criterion** of the task row in the plan. For each one, name the test or the evidence that proves it. If one is not met, finish it first or explain in the PR why not and ask the human.
3. **Definition of done (plan §0.3):** help with two or more examples on new public functions, a failure-path test for new logic, no `Write-Host`, aliases, positional parameters or `+=` on arrays in module code, docs updated where users see a change.
4. **Ledger.** Set your row in `PROGRESS.md` to `Done`. Add a line under `Unreleased` in `CHANGELOG.md` (Keep a Changelog sections: Added, Changed, Fixed, Security). If tests were added, update `tests/expected-test-count.txt` once that file exists.
5. **Verify.** Run `/verify`. It must be green.
6. **Review.** Start the `plan-reviewer` and `security-reviewer` subagents in parallel. Give each the task id and the branch name. Fix every "Must fix", rerun `/verify`, and run the reviewer again if the fix was not trivial. Keep the "Should fix" items you did not fix for the PR.
7. **Commit and push.** Conventional Commit messages, for example `feat(snmp): parse LLDP remote table (P3.3)`. Then `git push -u origin HEAD`.
8. **Write the PR body** to a temp file (for example `/tmp/pr-body.md`) following `.github/pull_request_template.md`. Fill in every section. Write "None" where a section has nothing.
9. **Open the PR:** `gh pr create --base main --title "<type>(<scope>): <summary> (<id>)" --body-file /tmp/pr-body.md`.
10. **CI.** Once the workflow exists (P0.3), find the run of the pushed commit with `gh run list --commit "$(git rev-parse HEAD)" --workflow ci.yml --json databaseId --jq '.[0].databaseId'`. If that prints nothing, the run has not started yet: wait a few seconds and list again. Then run `gh run watch <id> --exit-status > /dev/null` (without the redirect it prints the whole job list every 3 seconds). Do not use `gh pr checks`: the token cannot read check runs. If a check fails, read the log with `gh run view <id> --log-failed`, fix the cause, run `/verify`, push and watch the new run.
11. **Stop.** Your final reply has: the PR link, one or two lines on what changed, CI status, the open reviewer findings, and your questions for the human. Do not start the next task.
