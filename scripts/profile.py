"""Validate a Developer ID profile and emit only the entitlements used by Plain Things."""
import datetime
import fnmatch
import os
import plistlib
import subprocess
import sys
from pathlib import Path

profile, identity, output = sys.argv[1:]
team = os.environ.get('DEVELOPER_TEAM', '')
if not team:
    sys.exit('Set DEVELOPER_TEAM to the team authorized by your Developer ID profile.')
app = team + '.' + os.environ.get('BUNDLE_ID', 'com.plainthings.mac')
payload = plistlib.loads(subprocess.check_output(['security','cms','-D','-i',profile]))
allowed = payload['Entitlements']
cert = subprocess.check_output(['security','find-certificate','-c',identity,'-p'])
der = subprocess.check_output(['openssl','x509','-outform','der'], input=cert)
if not (payload.get('ProvisionsAllDevices') and 'OSX' in payload['Platform']
        and payload['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        and der in payload['DeveloperCertificates']
        and team in payload['TeamIdentifier']
        and fnmatch.fnmatchcase(app,allowed['com.apple.application-identifier'])
        and any(fnmatch.fnmatchcase(app,g) for g in allowed['keychain-access-groups'])):
    sys.exit('This Developer ID profile does not authorize Plain Things and its signing identity.')
Path(output).write_bytes(plistlib.dumps({'com.apple.application-identifier':app,
    'com.apple.developer.team-identifier':team, 'keychain-access-groups':[app]}))
