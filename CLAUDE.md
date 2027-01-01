# CLAUDE.md

A [Scoop](https://scoop.sh/) bucket - JSON app manifests for Windows.

**Context7 library ID: `/scoopinstaller/scoop`** - use it for Scoop schema or scripting API questions not covered here.

## Key Rules

- `bin/` is a BucketTemplate copy; never add or edit files there. Put bucket helpers in `tools/`.
- `deprecated/` is historical reference only; do not install its manifests.
- Never convert line endings yourself: git stores LF and checks out CRLF (`.gitattributes`), so a new file may be either. When `lint.ps1` reports `stray-cr` or `lf-only`, run `pwsh -NoProfile -File tools/lint.ps1 -Fix`.
- Use `pwsh -NoProfile` for repo tooling. Manifest install and uninstall scripts must remain PowerShell 5.1-compatible; CI tests PowerShell 5.1 and pwsh.
- Use `git -C <repo-root>` for Git commands.
- Never pipe remote install scripts into `iex` or `Invoke-Expression`; download and inspect them first.
- Do not add DLL-only or runtime payloads to `bin`; use `notes` for consumption and copy requirements.
- Keep GUI and CLI artifacts in separate manifests when their release feeds differ.
- Use literal versions in static `url`; reserve `$version` and `$matchXxx` for `autoupdate`.
- The manifest hash covers only `url`; downloads inside install scripts are unverified.
- Seed every manifest with a real hash. Use a vendor checksum or GitHub asset `.digest`; never commit `"hash": ""`.
- Seed new hashes with `tools/hashurl.ps1 <url>` when no vendor checksum exists.
- Use `tools/provehash.ps1 <app>` to prove autoupdate recomputes the hash; `checkver -u -f` alone can rewrite the same value.
- For file associations, use a stable install path or current junction, never a versioned Scoop directory or shim.
- Windows default-app changes require the system UI; never edit `UserChoice` directly.
- For `checkver` on a GitHub HTML `releases` page, anchor regex on `/releases/tag/` or the asset filename so other tags on the same page are not matched.
- For per-user font manifests, register `.ttf` as `<BaseName> (TrueType)` and `.otf` as `<BaseName> (OpenType)` in `HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts` with files in `%LOCALAPPDATA%\Microsoft\Windows\Fonts`.
- Reinstall with `scoop install <bucket>/<app>` (not a local file path) after pushing a manifest so `install.json` records the bucket for future `scoop update` runs.

## Verification

Run the narrow checks for the changed manifest:

```powershell
pwsh -NoProfile -File tools/lint.ps1 <app>
pwsh -NoProfile -File tools/checkautoupdate.ps1 <app>
pwsh -NoProfile -File tools/audit.ps1 <app> -Offline
pwsh -NoProfile -File bin/checkver.ps1 <app>
pwsh -NoProfile -File tools/provehash.ps1 <app>
```

For non-CLI or script-only changes (fonts, registry), also run `scoop uninstall <app>` then `scoop install <bucket>/<app>` and confirm files and registry entries exist after install and are gone after uninstall (`scoop install` alone skips already-installed apps).

Run `pwsh -NoProfile -File tools/check-fixed-hashes.ps1 [-App <name>]` to verify committed hashes of manifests without `autoupdate` (CI runs it monthly via `check-fixed-hashes.yml` and opens an issue on mismatch; network failures are warnings, not mismatches).

Run `pwsh -NoProfile -File tools/lint.ps1 -RepoStyle` for repository formatting checks (no stray CR, no BOM, trailing whitespace, final newline, PowerShell syntax; `.sh` and `.githooks/*` stay LF).

Local git hooks live in `.githooks/`; enable them per clone with `git config core.hooksPath .githooks` (enabled on this checkout). `pre-commit` lints staged manifests and repo style; `pre-push` runs full offline lint, repo-style, `checkautoupdate`, and `actionlint` when installed. CI runs the same offline checks in `.github/workflows/ci.yml` (`offline-audit`). The upstream Pester suite (`bin/test.ps1` / `Scoop-Bucket.Tests.ps1`) was retired; its schema and style checks are covered by `tools/lint.ps1`.

## Manifest Patterns

See `docs/scoop-manifest-reference.md` for the full schema and general multi-source/autoupdate traps, `docs/fonts.md` for font manifests, and `/scoop-add` for the manifest workflow.

- GitHub release: `fetch.json`, `toasty.json`, `spicetify.json`; `spicetify.json` uses the object form for `checkver`.
- CDN + named captures: `feishu.json`, `uu.json`, `leigod.json`; `$matchXxx` replays non-version tokens.
- Release-service channel JSON: `darkline.json`; use JSONPath version and hash with stable redirect URLs.
- Non-portable setup: only package `-np` wrappers that add real containment (suppress auto-start/auto-update, isolate state, e.g. `leigod.json`); skip installers that already self-update cleanly (let users run upstream setup directly).
- Mirror/derived URL: `blender-aliyun.json`; version from official source, download from mirror.
- Per-user fonts and vendor zips without version feeds: `otf-NotoSansMonoCJKsc.json`, `HarmonyOS-Sans-SC.json` (fixed SHA256 plus `##` reason), `otf-MochiMonoNF.json` (per-asset branch checkver), `Source-Serif-4.json` and `Schibsted-Grotesk.json` (anchored `extract_dir` + `pre_install` subset).
