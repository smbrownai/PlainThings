"""Regression checks for publication safeguards, using only synthetic files."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCANNER = Path(__file__).with_name('check-public-tree.py')

class PublicTreeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='public-tree-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root/'scripts').mkdir()
        shutil.copyfile(SCANNER, self.root/'scripts/check-public-tree.py')
        self.env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1')
        self.git('-c', 'init.templateDir=', 'init', '-q')
        self.git('add', '.')

    def git(self, *args):
        return subprocess.run(['git', '-C', str(self.root), *args], env=self.env,
                              check=True, capture_output=True)

    def scan(self):
        return subprocess.run(['python3', str(self.root/'scripts/check-public-tree.py')],
                              env=self.env, capture_output=True, text=True)

    def add(self, name, contents):
        path=self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)
        self.git('add', '-f', name)

    def test_clean_staged_source_passes(self):
        self.add('README.md', 'Public source only.\n')
        self.assertEqual(self.scan().returncode, 0)

    def test_ignored_signing_file_is_rejected_even_if_force_staged(self):
        self.add('.gitignore', 'iPad/Development.plist\n')
        self.add('iPad/Development.plist', 'synthetic export settings')
        self.assertNotEqual(self.scan().returncode, 0)

    def test_credential_pattern_is_rejected_without_echoing_value(self):
        value='sk-proj-' + '0'*32
        self.add('sample.swift', 'let value = "' + value + '"\n')
        result=self.scan()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(value, result.stdout+result.stderr)

    def test_symlink_to_external_material_is_rejected(self):
        (self.root/'outside').symlink_to('/tmp')
        self.git('add', 'outside')
        self.assertNotEqual(self.scan().returncode, 0)

if __name__ == '__main__':
    unittest.main()
