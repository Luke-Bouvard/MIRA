## Task

<!-- Task id and title from PROGRESS.md, for example: P3.3 LLDP parsers -->

## What changed

<!-- Two to five lines. What a reviewer needs to know, not a file list. -->

## Acceptance criteria

<!-- One line per criterion from the plan row, with the evidence. -->

* [ ] <criterion>: <test name or file>

## Tests

<!-- Tests added or changed, total test count, coverage on core logic if it changed. -->

## Verify and CI

<!-- Result of .claude/scripts/verify.ps1 and of CI. Before P0.3 there is no CI: say so. -->

## Reviewer findings

<!-- Open "Should fix" items from plan-reviewer and security-reviewer, and why they stay open. -->

## Plan changes requested

<!-- Where the plan is wrong, unclear or out of date, with the section. "None" if nothing. -->

## Harness suggestions

<!-- Changes to CLAUDE.md, hooks, skills or the dev container that would have helped. "None" if nothing. -->

## Questions for the human

<!-- Decisions you need. "None" if nothing. -->

## Definition of done (plan 0.3)

* [ ] Behaviour matches the acceptance criteria
* [ ] Unit tests cover the new logic, including a failure path
* [ ] PSScriptAnalyzer clean with the repository settings
* [ ] Public functions have complete help with two or more examples
* [ ] No new `Write-Host`, aliases, positional parameters in module code, or `+=` on arrays in loops
* [ ] Docs, `CHANGELOG.md` (Unreleased) and `PROGRESS.md` updated
* [ ] No traffic outside 198.18.0.0/15, no credentials or canary values outside tests and lab, no new dependencies
