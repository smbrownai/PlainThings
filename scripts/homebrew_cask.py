#!/usr/bin/env python3
"""Prepare a Mac installer and immutable Homebrew ZIP from one verified, notarized Mac app."""
import argparse
from datetime import datetime
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import plistlib
import re
import os
import xml.etree.ElementTree as ET
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT=Path(__file__).resolve().parents[1]
REPOSITORY='https://github.com/smbrownai/PlainThings'
BUNDLE_ID='com.plainthings.mac'

def sha256(path):
    h=hashlib.sha256()
    with path.open('rb') as stream:
        for part in iter(lambda:stream.read(1024*1024),b''):h.update(part)
    return h.hexdigest()

def require(ok,message):
    if not ok:raise ValueError(message)

def identity(info,commit,arch='arm64'):
    version=info.get('CFBundleShortVersionString','');build=info.get('CFBundleVersion','')
    require(bool(re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,3}',version)),'Expected a numeric app version.')
    require(bool(re.fullmatch(r'[0-9]{14}',build)),'Expected a timestamp build number.')
    datetime.strptime(build,'%Y%m%d%H%M%S')
    require(info.get('CFBundleIdentifier')==BUNDLE_ID,'Unexpected bundle identifier.')
    require(info.get('CFBundleExecutable')=='PlainThings','Unexpected executable.')
    require(info.get('LSMinimumSystemVersion') in ('27','27.0'),'Review Homebrew OS requirements when changing the deployment target.')
    require(arch=='arm64','This cask currently supports Apple silicon only.')
    require(bool(re.fullmatch(r'[0-9a-f]{40}',commit)),'Expected an exact public source commit.')
    tag=f'v{version}-{build}';asset=f'PlainThings-{version}-{build}-macOS-arm64.zip'
    installer=asset[:-4]+'.pkg'
    return {'installer':installer,'installer_url':f'{REPOSITORY}/releases/download/{tag}/{installer}',
            'version':version,'build':build,'tag':tag,'asset':asset,'source_commit':commit,
            'arch':'arm64','minimum_macos':'27.0','url':f'{REPOSITORY}/releases/download/{tag}/{asset}'}

def render(metadata):
    require(bool(re.fullmatch(r'[0-9a-f]{64}',metadata.get('sha256',''))),'Expected a real SHA-256 digest.')
    return f'''cask "plain-things@beta" do
  version "{metadata['version']},{metadata['build']}"
  sha256 "{metadata['sha256']}"

  url "{REPOSITORY}/releases/download/v#{{version.csv.first}}-#{{version.csv.second}}/PlainThings-#{{version.csv.first}}-#{{version.csv.second}}-macOS-arm64.zip"
  name "Plain Things"
  desc "Persistent text buffers with optional AI assistance"
  homepage "{REPOSITORY}"

  livecheck do
    skip "Updated with verified project releases"
  end

  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Plain Things.app"
end
'''

def prerelease_allowlist(metadata):
    return {"plain-things@beta": metadata['version']+','+metadata['build']}

def inspect_archive(path):
    require(path.is_file() and not path.is_symlink(),'Expected a regular app ZIP.')
    with zipfile.ZipFile(path) as archive:
        entries=archive.infolist()
        require(bool(entries),'Empty download.')
        for item in entries:
            p=PurePosixPath(item.filename)
            require(not p.is_absolute() and '..' not in p.parts,'Unsafe ZIP path.')
            require(p.parts and p.parts[0]=='Plain Things.app','Only the Mac app may be uploaded; no beta bundles or metadata folders.')
            require(not stat.S_ISLNK(item.external_attr>>16),'Unexpected symlink in release ZIP.')
        require(archive.testzip() is None,'Damaged release ZIP.')

def profile_is_public(payload):
    require(payload.get('ProvisionsAllDevices') is True and 'OSX' in payload.get('Platform',[]),
            'Only a Developer ID profile for all Macs is permitted.')
    require(not payload.get('ProvisionedDevices'),'Device registration identifiers must not be in a public Mac download.')

def checks_module():
    spec=importlib.util.spec_from_file_location('release_checks',ROOT/'scripts/release_checks.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module

def inspect_app_payload(app):
    require(app.name=='Plain Things.app' and app.is_dir() and not app.is_symlink(),'Expected a standalone Plain Things.app.')
    # Every shipped file must be part of this app, its signature/ticket, or a known resource.
    fixed={'Contents/Info.plist','Contents/MacOS/PlainThings','Contents/embedded.provisionprofile',
           'Contents/_CodeSignature/CodeResources','Contents/CodeResources'}
    for p in app.rglob('*'):
        require(not p.is_symlink(),'Unexpected app symlink.')
        if p.is_file():
            name=p.relative_to(app).as_posix()
            require(name in fixed or name.startswith('Contents/Resources/'),'Unexpected file in app payload.')
    profile=plistlib.loads(subprocess.check_output(['security','cms','-D','-i',str(app/'Contents/embedded.provisionprofile')]))
    profile_is_public(profile)
    checks_module().check_app(app,True)
    signature=subprocess.run(['codesign','-dv','--verbose=2',str(app)],capture_output=True,text=True,check=True).stderr
    require('Authority=Developer ID Application:' in signature,'Developer ID signing is required.')
    executable=app/'Contents/MacOS/PlainThings'
    arch=subprocess.check_output(['lipo','-archs',str(executable)],text=True).strip()
    return plistlib.loads((app/'Contents/Info.plist').read_bytes()),arch

def checksums(data):
    return (f"{data['sha256']}  {data['asset']}\n"
            f"{data['installer_sha256']}  {data['installer']}\n")

def installer_version(data):
    return f"{data['version']}.{data['build']}"

def app_team(app):
    details=subprocess.run(['codesign','-dv','--verbose=2',app],capture_output=True,text=True,check=True)
    match=re.search(r'^TeamIdentifier=([A-Z0-9]+)$',details.stderr,re.M)
    require(match,'Missing app signing team.')
    return match.group(1)

def build_installer(payload,package,data,work):
    profile=os.environ.get('NOTARY_PROFILE')
    require(profile,'Set NOTARY_PROFILE to notarize the installer.')
    team=app_team(payload/'Plain Things.app')
    identities=subprocess.check_output(['security','find-identity','-v','-p','basic'],text=True)
    matches=[line.split()[1] for line in identities.splitlines()
             if 'Developer ID Installer:' in line and '('+team+')' in line]
    require(len(matches)==1,'Expected one valid Developer ID Installer identity for the app signing team.')
    component=work/'component.pkg'
    settings=work/'components.plist'
    settings.write_bytes(plistlib.dumps([dict(RootRelativeBundlePath='Plain Things.app',
        BundleHasStrictIdentifier=True,BundleIsVersionChecked=True,BundleIsRelocatable=False,
        BundleOverwriteAction='upgrade')]))
    subprocess.run(['pkgbuild','--root',payload,'--component-plist',settings,'--identifier',BUNDLE_ID+'.pkg',
                    '--version',installer_version(data),'--install-location','/Applications',
                    '--ownership','recommended',component],check=True)
    requirements=work/'requirements.plist'
    requirements.write_bytes(plistlib.dumps(dict(os=[data['minimum_macos']],arch=[data['arch']])))
    distribution=work/'Distribution'
    subprocess.run(['productbuild','--synthesize','--product',requirements,'--package',component,distribution],check=True)
    tree=ET.parse(distribution)
    title=ET.Element('title')
    title.text='Plain Things '+data['version']
    tree.getroot().insert(0,title)
    tree.getroot().insert(1,ET.Element('domains',enable_anywhere='false',enable_currentUserHome='false',
                                       enable_localSystem='true'))
    tree.write(distribution,encoding='utf-8',xml_declaration=True)
    subprocess.run(['productbuild','--distribution',distribution,'--package-path',work,'--sign',matches[0],
                    '--timestamp',package],check=True)
    result=json.loads(subprocess.check_output(['xcrun','notarytool','submit',package,'--keychain-profile',
                                               profile,'--wait','--output-format','json']))
    require(result.get('status')=='Accepted','Installer notarization failed. Check submission '+str(result.get('id')))
    subprocess.run(['xcrun','stapler','staple',package],check=True)

def verify_installer(package,payload,data,work):
    signature=subprocess.check_output(['pkgutil','--check-signature',package],text=True)
    team=app_team(payload/'Plain Things.app')
    require(any('Developer ID Installer:' in line and '('+team+')' in line for line in signature.splitlines()),
            'Installer signing team does not match app.')
    subprocess.run(['xcrun','stapler','validate',package],check=True)
    subprocess.run(['spctl','--assess','--type','install',package],check=True)
    expanded=work/'expanded'
    subprocess.run(['pkgutil','--expand-full',package,expanded],check=True)
    component=expanded/'component.pkg'
    require(set(expanded.iterdir())=={component,expanded/'Distribution'} and
            {p.name for p in component.iterdir()}=={'PackageInfo','Bom','Payload'},
            'Unexpected installer components or scripts.')
    info=ET.parse(component/'PackageInfo').getroot()
    require(info.get('install-location')=='/Applications' and info.get('relocatable')=='false'
            and info.get('identifier')==BUNDLE_ID+'.pkg' and info.get('version')==installer_version(data),
            'Wrong installation destination, identifier or version.')
    dist=ET.parse(expanded/'Distribution')
    require(dist.find('options').get('hostArchitectures')==data['arch'] and
            dist.find('volume-check/allowed-os-versions/os-version').get('min')==data['minimum_macos'],
            'Unexpected installer system requirements.')
    installed=component/'Payload'
    inspect_app_payload(installed/'Plain Things.app')
    subprocess.run(['diff','-qr',payload,installed],check=True)

def verify_directory(directory, native=True):
    data=json.loads((directory/'release.json').read_text())
    expected=identity({'CFBundleShortVersionString':data['version'],'CFBundleVersion':data['build'],
                       'CFBundleIdentifier':BUNDLE_ID,'CFBundleExecutable':'PlainThings','LSMinimumSystemVersion':data['minimum_macos']},data['source_commit'],data['arch'])
    require(all(data.get(k)==v for k,v in expected.items()),'Release metadata does not match canonical naming.')
    asset=directory/data['asset'];require(sha256(asset)==data['sha256'],'Release ZIP changed.')
    inspect_archive(asset)
    package=directory/data['installer']
    require(package.is_file() and not package.is_symlink() and sha256(package)==data.get('installer_sha256'),
            'Missing or changed Mac installer.')
    if native:
        with tempfile.TemporaryDirectory(prefix='homebrew-release-check-') as t:
            payload=Path(t)/'payload'
            subprocess.run(['ditto','-xk',asset,payload],check=True)
            info,arch=inspect_app_payload(payload/'Plain Things.app')
            verify_installer(package,payload,data,Path(t))
            require(identity(info,data['source_commit'],arch)==expected,'Downloaded app does not match its release metadata.')
    require((directory/'plain-things@beta.rb').read_text()==render(data),'Cask changed or has an incorrect digest.')
    require(json.loads((directory/'github_prerelease_allowlist.json').read_text())==prerelease_allowlist(data),
            'The beta audit declaration must permit only this exact version/build.')
    require((directory/'SHA256SUMS').read_text()==checksums(data),'Checksum record changed.')
    return data

def prepare(app,output,commit):
    actual=subprocess.check_output(['git','-C',str(ROOT),'rev-parse','HEAD'],text=True).strip()
    require(actual==commit,'The release must identify the exact checked-out public commit.')
    require(subprocess.run(['git','-C',str(ROOT),'diff','--quiet','HEAD'],check=False).returncode==0,'Tracked source has changed since the public commit.')
    require(not output.exists(),'Use a new output directory; existing downloads are never overwritten.')
    info,arch=inspect_app_payload(app);data=identity(info,commit,arch)
    output.mkdir(parents=True)
    try:
        asset=output/data['asset']
        # Strip filesystem metadata, then prove the notarization ticket/signature survived.
        subprocess.run(['ditto','--norsrc','--noextattr','-c','-k','--keepParent',str(app),str(asset)],check=True)
        inspect_archive(asset);data['sha256']=sha256(asset)
        checks_module().verify(asset,app,data['sha256'],True)
        package=output/data['installer']
        with tempfile.TemporaryDirectory(prefix='plainthings-installer-') as t:
            payload=Path(t)/'payload'
            subprocess.run(['ditto','-xk',asset,payload],check=True)
            build_installer(payload,package,data,Path(t))
        data['installer_sha256']=sha256(package)
        (output/'plain-things@beta.rb').write_text(render(data))
        (output/'github_prerelease_allowlist.json').write_text(json.dumps(prerelease_allowlist(data),indent=2)+'\n')
        (output/'SHA256SUMS').write_text(checksums(data))
        (output/'release.json').write_text(json.dumps(data,indent=2)+'\n')
        (output/'RELEASE_NOTES.md').write_text(
            f"Plain Things {data['version']} for Apple silicon Macs running macOS 27 or newer. "
            f"Build {data['build']} is a testing prerelease.\n\n"
            f"Choose the [Mac installer]({data['installer_url']}) or the [ZIP]({data['url']}). "
            "Both contain the same signed, notarized app. Homebrew users can upgrade through the cask.\n\n"
            f"Source commit: {data['source_commit']}\n\nSHA-256 checksums\n\n```\n{checksums(data)}```\n")
        verify_directory(output)
    except Exception:
        # Keep a failed local output for diagnosis; it is not marked verified or uploaded.
        raise
    return data

def main():
    p=argparse.ArgumentParser(description=__doc__)
    sub=p.add_subparsers(dest='command',required=True)
    s=sub.add_parser('prepare');s.add_argument('--app',type=Path,required=True);s.add_argument('--output',type=Path,required=True);s.add_argument('--commit',required=True)
    s=sub.add_parser('verify');s.add_argument('directory',type=Path)
    args=p.parse_args()
    try:
        data=prepare(args.app.resolve(),args.output.resolve(),args.commit) if args.command=='prepare' else verify_directory(args.directory.resolve())
        print(json.dumps(data,indent=2))
    except (ValueError,subprocess.CalledProcessError,FileNotFoundError) as error:
        print('REFUSED: '+str(error),file=sys.stderr);return 1
    return 0

if __name__=='__main__':sys.exit(main())
