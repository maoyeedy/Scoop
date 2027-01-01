# Font Manifests

Field notes for packaging per-user fonts in this bucket. Companion to `CLAUDE.md` (repo rules), `docs/scoop-manifest-reference.md` (schema), and Pattern G in `.claude/skills/scoop-add/SKILL.md`.

## 1. Per-user font install model

Fonts can be installed for the current user without admin rights on Windows 10 1809+ (build 17763):

- Files go to `%LOCALAPPDATA%\Microsoft\Windows\Fonts`.
- Registry values go under `HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`. Use file-name keys `<BaseName> (TrueType)` for `.ttf` and `<BaseName> (OpenType)` for `.otf`/`.ttc`. The space and parentheses are required (`nerd-fonts` and `otf-SF-Mono` follow `<BaseName> (TrueType)`). A value like `FiraSans-BoldTrueType` is rejected by `tools/lint.ps1` rule `font-registry-suffix` and breaks `uninstaller` cleanup.
- For global installs (`scoop install -g`), files go to `%windir%\Fonts`, registry values go under `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`, and the value should be just the file name (not the full path).
- Grant `ReadAndExecute` ACL to `S-1-15-2-1` (ALL APPLICATION PACKAGES) and `S-1-15-2-2` (ALL RESTRICTED APPLICATION PACKAGES) on the per-user font directory so Store/UWP apps can read the fonts. Scoop's `Copy-Item` preserves existing directory ACLs.
- Hook scripts must remain PowerShell 5.1 compatible (no `??`, `&&`, `||`, ternary `? :`). `tools/lint.ps1` checks `script-syntax` on the full joined script block and `ps7-syntax` line by line.
- Hook scripts run in child scope via `Invoke-Command`: `$dir` is the versioned install directory (`...\apps\<app>\<version>`) in both install and uninstall hooks (never overwrite `$dir` inside a script; pipe `Get-ChildItem $dir` into variables instead).

## 2. Choosing family names, formats and weights

1. **Nerd Fonts vs original family names**
   - `nerd-fonts` bucket packages ship patched fonts with icons. Many are renamed to avoid trademarks or mark monospace variants: e.g. `CascadiaCode-NF-Mono` registers `CaskaydiaCove NFM`, `GeistMono-NF-Mono` registers `GeistMono NFM`. In `nerd-fonts`, `IBMPlexSans` / `IBMPlexMono` are the **unpatched** originals.
   - Match what presets or apps ask for. A renamed Nerd Font will not match `"Cascadia Code"` or `"IBM Plex Mono"` in CSS.
   - `nerd-fonts` `*-Mono` packages force strictly monospaced metrics (terminals); non-`-Mono` NF packages may carry proportional variants. For prose/serif/sans fonts prefer upstream original TTFs; for CJK programming fonts keep `NotoSansMonoCJKsc` separate from non-mono `NotoSansCJK`.
2. **Static weights vs variable fonts (numeric CSS weights)**
   - If a preset uses a non-standard weight such as `450` or `550`, static TTFs (400/500 only) cannot render it; install the variable font (`Newsreader`).
   - Variable fonts store the clean family name in name table ID 16 (`Newsreader`) and a longer sub-family name in ID 1 (`Newsreader 16pt`). GDI+/DirectWrite and modern browsers read ID 16, so a VF file named `Newsreader-VF.ttf` resolves as family `Newsreader`.
   - Static optical-size subfamilies install extra family names (`Source Serif 4 Caption`, `Source Serif 4 Display`, `Source Serif 4 SmText`). Filter them in `pre_install` so only the main family is installed (`Source-Serif-4` keeps `SourceSerif4-*` without Caption/Display/SmText/Subhead).
3. **Verify the family name directly from TTF name table**
   - `PrivateFontCollection.AddFontFile(path)` (`System.Drawing`) reads the family name without needing a session restart; `Get-Content` cannot do this.
   - Real examples found in this bucket:
     - `Commit Mono` family name is `CommitMono` (no space).
     - `LXGW Neo XiHei Code` family name is `NeoXiHei Code` (also has Chinese localized name `新晰黑 Code`).
     - Nerd Font variants above use `CaskaydiaCove NFM` / `GeistMono NFM` short names.

