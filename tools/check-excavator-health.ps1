<#
.SYNOPSIS
    Run Scoop checkver -Update -SkipUpdated against a temporary copy of the bucket to surface
    errors that Excavator / checkver report on stdout without exiting non-zero.
.DESCRIPTION
    Excavator's auto-pr.ps1 runs checkver without -ThrowError, so hash-download failures or
    checkver mismatches only appear in the log as 'ERROR ...', '<app>: couldn't match ...' or
    '<app>: ... is not valid' lines while the workflow finishes green. This script replays the
    same checks in an isolated temp bucket and temp SCOOP_CACHE (never touching real manifests
    or cache) and reports structured per-app failures. Exits 1 when failures exist, 0 when clean,
    2 when the check itself could not run.
.EXAMPLE
    .\tools\check-excavator-health.ps1 -App blender-aliyun
    .\tools\check-excavator-health.ps1 -AsJson
#>
#Requires -Version 7
param(
    [String] $App = '*',
    [String] $Dir,
    [Switch] $AsJson
)
. "$PSScriptRoot\common.ps1"
if (!$Dir) { $Dir = $BucketDir }

$work = Join-Path ([IO.Path]::GetTempPath()) "excavator-health-$(Get-Random)"
$bucketCopy = New-Item -ItemType Directory -Path "$work\bucket" -Force
$cacheDir = New-Item -ItemType Directory -Path "$work\cache" -Force
try {
    Copy-Item -Path (Join-Path $Dir '*.json') -Destination $bucketCopy.FullName -Force
    $names = @(Get-ChildItem $bucketCopy.FullName -Filter '*.json' | ForEach-Object { $_.BaseName })
    # Longest-first so 'foo' does not shadow prefix-matching inside lines (anchored with ': ' anyway)
    $namesRegex = ($names | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|'

    $savedCache = $env:SCOOP_CACHE
    $env:SCOOP_CACHE = $cacheDir.FullName
    try {
        $raw = pwsh -NoProfile -File "$env:SCOOP_HOME\bin\checkver.ps1" -App $App -Dir $bucketCopy.FullName -Update -SkipUpdated 2>&1
    } finally {
        $env:SCOOP_CACHE = $savedCache
    }

    $errorLines = [ordered]@{}
    $current = $null
    $errorPattern = '^(ERROR\s|.*URL https?://\S+ is not valid|couldn''t (match|find|retrieve)|Could not find hash in|Could not update \S+, hash|Invalid URL|invalid version )'

    foreach ($item in $raw) {
        $line = ("$item" -replace '\e\[[\d;]*m', '').TrimEnd()
        if (!$line) { continue }
        if ($line -match "^($namesRegex):(?:\s+(.*))?$") {
            $current = $Matches[1]
            $rest = $Matches[2]
            if ($rest -and $rest -match $errorPattern) {
                $errorLines[$current] = @($errorLines[$current] + $rest)
            }
            continue
        }
        # Indented continuation lines ('URL ... is not valid', hash failure detail) belong to last app
        if ($line -match $errorPattern) {
            if ($line -match 'Could not update (\S+?), hash' -and ($names -contains $Matches[1])) {
                $current = $Matches[1]
            }
            if ($current) { $errorLines[$current] = @($errorLines[$current] + $line) }
        } elseif ($current -and $errorLines[$current]) {
            # Keep detail lines (e.g. 404 URL line after 'The remote server returned ...' inside a hash error)
            if ($line -match '^(URL https?://|Downloading |The remote server returned)' -and $errorLines[$current][-1] -notmatch 'is not valid$') {
                $errorLines[$current] = @($errorLines[$current] + $line)
            }
        }
    }

    $failures = foreach ($key in $errorLines.Keys) {
        # De-duplicate while keeping order, cap to 6 lines per app for readability
        $uniq = @($errorLines[$key] | Select-Object -Unique | Select-Object -First 6)
        [PSCustomObject]@{ App = $key; Error = ($uniq -join ' | ') }
    }
    if ($AsJson) {
        ConvertTo-Json -InputObject @($failures) -Compress -Depth 4
    } else {
        foreach ($f in $failures) { Write-Host "$($f.App): $($f.Error)" -ForegroundColor Red }
        Write-Host "check-excavator-health: $(@($names.Count)) checked, $(@($failures).Count) failed"
    }
    exit [int]([bool]@($failures).Count)
} catch {
    Write-Error "check-excavator-health failed to run: $_"
    exit 2
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
