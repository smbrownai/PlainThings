#!/usr/bin/env python3
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import migrate_heynote as migration


def source_bytes(name, blocks):
    header = json.dumps({'formatVersion': '2.0.0', 'name': name, 'cursors': {}, 'foldedRanges': []})
    return (header + ''.join('\n∞∞∞' + mode + ';created=2026-01-01T00:00:00Z\n' + body for mode, body in blocks)).encode('utf-8')

class MigrationTests(unittest.TestCase):
    def test_protection_blocks_preview_and_apply(self):
        with tempfile.TemporaryDirectory() as root:
            destination = Path(root)
            for name in ('LibraryProtection.json', 'LibraryProtection.json.previous', 'VersionHistory.git'):
                with self.subTest(name=name), patch.object(migration, 'require_apps_closed'):
                    marker = destination / name
                    marker.touch()
                    with self.assertRaises(migration.MigrationError):
                        migration.make_plan(destination, destination)
                    with self.assertRaises(migration.MigrationError):
                        migration.apply_plan(dict(source=root, destination=root))
                    marker.unlink()

    def test_header_auto_modes_unicode_and_exact_whitespace(self):
        data = source_bytes('Name 🌍', [('markdown-a', '  # Heading\n\n'), ('markdown', '\tfinal\n')])
        note = migration.parse_buffer(data, 'fallback')
        self.assertEqual(note['title'], 'Name 🌍')
        self.assertEqual(note['text'], '  # Heading\n\n\n\n\tfinal\n')
        self.assertEqual(note['language'], 'Markdown'); self.assertEqual(note['blocks'], 2)
    def test_mixed_math_and_unsupported_modes_stay_literal(self):
        image = '<∞img;id=x;file=heynote-file:///.images/x.png;w=1;h=1∞>'
        note = migration.parse_buffer(source_bytes('Mixed', [('math', '1 + 2'), ('shell-a', image)]), 'fallback')
        self.assertEqual(note['text'], '1 + 2\n\n' + image)
        self.assertEqual(note['language'], 'Plain Text'); self.assertEqual(note['image_references'], 1)
        self.assertEqual(note['unsupported_modes'], ['math'])
    def test_legacy_buffer_and_delimiter_like_ordinary_text(self):
        text = '\n∞∞∞text\nfirst\n∞∞∞notalanguage\nliteral\n'
        note = migration.parse_buffer(text.encode(), 'Legacy')
        self.assertEqual(note['text'], 'first\n∞∞∞notalanguage\nliteral\n')
        self.assertEqual(note['title'], 'Legacy')
    def test_invalid_or_unknown_format_is_not_guessed(self):
        for data in [b'plain text', b'\xff', b'\x00', b'{bad}\n\xe2\x88\x9e\xe2\x88\x9e\xe2\x88\x9etext\nhi', source_bytes('Name', [('text', 'x')]).replace(b'2.0.0', b'3.0.0')]:
            with self.assertRaises(migration.MigrationError): migration.parse_buffer(data, 'Fallback')
    def fixture(self, root):
        source = root / 'Heynote'; target = root / 'PlainThings'
        source.mkdir(); (target / 'Buffers').mkdir(parents=True)
        (source / 'one.txt').write_bytes(source_bytes('Existing', [('text', 'first 🌍')]))
        (source / 'two.txt').write_bytes(source_bytes('Second', [('python', 'print(1)')]))
        current = {'schemaVersion': 1, 'id': 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', 'title': 'Existing', 'text': 'untouched', 'language': 'Plain Text'}
        (target / 'Buffers' / (current['id'] + '.json')).write_text(json.dumps(current))
        return source, target
    def test_apply_backups_title_collision_verification_and_idempotency(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(migration, 'require_apps_closed'):
            source, target = self.fixture(Path(tmp))
            before = migration.destination_inventory(target); src_before = migration.inventory(source)
            plan = migration.make_plan(source, target)
            self.assertEqual(plan['entries'][0]['title'], 'Existing (Heynote)')
            result = migration.apply_plan(plan)
            self.assertEqual(result['created'], 2)
            self.assertEqual(migration.inventory(source), src_before)
            self.assertTrue(all(migration.destination_inventory(target)[k] == v for k, v in before.items()))
            backup = Path(result['backup'])
            self.assertEqual(migration.inventory(backup / 'Heynote-notes'), src_before)
            rerun = migration.make_plan(source, target)
            self.assertTrue(all(e['skip'] for e in rerun['entries']))
            self.assertEqual(migration.apply_plan(rerun)['created'], 0)
    def test_existing_exact_duplicate_and_trash_are_not_reimported(self):
        with tempfile.TemporaryDirectory() as tmp:
            source, target = self.fixture(Path(tmp)); plan = migration.make_plan(source, target)
            entry = plan['entries'][1]; (target / 'Recently Deleted').mkdir()
            (target / 'Recently Deleted' / (entry['id'] + '.json')).write_text(json.dumps(entry['payload']))
            note = plan['entries'][0]['payload'].copy(); note['id'] = 'BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB'; note['title'] = 'Existing'
            (target / 'Buffers' / (note['id'] + '.json')).write_text(json.dumps(note))
            rerun = migration.make_plan(source, target)
            self.assertTrue(all(e['skip'] for e in rerun['entries']))
    def test_partial_failure_rolls_back_only_created_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(migration, 'require_apps_closed'):
            source, target = self.fixture(Path(tmp)); plan = migration.make_plan(source, target)
            before = migration.destination_inventory(target); original_write = migration.write_json
            def fail_second(path, obj):
                if path.parent.name == 'Buffers' and obj.get('title') == 'Second': raise OSError('Injected failure')
                return original_write(path, obj)
            with patch.object(migration, 'write_json', side_effect=fail_second):
                with self.assertRaises(OSError): migration.apply_plan(plan)
            self.assertEqual(migration.destination_inventory(target), before)
    def test_changed_source_and_exclusive_existing_file_are_preserved(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(migration, 'require_apps_closed'):
            source, target = self.fixture(Path(tmp)); plan = migration.make_plan(source, target)
            (source / 'one.txt').write_bytes(source_bytes('Changed', [('text', 'new')]))
            with self.assertRaises(migration.MigrationError): migration.apply_plan(plan)
            file = Path(tmp) / 'existing.json'; file.write_text('original')
            with self.assertRaises(FileExistsError): migration.write_json(file, {'value': 1})
            self.assertEqual(file.read_text(), 'original')
    def test_symlinks_are_not_followed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); outside = root / 'outside'; outside.write_text('private')
            source = root / 'source'; source.mkdir(); (source / 'note.txt').symlink_to(outside)
            with self.assertRaises(migration.MigrationError): migration.inventory(source)

if __name__ == '__main__': unittest.main()
