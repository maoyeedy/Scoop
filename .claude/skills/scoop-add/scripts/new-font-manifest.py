#!/usr/bin/env python3
"""Generate a per-user font Scoop manifest with tested PowerShell templates.

Usage (one of):
  python new-font-manifest.py --name otf-Example --version 1.2.3 --url https://.../font.zip --hash <sha256> --zip-ext otf
  python new-font-manifest.py --spec spec.json --out-dir C:/path/to/bucket

Spec JSON fields:
  name        manifest basename (required)
  version     version string (required)
  description, homepage, license (string or {identifier, url})
  url         string or list of strings (static URLs, literal version)
  hash        string or list of strings (optional if auto_hash is true)
  auto_hash   true -> download each url (stripping #/fragment) and compute SHA256
  pre_install list of extra PS 5.1 script lines (e.g. move/filter files into $dir root)
  ext_filter  '*.ttf' (default) or '*.otf' or '*.ttc' (files to register)
  recurse     bool (default false: search $dir only after pre_install flattens; set true if fonts stay nested)
  extract_dir optional static extract_dir
  notes, "##" optional notes/reason strings
  checkver    object/string (optional; pair with autoupdate)
  autoupdate  object (optional)
  keep        list of exact filenames to keep from extracted TTF/OTF files (pre_install filter, overrides ext_filter matching for install/uninstall? No: filters via pre_install only)

After writing, run: pwsh -NoProfile -File bin/formatjson.ps1 <name>
and then the lint / checkver / provehash steps from CLAUDE.md.
"""
import argparse
import hashlib
import json
import os
import sys
import urllib.request


def build_scripts(ext_filter, recurse):
    rec = " -Recurse" if recurse else ""
    kind = "OpenType" if ext_filter in ("*.otf", "*.ttc") else "TrueType"
    # Keep these PowerShell strings verbatim: ' (TrueType)' with a leading space is required.
    install = [
        '$fontInstallDir = if ($global) { "$env:windir\\Fonts" } else { "$env:LOCALAPPDATA\\Microsoft\\Windows\\Fonts" }',
        'New-Item $fontInstallDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null',
        'if (-not $global) {',
        '    $acl = Get-Acl $fontInstallDir',
        "    foreach ($sid in @('S-1-15-2-1', 'S-1-15-2-2')) {",
        "        $acl.SetAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule([System.Security.Principal.SecurityIdentifier]::new($sid), 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))",
        '    }',
        '    Set-Acl -Path $fontInstallDir -AclObject $acl',
        '}',
        '$registryKey = "$(if ($global) { \'HKLM\' } else { \'HKCU\' }):\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"',
        f"Get-ChildItem $dir -Filter '{ext_filter}'{rec} | ForEach-Object {{",
        '    $value = if ($global) { $_.Name } else { "$fontInstallDir\\$($_.Name)" }',
        f"    New-ItemProperty -Path $registryKey -Name $_.Name.Replace($_.Extension, ' ({kind})') -Value $value -Force | Out-Null",
        '    Copy-Item -LiteralPath $_.FullName -Destination $fontInstallDir -Force',
        '}',
    ]
    uninstall = [
        '$fontInstallDir = if ($global) { "$env:windir\\Fonts" } else { "$env:LOCALAPPDATA\\Microsoft\\Windows\\Fonts" }',
        '$registryKey = "$(if ($global) { \'HKLM\' } else { \'HKCU\' }):\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"',
        f"Get-ChildItem $dir -Filter '{ext_filter}'{rec} | ForEach-Object {{",
        f"    Remove-ItemProperty -Path $registryKey -Name $_.Name.Replace($_.Extension, ' ({kind})') -Force -ErrorAction SilentlyContinue",
        '    Remove-Item "$fontInstallDir\\$($_.Name)" -Force -ErrorAction SilentlyContinue',
        '}',
    ]
    return install, uninstall


