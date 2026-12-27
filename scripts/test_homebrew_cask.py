"""Offline checks for the public Mac-only Homebrew release format."""
from pathlib import Path
import importlib.util
import json
import tempfile
import unittest
import zipfile

spec=importlib.util.spec_from_file_location('homebrew_cask',Path(__file__).with_name('homebrew_cask.py'))
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)

class HomebrewTests(unittest.TestCase):
    def info(self):return {'CFBundleShortVersionString':'0.9.7.5','CFBundleVersion':'20261226120000','CFBundleIdentifier':m.BUNDLE_ID,'CFBundleExecutable':'PlainThings','LSMinimumSystemVersion':'27.0'}
    def test_immutable_version_build_and_real_digest(self):
        d=m.identity(self.info(),'a'*40);d['sha256']='b'*64
        c=m.render(d)
        self.assertIn('cask "plain-things@beta" do',c)
        self.assertIn('version "0.9.7.5,20261226120000"',c)
        self.assertIn('sha256 "'+'b'*64+'"',c)
        self.assertEqual(d['installer'],'PlainThings-0.9.7.5-20261226120000-macOS-arm64.pkg')
        self.assertEqual(d['installer_url'],d['url'][:-4]+'.pkg')
        self.assertNotIn('.pkg',c)
        self.assertIn('depends_on arch: :arm64',c)
        self.assertIn('depends_on macos: :golden_gate',c)
        self.assertNotIn('zap',c);self.assertNotIn('sha256 :no_check',c)
    def test_invalid_version_build_os_arch_and_commit_are_rejected(self):
        for key,value in [('CFBundleShortVersionString','latest'),('CFBundleVersion','1'),('LSMinimumSystemVersion','26.0'),('CFBundleIdentifier','example.other')]:
            info=self.info();info[key]=value
            with self.assertRaises(ValueError):m.identity(info,'a'*40)
        with self.assertRaises(ValueError):m.identity(self.info(),'main')
        with self.assertRaises(ValueError):m.identity(self.info(),'a'*40,'x86_64')
    def test_invalid_checksum_is_rejected(self):
        d=m.identity(self.info(),'a'*40);d['sha256']='no_check'
        with self.assertRaises(ValueError):m.render(d)
    def test_registered_device_profiles_are_never_public(self):
        m.profile_is_public({'ProvisionsAllDevices':True,'Platform':['OSX']})
        with self.assertRaises(ValueError):m.profile_is_public({'ProvisionsAllDevices':True,'Platform':['OSX'],'ProvisionedDevices':['fixture']})
        with self.assertRaises(ValueError):m.profile_is_public({'Platform':['iOS']})
    def archive(self,folder,name):
        path=Path(folder)/'fixture.zip'
        with zipfile.ZipFile(path,'w') as z:z.writestr(name,'synthetic')
        return path
    def test_only_a_single_mac_app_can_be_packaged(self):
        with tempfile.TemporaryDirectory() as t:
            m.inspect_archive(self.archive(t,'Plain Things.app/Contents/Info.plist'))
            for name in ('beta-0.9.7.5/iPad/private.ipa','private.key','../outside','__MACOSX/metadata'):
                with self.assertRaises(ValueError):m.inspect_archive(self.archive(t,name))
    def test_modified_download_cask_or_metadata_is_rejected(self):
        with tempfile.TemporaryDirectory() as t:
            root=Path(t);d=m.identity(self.info(),'a'*40)
            asset=root/d['asset']
            with zipfile.ZipFile(asset,'w') as z:z.writestr('Plain Things.app/Contents/Info.plist','synthetic')
            d['sha256']=m.sha256(asset)
            (root/'github_prerelease_allowlist.json').write_text(json.dumps(m.prerelease_allowlist(d)))
            package=root/d['installer']
            package.write_bytes(b'synthetic installer')
            d['installer_sha256']=m.sha256(package)
            (root/'release.json').write_text(json.dumps(d))
            (root/'plain-things@beta.rb').write_text(m.render(d))
            sums=root/'SHA256SUMS'
            sums.write_text(m.checksums(d))
            self.assertEqual(sums.read_text().splitlines(),[f"{d['sha256']}  {asset.name}",
                                                          f"{d['installer_sha256']}  {package.name}"])
            self.assertEqual(m.verify_directory(root,native=False)['sha256'],d['sha256'])
            package.unlink()
            with self.assertRaises(ValueError):m.verify_directory(root,native=False)
            package.write_bytes(b'changed')
            with self.assertRaises(ValueError):m.verify_directory(root,native=False)
            package.write_bytes(b'synthetic installer')
            sums.write_text(f"{d['sha256']}  {asset.name}\n")
            with self.assertRaises(ValueError):m.verify_directory(root,native=False)
            sums.write_text(m.checksums(d))
            (root/'plain-things@beta.rb').write_text('changed')
            with self.assertRaises(ValueError):m.verify_directory(root,native=False)
            (root/'plain-things@beta.rb').write_text(m.render(d));asset.write_bytes(b'changed')
            with self.assertRaises(ValueError):m.verify_directory(root,native=False)

    def test_beta_audit_declaration_is_version_scoped(self):
        d=m.identity(self.info(),'a'*40)
        self.assertEqual(m.prerelease_allowlist(d),{'plain-things@beta':'0.9.7.5,20261226120000'})
if __name__=='__main__':unittest.main()
