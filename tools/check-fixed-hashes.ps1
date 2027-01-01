<#
.SYNOPSIS
    Check committed hashes of manifests that Excavator does not auto-update.
.DESCRIPTION
    Excavator (checkver -Update) only recomputes hashes when autoupdate finds a new version, and skips
    manifests with no autoupdate block altogether. This checks the committed `hash` against the bytes
    currently served by `url` for manifests without autoupdate (or with -All for every manifest).
    Downloads via url only (never runs pre_install/installer scripts). Network/HTTP failures are reported
    as Status 'DownloadFailed' (warning, does not exit 1) so transient CDN outages are not reported as
    tampering; only a completed download with a differing SHA256 is Status 'Mismatch' (exits 1).
.EXAMPLE
    pwsh -NoProfile -File tools/check-fixed-hashes.ps1
    pwsh -NoProfile -File tools/check-fixed-hashes.ps1 -App MiSans,otf-SF-Mono
#>
#Requires -Version 7
param(
    [String] $App,
    [Switch] $All,
    [Switch] $AsJson
)
. "$PSScriptRoot\common.ps1"
. "$env:SCOOP_HOME\lib\download.ps1"

$manifests = @(Get-BucketManifest)
if ($App) {
    $names = @($App -split '\s*,\s*' | Where-Object { $_ })
    $matched = foreach ($name in $names) { $manifests | Where-Object Name -Like $name }
    $manifests = @($matched | Sort-Object Name -Unique)
} elseif (!$All) {
    $manifests = @($manifests | Where-Object { !$_.Json.autoupdate })
}

$work = Join-Path ([IO.Path]::GetTempPath()) "fixed-hash-check-$(Get-Random)"
New-Item -ItemType Directory -Path $work -Force | Out-Null
try {
    $results = foreach ($m in $manifests) {
        $urls = @($m.Json.url)
        $hashes = @($m.Json.hash)
        if (!$urls.Count -and $m.Json.architecture.'64bit') {
            $urls = @($m.Json.architecture.'64bit'.url)
            $hashes = @($m.Json.architecture.'64bit'.hash)
        }
        if (!$urls.Count) { continue }
        for ($i = 0; $i -lt $urls.Count; $i++) {
            $cleanUrl = $urls[$i] -replace '#.*$', ''
            $file = Join-Path $work ("{0}-{1}" -f $i, [IO.Path]::GetFileName($cleanUrl))
            try {
                Invoke-WebRequest -Uri $cleanUrl -OutFile $file -UserAgent (Get-UserAgent) -TimeoutSec 120 -ErrorAction Stop
                $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLower()
                $expected = ([string]$hashes[$i]).ToLower() -replace '^sha256:', ''
                [PSCustomObject]@{
                    App      = $m.Name
                    Status   = if ($actual -eq $expected) { 'OK' } else { 'Mismatch' }
                    Url      = $cleanUrl
                    Expected = $expected
                    Actual   = $actual
                }
            } catch {
                # Network/HTTP timeouts and CDN failures are warnings; script/config bugs (e.g. missing
                # Get-UserAgent because Scoop core failed to load) must fail loudly rather than pass.
                $inner = $_.Exception
                while ($inner.InnerException) { $inner = $inner.InnerException }
                $isNetwork = ($inner -is [System.Net.WebException]) -or ($inner -is [System.Net.Http.HttpRequestException]) -or ($inner -is [System.Net.Sockets.SocketException]) -or ($_.Exception -is [System.Net.WebException])
                if (-not $isNetwork) {
                    throw ("check-fixed-hashes internal error for {0} ({1}): {2}" -f $m.Name, $cleanUrl, $_.Exception.Message)
                }
                [PSCustomObject]@{
                    App      = $m.Name
                    Status   = 'DownloadFailed'
                    Url      = $cleanUrl
                    Expected = [string]$hashes[$i]
                    Actual   = $_.Exception.Message
                }
            } finally {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
    }
    $mismatches = @($results | Where-Object Status -EQ 'Mismatch')
    $failures = @($results | Where-Object Status -EQ 'DownloadFailed')
    if ($AsJson) {
        ConvertTo-Json -InputObject @($results) -Depth 5 -Compress
    } else {
        foreach ($r in $results) {
            Write-Host ("{0,-28} {1}" -f $r.App, $r.Status)
        }
        Write-Host "check-fixed-hashes: $($manifests.Count) manifests checked, $($mismatches.Count) mismatches, $($failures.Count) download failures"
        if ($mismatches) {
            Write-Host "Mismatched files:"
            $mismatches | ForEach-Object { Write-Host "  $($_.App): $($_.Url)`n    expected $($_.Expected)`n    actual   $($_.Actual)" }
        }
    }
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
exit [int][bool]($results | Where-Object Status -EQ 'Mismatch')
