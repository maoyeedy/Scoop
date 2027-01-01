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

    Passes a GitHub token to checkver when available (SCOOP_GH_TOKEN / GH_TOKEN / GITHUB_TOKEN env
    vars, or local `gh auth token`) to avoid the 60 req/hr anonymous rate limit. Note that GitHub
    API URLs must use the current repository owner/name: HTTP 301 redirects to a renamed repo
    cause .NET WebClient to drop the Authorization header, resulting in anonymous 403s.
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

# Ensure GitHub API requests carry a token to avoid anonymous 60 req/hr 403s on full scans.
if (!$env:SCOOP_GH_TOKEN) {
    $tok = @($env:GH_TOKEN, $env:GITHUB_TOKEN) | Where-Object { $_ } | Select-Object -First 1
    if (!$tok -and (Get-Command gh -ErrorAction SilentlyContinue)) {
        $tok = ((& gh auth token 2>$null) -join '').Trim()
    }
    if ($tok) { $env:SCOOP_GH_TOKEN = $tok }
}

$work = Join-Path ([IO.Path]::GetTempPath()) "excavator-health-$(Get-Random)"
$bucketCopy = New-Item -ItemType Directory -Path "$work\bucket" -Force
$cacheDir = New-Item -ItemType Directory -Path "$work\cache" -Force
try {
    Copy-Item -Path (Join-Path $Dir '*.json') -Destination $bucketCopy.FullName -Force
    $manifests = @(Get-BucketManifest '*' $bucketCopy.FullName | Where-Object { $_.Name -like $App })
    $names = @($manifests.Name)

    $savedCache = $env:SCOOP_CACHE
    $env:SCOOP_CACHE = $cacheDir.FullName
    try {
        $raw = pwsh -NoProfile -File "$env:SCOOP_HOME\bin\checkver.ps1" -App $App -Dir $bucketCopy.FullName -Update -SkipUpdated 2>&1
    } finally {
        $env:SCOOP_CACHE = $savedCache
    }

    $namesRegex = ($names | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $appErrors = [ordered]@{}
    foreach ($item in $raw) {
        $line = ("$item" -replace '\e\[[\d;]*m', '').TrimEnd()
        if (!$line) { continue }

        # Explicit 'ERROR Could not update <name>, hash ...' carries the exact app name
        if ($line -match 'Could not update (\S+?), hash' -and ($names -contains $Matches[1])) {
            $n = $Matches[1]
            $appErrors[$n] = @($appErrors[$n] + $line)
            continue
        }

        # Lines prefixed '<app>: ...' (version-only matches like '<app>: 1.2.3' are NOT errors)
        if ($line -match "^($namesRegex):(?:\s+(.*))?$") {
            $n = $Matches[1]
            $rest = $Matches[2]
            if ($rest -and $rest -notmatch '^\d') {
                $appErrors[$n] = @($appErrors[$n] + $rest)
            }
        }
    }

    $failures = foreach ($key in $appErrors.Keys) {
        $uniq = @($appErrors[$key] | Select-Object -Unique | Select-Object -First 6)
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
