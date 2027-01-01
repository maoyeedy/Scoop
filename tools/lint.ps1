<#
.SYNOPSIS
    Offline check of manifests against the schema and this bucket's known pitfalls.
.DESCRIPTION
    No network. Each rule is a Key Rule in CLAUDE.md. Exits 1 when any error is found;
    warnings alone exit 0.
.PARAMETER RepoStyle
    Check the formatting of every file in the repo instead of the manifests.
.PARAMETER Fix
    RepoStyle, and rewrite the line endings it reports. It still exits 1 then: stage those files again.
.EXAMPLE
    .\tools\lint.ps1
    .\tools\lint.ps1 uu
#>
#Requires -Version 7
param(
    [String] $App = '*',
    [String] $Dir,
    [Switch] $RepoStyle,
    [Switch] $Fix
)

if ($RepoStyle -or $Fix) {
    # Replaces the style checks from the retired upstream Pester suite (Scoop-00File.Tests.ps1):
    # no stray CR, LF for .sh and .githooks, no BOM, trailing newline, no trailing whitespace, no leading tabs.
    # Plain LF or CRLF on disk is not checked: .gitattributes makes git store LF and check out CRLF.
    $root = Split-Path -Parent $PSScriptRoot
    $issues = @()
    $tracked = @(git -C $root ls-files --cached --others --exclude-standard)
    $files = foreach ($relPath in $tracked) {
        $full = Join-Path $root $relPath
        if ((Test-Path -LiteralPath $full -PathType Leaf) -and [System.IO.Path]::GetExtension($relPath) -notin '.exe', '.zip', '.dll', '.png', '.jpg') {
            Get-Item -LiteralPath $full
        }
    }
    foreach ($file in $files) {
        $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
        if ($bytes.Length -eq 0) { continue }
        $text = [System.IO.File]::ReadAllText($file.FullName)
        $rel = $file.FullName.Substring($root.Length + 1)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $issues += [PSCustomObject]@{ File = $rel; Rule = 'bom'; Detail = 'UTF-8 BOM is not allowed' }
        }
        if (-not $text.EndsWith("`n")) {
            $issues += [PSCustomObject]@{ File = $rel; Rule = 'eof-newline'; Detail = 'file does not end with a newline' }
        }
        $lfOnly = $rel -match '\.sh$' -or $rel -like '.githooks\*'
        $endings = if ($lfOnly -and $text -match '\r') {
            [PSCustomObject]@{ File = $rel; Rule = 'lf-only'; Detail = 'shell hook / .sh must stay LF so bash can execute it on Windows' }
        } elseif ($text -match '\r(?!\n)') {
            [PSCustomObject]@{ File = $rel; Rule = 'stray-cr'; Detail = 'CR without LF (such as CR CR LF), which git stores as is' }
        }
        if ($endings) {
            if ($Fix) {
                # Latin1 maps every byte to one character and back, so only line endings change.
                $latin1 = [System.Text.Encoding]::Latin1
                $eol = if ($lfOnly) { "`n" } else { "`r`n" }
                [System.IO.File]::WriteAllBytes($file.FullName, $latin1.GetBytes(($latin1.GetString($bytes) -replace '\r+\n|\r|\n', $eol)))
            }
            $endings.Detail += if ($Fix) { '; fixed on disk, stage it again' } else { '; run tools/lint.ps1 -Fix' }
            $issues += $endings
        }
        $lineNo = 0
        foreach ($line in $text.Split("`n")) {
            $line = $line.TrimEnd([char]13)
            $lineNo++
            if ($line -match '\s+$' -and $line -ne '') {
                $issues += [PSCustomObject]@{ File = $rel; Rule = 'trailing-space'; Detail = "line $lineNo has trailing whitespace" }
            }
            if ($file.Name -notmatch 'makefile' -and $line -match '^\s*\t') {
                $issues += [PSCustomObject]@{ File = $rel; Rule = 'leading-tab'; Detail = "line $lineNo starts with a tab" }
            }
        }
        if ($file.Extension -eq '.ps1') {
            $tokens = $null; $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors.Count) {
                $issues += [PSCustomObject]@{ File = $rel; Rule = 'ps-syntax'; Detail = $parseErrors[0].Message }
            }
        }
    }
    $issues
    Write-Host "repo-style: $($files.Count) files, $(@($issues).Count) issues"
    exit [int][bool]@($issues).Count
}

