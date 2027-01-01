---
name: scoop-bucket-sync
description: Use this skill to check or sync this bucket's CI workflows, bin wrappers and GitHub scaffolding against the official ScoopInstaller/BucketTemplate. Trigger when asked whether the repo has drifted from the bucket template, to bump or pin GitHub Actions, or when workflows have not been reviewed in a while.
---

# Sync with ScoopInstaller/BucketTemplate

Establish what upstream changed, report the drift, and apply only the parts that are ours to change. The template is a starting point, not a target: manifests, README, `.gitignore`, `docs/`, `CLAUDE.md` and `.claude/` are deliberately customized here.

## 1. Get the drift

```powershell
pwsh -NoProfile -File .claude/skills/scoop-bucket-sync/scripts/template-drift.ps1
```

It refreshes a shallow clone in the platform temp directory at `opencode/scoop-template`, prints the template's HEAD commit, then lists template files that are `Missing` or `Differs` here plus repo files the template lacks (`Extra`), then a unified diff per differing file. It compares tracked files only, so untracked scratch such as `repomix-output.xml` stays out of the report, and `bucket/`/`deprecated/` are excluded as ours. Read the template HEAD commit subject too: it states upstream's current policy (for example `ci: use pinned actions`), which explains why a given diff exists.

`.gitattributes` keeps line endings right: never convert them by hand. `tools/lint.ps1 -RepoStyle` checks tracked files for a stray CR and style, with `.githooks/*` and `.sh` held to LF so bash can run them.

These leftovers are expected and must not be "fixed":

| Difference | Why it is ours |
|---|---|
| `bin/auto-pr.ps1` | Holds `Maoyeedy/Scoop:master` instead of the `<username>/<bucketname>` placeholder. Default branch is `master`, not `main`. |
| `bin/test.ps1`, `Scoop-Bucket.Tests.ps1` (both `Missing`) | Retired upstream Pester runner (schema + CRLF/BOM/whitespace style checks via Pester/BuildHelpers). Replaced by `tools/lint.ps1` (schema + manifest pitfalls + `font-registry-suffix` + `script-syntax`) and `tools/lint.ps1 -RepoStyle` (formatting), run by CI `offline-audit` and `.githooks/pre-push`. |
| `.github/workflows/ci.yml` | Only the `offline-audit` job (pwsh, `tools/lint.ps1`, `tools/lint.ps1 -RepoStyle`, `tools/checkautoupdate.ps1`); upstream's Pester `test` matrix is removed. Still pin action SHAs when syncing. |
| `.gitattributes` | Adds `.githooks/* text eol=lf` and `*.sh text eol=lf` on top of `* text=auto eol=crlf` so local bash git hooks run on Windows. |
| `.github/workflows/pull_request.yml` (`permissions.issues: write`) | The PR Handler labels PRs via the GitHub Issues labels API; `pull-requests: write` alone returns 403 on label calls. Keep `issues: write` on top of template changes. |
| `.github/workflows/excavator.yml` (`Differs` by `concurrency`, `permissions.issues: write`, `Disable IPv6` and `Report silent checkver failures` steps) | Keep our concurrency lock, IPv6 disable step and silent-failure health check (Excavator/checkver exits 0 on failed hashes); merge template changes to the Excavate step underneath them. | Add `concurrency` lock and `Disable IPv6` step onto upstream's updated `excavator.yml` rather than replacing wholesale. |
| `check-fixed-hashes.yml` | Repo-only monthly check of hashes for manifests without `autoupdate` (calls `tools/check-fixed-hashes.ps1`); template has no counterpart. |
| `.gitignore`, `README.md` | Bucket-specific content. |
| no `bucket/app-name.json.template` | `scoop-add` covers manifest creation. |
| no `deprecated/.gitkeep` | The directory has real manifests. |
| no `.vscode/` | Editor settings deleted deliberately (`8597895`); the template's extension recommendations and PowerShell formatting settings are not wanted here. |
| extra `docs/`, `CLAUDE.md`, `.claude/`, `tools/`, `repomix-output.xml` | Repo-local. `tools/` holds this bucket's own maintenance scripts, kept out of `bin/` so `bin/` stays a pure template copy. `repomix-output.xml` is gitignored; "Only in" is not drift. `deprecated/scripts/` is excluded with `deprecated/`. |

A difference earns a row here only if it carries a repo-specific value or guards a failure the template cannot catch for this bucket; otherwise take the template. An Excavator guard against `"hash": ""` was considered and rejected: `tools/lint.ps1` (`hash-missing`) already fails on it, so the drift would buy nothing.

Everything else that differs is drift. Never add a file to `bin/`; a new helper goes in `tools/`. `bin/checkver.ps1`, `checkhashes.ps1`, `checkurls.ps1`, `formatjson.ps1` and `missing-checkver.ps1` are 4-line wrappers around `$SCOOP_HOME/bin/`; `auto-pr.ps1` is longer. When a wrapper differs, copy the template file rather than editing it.

## 2. Classify

Sort the drift into these buckets before touching anything, because the cheap ones hide the important one:

- **Pinned vs floating action refs** - a digest or tag (with its `# vX.Y.Z` comment) is upstream policy; `@main` works today and breaks silently later.
- **Outdated action versions** - bump the `uses:` line, keep the trailing version comment accurate.
- **Workflow structure** - an `if:` that decides whether the whole job runs belongs on the job, not on a step: a step-level condition still starts a `windows-latest` runner for every event that matches `on:`. Upstream folded the `issue_comment` handler into `pull_request.yml` for exactly this reason; a separate workflow file with a step-level guard is drift even though the behaviour looks identical.
- **Scaffolding** - issue-template config, `.yaml` schema hints, template JSON. Cheap, copy wholesale.

## 3. Apply

Prefer copying whole files (`cp <template>/.github/workflows/x.yml .github/workflows/x.yml`) over hand-merging, then re-apply any repo-specific value (currently only `bin/auto-pr.ps1`) on top. Delete a workflow file upstream no longer has once its content is folded in.

## 4. Verify

```bash
actionlint .github/workflows/*.yml
for f in .github/workflows/*.yml .github/ISSUE_TEMPLATE/config.yml; do yq eval '.' "$f" >/dev/null || echo "BAD $f"; done
gh api repos/<owner>/<repo>/commits/<tag> --jq .sha   # must equal the digest you pinned
```

Then re-run `template-drift.ps1` and confirm only the expected leftovers above remain. A digest check catches the copy-paste failure where the comment says v7.0.1 and the hash belongs to v6.0.2.

## 5. Commit

`ci: Sync workflows and tooling with BucketTemplate`, body listing each behavioural change and why. Stage the tooling paths by name (`git add -- .github/... bin/auto-pr.ps1`); this tree often carries unrelated in-progress edits to `CLAUDE.md`, `.claude/skills/*`, or `bucket/*.json`, and those must not be staged or reverted. Commit only; do not push.

## Out of scope

Manifest health is `scoop-audit`; creating a manifest is `scoop-add`. This skill only reconciles tooling and workflows.
