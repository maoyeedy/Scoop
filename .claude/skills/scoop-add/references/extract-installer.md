# Extracting green/portable files from a vendor installer

Read this when a vendor's `.exe` installer would write auto-start entries, background services, ad/updater components or registry junk, and you want to ship only the clean program files instead of running setup.

## Prefer extracting over `-np` wrapper scripts

- Do **not** wrap a polluting installer with `installer.script` that runs `setup.exe --silent` in a stable folder. Running setup still writes registry keys, services, scheduled tasks and auto-start entries outside `$dir`, and uninstall scripts rarely remove them cleanly. Instead extract the payload into `$dir` directly.
- Hash the **downloaded installer file itself** (`url`'s SHA256 via `tools/hashurl.ps1`), never a file after extraction.
- `hash` covers the installer file, so an auto-update changes `url` and `hash` together; keep download path tokens in named capture groups (`$matchBuild`, `$matchVer`) when version and CDN build number differ.

## How to inspect an `.exe` installer safely (offline, never run it)

1. Download once into a fresh temp dir (never launch the binary or `Start-Process` it).
2. Run `7z l <setup.exe>` to list contents. 7-Zip opens most NSIS, Inno Setup and self-extracting archives directly.
3. Look at where the main `.exe` and its runtime DLLs actually live:
   - Sometimes directly at root, or inside `$PLUGINSDIR` / `app-64.7z` / nested `.rdata` or `.7z` streams.
   - Extract a layer manually into temp (`7z x <setup.exe> -oout`) and repeat `7z l` on inner archives until you find the real app folder (e.g. a folder containing `<app>.exe` plus `resources\`, DLLs).

## Two working extraction patterns (from real manifests in this bucket)

### Pattern 1: Let Scoop auto-extract via URL fragment (`.7z` / `.zip`)

If one 7z pass exposes the app folder (plus installer leftovers like `$PLUGINSDIR`):

- Append `#/dl.7z` to `url` (and `autoupdate.url`). The `#/...` fragment coerces Scoop's local filename to `dl.7z`, which matches `Test-7zipRequirement` so Scoop extracts it with 7-Zip **automatically** before `installer.script` runs.
- Use `installer.script` only to delete installer leftovers: e.g. `Remove-Item "$dir\`$PLUGINSDIR" -Recurse -Force` (escape `` `$ `` in PowerShell string).
- Reference: `bucket/baidu-netdisk.json`.

### Pattern 2: Manual nested 7z extraction (`installer.script` with `Expand-7zipArchive`)

When the installer is an `.exe` that Scoop cannot auto-open and contains **two nested layers**:

- Use a `#/dl.exe` fragment so Scoop saves the installer as `dl.exe` without trying to run or auto-extract it.
- In `installer.script`, extract layer 1 then layer 2 with `Expand-7zipArchive` (built into Scoop, runs 7-Zip, deletes source file automatically), then remove any remaining outer stub:
  `Expand-7zipArchive "$dir\dl.exe" "$dir"`, `Expand-7zipArchive "$dir\.rdata" "$dir"`, `Remove-Item "$dir\dl.exe" -Force -ErrorAction SilentlyContinue`.
- Remove updater/uninstaller stubs in `post_install` if they would otherwise self-trigger (e.g. `Remove-Item "$dir\Uninstall.exe" -Force -ErrorAction SilentlyContinue` and the app's bundled updater path).
- Do **not** add `-Force` cleanup paths blindly -- verify the actual inner filename (`$dir\.rdata` vs `$dir\$PLUGINSDIR\...`) in a real install round-trip.
- Reference: `bucket/leigod.json`.

## Pitfalls specific to extraction manifests

- If the extracted folder has one top-level wrapper folder, either set `"extract_dir": "<that folder>"` (cleaner, Scoop handles nesting) or move its contents into `$dir` before defining `bin`/`shortcuts`.
- Check `7z l` output for bundled `unins*.exe` / `updater.exe` / service daemons: `shortcuts` and `bin` must point only to the real app and CLI, never to updater helpers.
- Run a full local round-trip before committing: install from a temp bucket, check `Get-ChildItem (scoop prefix <app>)` has the expected `.exe` and no `$PLUGINSDIR` or installer leftovers, launch `bin` with `--version` (or check GUI shortcut target), then `scoop uninstall <app>` and verify no files or services remain.
