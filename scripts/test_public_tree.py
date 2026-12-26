"""Regression checks for publication safeguards, using only synthetic files."""
import os
import io
import struct
import zipfile
import zlib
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
        push=SCANNER.with_name('check-public-push.py')
        if push.exists():shutil.copyfile(push,self.root/'scripts/check-public-push.py')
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

    def commit(self):
        self.git('-c','user.name=Fixture','-c','user.email=fixture@example.invalid',
                 '-c','commit.gpgsign=false','commit','-qm','Synthetic fixture')
        return self.git('rev-parse','HEAD').stdout.decode().strip()

    def test_bad_intermediate_commit_is_rejected_even_when_tip_is_clean(self):
        base=self.commit()
        value='sk-proj-'+'0'*32
        self.add('sample.swift','let value = "'+value+'"\n');self.commit()
        self.add('sample.swift','let value = "fixture"\n');tip=self.commit()
        self.assertEqual(self.scan().returncode,0)
        result=subprocess.run(['python3',str(self.root/'scripts/check-public-push.py')],
                              input=f'refs/heads/main {tip} refs/heads/main {base}\n',
                              env=self.env,capture_output=True,text=True)
        self.assertNotEqual(result.returncode,0)
        self.assertNotIn(value,result.stdout+result.stderr)

    def test_commit_scan_ignores_unstaged_files_but_reads_actual_commit(self):
        sha=self.commit()
        (self.root/'untracked.txt').write_text('sk-proj-'+'0'*32)
        result=subprocess.run(['python3',str(self.root/'scripts/check-public-tree.py'),'--commit',sha],
                              env=self.env,capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stdout)

    def test_personal_signing_group_is_rejected_without_echoing_value(self):
        value='TEST123456'+'.com.example.app'
        self.add('sample.swift','let group = "'+value+'"\n')
        result=self.scan()
        self.assertNotEqual(result.returncode,0)
        self.assertNotIn(value,result.stdout+result.stderr)

    def test_credential_in_commit_message_is_rejected(self):
        self.commit()
        value='sk-proj-'+'0'*32
        self.git('-c','user.name=Fixture','-c','user.email=fixture@example.invalid',
                 '-c','commit.gpgsign=false','commit','--allow-empty','-qm',value)
        sha=self.git('rev-parse','HEAD').stdout.decode().strip()
        result=subprocess.run(['python3',str(self.root/'scripts/check-public-tree.py'),'--commit',sha],
                              env=self.env,capture_output=True,text=True)
        self.assertNotEqual(result.returncode,0)
        self.assertNotIn(value,result.stdout+result.stderr)

    def test_png_text_metadata_is_rejected(self):
        def chunk(kind,data):
            return struct.pack('>I',len(data))+kind+data+struct.pack('>I',zlib.crc32(kind+data))
        image=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',1,1,8,2,0,0,0))
        image+=chunk(b'tEXt',b'Author\0Synthetic fixture')+chunk(b'IDAT',zlib.compress(b'\0\0\0\0'))+chunk(b'IEND',b'')
        p=self.root/'icon.png';p.write_bytes(image);self.git('add','icon.png')
        self.assertNotEqual(self.scan().returncode,0)

    def test_document_creator_metadata_is_rejected(self):
        path=self.root/'Tests/Fixtures/WordImport/body.docx';path.parent.mkdir(parents=True)
        with zipfile.ZipFile(path,'w') as archive:
            archive.writestr('docProps/core.xml','Synthetic creator metadata')
        self.git('add',str(path.relative_to(self.root)))
        self.assertNotEqual(self.scan().returncode,0)

if __name__ == '__main__':
    unittest.main()