def compute_sha256(url):
    clean = url.split('#')[0]
    req = urllib.request.Request(clean, headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Scoop'})
    h = hashlib.sha256()
    with urllib.request.urlopen(req, timeout=120) as r:
        while True:
            chunk = r.read(1024 * 256)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def make_manifest(spec):
    name = spec['name']
    ext_filter = spec.get('ext_filter', '*.ttf')
    if not spec['url'].endswith(('.ttf', '.otf', '.ttc')) and isinstance(spec['url'], str):
        pass
    url = spec['url']
    first_url = url[0] if isinstance(url, list) else url
    # Default recurse=True only when pre_install already flattens or extract_dir points into a folder; explicit flag preferred.
    recurse = spec.get('recurse', False)
    install, uninstall = build_scripts(ext_filter, recurse)

    m = {
        'version': str(spec['version']),
        'description': spec['description'],
        'homepage': spec['homepage'],
        'license': spec.get('license', 'OFL-1.1'),
        'url': url,
    }
    if spec.get('##'):
        m['##'] = spec['##']
    hashes = spec.get('hash')
    if not hashes and spec.get('auto_hash'):
        urls_list = url if isinstance(url, list) else [url]
        hashes = [compute_sha256(u) for u in urls_list]
    if hashes is None:
        raise SystemExit(f"{name}: missing hash (pass hash or auto_hash=true; never commit empty hash)")
    if isinstance(url, str) and isinstance(hashes, list) and len(hashes) == 1:
        hashes = hashes[0]
    m['hash'] = hashes
    if spec.get('extract_dir'):
        m['extract_dir'] = spec['extract_dir']
    if spec.get('pre_install'):
        m['pre_install'] = spec['pre_install']
    m['installer'] = {'script': install}
    m['uninstaller'] = {'script': uninstall}
    if spec.get('notes'):
        m['notes'] = spec['notes']
    if spec.get('checkver'):
        m['checkver'] = spec['checkver']
    if spec.get('autoupdate'):
        m['autoupdate'] = spec['autoupdate']
    return name, m


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--spec', help='Path to spec JSON (single object or array of objects)')
    ap.add_argument('--out-dir', default='bucket', help='Manifest output directory (default: ./bucket)')
    ap.add_argument('--name')
    ap.add_argument('--version')
    ap.add_argument('--url', action='append')
    ap.add_argument('--hash', action='append')
    ap.add_argument('--zip-ext', default='ttf', choices=['ttf', 'otf', 'ttc'])
    ap.add_argument('--extract-dir')
    ap.add_argument('--recurse', action='store_true')
    ap.add_argument('--auto-hash', action='store_true')
    ap.add_argument('--description')
    ap.add_argument('--homepage')
    args = ap.parse_args()

    if args.spec:
        with open(args.spec, encoding='utf-8') as f:
            specs = json.load(f)
        if isinstance(specs, dict):
            specs = [specs]
    else:
        if not (args.name and args.version and args.url):
            ap.error('either --spec or --name + --version + --url is required')
        specs = [{
            'name': args.name,
            'version': args.version,
            'url': args.url[0] if len(args.url) == 1 else args.url,
            'hash': args.hash if args.hash and len(args.hash) > 1 else (args.hash[0] if args.hash else None),
            'auto_hash': args.auto_hash,
            'ext_filter': f"*.{args.zip_ext}",
            'extract_dir': args.extract_dir,
            'recurse': args.recurse,
            'description': args.description or args.name,
            'homepage': args.homepage or 'https://example.com',
        }]

    os.makedirs(args.out_dir, exist_ok=True)
    for s in specs:
        name, m = make_manifest(s)
        path = os.path.join(args.out_dir, name + '.json')
        with open(path, 'w', encoding='utf-8', newline='\r\n') as f:
            json.dump(m, f, indent=4, ensure_ascii=False)
            f.write('\n')
        print(f"wrote {path}; run: pwsh -NoProfile -File bin/formatjson.ps1 {name} && pwsh -NoProfile -File tools/lint.ps1 {name}")


if __name__ == '__main__':
    main()
