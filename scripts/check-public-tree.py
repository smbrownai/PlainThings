#!/usr/bin/env python3
"""Check staged publication files without printing matched credential values."""
import io
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]

def git(*args):
    return subprocess.check_output(['git', '-C', str(ROOT), *args])

PATTERNS = {
    'private key': re.compile(rb'-----BEGIN [A-Z ]*PRIVATE KEY-----'),
    'provider API key': re.compile(rb'\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}\b'),
    'GitHub token': re.compile(rb'\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b'),
    'AWS access ID': re.compile(rb'\bAKIA[A-Z0-9]{16}\b'),
    'signed token literal': re.compile(rb'\beyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}'),
    'literal signing team': re.compile(rb'(?m)(?:team\s*=\s*[\"\x27]|<key>teamID</key>\s*<string>)([A-Z0-9]{10})(?:[\"\x27]|</string>)'),
}
BLOCKED_SUFFIXES = {'.zip', '.ipa', '.app', '.p12', '.pfx', '.p8', '.pem', '.key', '.cer',
                    '.csr', '.mobileprovision', '.provisionprofile', '.log', '.pyc', '.tar', '.tgz', '.gz'}
BLOCKED_PARTS = {'.build', '.swiftpm', 'dist', 'Builds', 'DerivedData', 'xcuserdata',
                 '__pycache__', 'secrets', 'credentials'}
failures = []

def scan(label, data):
    # Assemble this fragment so the scanner does not match its own source.
    if (('/' + 'Users' + '/').encode() in data):
        failures.append((label, 'absolute personal home path'))
    for name, pattern in PATTERNS.items():
        if pattern.search(data): failures.append((label, name))

entries = git('ls-files', '--stage', '-z').split(b'\0')
count = 0
for entry in entries:
    if not entry: continue
    meta, raw_name = entry.split(b'\t', 1)
    mode, oid, stage = meta.split()
    name = raw_name.decode('utf-8')
    path = PurePosixPath(name)
    count += 1
    if mode not in (b'100644', b'100755') or stage != b'0':
        failures.append((name, 'symlink, submodule or unresolved index entry'))
        continue
    if (any(part in BLOCKED_PARTS or part.endswith(('.xcarchive', '.dSYM', '.xcresult', '.xcuserdatad')) for part in path.parts)
        or path.suffix in BLOCKED_SUFFIXES or path.name == '.DS_Store'
        or name == 'iPad/Development.plist'
        or path.name.startswith('.env') and path.name != '.env.example'):
        failures.append((name, 'private configuration or generated artifact'))
    data = git('cat-file', 'blob', oid.decode())
    scan(name, data)
    if path.suffix == '.docx':
        if not name.startswith('Tests/Fixtures/WordImport/'):
            failures.append((name, 'unexpected document outside synthetic fixtures'))
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                for member in archive.infolist():
                    if member.file_size > 2_000_000:
                        failures.append((name, 'unexpectedly large fixture member'))
                        continue
                    if member.filename.startswith('docProps/'):
                        failures.append((name, 'document author metadata'))
                    scan(name + ':' + member.filename, archive.read(member))
        except zipfile.BadZipFile:
            if path.name != 'malformed.docx': failures.append((name, 'unreadable fixture'))
if not count:
    failures.append(('.', 'no staged files to check'))
if subprocess.run(['git', '-C', str(ROOT), 'diff', '--quiet'], check=False).returncode:
    failures.append(('.', 'unstaged changes; stage the exact publication tree before checking'))
if failures:
    for name, reason in failures: print(f'FAIL {name}: {reason}')
    sys.exit(1)
print(f'PASS: checked {count} staged files, including synthetic DOCX contents; no blocked artifacts or configured sensitive patterns found.')
print('This pattern check complements manual review; it cannot recognize every possible secret format.')
