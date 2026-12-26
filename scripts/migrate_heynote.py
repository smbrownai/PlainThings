#!/usr/bin/env python3
"""One-time, local Heynote -> PlainThings migration. Default: preview only.

Copies one source buffer to one new destination buffer, preserving block text.
Does not execute source content, call AI/network services, or modify preferences.
"""
import argparse
import collections
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import uuid

NAMESPACE = uuid.UUID('7e7394ad-c00e-4644-8f2b-394d96464134')
REFERENCE_DATE = 978307200.0  # Foundation Date: seconds since 2001-01-01 UTC.
HEYNOTE_MODES = frozenset('text math json python html sql markdown java lezer php css xml cpp rust csharp ruby shell yaml toml golang clojure elixir erlang javascript jsx typescript tsx swift kotlin lua groovy diff powershell vue dart scala mermaid'.split())
DELIMITER = re.compile(r'(?:\A|\n)∞∞∞(' + '|'.join(sorted(HEYNOTE_MODES, key=len, reverse=True)) + r')(-a)?((?:;[^\r\n]*)?)\r?\n')
LANGUAGES = {'text': 'Plain Text', 'json': 'JSON', 'markdown': 'Markdown',
             'python': 'Python', 'shell': 'Shell', 'swift': 'Swift'}
MANAGED = ('Buffers', 'Recently Deleted', 'Recovery')

class MigrationError(Exception):
    pass

def digest(data):
    return hashlib.sha256(data).hexdigest()

