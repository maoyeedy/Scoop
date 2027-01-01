---
name: scoop-add
description: >
  Create Scoop bucket manifests from scratch, including GitHub releases, CDN downloads, custom
  version sources, release-service channels, non-portable setup installers, fonts, and projects
  without releases. Use when adding or updating an app or font manifest, packaging for Scoop,
  adding a bucket entry for a URL, or handling a GitHub, download, or install-script URL, including
  irm ... | iex commands and -np non-portable packages; always probe the source first and build
  incrementally.
disable-model-invocation: false
---

# Create Scoop Bucket Manifest

This skill walks through adding a new `bucket/<appname>.json` manifest safely. The full
schema reference is at `docs/scoop-manifest-reference.md` — consult it for deep dives.
This skill focuses on the workflow and the pitfalls that burn you in practice.

---

## Step 1 — Gather Input

If not already provided, identify:
- **App name** — becomes the JSON filename (e.g., `toasty` → `bucket/toasty.json`)
- **Source URL** — GitHub repo, download page, or direct download URL
- **Architectures** — does the app provide separate 64bit/arm64/32bit binaries?

For GitHub URLs, extract `owner/repo` immediately — you'll use it in every `gh` command.

---

## Step 2 — Probe the Source

Always probe before writing any JSON. Never guess URL patterns.

### Pasted install scripts

When the user pastes `irm <url> | iex`, `iex (irm <url>)`, or a similar command, do not execute it. Download the script to a temporary file and inspect it with the file tools. Extract artifact URLs, version metadata, and checksums from the text; never pipe remote content into `iex` or `Invoke-Expression` while creating a manifest.

### GitHub repos

```bash
gh repo view <owner>/<repo> --json url,description,licenseInfo -q '{homepage:.url, description:.description, license:.licenseInfo.spdxId}'
gh api repos/<owner>/<repo>/releases/latest --jq '{version:.tag_name, assets:[.assets[] | {name, content_type, size, browser_download_url}]}'
```

From these outputs, capture:
- `homepage`, `description`, `license` (use `spdxId`; `null` → check for a LICENSE file; if none → `"Freeware"`)
- `version`: strip any leading `v` from the tag (e.g., `v0.6` → `"0.6"`)
- Windows asset filenames — identify which are for 64bit/arm64/32bit and note exact names

If `releases/latest` returns 404, query the release list and tags instead. Look for a release-service/channel JSON or stable download alias referenced by the install script; do not force `checkver: "github"` when no release exists.

