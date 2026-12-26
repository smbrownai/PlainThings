"""Deterministic build inputs and independent distribution artifact verification."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def manifest():
    paths = [ROOT / 'LICENSE', ROOT / 'THIRD_PARTY_NOTICES.md',
             ROOT / 'Package.swift', ROOT / 'Resources/Info.plist',
             ROOT / 'Resources/Warm Paper Icon with Teal Cursor.png']
    for folder in ('Sources', 'Tests', 'scripts'):
        for path in (ROOT / folder).rglob('*'):
            if path.is_file() and (path.suffix in {'.swift', '.sh', '.py', '.h', '.modulemap'}
                                   or 'Fonts' in path.parts and not path.name.startswith('.')):
                paths.append(path)
    return {str(p.relative_to(ROOT)): sha256(p) for p in sorted(paths)}


def check_app(app, production):
    require(app.is_dir() and not app.is_symlink(), 'Invalid bundle')
    contents = app / 'Contents'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    expected = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
    build = info.get('CFBundleVersion')
    require(isinstance(build, str) and len(build) == 14 and build.isascii() and build.isdigit(),
            'Expected CFBundleVersion in YYYYMMDDHHMMSS format')
    try:
        datetime.strptime(build, '%Y%m%d%H%M%S')
    except ValueError:
        raise SystemExit('Invalid CFBundleVersion date or time')
    for key in ('CFBundleIdentifier', 'CFBundleExecutable',
                'CFBundleShortVersionString', 'LSMinimumSystemVersion'):
        require(info[key] == expected[key], 'Unexpected ' + key)
    resources = contents / 'Resources'
    fonts = ROOT / 'Sources/PlainThings/Resources/Fonts'
    require(not any(p.is_symlink() for p in app.rglob('*')), 'Unexpected bundle link')
    files = {str(p.relative_to(resources)) for p in resources.rglob('*') if p.is_file()}
    allowed = {'AppIcon.icns'}
    for name in ('LICENSE', 'THIRD_PARTY_NOTICES.md'):
        dest = 'Legal/' + name
        allowed.add(dest)
        require(sha256(ROOT / name) == sha256(resources / dest), 'Bundled legal notice mismatch')
    for path in fonts.rglob('*'):
        if path.is_file() and not path.name.startswith('.'):
            dest = 'Fonts/' + str(path.relative_to(fonts))
            allowed.add(dest)
            require(sha256(path) == sha256(resources / dest), 'Bundled font resource mismatch')
    require(files == allowed, 'Unexpected or missing resources')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    if production:
        signed = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', app]))
        group = info.get('PlainThingsKeychainAccessGroup', '')
        require(isinstance(group, str) and group.endswith('.' + info['CFBundleIdentifier']),
                'Missing or inconsistent distribution Keychain group')
        team = group.split('.', 1)[0]
        require(len(team) == 10 and team.isalnum() and team.isascii(), 'Invalid signing team metadata')
        require(signed == {'com.apple.application-identifier':group,
                           'com.apple.developer.team-identifier':team,
                           'keychain-access-groups':[group]}, 'Unexpected entitlements')
        require((contents / 'embedded.provisionprofile').is_file(), 'Missing provisioning profile')
        subprocess.run(['xcrun', 'stapler', 'validate', app], check=True)
        subprocess.run(['spctl', '--assess', '--type', 'execute', app], check=True)


def verify(zipfile, original, digest, production):
    require(sha256(zipfile) == digest, 'ZIP digest mismatch')
    with tempfile.TemporaryDirectory() as directory:
        subprocess.run(['ditto', '-xk', zipfile, directory], check=True)
        app = Path(directory) / original.name
        require(list(Path(directory).iterdir()) == [app], 'Unexpected ZIP contents')
        check_app(app, production)
        for bundle in (app, original):
            require(not any(p.is_symlink() for p in bundle.rglob('*')), 'Unexpected symbolic link')
        def inventory(bundle):
            return {p.relative_to(bundle):sha256(p) for p in bundle.rglob('*') if p.is_file()}
        require(inventory(app) == inventory(original), 'Extracted files differ from staged application')
    require(sha256(zipfile) == digest, 'ZIP changed during verification')
    print('Verified archive SHA-256', digest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['manifest','compare','verify','verify-local'])
    parser.add_argument('path', type=Path)
    parser.add_argument('--app', type=Path)
    parser.add_argument('--digest')
    args = parser.parse_args()
    if args.action == 'manifest':
        args.path.write_text(json.dumps(manifest(), sort_keys=True, indent=2) + '\n')
    elif args.action == 'compare':
        require(manifest() == json.loads(args.path.read_text()), 'Build inputs changed during release')
    else:
        verify(args.path, args.app, args.digest, args.action == 'verify')
