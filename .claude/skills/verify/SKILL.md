---
name: verify
description: Run every local MIRA check (build, PSScriptAnalyzer, Pester unit and contract tests, harness secret checks) and fix what fails. Use before every commit that touches code, before opening a PR, and whenever the Stop hook asks for it.
argument-hint: "[--integration]"
---

# Verify

## Run

```bash
pwsh -NoProfile -File ./.claude/scripts/verify.ps1
```

A full run took about two minutes on 2026-12-22 (1254 tests) and grows with the test count. The Bash tool stops waiting after two minutes by default, so pass a longer `timeout` with the call.

With `--integration` in the arguments (`$ARGUMENTS`), also run the integration tests. Start the lab first and stop it afterwards:

```bash
pwsh -NoProfile -File ./lab/Start-MiraLab.ps1 -Topology small
pwsh -NoProfile -File ./.claude/scripts/verify.ps1 -IncludeIntegration
pwsh -NoProfile -File ./lab/Stop-MiraLab.ps1
```

The script adapts to the phase. Once `build/build.ps1` exists it runs the build tasks that file declares (Bootstrap and Fetch only when needed, then Build, Analyze and UnitTest). Before that it runs a parse check, PSScriptAnalyzer with default rules, an import smoke test and Pester when installed. It always runs the harness checks for secrets, canary values and forbidden APIs. On success it writes `out/.harness/verify.json`, which the Stop hook reads.

## When something fails

1. Read the first failure completely. Fix the cause, not the symptom.
2. Rerun only the failing part while you work: one Pester file with `Invoke-Pester -Path <file> -Output Detailed`, or `Invoke-ScriptAnalyzer -Path <file> -Settings build/PSScriptAnalyzerSettings.psd1`.
3. Rerun the full script at the end. Only a full green run counts.

Not allowed, unless the human agrees in this session:

* deleting, skipping or loosening a test, or marking it pending;
* `[Diagnostics.CodeAnalysis.SuppressMessageAttribute]` without a justification in its `Justification` argument;
* lowering the coverage target, `tests/expected-test-count.txt` or the analyzer settings (the edit guard always refuses a lower test count, so the human changes that file);
* changing a golden file without regenerating it through its helper and explaining the diff in the PR.

If a failure is outside your task (for example CI on Windows only, or a flaky lab start), say so plainly in your reply with the evidence, and do not hide it.

## Report

One short block: green or not, the steps that ran, the number of tests, and any warning worth the human's attention.
