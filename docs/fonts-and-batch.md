# Font Manifests and Batch Packaging Notes

Field notes from packaging per-user fonts and third-party GitHub/URL artifacts in this bucket. Companion to `docs/scoop-manifest-reference.md` (schema) and `CLAUDE.md` (repo rules).

## 1. Per-user font install model

Fonts can be installed for the current user without admin rights on Windows 10 1809+ (build 17763):

- Files go to `%LOCALAPPDATA%\Microsoft\Windows\Fonts`.
- Registry values go under `HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`. Use file-name keys `<BaseName> (TrueType)` for `.ttf` and `<BaseName> (OpenType)` for `.otf`/`.ttc`. The space and parentheses are required (`nerd-fonts` and `otf-SF-Mono` follow `<BaseName> (TrueType)`). A value like `FiraSans-BoldTrueType` is rejected by `tools/lint.ps1` rule `font-registry-suffix` and breaks `uninstaller` cleanup.
- For global installs (`scoop install -g`), files go to `%windir%\Fonts`, registry values go under `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`, and the value should be just the file name (not the full path).
- Grant `ReadAndExecute` ACL to `S-1-15-2-1` (ALL APPLICATION PACKAGES) and `S-1-15-2-2` (ALL RESTRICTED APPLICATION PACKAGES) on the per-user font directory so Store/UWP apps can read the fonts. Scoop's `Copy-Item` preserves existing directory ACLs.
- PowerShell 5.1 compatibility: hook scripts run in the user's shell. Avoid `??`, `&&`, `||`, and ternary `? :`. Joined hook script strings are checked for syntax by `tools/lint.ps1` (`script-syntax`).
- Hook scripts cannot read local variables of `Invoke-Installer` (`$Path`); Scoop injects `$dir`, `$app`, `$version`, `$global` dynamically into hook scope. `uninstaller`/`pre_uninstall` scripts see `$dir` as the versioned directory (`...\apps\<app>\<version>`), **not** the `current` junction. Read them dynamically and never overwrite `$dir` inside a script block (`Get-ChildItem` into a pipeline variable instead of reassigning `$dir`).

## 2. Choosing the right font archive / URL

Before writing a font manifest, know which family name and files you want to register:

1. **Nerd Fonts vs original family names**
   - `nerd-fonts` bucket packages ship patched fonts with icons. Many are renamed to avoid trademarks or mark monospace variants: e.g. `CascadiaCode-NF-Mono` registers `CaskaydiaCove NFM`, `GeistMono-NF-Mono` registers `GeistMono NFM`, and `IBMPlexSans`/`IBMPlexMono` in `nerd-fonts` are actually the **unpatched** originals.
   - Check the exact family a preset or app asks for. A renamed Nerd Font will not match `"Cascadia Code"` in CSS.
2. **Static weights vs variable fonts (important for numeric CSS weights)**
   - If a design preset uses a non-standard weight such as `450` or `550`, static TTFs (only 400/500) cannot provide it. Install the variable font.
   - Variable fonts store the clean family name in name table ID 16 (`Newsreader`) and a longer sub-family name in ID 1 (`Newsreader 16pt`). GDI+/DirectWrite and modern browsers use ID 16, so a VF file named `Newsreader-VF.ttf` resolves as family `Newsreader`.
   - Optical-size static weights often install extra family names (`Source Serif 4 Caption`, `Source Serif 4 Display`, `Newsreader 16pt`). Filter `pre_install` to keep only the main family if the manifest should stay focused (`Source-Serif-4` keeps only `SourceSerif4-*` without Caption/Display/SmText/Subhead).
3. **Mono vs proportional in Nerd Fonts**
   - Nerd Fonts `-Mono` suffix packages mean "strictly monospaced metrics for terminals"; `-NF` or plain packages may include proportional fallback or non-mono variants. In this bucket we usually prefer upstream original fonts for prose/serif/sans and explicit per-user font manifests for CJK mono.

## 3. Archive layouts: `extract_dir` vs `pre_install`

`extract_dir` in Scoop is moved to `$dir` root by `movedir` (robocopy `/e /move`) **only after** 7-Zip extracts with `-ir!<ExtractDir>\*`.

- **Never rely on `extract_dir` alone to flatten nested font folders.** On `Fira-Sans` (`Fira-4.202/ttf`), `extract_dir` extracted the target folder's TTFs, which also mixed `FiraMono-*.ttf` sitting in the same `ttf/` folder. `Source-Serif-4`'s `extract_dir` was `.../TTF`, which kept all 5 subfamilies (main, Caption, Display, SmText, Subhead).
- Prefer a **stable** `extract_dir` when the path does not depend on version (e.g. `ttf` or `TrueType/IBM-Plex-Sans`), and put a narrow `pre_install` filter on `$dir` when you only want a subset of weights or one family:
  ```json
  "pre_install": [
      "$keep = @('FiraSans-Thin.ttf', 'FiraSans-ThinItalic.ttf', ...)",
      "Get-ChildItem $dir -Filter '*.ttf' | Where-Object { $_.Name -notin $keep } | Remove-Item -Force"
  ]
  ```
