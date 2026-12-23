# Agent Rules & Workflow

## 1. Context & Pre-Edit Discipline
- Read `docs/SPEC.md` and `docs/DECISIONS.md` (`DECISIONS.md` overrides `SPEC.md` on any conflict) and inspect existing code before editing.
- Use Flutter `3.32.8` pinned via FVM (`fvm flutter`, `fvm dart`). Target Android only (`com.bulksms.app`, `minSdk 23`, `targetSdk 35`, `compileSdk 35`).

## 2. Scope & Conflict Rules
- Change only what the task needs; do not rewrite working code.
- Add no features or dependencies without asking first.
- Ask when requirements conflict or are ambiguous.
- Keep secrets, keystores, and credentials out of Git.

## 3. Git & Branching Workflow
- Always branch from the latest `develop`.
- Use **Conventional Commits** (`feat:`, `fix:`, `chore:`, `docs:`, `refactor:`, `test:`, etc.).
- Never merge with a failure or unresolved critical issue.
- Before merging into `develop`, all of the following must pass:
  1. `fvm dart format --set-exit-if-changed .`
  2. `fvm flutter analyze`
  3. `fvm flutter test`
  4. Release build (`fvm flutter build apk --release` or appbundle)
  5. CI green (once CI exists)
- When all checks pass, merge with `git merge --no-ff` into `develop` and push.

## 4. Honesty & Reporting
- If a tool or network access is missing, say so explicitly; never claim an unrun check passed.
- End every task with a structured report containing:
  - **Files changed**
  - **Tests run**
  - **Results**
  - **Known issues**
  - **Commit hashes**
  - **Manual steps for the user**
