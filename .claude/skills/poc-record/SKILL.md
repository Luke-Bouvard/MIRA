---
name: poc-record
description: Run a MIRA proof of concept (Phase 0 tasks P0.4 to P0.9, and PoC 7 at the start of N5) and write its record in docs/poc/. Use for any task whose row says PoC.
argument-hint: "[PoC number and name, for example 1 sharpsnmplib]"
---

# Proof of concept and its record

A PoC answers one question with evidence. It confirms a provisional choice from plan §2.2 or takes the fallback named in the plan. It never introduces a third option on its own.

## Rules

* Scripts go in `poc/NN-<name>/`. They are not shipped and not measured for coverage, but they still pass the analyzer.
* Only lab traffic (`198.18.0.0/15`), as everywhere else.
* Measure, do not guess. Run timings at least three times and report the median.
* Write down the exact versions: PowerShell, OS, library and tool versions.
* If the PoC points to the fallback, stop and ask the human before you change anything else. After approval, the plan change (with §2.2 if a dependency changes) goes in the same PR through the approval prompt.
* A wholly different option (not the named fallback) is a question for the human, never a decision.

## Record template

Write `docs/poc/NN-<name>.md` (`01-sharpsnmplib.md`, `02-snmpsim-lab.md`, `03-icmp-sweep.md`, `04-report.md`, `05-json-scale.md`, `06-pester6.md`):

```markdown
# PoC N: <title>

Task: P0.x. Date: YYYY-MM-DD.

## Question
What this PoC must decide, in one or two sentences, with the plan section.

## Setup
Versions, platform, lab topology, scripts in poc/NN-<name>/ and how to run them.

## Results
Measurements in a table, or observations as a short list. Include failures.

## Decision
Confirmed, or fallback taken. One paragraph on why, based on the results.

## Consequences
Defaults chosen (for example Icmp.Method, ThrottleLimit), plan sections to update, follow-up tasks.
```

Screenshots (PoC 4) go next to the record as `docs/poc/04-report.png`.

## Finish

Commit the scripts and the record, mention the decision in the PR title or summary, and use `/open-pr`.
