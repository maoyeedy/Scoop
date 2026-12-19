# CLAUDE.md

A [Scoop](https://scoop.sh/) bucket - JSON app manifests for Windows.

**Context7 library ID: `/scoopinstaller/scoop`** - use it for Scoop schema or scripting API questions not covered here.

## Key Rules

- `bin/` is a BucketTemplate copy; never add or edit files there. Put bucket helpers in `tools/`.
- `deprecated/` is historical reference only; do not install its manifests.
- Keep CRLF line endings (`.gitattributes`).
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

## Verification

Run the narrow checks for the changed manifest:

```powershell
pwsh -NoProfile -File tools/lint.ps1 <app>
pwsh -NoProfile -File tools/checkautoupdate.ps1 <app>
pwsh -NoProfile -File bin/checkver.ps1 <app>
pwsh -NoProfile -File tools/provehash.ps1 <app>
```

Run `pwsh -NoProfile -File bin/test.ps1` for the full Pester suite when BuildHelpers and Pester are available.

## Manifest Patterns

See `docs/scoop-manifest-reference.md` for the full schema. Use `/scoop-add` for the manifest workflow.

- GitHub release: `fetch.json`, `toasty.json`, `spicetify.json`; `spicetify.json` uses the object form for `checkver`.
- CDN + named captures: `feishu.json`, `uu.json`, `leigod.json`; `$matchXxx` replays non-version tokens.
- Release-service channel JSON: `darkline.json`, `darkline-cli.json`; use JSONPath version and hash with stable redirect URLs.
- Non-portable setup: `darkline-np.json`; use a stable per-user install root and let setup register shortcut, PATH, and PDF Open with.
- Mirror/derived URL: `blender-aliyun.json`; version from official source, download from mirror.