- If `extract_dir` must contain the version (source-code zips from GitHub like `Fira-4.202.zip` where the root folder is `Fira-$version`), the path is **literal in static `extract_dir`**, e.g. `Fira-4.202/ttf`, and `autoupdate.extract_dir` must use `$version` (`Fira-$version/ttf`). Note `extract_dir` itself does **not** substitute `$version` at install time—only `autoupdate.extract_dir` is rewritten by `checkver -u` into a literal path for the next release.
- **macOS metadata (`._*`, `.DS_Store`, `__MACOSX`)**: several vendor zips (HarmonyOS Sans, MiSans) include AppleDouble `._*.ttf` files and `__MACOSX/` folders. Remove `._*` first, then move real `.ttf` files to `$dir` root, then remove empty subdirectories:
  ```powershell
  "Get-ChildItem $dir -Filter '._*' -Recurse | Remove-Item -Force -ErrorAction SilentlyContinue",
  "Get-ChildItem $dir -Filter '*.ttf' -Recurse | Move-Item -Destination $dir -Force",
  "Get-ChildItem $dir -Directory | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue"
  ```
- **OTF + TTF duplicate families**: zips that contain both `*.otf` and `*.ttf` of the same font (e.g. `CommitMono-1.143.zip` has root OTFs and `ttfautohint/*.ttf`) will install twice and collide in Windows. Pick one format (TTF) in `pre_install` before registering.
- **Large source-code zips**: a repo tarball such as `mozilla/Fira` has 25,000+ entries (mostly web images/proofing HTML). Unzipping everything with `Expand-Archive` into a temp folder in PowerShell takes tens of seconds; `extract_dir` with Scoop's 7-Zip filter avoids extracting the rest.

## 4. Font family name and version probes (no downloads of whole zips)

- **ZIP central directory over HTTP Range**: do not download a 50–100 MB vendor zip just to see folder names. The helper snippet in `scoop-add` reads the last 1.5 MB via `Range` requests in ~1 s. On servers rejecting `HEAD` (e.g. `developer.huawei.com` returns 403 to HEAD but 206 to `GET` with `Range`), probe with `GET` + `Range: bytes=0-0` and read `Content-Range` for the total size.
- **TTF internal version and family name**: read the `name` table directly with a tiny script instead of trusting marketing labels:
  - HarmonyOS zip: internal `Version 2.400` (marketing page has no version string).
  - MiSans zip: internal `Version 2.000`.
  - OPPO Sans 4.0 zip: marketing `4.0`, internal `Version 1.8100` — use the marketing version and note the internal version in `##`.
  - `CommitMono` family name is `CommitMono` (no space), `LXGW Neo XiHei Code` family name is `NeoXiHei Code` (also has Chinese localized name `新晰黑 Code`).

## 5. Fonts without standard GitHub latest-release feeds

| Upstream shape | Pattern used in this bucket | Examples |
|---|---|---|
| Tagged per-variant releases in one repo | Filter releases API JSON by asset name present, parse numeric tag only (`^v?[0-9]+(\.[0-9]+)*$`), sort numerically. Put regex `"([0-9.]+)"` so lint finds group 1. | `otf-MochiMono`, `otf-MochiMonoNF*` (`checkver.url` = `https://api.github.com/repos/<owner>/<repo>/releases?per_page=20`) |
| Suffix tag branch (`v1.000-ligature`) | Match `^v?[0-9]+(\.[0-9]+)*-ligature$` and strip `-ligature` in `checkver.script`; `autoupdate.url` keeps `v$version-ligature`. | `otf-MochiMonoLigature` |
| Unversioned vendor zip, fixed URL, no checksum | Omit `checkver`/`autoupdate`, add `"##"` explaining why and stating the internal version; pin real SHA256. Add `pre_install` for folder cleanup. | `HarmonyOS-Sans-SC`, `MiSans`, `OPPO-Sans` (URL has content hash), `otf-SF-Mono` |
| Archived repo with mixed tag styles (`26.11.10` and `v1.305`) | HTML `releases` page regex matching date tags only: `/releases/tag/([0-9]{2}\.[0-9]{2}\.[0-9]+)`. | `LXGWNeoXiHeiCode` |
| Google Fonts repo files (no release tags) or archived font repo with TTFs in tree | Pin a commit SHA in `raw.githubusercontent.com/<owner>/<repo>/<commit>/...` URLs (or URL array for each static TTF), hash each with `tools/hashurl.ps1`, omit `checkver`/`autoupdate` with `"##"` reason. | `Newsreader` (2 VF files from `google/fonts`), `Atkinson-Hyperlegible-Next` (14 static TTFs from `googlefonts/atkinson-hyperlegible-next`) |