. "$PSScriptRoot\common.ps1"
if (!$Dir) { $Dir = $BucketDir }

Add-Type -Path "$env:SCOOP_HOME\supporting\validator\bin\Scoop.Validator.dll"
$validator = New-Object Scoop.Validator("$env:SCOOP_HOME/schema.json", $true)

$userShellFields = 'pre_install', 'post_install', 'pre_uninstall', 'post_uninstall'
$ps7Syntax = '\?\?|&&|\|\||-Parallel\b|\?\.|[\w\)\]]\s+\?\s'
$downloadCall = 'Invoke-WebRequest|Invoke-RestMethod|DownloadFile|Start-BitsTransfer|\bcurl\b|\bwget\b|\biwr\b|\birm\b'

# Lines of script that run in the user's shell, top level and per architecture.
function Get-UserShellScript($Json) {
    foreach ($node in @($Json) + @($Json.architecture.PSObject.Properties.Value)) {
        if (!$node) { continue }
        foreach ($field in $userShellFields) { $node.$field }
        $node.installer.script
        $node.uninstaller.script
    }
}

$results = foreach ($m in Get-BucketManifest $App $Dir) {
    $json = $m.Json
    $issue = { param($level, $rule, $detail) [PSCustomObject]@{ App = $m.Name; Level = $level; Rule = $rule; Detail = $detail } }
    if (!$json) { & $issue error invalid-json 'does not parse as JSON'; continue }

    if (!$validator.Validate($m.File)) {
        # The validator nests anyOf branches; the last message is the most specific one.
        $text = $validator.Errors -join "`n"
        $last = [Regex]::Matches($text, 'Error: ([^\r\n]+)') | Select-Object -Last 1
        & $issue error schema "$($last.Groups[1].Value) (line $([Regex]::Match($text, '\.json:(\d+):').Groups[1].Value))"
    }

    foreach ($bin in @($json.bin) + @($json.autoupdate.bin) + @($json.architecture.PSObject.Properties.Value | ForEach-Object { $_.bin })) {
        if ($bin -is [Array] -and $bin.Count -ge 2 -and $bin[1] -match '\.(exe|com|bat|cmd|ps1)$') {
            & $issue warn bin-alias-ext "bin alias '$($bin[1])' has an extension: Scoop creates $<name>.exe, which PATH won't resolve; use '$($bin[1] -replace '\.[^.]+$', '')'"
        }
    }

    foreach ($slot in Get-UrlSlot $json) {
        $where = if ($slot.Arch) { "architecture.$($slot.Arch)" } else { 'top level' }
        if ($slot.Hash.Count -lt $slot.Url.Count -or @($slot.Hash | Where-Object { !$_ }).Count) {
            & $issue error hash-missing "$where`: a url has no hash; install proceeds unverified and Excavator never fills it"
        }
        if ($slot.Url -match '\$(version|match)') {
            & $issue error static-var "$where`: `$version/`$match in a static url is never substituted"
        }
        if ($json.autoupdate -and !$slot.AutoUrl.Count) {
            & $issue error autoupdate-url-missing "$where`: autoupdate has no url; url stays stale and a download hash is written as `"`""
        }
    }

    if (!$json.checkver) {
        if (!$json.'##') { & $issue error no-checkver 'no checkver and no "##" reason' }
    } else {
        if ($json.checkver -eq 'github' -and $json.homepage -notmatch '^https://github\.com/[^/]+/[^/]+/?$') {
            & $issue error github-homepage "checkver 'github' needs homepage https://github.com/owner/repo, got $($json.homepage)"
        }
        if ($json.checkver.script -and !$json.checkver.url -and !$json.checkver.github) {
            & $issue warn script-no-url 'checkver.script without checkver.url or checkver.github: the script only runs if the homepage downloads'
        }
        if ($json.checkver.url -match '^https://api\.github\.com/') {
            & $issue warn checkver-github-api-url "checkver.url '$($json.checkver.url)' goes to api.github.com without auth (60 req/hr); use checkver.github instead (attaches GitHub token)"
        }
        if ($json.autoupdate) {
            $hashConfigs = @()
            if ($json.autoupdate.hash) { $hashConfigs += $json.autoupdate.hash }
            foreach ($archNode in @($json.autoupdate.architecture.PSObject.Properties.Value)) {
                if ($archNode.hash) { $hashConfigs += $archNode.hash }
            }
            foreach ($hc in $hashConfigs) {
                $isJsonMode = ($hc.mode -eq 'json') -or $hc.jp -or $hc.jsonpath
                if (!$isJsonMode -and $hc.url -match '^https://api\.github\.com/') {
                    & $issue warn hash-github-api-unauth "autoupdate.hash.url '$($hc.url)' in non-json mode fetches api.github.com without auth; use mode 'json' with jp or a github.com URL"
                }
            }
        }
        $regex = if ($json.checkver.re) { $json.checkver.re } elseif ($json.checkver.regex) { $json.checkver.regex }
        if ($regex) {
            $cvUrl = $json.checkver.url
            if (!$json.checkver.jp -and !$json.checkver.jsonpath -and !$json.checkver.script -and !$json.checkver.replace -and
                $cvUrl -match '^https?://github\.com/[^/]+/[^/]+/releases/?$' -and $regex -notmatch 'tag/' -and
                $regex -notmatch '\.(zip|exe|msi|7z|tar|ttf|otf|ttc|dmg|deb|rpm|pkg)') {
                & $issue warn checkver-broad-regex "regex '$regex' on an HTML releases listing has no tag/ or filename anchor; it can match unrelated releases on the same page (anchor with /releases/tag/ or filename)"
            }
            $names = [Regex]::new($regex).GetGroupNames() | Where-Object { $_ -ne '0' }
            $unnamed = @($names | Where-Object { $_ -match '^\d+$' })
            $named = @($names | Where-Object { $_ -notmatch '^\d+$' })
            if (!$json.checkver.replace) {
                if (!$unnamed.Count -and $named -notcontains 'version') {
                    & $issue error regex-version 'no unnamed group and no (?<version>...): checkver finds no version'
                } elseif ($unnamed.Count -gt 1) {
                    & $issue warn regex-version "$($unnamed.Count) unnamed groups: only group 1 becomes the version"
                }
            }
            $named | Where-Object { $_ -cnotmatch '^[a-z]+$' } | ForEach-Object {
                & $issue warn group-name "(?<$_>) becomes `$match$((Get-Culture).TextInfo.ToTitleCase($_)); use one lowercase word"
            }
            if ($json.autoupdate) {
                $defined = @('Head', 'Tail') + ($names | ForEach-Object { (Get-Culture).TextInfo.ToTitleCase($_) })
                $used = [Regex]::Matches(($json.autoupdate | ConvertTo-Json -Depth 10 -Compress), '\$match(\w+)') | ForEach-Object { $_.Groups[1].Value }
                $used | Select-Object -Unique | Where-Object { $defined -cnotcontains $_ } | ForEach-Object {
                    & $issue error match-undefined "autoupdate uses `$match$_, which checkver.regex does not define"
                }
            }
        }
    }

    foreach ($line in Get-UserShellScript $json) {
        if ($line -match $ps7Syntax) {
            & $issue error ps7-syntax "runs in the user's shell (maybe 5.1): $($line.Trim())"
        }
        if ($line -match $downloadCall) {
            & $issue warn unhashed-download "downloads outside url, so hash does not cover it: $($line.Trim())"
        }
        if ($line -match '\.Replace\(\$_\.(?:Extension)\s*,\s*''([^'']+)''\s*\)' -and $Matches[1] -notmatch '^ \((TrueType|OpenType)\)$') {
            & $issue error font-registry-suffix "registry name replacement '$($Matches[1])' needs a leading space and parentheses, e.g. ' (TrueType)' or ' (OpenType)'"
        }
    }
    foreach ($node in @($json) + @($json.architecture.PSObject.Properties.Value)) {
        if (!$node) { continue }
        foreach ($field in $userShellFields) {
            $scriptText = @($node.$field) -join "`r`n"
            if (!$scriptText) { continue }
            $tokens = $null; $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors.Count) {
                & $issue error script-syntax "PowerShell parse error in $field script: $($parseErrors[0].Message)"
            }
        }
        foreach ($field in 'installer', 'uninstaller') {
            $scriptText = @($node.$field.script) -join "`r`n"
            if (!$scriptText) { continue }
            $tokens = $null; $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors.Count) {
                & $issue error script-syntax "PowerShell parse error in $field.script: $($parseErrors[0].Message)"
            }
        }
    }
}

$results
Write-Host "lint: $(@(Get-BucketManifest $App $Dir).Count) manifests, $(@($results).Count) issues"
exit [int][bool]($results | Where-Object Level -EQ error)