The release API caps `.assets` at **30** by default. When a repo publishes many assets (fonts, icon variants), list them all with `gh api 'repos/<owner>/<repo>/releases/<id>/assets?per_page=100' --jq '.[].name'`, and check `gh api 'repos/<owner>/<repo>/releases?per_page=20' --jq '.[].tag_name'` for per-variant release tags (a repo's "latest" tag may belong to an italic or sub-variant branch only).

Some CDN hosts (e.g. Huawei `developer.huawei.com`) return `403` to `HEAD` requests while serving `GET` normally. Probe them with a ranged `GET` (`curl -sL -r 0-200 -D - ...`) instead of `curl -I`.

### JSON and HTML sources

Inspect the response and identify fields or links containing the version, download URL, and checksum. Do not guess field names or URL patterns.

### Inspecting a large ZIP without downloading it

To decide `extract_dir` and `bin`, you only need the ZIP central directory, which sits at the
end of the file. Read the last ~1.5 MB with an HTTP `Range` request instead of pulling a
400 MB artifact (this takes ~1 second and works on servers that support byte ranges, e.g.
`download.blender.org`):

```python
import urllib.request, struct
url = 'https://example.org/app-1.2.3-windows-x64.zip'
r = urllib.request.urlopen(url, timeout=30)
total = int(r.headers['Content-Length']); r.close()
req = urllib.request.Request(url, headers={'Range': f'bytes={total-1500000}-{total-1}'})
r = urllib.request.urlopen(req, timeout=60); data = r.read()
start = int(r.headers['Content-Range'].split()[1].split('-')[0])
i = data.rfind(b'PK\x05\x06')                    # End of Central Directory record
cd_size, cd_off = struct.unpack_from('<II', data, i + 12)
cd = data[cd_off - start : cd_off - start + cd_size]
p, names = 0, []
while p < len(cd):
    nlen, elen, clen = struct.unpack_from('<HHH', cd, p + 28)
    names.append(cd[p + 46 : p + 46 + nlen].decode('utf-8', 'replace'))
    p += 46 + nlen + elen + clen
print(sorted({n.split('/')[0].rstrip('/') for n in names}))  # root folder -> extract_dir
print([n for n in names if n.count('/') == 1])               # top-level exes -> bin
```

Do **not** use `Net.Webclient.DownloadData` in `pwsh` to probe a big artifact just to read a
checksum or header -- it buffers the whole download and can appear to hang. Prefer the vendor
`.sha256`/`.digest` file (a few hundred bytes) or a ranged read.

---

## Step 3 — Select Manifest Pattern

Based on what you found, pick one:

**Pattern A — GitHub release** (most common)
- Standard GitHub releases with version tags
- Download URLs are stable: `https://github.com/<owner>/<repo>/releases/download/v<version>/<asset>`
- Use `"checkver": "github"` (or `{"github": "<url>"}` if homepage differs from repo)
- **`homepage` must be the GitHub repo URL** (`https://github.com/owner/repo`) when `checkver` is `"github"` — `checkver` reads the repo URL from `homepage` to find the latest release. A custom project page (e.g. `gruntwork.io`) will cause `checkver` to fail with "expects the homepage to be a github repository".
- Examples: `fetch.json`, `toasty.json`, `spicetify.json`, `editorconfig-checker.json`

**Pattern B — CDN with non-version tokens**
- Download URLs contain build IDs, CDN keys, or other tokens that change with each release
- Need `checkver` with JSONPath/regex + named capture groups
- `autoupdate` URL uses `$matchXxx` variables to replay those tokens
- Examples: `feishu.json`, `uu.json`, `leigod.json`

**Pattern C — Mirror/derived URL**
- Version is detected from the original source, but download comes from a different mirror
- URL structure often uses `$majorVersion.$minorVersion` for path construction
- Example: `blender-aliyun.json`

**Pattern D — Artifact behind a signed/rotating link**
- A landing page or API hands out a link with per-request tokens (`?key1=...`), so neither the page nor the signed link can be a static `url`, and the page itself cannot be hashed (it changes every request)
- Test whether the tokens are cosmetic: fetch the link with no query and with bogus keys, and compare `ETag` / `x-goog-generation` against the signed response to confirm it is the same object
- If the object is public, use it directly (`.../UU-$version.exe#/dl.7z`) and keep `checkver` on the official page
- Capture a changing path segment as a named group, but keep the version as the first unnamed group
- Example: `uu.json`

**Pattern E -- Release-service channel JSON (including no GitHub releases)**
- Use when a channel JSON provides `release.version`, target `url` and `sha256`, and a stable download alias exists.
- Read the version with `checkver.jp` at `$.release.version`.
- Use `autoupdate.hash` with `mode: "json"` and a JSONPath to the target's `sha256`; bracket notation handles target keys containing hyphens.
- Keep `url` and `autoupdate.url` on the stable alias when possible, avoiding content-addressed path variables.
- If GUI and CLI use different channel JSON files, create separate manifests.
- If no trackable version exists, omit `checkver`/`autoupdate` and explain why in `##`.
- Example: `darkline.json`

### Pattern F - Non-portable setup installer

- Use the `-np` filename suffix for setup or MSI installers that install outside Scoop or register system state.
- Inspect upstream installer source or its release install script for exact silent install and uninstall arguments; do not launch a GUI to discover flags.
- Prefer a stable per-user install root. Never register file associations against a versioned Scoop directory or shim.
- When setup registers the Start menu shortcut, CLI PATH, or PDF handler, avoid duplicating them in the manifest.
- Windows default-app changes require the system UI; never edit `UserChoice` directly.
- Keep installer and uninstaller scripts PowerShell 5.1-compatible and check process exit codes.
- Gate (before writing): reject a wrapper `-np` manifest when upstream setup already installs cleanly and self-updates (e.g. Darkline/Hex `darkline-np.json`, which was removed for this) -- telling the user to run upstream setup directly keeps one update owner. Add one only when the manifest does real containment work upstream setup will not do, such as suppressing auto-start/auto-update, isolating registry/services, or cleaning leftover state (e.g. `bucket/leigod.json`).

### Pattern G — Per-user font (TTF/OTF/TTC)

- Install files into `%LOCALAPPDATA%\Microsoft\Windows\Fonts` (or `%windir%\Fonts` when `$global`) and register in `HKCU`/`HKLM` under `SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`. Grant `S-1-15-2-1` and `S-1-15-2-2` `ReadAndExecute` ACL on the per-user directory.
- Register names with `$_.Name.Replace($_.Extension, ' (TrueType)')` for `.ttf` and `' (OpenType)'` for `.otf` — **the leading space and parentheses are required** (`tools/lint.ps1` rule `font-registry-suffix`). Keep install and uninstall replacements identical so uninstall removes every key.
- Prefer upstream original families over Nerd Font packages when presets/apps ask for names like `Cascadia Mono`, `IBM Plex Sans`, or `Newsreader` (`CascadiaCode-NF-Mono` registers as `CaskaydiaCove NFM`). `nerd-fonts` also hosts unpatched `IBMPlexSans` / `IBMPlexMono`.
- Use variable fonts when presets need non-standard numeric weights (e.g. Newsreader at 450); variable fonts carry the clean family name in name ID 16 even when the file or subfamily has `16pt` in its name.
- Generate font manifests with `scripts/new-font-manifest.py` (in this skill's folder) so the PowerShell install/uninstall templates, SHA256 seeding, and CRLF formatting come from tested code instead of hand-built string templates. Never write ad-hoc Python generators with nested quote concatenation for hook strings.
- Full recipes and examples: `docs/fonts.md`. Examples in `bucket/`: `otf-NotoSansMonoCJKsc.json`, `otf-MochiMonoNF.json` (multi-file URL array), `HarmonyOS-Sans-SC.json` (unversioned vendor zip), `Source-Serif-4.json`, `Schibsted-Grotesk.json`, `Newsreader.json` (pinned commit VF from `google/fonts`), `Atkinson-Hyperlegible-Next.json` (multi-URL TTFs from an archived repo).

---

## Step 4 — Build the Manifest

### CRITICAL: Static URL vs Autoupdate URL

The `url` field in the manifest body uses **literal** version strings. The `autoupdate.url` field uses `$version` and `$matchXxx` **substitution variables**. Mixing these up causes 404 errors on install.

```json
// CORRECT
"url": "https://github.com/user/repo/releases/download/v0.6/app-x64.exe#/app.exe",
"autoupdate": {
    "url": "https://github.com/user/repo/releases/download/v$version/app-x64.exe#/app.exe"
}

// WRONG — $version is not substituted in static url fields
"url": "https://github.com/user/repo/releases/download/v$version/app-x64.exe#/app.exe"
```

### URL Fragment Rules

| Fragment | Effect | When to use |
|---|---|---|
| `#/name.exe` | Rename the downloaded file | Single `.exe` releases with unstable filenames |
| `#/dl.7z` | Extract the `.exe` as a 7z archive | Installer `.exe` files that would trigger UAC/registry changes |
| `#/dl.exe` | Rename to `.exe`, then use `installer.script` | Nested archives (e.g., leigod: .exe → .rdata → files) |

### `bin` aliases and avoiding PATH collisions

`bin` entries are `[target, alias]` pairs. The **alias is the literal command name in PATH**
(without `.exe`), resolved by Windows `PATHEXT`:

```json
"bin": [
    ["blender.exe", "blender"],
    ["blender-launcher.exe", "blender-lts-launcher"]
]
```

`["blender.exe", "blender.exe"]` creates `blender.exe.exe` in `~/scoop/shims`; Windows
will never find `blender` on PATH. A plain string `"blender.exe"` shims the name without
extension (`blender`), which is fine.

When multiple manifests ship the same upstream executable (e.g. `blender` stable and
`blender-lts-5.2`, or Node LTS vs current), Scoop has **no priority setting**:
`warn_on_overwrite` (`lib/core.ps1`) renames the previous shim to `<name>.<app>` and prints
`WARN Overwriting shim`. The last installed/updated app wins the generic name, and upgrades
can flip it silently. Choose deliberately:

- **One canonical app owns the generic name** (`blender`), other branches expose only suffixed aliases (`blender-lts-launcher`). This is the safest choice for agents/tools that hardcode `blender --background ...`.
- **Accept last-install-wins** and document it in `notes`, when users are expected to switch actively.
- Avoid shipping the generic name in two manifests at all unless you want that churn; do not try to work around it with `env_set`/PATH hacks.

Uninstalling a manifest whose shim was renamed leaves the `.shim.<app>` fragments behind;
clean `~/scoop/shims` manually if you switch back and forth during testing.

### Checkver version ordering (lexicographic vs numeric)

`checkver.regex` + `reverse: true` picks the last *string* match. That works for `5.2.6`
vs `5.2.5`, but breaks once a component reaches two digits (`5.2.10` sorts before `5.2.9`).
For directory listings with many patch releases, use a short `checkver.script` that parses
`[version]` and picks the highest `>= [version]$expected_ver`, then outputs
`"{0}.{1}.{2}" -f $pick.Major, $pick.Minor, $pick.Build`: numeric ordering, no branch
jumping (e.g. 5.2 LTS stays on 5.2.x), and no `5.2` vs `5.2.0` formatting surprises.
Remember `checkver.url` must resolve successfully -- on download failure the script never runs.

### License Field

| Situation | Value |
|---|---|
| GitHub repo has a license | `"MIT"`, `"GPL-3.0-or-later"`, etc. (SPDX ID from `gh repo view`) |
| Free app, no license file | `"Freeware"` |
| Proprietary with terms URL | `{ "identifier": "Proprietary", "url": "https://..." }` |
| Object form (used in this bucket) | `{ "identifier": "Freeware" }` |

### Non-CLI and DLL Payloads

Do not put DLL-only libraries or runtime payloads in `bin`; `bin` is for executable entry points. Preserve library files under `architecture`/`extract_dir`, then use `notes` to explain:

- that the package has no executable entry point, if true
- the architecture expected by consuming applications
- whether headers, import libraries, or another SDK package are required
- where files must be copied or how an environment variable is configured

Never copy DLLs automatically into an unrelated application directory. Document side-loading or compatibility-library workflows instead of linking the DLL as a binary.

### Architecture Block

Use `architecture` (with `64bit`/`arm64`/`32bit` keys) when download URLs differ per arch. Use top-level `url`/`hash` when there is only one binary for all architectures.

```json
// Single binary (top-level)
"url": "https://example.com/app.exe#/app.exe",
"hash": "<real-sha256>"

// Multiple binaries (architecture block)
"architecture": {
    "64bit": {
        "url": "https://example.com/app-x64.exe#/app.exe",
        "hash": "<real-sha256>"
    },
    "arm64": {
        "url": "https://example.com/app-arm64.exe#/app.exe",
        "hash": "<real-sha256>"
    }
}
```

### Pattern A Template (GitHub release)

```json
{
    "version": "1.2.3",
    "description": "...",
    "homepage": "https://github.com/owner/repo",
    "license": "MIT",
    "architecture": {
        "64bit": {
            "url": "https://github.com/owner/repo/releases/download/v1.2.3/app-x64.exe#/app.exe",
            "hash": "<real-sha256>"
        },
        "arm64": {
            "url": "https://github.com/owner/repo/releases/download/v1.2.3/app-arm64.exe#/app.exe",
            "hash": "<real-sha256>"
        }
    },
    "bin": "app.exe",
    "checkver": "github",
    "autoupdate": {
        "architecture": {
            "64bit": {
                "url": "https://github.com/owner/repo/releases/download/v$version/app-x64.exe#/app.exe"
            },
            "arm64": {
                "url": "https://github.com/owner/repo/releases/download/v$version/app-arm64.exe#/app.exe"
            }
        }
    }
}
```

For a zip archive (no rename needed):
```json
"url": "https://github.com/owner/repo/releases/download/v1.2.3/app-1.2.3-windows-x64.zip",
"autoupdate": {
    "url": "https://github.com/owner/repo/releases/download/v$version/app-$version-windows-x64.zip"
}
```

For a single `.exe` (no architecture split):
```json
"url": "https://github.com/owner/repo/releases/download/v1.2.3/app.exe#/app.exe",
"hash": "<real-sha256>",
"bin": "app.exe",
"checkver": "github",
"autoupdate": {
    "url": "https://github.com/owner/repo/releases/download/v$version/app.exe#/app.exe"
}
```

### Pattern B Template (CDN with named captures)

The key insight: named capture groups in `checkver.regex` become `$matchGroupName` variables in `autoupdate`, via `'$match' + (Get-Culture).TextInfo.ToTitleCase(name)` (`lib/autoupdate.ps1:467`) — title case, not "capitalize the first letter", so the rest of each word is lowercased too: `(?<build>...)` → `$matchBuild`, but `(?<buildId>...)` → `$matchBuildid` and `(?<build_id>...)` → `$matchBuild_Id`. Use single-word lowercase group names.

```json
{
    "version": "7.65.8",
    "description": "...",
    "homepage": "https://example.com/",
    "license": { "identifier": "Freeware" },
    "url": "https://cdn.example.com/<literal-id>/App-<literal-arch>-7.65.8.exe#/dl.7z",
    "hash": "<real-sha256>",
    "checkver": {
        "url": "https://example.com/api/versions",
        "jp": "$.versions.Windows.download_link",
        "regex": "/(?<id>[\\w]+)/App-(?<arch>[\\w_]+)-([\\d\\.]+)\\.exe"
    },
    "autoupdate": {
        "url": "https://cdn.example.com/$matchId/App-$matchArch-$version.exe#/dl.7z",
        "hash": {
            "url": "https://example.com/api/versions",
            "jp": "$.versions.Windows.hash"
        }
    }
}
```

See `bucket/feishu.json` (jp + regex + CDN hash) and `bucket/uu.json` (regex + reverse + query params) for real examples.

---

## Step 5 — Compute Hashes

Do **not** use `checkhashes.ps1` to fill a hash you do not have. It cannot write one: with
a top-level `"hash": ""` (or the key missing) `-Update` falls into the `architecture`
branch and errors on `Get-Member` and null method calls (Scoop core `checkhashes.ps1:163-178`),
leaving `hash` as it was. `URLS and hashes count mismatch` (`checkhashes.ps1:91`) is a different failure — the
`url` and `hash` arrays differ in length. A wrong non-empty hash is rewritten correctly,
but for a new manifest you have no hash to start from.

Instead, hash each url with `tools/hashurl.ps1`. It strips the `#/...` fragment (a Scoop
directive, not part of the HTTP URL), uses Scoop's user agent, and prints lowercase SHA256
(Scoop's default; no prefix needed in `hash`). Pass every arch url for multi-arch manifests:

```bash
pwsh -NoProfile -File tools/hashurl.ps1 'https://example.com/v1.2.3/app-x64.exe#/app.exe' 'https://example.com/v1.2.3/app-arm64.exe#/app.exe'
```

Key rules:

- If the source provides a checksum file (e.g., `SHA256SUMS`), verify against it as a sanity check, and point `autoupdate.hash` at it (`url` + `regex`/`jp`) instead of `mode: download`: a vendor checksum proves what the vendor published, a computed one only what the CDN served
- For GitHub releases, Scoop defaults to `mode: "github"` for `autoupdate.hash` automatically when the download URL matches `github.com/<owner>/<repo>/releases/download/...`, reading the asset's `.digest` via the releases API — omitting `autoupdate.hash` already hashes by vendor digest (works for multi-URL arrays too, verified with `provehash.ps1`). Specify explicit `autoupdate.hash` (`mode: "json"` / `extract`) only when the asset lives outside GitHub or lacks `.digest`.
- **Seed a real hash, never `""`:** Scoop only autoupdates a top-level hash that is already non-empty (`Update-ManifestProperty`), so an empty hash is permanent. If you must hash by download, give `autoupdate` its own version-less `url` — without it Scoop has nothing to download and writes `""` while exiting 0.

---

## Step 6 — Write and Format

Write the JSON to `bucket/<appname>.json` with the hashes filled in, then format it:

```powershell
pwsh -NoProfile -File bin/formatjson.ps1 <appname>
```

`formatjson.ps1` normalizes key ordering and indentation to match the bucket style. It also handles CRLF line endings (required by the repo's `.gitattributes`).

If upstream has no trackable version, omit `checkver`/`autoupdate` and say why in a `"##"` comment (see `otf-SF-Mono.json`), so `missing-checkver.ps1` output stays explainable.

---

## Step 7 — Verify

Run these in order. Each should succeed before moving to the next.

**0. Offline checks** (schema, Key Rules, and autoupdate URL consistency):

```bash
pwsh -NoProfile -File tools/lint.ps1 <appname>
pwsh -NoProfile -File tools/checkautoupdate.ps1 <appname>
pwsh -NoProfile -File tools/audit.ps1 <appname> -Offline
```

Fix every `error` row before going on.

**1. Version detection:**
```powershell
pwsh -NoProfile -File bin/checkver.ps1 <appname>
```
Expected: prints `<appname>: <version>` with no errors.

If it fails, re-probe the source and inspect the `checkver` URL, JSONPath, and regex for changed fields.

**2. Autoupdate hash proof:**
```bash
pwsh -NoProfile -File tools/provehash.ps1 <appname>
```
On a temp copy it sets every hash to 64 zeros, empties `SCOOP_CACHE`, runs `checkver -u -f`, and compares the result with your committed hash; `bucket/` is untouched. `ok` proves the autoupdate url and hash path. `not-computed` means `autoupdate.url` is missing or the hash extraction found nothing (log path in the row); `differs` means your seeded hash is wrong or the artifact changed. Plain `checkver -f` proves nothing here: with the correct hash in place it rewrites the same value.

**3. Install test:**

```powershell
scoop install "$(pwd)/bucket/<appname>.json"
```

Use an **absolute path** -- a relative `bucket/<app>.json` is parsed as a bucket name by
Scoop (`WARN Bucket 'bucket' not added`).

Then run this checklist (do not trust `Creating shim for ...` alone):

```powershell
scoop prefix <appname>                         # actual install path / current junction
Get-Command <alias>, <appname> -ErrorAction SilentlyContinue | Select-Object Name, Source
Get-Content ~/scoop/shims/<alias>.shim         # must point at the installed file
<alias> --version                              # app really runs via PATH
Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu\Programs" -Recurse -Filter "*<Name>*"
Get-ChildItem ~/scoop/persist/<appname>        # persist dir created
```

If you tested with a local file path first, reinstall once with `scoop install <bucket>/<appname>` after the manifest is on the bucket remote so `install.json`/`scoop-install.json` records `"bucket"` (a local path leaves no bucket field, so `scoop update` never updates it).

If you edit `pre_install`/`installer`/`uninstaller` scripts of an **already installed** manifest, `scoop install` skips it (`WARN ... already installed`). Run `scoop uninstall <app>` then `scoop install <bucket>/<app>` to test the changed scripts, and verify that the uninstaller removed both the files and any registry entries it wrote.

Watch for `WARN Overwriting shim` (another app owns that command name). For `-np` packages,
also verify the stable install location and any Start menu, PATH, or file-association
registrations. Uninstall test packages when done unless the user wants them kept. If you
installed a scratch copy to test alias behavior, uninstall it too and remove any leftover
`*.shim.<app>` fragments from `~/scoop/shims`.

---

## Step 8 — Commit

Use `Add <appname>` for a new manifest and `<appname>: Update to version X.Y.Z` for an update. Stage only the manifest and any intentional skill or documentation changes.

---

## Pitfalls Reference

| Pitfall | Symptom | Fix |
|---|---|---|
| `$version` in static `url` | 404 on `scoop install` | Use literal version in `url`; `$version` only in `autoupdate` |
| Placeholder hashes with `checkhashes.ps1` | `-Update` on `""` errors on a null method call and changes nothing; unequal url/hash arrays print `URLS and hashes count mismatch` | Compute hashes manually with `Get-FileHash`; skip `checkhashes.ps1` for new manifests |
| `autoupdate.hash` with `mode: "download"` but no `autoupdate.url` | `checkver -u -f` exits 0 and writes `"hash": ""` | Add a version-less `autoupdate.url`; it may repeat the static `url` |
| `"hash": ""` in a committed manifest | Install only warns `No hash in manifest` and proceeds unverified (`download.ps1:730`); Excavator never fills it | Seed a real hash; Scoop only updates a non-empty top-level hash |
| `checkver -f` "passes" but hash was never computed | Same manifest hash rewritten, no download log | `tools/provehash.ps1 <app>` (zeros, not `""`: an empty hash takes the `architecture` branch and stays empty) |
| URL fragment in `Invoke-WebRequest` | File downloads as empty or errors | `tools/hashurl.ps1` strips it |
| Wrong named capture casing | `$match` variable resolves empty | Title case via .NET, so `(?<buildId>...)` → `$matchBuildid`, not `$matchBuildId`. Keep group names one lowercase word |
| Unnamed group before a named `version` | checkver reports that token (e.g. the build id) as the version | Group 1 wins; a `version`-named group is only a fallback when group 1 is empty. Keep the version as the only unnamed group, or name it `version` with no unnamed groups |
| `7z l` reports `Type = PE` on an SFX | You assume it is not extractable and drop the archive | The same listing includes the embedded 7z stream; `7z x` extracts it, so `#/dl.7z` works |
| Hashing a signed/rotating landing page | Hash changes on every request, installs fail | Hash the artifact, not the page: point `url` at the public CDN object (Pattern D) |
| `powershell` instead of `pwsh` | `Get-FileHash` not recognized (inherited `PSModulePath` puts PS7's Utility module first) | Always use `pwsh -NoProfile` |
| No `extract_dir` for zips with a root folder | App files scattered or not found | Check zip structure with `7z l <file>.zip`, or use the ranged central-directory probe in Step 2; add `extract_dir` matching the folder name |
| `.exe` in a `bin` alias (`["app.exe", "app.exe"]`) | Creates `app.exe.exe` in `~/scoop/shims`; `Get-Command app` fails, agents/tools can't call the app | Alias is the literal PATH command name, no extension: `["app.exe", "app"]`. `tools/lint.ps1` warns `bin-alias-ext` |
| Relative path in `scoop install bucket/app.json` | `WARN Bucket 'bucket' not added` / `Couldn't find manifest` | Use `scoop install "$(pwd)/bucket/app.json"` |
| Two manifests exposing the same generic `bin` name | `WARN Overwriting shim`; the older shim becomes `<name>.<app>`, last install/upgrade wins PATH | Let one canonical manifest own the generic name; give other branches suffixed aliases (`app-lts`) |
| Uninstall leaves `*.shim.<app>` / `*.exe.<app>` fragments | Stale shims still visible in `~/scoop/shims` after switching aliases or test installs | Remove the leftover fragments manually; `rm_shim` only renames the last collision |
| `Net.Webclient.DownloadData` to inspect a large artifact | Appears to hang (buffers hundreds of MB), hits timeouts | Read vendor `.sha256`/`.digest` or use an HTTP `Range` central-directory read (Step 2) |
| `checkver.regex` + `reverse: true` on a directory listing | `5.2.10` loses to `5.2.9` (lexicographic), or a new minor branch wins | Use a numeric `[version]` `checkver.script` bounded by `[version]$expected_ver` (Step 4) |
| Assuming `autoupdate.hash.url` with a multi-line checksum file grabs the first line | You add a custom `find` regex to fix a bug that doesn't exist | Scoop's `find_hash_in_textfile` falls back to matching `$basename`, so `"url": "$baseurl/file.sha256"` picks the right line; verify with `tools/provehash.ps1` before adding complexity |
| Unanchored `checkver.regex` on HTML `.../releases` page | Version detected as `3` or `11` (from another product's link on the page); autoupdate downloads 404 during `provehash` | Anchor with `/releases/tag/` (`/releases/tag/v([0-9]+\.[0-9]+)`) or the exact asset filename; `lint.ps1` warns `checkver-broad-regex` |
| `checkver.script` without matching `regex` | `couldn't retrieve content from the output of script` or wrong version | `checkver.ps1` replaces `$page` with script output, then still applies `regex` to it: return the version string from the script and set `regex` to `([0-9.]+)` (needed for lint group-1 check) |
| Font manifest hook string `.Replace($_.Extension, 'TrueType')` or quote-built suffix | Registry keys named `FiraSans-BoldTrueType`, fonts never removed on uninstall | Always `' (TrueType)'` / `' (OpenType)'` with leading space and parentheses; generate via `scripts/new-font-manifest.py`; `lint.ps1` checks `font-registry-suffix` and `script-syntax` |
| Relying on `extract_dir` to isolate font weights in a shared folder | Extra subfamilies (`Caption`/`Display`, `FiraMono`) or unwanted weights installed and registered | Use `extract_dir` for the base folder, then a `pre_install` allowlist/filter on `$dir` (`Get-ChildItem $dir -Filter '*.ttf' \| Where-Object ...`) |
| Vendor font zip contains `._*.ttf` / `__MACOSX` or both OTF and TTF | AppleDouble junk files moved or same family registered twice | `pre_install`: delete `._*`, pick one font format, `Move-Item` TTFs to `$dir` root, delete leftover directories |

---

## Quick Checklist (copy per manifest)

- [ ] Source probed with `curl` / `gh` / Exa; version, license, hashes come from upstream, not guesses
- [ ] Large ZIP layout checked via ranged central directory (or `7z l`), `extract_dir` set if there's a root folder; `autoupdate.extract_dir` uses `$version` when `extract_dir` contains the version
- [ ] Static `url` has literal version and real SHA256 (vendor checksum preferred); no `$version` / `$match*` in static `url`
- [ ] `bin` aliases are bare names without `.exe`; generic name ownership decided across related manifests
- [ ] `shortcuts` and `persist` set where appropriate (GUI apps: `persist: "portable"`)
- [ ] `checkver` uses numeric version ordering when patch numbers can reach 2 digits, and stays within its branch
- [ ] `autoupdate.url` + `autoupdate.hash` reproduce the static `url` and hashes (`provehash.ps1` = `ok`)
- [ ] Offline checks clean: `lint.ps1`, `checkautoupdate.ps1`, `audit.ps1 <app> -Offline`
- [ ] Online checks clean: `bin/checkver.ps1`, `tools/checksources.ps1`, `tools/provehash.ps1`
- [ ] Installed (`maoyeedy_scoop/<app>` once pushed so `bucket` is recorded in `install.json`); `Get-Command <alias>` and `<alias> --version` work; Start menu, PATH, and persist verified
- [ ] Fonts / script-only manifests: uninstall -> install round trip leaves expected font files and ` (TrueType)`/` (OpenType)` HKCU keys, and uninstall removes both
- [ ] CRLF line endings and `bin/formatjson.ps1 <app>` applied

---

## Reference

**Full schema:** `docs/scoop-manifest-reference.md` — covers all fields, all `checkver` strategies, all hash modes, all variables, and advanced patterns.

**Fonts:** `docs/fonts.md` — per-user font registration, family vs optical-size names, variable fonts, branch tag checkver, vendor zips without versions, commit-pinned URLs, and the bundled `scripts/new-font-manifest.py` generator. General URL/autoupdate traps are in `docs/scoop-manifest-reference.md` (section 7).

**Font manifest examples by pattern:**

- Pattern G (per-user font zip): `bucket/otf-NotoSansMonoCJKsc.json`
- Per-branch release tag checkver: `bucket/otf-MochiMonoNF.json`, `bucket/otf-MochiMonoLigature.json`
- Vendor unversioned zip (no checkver, `##` reason): `bucket/HarmonyOS-Sans-SC.json`, `bucket/MiSans.json`, `bucket/OPPO-Sans.json`
- GitHub release font zip with subset `pre_install`: `bucket/Source-Serif-4.json`, `bucket/Fira-Sans.json`
- Commit-pinned Google Fonts / raw TTF URLs: `bucket/Newsreader.json`, `bucket/Atkinson-Hyperlegible-Next.json`

**Example manifests by pattern:**

- Pattern A (GitHub): `bucket/fetch.json`, `bucket/toasty.json`, `bucket/spicetify.json`, `bucket/chill.json`
- Pattern B (CDN): `bucket/feishu.json`, `bucket/uu.json`, `bucket/leigod.json`, `bucket/baidu-netdisk.json`
- Pattern C (Mirror): `bucket/blender-aliyun.json`
- Pattern E (Release-service channel): `bucket/darkline.json`
- Pattern F (Non-portable setup): non-self-updating setup installers only (see the Pattern F notes above)