### `autoupdate.hash` for GitHub multi-file URLs

GitHub release assets often have `.digest` (SHA256). Scoop's `get_hash_for_app` defaults to `mode: "github"` automatically when `$hashfile_url` is empty and the URL matches `github.com/<owner>/<repo>/releases/download/...`. It queries `https://api.github.com/repos/<owner>/<repo>/releases` (all pages up to default 30) and finds the asset by `browser_download_url`.

- `tools/provehash.ps1` proved multi-URL `.digest` lookup works for `otf-MochiMono*` (all 6 passed).
- GitHub release `assets` arrays are **paginated at 30** by default. Use `/releases/{id}/assets?per_page=100` to list all assets of a release when checking what exists.
- If a single multi-URL manifest pulls files from **different release tags** (like Mochi Italic in `v1.300` and Regular in `v1.100`), autoupdate only substitutes one `$version`. Keep each manifest's files within one release tag or omit `autoupdate` for cross-tag sets.

## 6. GitHub HTML `releases` regex pollution

`bin/checkver.ps1` fetches the HTML page (not the API) for `checkver.url: https://github.com/<owner>/<repo>/releases`.

- A loose regex like `"([0-9.]+)R"` or `"([0-9.]+)"` matches links to **other products' tags on the same page**. On `adobe-fonts/source-serif/releases`, `([0-9.]+)R` matched Source Sans `3R` first, producing version `3` and downloading `source-serif-3_Desktop.zip` (404 during `provehash`).
- Always anchor on `/releases/tag/` plus the tag pattern: `"/releases/tag/([0-9]+\\.[0-9]+)R"` or `"/releases/tag/v([0-9]+\\.[0-9]+)"`. Anchor on asset filenames (`iasl-win-(\d{8})\.zip`) as another valid anchor. `tools/lint.ps1` warns `checkver-broad-regex` when an HTML releases regex has neither `tag/` nor an asset extension.
- Single-group requirement: `lint.ps1` requires an unnamed group (group 1 becomes the version) or `(?<version>...)`. Even with `checkver.script`, `checkver.ps1` only overwrites `$page` with script output and then still runs `regex` on that output—so `checkver.script` must return a version string and `checkver.regex` must match that exact string (e.g. `"([0-9.]+)"`, not a raw `$page` JSON snippet).

## 7. Verification reality checks

- **Installing from a local path vs `bucket/app`**: `scoop install C:/path/to/bucket/app.json` writes `"url": "<local path>"` (no `"bucket"` field) into `install.json`/`scoop-install.json`. `scoop update` then will not follow the bucket. Once pushed to the bucket, reinstall with `scoop install <bucket>/<app>` so `install.json` records `"bucket": "maoyeedy_scoop"`.
- **`scoop install` skips already-installed apps**: after editing scripts in a manifest, `scoop install <app>` only prints `WARN ... already installed. Skipping.` You must `scoop uninstall <app>` then `scoop install <bucket>/<app>` to exercise changed scripts. A correct `uninstaller` must also delete the copied font files and registry keys.
- **Font cache and GDI+**: a newly copied font may not appear in `[System.Drawing.Text.InstalledFontCollection]` until registered in HKCU and (for the running session) broadcast via `WM_FONTCHANGE` or a sign-out/restart of the app. Verify via three layers:
  1. Registry values exist and end with ` (TrueType)` or ` (OpenType)`.
  2. Registry value paths exist on disk (`Test-Path`), and uninstall leaves zero leftovers.
  3. Expected family names resolve (`PrivateFontCollection.AddFontFile` reads the exact family name without needing a reboot).
- **`sfsu` quirks observed on this machine**:
  - `sfsu search` is case-sensitive by default (query `cascadia` returns nothing; `Cascadia*` or `sfsu search --case-sensitive` finds `CascadiaCode-NF-Mono`).
  - Modern Scoop stores `scoop-manifest.json` and `scoop-install.json` (older installs have `manifest.json` and `install.json`). Match both when inspecting installed packages.

## 8. Batch packaging: script the template, hand-probe each source

Keep the deterministic part (font install/uninstall PowerShell scripts, JSON formatting, SHA256 computation) in a script, and keep the non-deterministic part (probing the source, choosing family/weights, designing checkver) with the agent.

- `.claude/skills/scoop-add/scripts/new-font-manifest.py` generates font manifests from a spec JSON or CLI args using tested PowerShell templates (proper `' (TrueType)'`/`' (OpenType)'` strings, ACL setup, global vs user paths), computes SHA256 for multiple URLs automatically, and normalizes CRLF.
- After generating, always run `bin/formatjson.ps1 <app>` and `tools/lint.ps1 <app>`; then `checkver` + `provehash` for autoupdated manifests, and an `uninstall` → `install` round trip on a real install to confirm files and registry keys land and clean up cleanly.