def inventory(root):
    """Hash regular files only; never follow source/destination symlinks."""
    result = {}
    if not root.exists():
        return result
    if root.is_symlink() or not root.is_dir():
        raise MigrationError('Expected a regular directory: ' + str(root))
    for directory, dirs, files in os.walk(str(root), followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            if path.is_symlink():
                raise MigrationError('Symlink found; migration will not follow it: ' + str(path))
        for name in files:
            path = Path(directory) / name
            if not stat.S_ISREG(path.stat().st_mode):
                raise MigrationError('Nonregular file found: ' + str(path))
            result[path.relative_to(root).as_posix()] = digest(path.read_bytes())
    return result

def destination_inventory(root):
    return {name + '/' + rel: value for name in MANAGED
            for rel, value in inventory(root / name).items()}

def parse_buffer(data, fallback_name):
    try:
        text = data.decode('utf-8')
    except UnicodeDecodeError:
        raise MigrationError('Heynote input must be valid UTF-8')
    if '\x00' in text:
        raise MigrationError('Binary/null data found in a note')
    text = text.removeprefix('\ufeff')
    matches = list(DELIMITER.finditer(text))
    if not matches:
        raise MigrationError('No recognized Heynote block delimiter; refusing to guess')
    prefix = text[:matches[0].start()].strip()
    header = {}
    if prefix:
        try:
            header = json.loads(prefix)
        except ValueError:
            raise MigrationError('Unrecognized content before the first block')
        if not isinstance(header, dict):
            raise MigrationError('Heynote metadata must be an object')
        version = header.get('formatVersion')
        if not isinstance(version, str) or not re.fullmatch(r'[012]\.\d+\.\d+', version):
            raise MigrationError('Unsupported Heynote metadata version')
    bodies, modes = [], []
    for i, match in enumerate(matches):
        end = matches[i + 1].start() if i + 1 < len(matches) else len(text)
        bodies.append(text[match.end():end])
        modes.append(match.group(1))
    name = header.get('name', fallback_name)
    if not isinstance(name, str) or not name.strip() or '\x00' in name:
        raise MigrationError('Invalid note name')
    language = LANGUAGES[modes[0]] if len(set(modes)) == 1 and modes[0] in LANGUAGES else 'Plain Text'
    body = '\n\n'.join(bodies)
    return {'title': name, 'text': body, 'language': language,
            'blocks': len(bodies), 'source_modes': sorted(set(modes)),
            'image_references': len(re.findall(r'<∞img;[^\r\n]*?∞>', body)),
            'unsupported_modes': sorted(set(modes) - set(LANGUAGES))}

def source_default():
    home = Path.home()
    config = home / 'Library/Application Support/Heynote/config.json'
    if config.exists():
        value = json.loads(config.read_text()).get('settings', {}).get('bufferPath', '')
        if value:
            return Path(os.path.expanduser(value))
    return home / 'Library/Application Support/Heynote/notes'

def load_existing(root):
    records = {}
    for directory in ('Buffers', 'Recently Deleted'):
        for path in sorted((root / directory).glob('*.json')):
            obj = json.loads(path.read_text(encoding='utf-8'))
            if obj.get('schemaVersion') not in (1, 2):
                raise MigrationError('Unsupported destination schema; leaving it untouched: ' + path.name)
            ident = str(uuid.UUID(obj['id'])).upper()
            if ident != path.stem or not isinstance(obj.get('text'), str) or not isinstance(obj.get('title'), str):
                raise MigrationError('Invalid destination document: ' + path.name)
            if obj.get('language') not in LANGUAGES.values():
                raise MigrationError('Invalid destination language: ' + path.name)
            records.setdefault(ident, obj)
    return records

def require_plain_library(destination):
    if destination.is_symlink() or (destination / 'Migration Backups').is_symlink() or any(os.path.lexists(str(destination / name)) for name in
            ('LibraryProtection.json', 'LibraryProtection.json.previous', 'VersionHistory.git')):
        raise MigrationError('Migration requires an unprotected local library')
    for name in ('Buffers', 'Recently Deleted', 'Recovery'):
        directory = destination / name
        if directory.is_symlink():
            raise MigrationError('Linked library directory refused')
        if directory.exists():
            for item in directory.iterdir():
                if item.is_symlink():
                    raise MigrationError('Linked library file refused')
                if item.is_file() and item.name.endswith(('.json', '.previous')):
                    with item.open('rb') as stream:
                        if stream.read(256).lstrip()[:1] != b'{':
                            raise MigrationError('Unrecognized or encrypted library')


def make_plan(source, destination):
    source = source.expanduser().absolute()
    destination = destination.expanduser().absolute()
    require_plain_library(destination)
    if not source.is_dir():
        raise MigrationError('Heynote notes directory not found: ' + str(source))
    if source == destination or source in destination.parents or destination in source.parents:
        raise MigrationError('Source and destination directories must be separate')
    src_files = inventory(source)
    dst_files = destination_inventory(destination)
    existing = load_existing(destination)
    names = {obj['title'].casefold() for obj in existing.values()}
    duplicate_texts = {(obj['title'].casefold(), digest(obj['text'].encode('utf-8'))): ident
                       for ident, obj in existing.items()}
    entries = []
    for rel in sorted(src_files):
        path = Path(rel)
        if path.suffix.lower() != '.txt' or any(part.startswith('.') for part in path.parts):
            continue
        parsed = parse_buffer((source / rel).read_bytes(), path.stem)
        ident = str(uuid.uuid5(NAMESPACE, str(source.resolve()) + '\n' + rel)).upper()
        body_hash = digest(parsed['text'].encode('utf-8'))
        duplicate = duplicate_texts.get((parsed['title'].casefold(), body_hash))
        skip = 'already imported ID (existing content retained)' if ident in existing else 'existing same-name/text buffer retained' if duplicate else None
        # Also respect a previous file or durable deletion even if its current file is absent.
        if not skip and (destination / 'Buffers' / (ident + '.json.previous')).exists():
            skip = 'previous imported copy retained'
        title = parsed['title']
        if not skip:
            suffix = 1
            while title.casefold() in names:
                title = parsed['title'] + (' (Heynote)' if suffix == 1 else ' (Heynote ' + str(suffix) + ')')
                suffix += 1
            names.add(title.casefold())
        info = (source / rel).stat()
        created = min(getattr(info, 'st_birthtime', info.st_mtime), info.st_mtime)
        payload = {'schemaVersion': 1, 'id': ident, 'title': title, 'text': parsed['text'],
                   'language': parsed['language'], 'created': created - REFERENCE_DATE,
                   'modified': info.st_mtime - REFERENCE_DATE, 'revision': 0, 'contentRevision': 0, 'messages': []}
        entries.append({'source': rel, 'source_sha256': src_files[rel], 'source_title': parsed['title'],
                        'id': ident, 'title': title, 'language': parsed['language'],
                        'text_sha256': body_hash, 'text_utf8_bytes': len(parsed['text'].encode('utf-8')),
                        'blocks': parsed['blocks'], 'source_modes': parsed['source_modes'],
                        'unsupported_modes': parsed['unsupported_modes'], 'image_references': parsed['image_references'],
                        'skip': skip, 'existing_id': duplicate, 'payload': payload})
    if not entries:
        raise MigrationError('No Heynote text buffers were found')
    return {'source': str(source), 'destination': str(destination), 'source_inventory': src_files,
            'destination_before': dst_files, 'existing_buffer_count': len(list((destination / 'Buffers').glob('*.json'))),
            'entries': entries}

def public_plan(plan):
    entries = [{k: v for k, v in entry.items() if k != 'payload'} for entry in plan['entries']]
    return {**{k: v for k, v in plan.items() if k != 'entries'}, 'entries': entries,
            'summary': {'source_buffers': len(entries), 'new_buffers': sum(not e['skip'] for e in entries),
                        'skipped_existing': sum(bool(e['skip']) for e in entries),
                        'blocks_preserved': sum(e['blocks'] for e in entries),
                        'image_references_kept_literal': sum(e['image_references'] for e in entries),
                        'title_collisions_resolved': sum(e['title'] != e['source_title'] for e in entries if not e['skip']),
                        'destination_languages': dict(collections.Counter(e['language'] for e in entries if not e['skip'])),
                        'unsupported_modes_kept_as_text': sorted({m for e in entries for m in e['unsupported_modes']})}}

def write_json(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, 'O_NOFOLLOW'):
        flags |= os.O_NOFOLLOW
    fd = os.open(str(path), flags, 0o600)
    inode = os.fstat(fd).st_ino
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as file:
            json.dump(obj, file, ensure_ascii=False, sort_keys=True, indent=2)
            file.write('\n'); file.flush(); os.fsync(file.fileno())
    except Exception:
        if path.exists() and path.lstat().st_ino == inode:
            path.unlink()
        raise

def update_manifest(path, obj):
    temporary = path.with_name(path.name + '.' + uuid.uuid4().hex + '.tmp')
    write_json(temporary, obj); os.replace(str(temporary), str(path))

def require_apps_closed():
    result = subprocess.run(['/bin/ps', '-A', '-o', 'pid=,comm='], check=True, capture_output=True, text=True)
    running = []
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2:
            name = Path(parts[1]).name
            if name.casefold() in ('heynote', 'plainthings') or name.casefold().startswith('heynote helper'):
                running.append(name)
    if running:
        raise MigrationError('Quit Heynote and PlainThings before applying the migration')

def verify(plan, created_ids):
    source = Path(plan['source']); destination = Path(plan['destination'])
    require_plain_library(destination)
    if inventory(source) != plan['source_inventory']:
        raise MigrationError('Heynote source changed during the migration')
    after = destination_inventory(destination)
    for rel, sha in plan['destination_before'].items():
        if after.get(rel) != sha:
            raise MigrationError('A pre-existing PlainThings file changed: ' + rel)
    for entry in plan['entries']:
        if entry['id'] not in created_ids:
            continue
        path = destination / 'Buffers' / (entry['id'] + '.json')
        if json.loads(path.read_text(encoding='utf-8')) != entry['payload']:
            raise MigrationError('Imported note verification failed: ' + entry['id'])
    expected = set(plan['destination_before']) | {'Buffers/' + ident + '.json' for ident in created_ids}
    if set(after) != expected:
        raise MigrationError('Unexpected destination file changes detected')

def apply_plan(plan):
    require_apps_closed()
    source = Path(plan['source']); destination = Path(plan['destination'])
    require_plain_library(destination)
    if inventory(source) != plan['source_inventory'] or destination_inventory(destination) != plan['destination_before']:
        raise MigrationError('Library changed after preview; run the preview again')
    if all(e['skip'] for e in plan['entries']):
        return {'status': 'nothing to import', 'created': 0, 'summary': public_plan(plan)['summary']}
    destination.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock_path = destination / '.library-protection.lock'
    lock_fd = os.open(str(lock_path), os.O_RDWR | os.O_CREAT | getattr(os, 'O_NOFOLLOW', 0), 0o600)
    with os.fdopen(lock_fd, 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        require_plain_library(destination)
        stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S') + '-' + uuid.uuid4().hex[:6]
        backup = destination / 'Migration Backups' / ('heynote-' + stamp)
        backup.mkdir(parents=True, mode=0o700)
        os.chmod(str(backup.parent), 0o700)
        shutil.copytree(str(source), str(backup / 'Heynote-notes'), symlinks=True)
        for name in MANAGED:
            if (destination / name).exists():
                shutil.copytree(str(destination / name), str(backup / 'PlainThings-before' / name), symlinks=True)
        for copied in backup.rglob('*'):
            if not copied.is_symlink():
                copied.chmod(0o700 if copied.is_dir() else 0o600)
        if inventory(backup / 'Heynote-notes') != plan['source_inventory']:
            raise MigrationError('Source backup verification failed')
        if destination_inventory(backup / 'PlainThings-before') != plan['destination_before']:
            raise MigrationError('Destination backup verification failed')
        manifest = {**public_plan(plan), 'status': 'applying', 'created_ids': [], 'backup': str(backup)}
        manifest_path = backup / 'manifest.json'; write_json(manifest_path, manifest)
        require_apps_closed()
        if inventory(source) != plan['source_inventory'] or destination_inventory(destination) != plan['destination_before']:
            raise MigrationError('Library changed while backing up; no notes imported')
        (destination / 'Buffers').mkdir(exist_ok=True, mode=0o700)
        created = {}
        try:
            for entry in plan['entries']:
                if entry['skip']:
                    continue
                require_apps_closed()
                path = destination / 'Buffers' / (entry['id'] + '.json')
                require_plain_library(destination)
                write_json(path, entry['payload'])
                created[entry['id']] = digest(path.read_bytes())
                manifest['created_ids'] = list(created); update_manifest(manifest_path, manifest)
            verify(plan, set(created))
            manifest['status'] = 'complete'; manifest['created_count'] = len(created)
            manifest['verification'] = 'source and existing files unchanged; all imported documents match conversion'
            update_manifest(manifest_path, manifest)
            return {'status': 'complete', 'created': len(created), 'backup': str(backup),
                    'manifest': str(manifest_path), 'summary': manifest['summary']}
        except Exception as error:
            retained = []
            for ident, sha in created.items():
                path = destination / 'Buffers' / (ident + '.json')
                if path.exists() and digest(path.read_bytes()) == sha:
                    path.unlink()
                elif path.exists():
                    retained.append(ident)
            manifest['status'] = 'failed'; manifest['error_type'] = type(error).__name__
            manifest['changed_new_files_retained'] = retained
            update_manifest(manifest_path, manifest)
            raise

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path)
    parser.add_argument('--destination', type=Path, default=Path.home() / 'Library/Application Support/PlainThings')
    parser.add_argument('--apply', action='store_true', help='Back up and import; otherwise preview only')
    parser.add_argument('--report', type=Path, help='Write a content-free preview/result report')
    args = parser.parse_args()
    try:
        plan = make_plan(args.source or source_default(), args.destination)
        result = apply_plan(plan) if args.apply else {'status': 'preview only', **public_plan(plan)}
        if args.report:
            update_manifest(args.report, result)
        print(json.dumps({k: v for k, v in result.items() if k in ('status', 'created', 'backup', 'manifest', 'summary')}, indent=2))
        return 0
    except Exception as error:
        print('Migration stopped: ' + str(error), file=sys.stderr)
        return 1

if __name__ == '__main__':
    sys.exit(main())
