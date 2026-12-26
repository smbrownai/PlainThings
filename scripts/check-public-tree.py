#!/usr/bin/env python3
"""Inspect staged blobs or a commit; never print matched credential values."""
import argparse
import io
from pathlib import Path, PurePosixPath
import re
import struct
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PATTERNS = {
    'private key': re.compile(rb'-----BEGIN [A-Z ]*PRIVATE KEY-----'),
    'provider API key': re.compile(rb'\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}\b'),
    'GitHub token': re.compile(rb'\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b'),
    'AWS access ID': re.compile(rb'\bAKIA[A-Z0-9]{16}\b'),
    'signed token literal': re.compile(rb'\beyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}'),
    'literal signing team': re.compile(rb'(?m)(?:DEVELOPMENT_TEAM\s*[=:]\s*[\"\x27]?|team\s*=\s*[\"\x27]|<key>teamID</key>\s*<string>)([A-Z0-9]{10})(?:[\"\x27;\s]|</string>)'),
    'personal Keychain group': re.compile(rb'\b[A-Z0-9]{10}\.com\.[A-Za-z0-9_.-]+'),
    'literal signing setting': re.compile(rb'''\b(?:NOTARY_PROFILE|DEVELOPER_ID|DEVELOPER_PROFILE)\s*=\s*["']([^"'$]{3,})["']'''),
}
BLOCKED_SUFFIXES = {'.zip', '.ipa', '.app', '.p12', '.pfx', '.p8', '.pem', '.key', '.cer',
                    '.crt', '.csr', '.mobileprovision', '.provisionprofile', '.log', '.pyc',
                    '.tar', '.tgz', '.gz', '.xz', '.bz2', '.7z', '.dmg', '.pkg', '.sqlite', '.db'}
BLOCKED_PARTS = {'.build', '.swiftpm', 'dist', 'Builds', 'DerivedData', 'xcuserdata',
                 '__pycache__', 'secrets', 'credentials', '.ssh', '.aws', 'publication', 'github-publication'}

def git(root, *args):
    return subprocess.check_output(['git', '-C', str(root), *args])

def blocked_path(name):
    path = PurePosixPath(name)
    return (path.is_absolute() or '..' in path.parts
            or any(p in BLOCKED_PARTS or p.endswith(('.app', '.xcarchive', '.dSYM', '.xcresult', '.xcuserdatad')) for p in path.parts)
            or path.suffix.lower() in BLOCKED_SUFFIXES or path.name in ('.DS_Store', '.netrc', '.git-credentials')
            or name in {'iPad/Development.plist','scripts/github-update.py','scripts/test_github_update.py',
                        'scripts/list-notary-profiles.swift','docs/DECISIONS.md','docs/MANUAL_VERIFICATION.md',
                        'PUBLICATION_REVIEW.md','PUBLIC_SOURCE_MANIFEST.json','PUBLISHED.json'}
            or name.startswith(('docs/CLEANUP_', 'docs/VALIDATION', 'docs/BETA_', 'docs/SPECIFICATION_AUDIT'))
            or path.name.startswith('.env') and path.name != '.env.example')

def png_metadata_safe(data):
    if not data.startswith(b'\x89PNG\r\n\x1a\n'): return False
    pos = 8
    try:
        while pos < len(data):
            size = struct.unpack('>I', data[pos:pos+4])[0]
            kind = data[pos+4:pos+8]
            body = data[pos+8:pos+8+size]
            if len(body) != size: return False
            if kind in (b'tEXt', b'zTXt', b'iTXt'): return False
            if kind == b'eXIf':
                endian = '<' if body[:2] == b'II' else '>'
                seen = set()
                def ifd(offset):
                    if offset in seen: return False
                    seen.add(offset)
                    count = struct.unpack(endian+'H', body[offset:offset+2])[0]
                    if count > 32: return False
                    for i in range(count):
                        row = body[offset+2+12*i:offset+14+12*i]
                        tag, typ, length, value = struct.unpack(endian+'HHII', row)
                        if tag == 0x8769:
                            if not ifd(value): return False
                        elif tag not in (0x0112, 0xa001, 0xa002, 0xa003): return False
                    return True
                if not ifd(struct.unpack(endian+'I', body[4:8])[0]): return False
            pos += size + 12
        return pos == len(data)
    except (struct.error, IndexError): return False

