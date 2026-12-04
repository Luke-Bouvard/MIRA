---
name: phase-gate
description: Check whether a MIRA phase (or the MVP gate in plan section 10) is complete, report the evidence, and after the human confirms, mark the gate Passed in PROGRESS.md through a small PR. Use when every task of a phase is Done on main.
disable-model-invocation: true
argument-hint: "[phase number, or MVP]"
---

# Phase gate

## Steps

1. `git switch main && git pull --ff-only`. Work from what is merged, nothing else.
2. Take the phase from `$ARGUMENTS`. Every task row of that phase must be `Done` on `main`. If not, list the missing ones and stop.
3. Collect the evidence:
   * the gate text of the phase in the plan (Phase 0 has its own gate list; for other phases the gate is every acceptance criterion of the phase plus green CI on `main`);
   * for `MVP`: every checkbox of plan §10;
   * CI on `main`: `gh run list --branch main --limit 5`;
   * a full `/verify` on `main` (with `--integration` from Phase 4 on);
   * for Phase 0: the six PoC records in `docs/poc/`, real hashes in `build/dependencies.psd1`, and any fallback reflected in the plan.
4. Write the gate report in your reply: one line per criterion with `met` or `not met` and the evidence (test name, file, CI run). Add the time spent against the timebox.
5. Ask the human to confirm. Do not mark a gate as Passed without that answer in this session.
6. After confirmation: `git switch -c task/gate-p<N>` (or `task/gate-mvp`), set the gate row to `Passed` with today's date, record the confirmation in the Decisions table, then use `/open-pr` with the title `chore(progress): pass phase <N> gate`. The gate report goes in the PR body.

The MVP gate also needs the README walk-through from §10 by someone other than the author. If the human cannot arrange that, do it in a fresh container following only the README, and write down every point where you had to guess.