## 3. Archive layouts: `extract_dir` vs `pre_install`

Scoop's 7-Zip step runs `-ir!<extract_dir>\*` and then `movedir` (robocopy `/e /move`) moves `<extract_dir>`'s **contents** into `$dir` root.

- **`extract_dir` extracts the whole target folder, not one font family inside it.** On `Fira-Sans` (`Fira-4.202/ttf`), `extract_dir` also brings `FiraMono-*.ttf` sitting beside `FiraSans-*`. Use `extract_dir` to narrow to a folder, then a `pre_install` allowlist to pick exact weight files:
  ```json
  "pre_install": [
      "$keep = @('FiraSans-Thin.ttf', 'FiraSans-ThinItalic.ttf')",
      "Get-ChildItem $dir -Filter '*.ttf' | Where-Object { $_.Name -notin $keep } | Remove-Item -Force"
  ]
  ```
- **Prefer an allowlist of explicit filenames over complex regexes.** On Fira Sans 4.202, there is no `Black`/`BlackItalic` weight (the heavier weights are named `Heavy`/`Ultra`/`Two`/`Eight`/`Four`/`Hair`), and the separator is a hyphen (`FiraSans-Hair.ttf`, not `FiraSansHair`). A filename allowlist in `$keep` is immune to naming surprises.
- **Versioned `extract_dir` paths (source-code zips):** GitHub source archives like `Fira-4.202.zip` unpack under `Fira-4.202/ttf`. In static `extract_dir` write the **literal** version path (`Fira-4.202/ttf`, because `extract_dir` is **not** variable-substituted by Scoop at install time), and in `autoupdate.extract_dir` write `Fira-$version/ttf` so `checkver -u` rewrites it for each release. `tools/checkautoupdate.ps1` does not check `extract_dir`—verify it in `provehash.ps1`.
- **macOS metadata (`._*`, `.DS_Store`, `__MACOSX`)**: HarmonyOS Sans and MiSans zips include AppleDouble `._*.ttf` files. Delete `._*` first, then `Move-Item` TTFs to `$dir` root and remove leftover directories:
  ```powershell
  "Get-ChildItem $dir -Filter '._*' -Recurse | Remove-Item -Force -ErrorAction SilentlyContinue",
  "Get-ChildItem $dir -Filter '*.ttf' -Recurse | Move-Item -Destination $dir -Force",
  "Get-ChildItem $dir -Directory | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue"
  ```
- **OTF + TTF duplicate families**: zips that contain both `.otf` and `.ttf` of the same font (e.g. `CommitMono-1.143.zip` has root OTFs and `ttfautohint/*.ttf`) collide in Windows if both are registered. Install one format only (keep `.ttf`, delete the rest in `pre_install`).
- **Large source-code zips**: a repo tarball such as `mozilla/Fira` has 25,000+ entries. Do not run `Expand-Archive` on the whole zip into a temp dir just to filter; use `extract_dir` so Scoop's 7-Zip only extracts that folder.

## 4. Version and hash strategies for font sources