def scan_data(label, data, failures, private_markers=()):
    homes = [('/'+'Users'+'/').encode(), ('/'+'home'+'/').encode(), ('C:'+'\\Users'+'\\').encode()]
    if any(x in data for x in homes): failures.append((label, 'absolute personal home path'))
    if any(x and x in data for x in private_markers): failures.append((label, 'private workspace marker'))
    for reason, pattern in PATTERNS.items():
        if pattern.search(data): failures.append((label, reason))

def inspect_files(files, private_markers=()):
    """files contains (relative path, Git mode, bytes) tuples."""
    failures = []
    for name, mode, data in files:
        name_failures=[]
        scan_data('@file-name',name.encode(),name_failures,private_markers)
        if name_failures:
            failures.extend(name_failures)
            continue
        if mode not in ('100644', '100755'):
            failures.append((name, 'symlink, submodule or unsupported Git mode'))
            continue
        if blocked_path(name): failures.append((name, 'private configuration or generated artifact'))
        scan_data(name, data, failures, private_markers)
        if name.lower().endswith('.png') and not png_metadata_safe(data):
            failures.append((name, 'unreviewed or malformed image metadata'))
        if name.endswith('.docx'):
            if not name.startswith('Tests/Fixtures/WordImport/'):
                failures.append((name, 'unexpected document outside synthetic fixtures'))
            try:
                with zipfile.ZipFile(io.BytesIO(data)) as archive:
                    members = archive.infolist()
                    if len(members) > 100 or sum(m.file_size for m in members) > 4_000_000:
                        failures.append((name, 'oversized document fixture'))
                        continue
                    for member in members:
                        if member.filename.startswith('docProps/'):
                            failures.append((name, 'document author metadata'))
                        scan_data(name+':'+member.filename, archive.read(member), failures, private_markers)
            except (zipfile.BadZipFile, RuntimeError):
                if PurePosixPath(name).name != 'malformed.docx': failures.append((name, 'unreadable fixture'))
    return failures

def tree_files(root, commit=None):
    result = []
    if commit:
        commit = git(root, 'rev-parse', '--verify', commit+'^{commit}').decode().strip()
        rows = git(root, 'ls-tree', '-rz', commit).split(b'\0')
    else:
        rows = git(root, 'ls-files', '--stage', '-z').split(b'\0')
    for row in filter(None, rows):
        meta, raw = row.split(b'\t', 1)
        mode, kind, stage = meta.decode().split()
        if commit:
            oid = stage
            if kind != 'blob': result.append((raw.decode(), mode, b'')); continue
        else:
            oid = kind
            if stage != '0': raise ValueError('Unmerged index entries are not publishable.')
        result.append((raw.decode(), mode, git(root, 'cat-file', 'blob', oid)))
    return result

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--commit', help='Inspect this commit rather than the index.')
    args = parser.parse_args()
    files = tree_files(ROOT, args.commit)
    failures = inspect_files(files)
    if args.commit:
        message = git(ROOT, 'show', '-s', '--format=%B', args.commit)
        scan_data('@commit-message', message, failures)
    if not files: failures.append(('.', 'no files to inspect'))
    if not args.commit and subprocess.run(['git','-C',str(ROOT),'diff','--quiet'],check=False).returncode:
        failures.append(('.', 'unstaged changes; stage the exact publication tree before checking'))
    if failures:
        for name, reason in failures: print(f'FAIL {name}: {reason}')
        return 1
    print(f'PASS: checked {len(files)} files; no blocked artifacts, metadata or configured sensitive patterns found.')
    print('Pattern checks complement manual review and cannot recognize every possible secret format.')
    return 0

if __name__ == '__main__':
    sys.exit(main())
