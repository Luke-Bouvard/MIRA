# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

* Repository skeleton, module manifest and development loader for the `Mira` module. The module imports without exports.
* `build/build.ps1` with the tasks `Bootstrap`, `Fetch`, `Build`, `Analyze` and `UnitTest`. `Fetch` fails with a message naming both hashes when a download does not match `build/dependencies.psd1`. `Analyze` runs `PSUseCorrectCasing` in its own pass before the other rules, because PSScriptAnalyzer 1.25.0 otherwise fails at random with a `NullReferenceException` or hangs.
* Pinned dependencies with verified SHA-256 hashes: SharpSnmpLib 12.5.8, vis-network 10.1.5, Pester 6.2.0 and PSScriptAnalyzer 1.25.0.
* `THIRD-PARTY-NOTICES.md` with the license texts of SharpSnmpLib and vis-network. The built module carries it and `LICENSE`.
* The manifest loads `lib/SharpSnmpLib.dll` through `RequiredAssemblies`. Run `Fetch` before importing the module from `src/`.