| Upstream shape | Manifest pattern | Examples |
|---|---|---|
| Tagged per-variant releases in one repo (separate branch tags for base, NF, dotted zero, italic) | Filter releases API JSON by the asset filename present, accept pure numeric tags only (`^v?[0-9]+(\.[0-9]+)*$`), strip `v`, sort numerically; `checkver.regex` = `([0-9.]+)` for group-1 lint | `otf-MochiMono`, `otf-MochiMonoNF*` (`checkver.url` = `https://api.github.com/repos/<owner>/<repo>/releases?per_page=20`) |
| Suffix tag branch (`v1.000-ligature`) | Match `^v?[0-9]+(\.[0-9]+)*-ligature$`, strip `-ligature` in `checkver.script`; `autoupdate.url` keeps `v$version-ligature` | `otf-MochiMonoLigature` |
| Unversioned vendor zip at fixed URL, no published checksum | Omit `checkver`/`autoupdate`, explain in `##` and record the internal TTF version (`name` table ID 5); pin real SHA256. Read internal version with a script rather than guessing marketing numbers (HarmonyOS zip = `Version 2.400`; MiSans = `Version 2.000`; OPPO Sans 4.0 = internal `1.8100`, use marketing `4.0` and note both). | `HarmonyOS-Sans-SC`, `MiSans`, `OPPO-Sans` (hash in URL path), `otf-SF-Mono` |
| Archived repo with mixed tag styles (`26.11.10` and `v1.305`) | HTML `releases` regex matching date tags only: `/releases/tag/([0-9]{2}\.[0-9]{2}\.[0-9]+)` | `LXGWNeoXiHeiCode` |
| No releases / repo archived with TTFs or VF in tree (Google Fonts, Atkinson Next) | Pin a commit SHA in `raw.githubusercontent.com/<owner>/<repo>/<commit>/...` URLs; for multiple static TTFs use a `url` array + matching `hash` array; omit `checkver`/`autoupdate` with `##` reason. If you rename via `#/Name-VF.ttf` fragments, `tools/hashurl.ps1` strips the fragment before hashing. | `Newsreader` (2 VF files from `google/fonts`), `Atkinson-Hyperlegible-Next` (14 static TTFs from `googlefonts/atkinson-hyperlegible-next`) |

### Multi-URL `autoupdate.hash` notes

- For GitHub release URLs (`github.com/<owner>/<repo>/releases/download/...`), Scoop automatically uses `mode: "github"` to read each asset's `.digest` SHA256 from the releases API when `autoupdate.hash` is omitted. This works for multi-URL arrays (`otf-MochiMono*` all pass `provehash`).
- Keep every URL in one multi-URL `url` array on the **same release tag** (Mochi Italic lives in a different tag `v1.300` from Regular `v1.100` and is therefore not bundled into the base manifests).

## 5. Generating font manifests with the script

Use `.claude/skills/scoop-add/scripts/new-font-manifest.py` for deterministic scaffolding so hook strings come from tested templates (correct `' (TrueType)'` / `' (OpenType)'` strings, ACL setup, global vs user paths) rather than hand-concatenated strings.

- Pass a JSON spec with `--spec spec.json --out-dir bucket` for multi-URL or custom `pre_install` cases, or CLI flags (`--name`, `--version`, `--url`, `--zip-ext ttf|otf|ttc`, `--auto-hash`).
- Set `ext_filter` to `*.ttf` or `*.otf` and `recurse` to `true` only if `pre_install` is not flattening the files into `$dir` root.
- After generating: `pwsh -NoProfile -File bin/formatjson.ps1 <name>`, then `tools/lint.ps1 <name>`.

## 6. Verifying a font manifest locally

1. Run offline checks: `lint.ps1`, `checkautoupdate.ps1`, `audit.ps1 <app> -Offline`, `lint.ps1 -RepoStyle`.
2. Run `bin/checkver.ps1 <app>` and `tools/provehash.ps1 <app>` for manifests with autoupdate.
3. Once pushed to `maoyeedy_scoop`, run `scoop install maoyeedy_scoop/<app>` (not a local file path) so `install.json` records `"bucket": "maoyeedy_scoop"`.
4. For every edit to install/uninstall scripts, run `scoop uninstall <app>` then `scoop install maoyeedy_scoop/<app>` and verify three layers:
   - Registry values exist with ` (TrueType)` / ` (OpenType)` names and absolute paths under the font folder.
   - Font files exist at those paths, and `scoop uninstall` removes **both** the registry keys and the files (zero leftovers).
   - `PrivateFontCollection` or `InstalledFontCollection` sees the expected family names. Running apps need restart (or a font-change broadcast) to pick up new fonts.
5. Manual font scripts (such as a user's `fonts.json` installer) may still contain the same entries. Check by font family name first so manual scripts skip already-installed families and never fight Scoop over the same `.ttf` files.
