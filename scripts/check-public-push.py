#!/usr/bin/env python3
"""Check each outgoing commit, including intermediate commits, before a push."""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]

def outgoing(local, remote):
    if not re.fullmatch(r'[0-9a-f]{40,64}', local ) or not re.fullmatch(r'[0-9a-f]{40,64}',remote):
        raise ValueError('Invalid push object ID.')
    if set(local)=={'0'}: return []
    command=['git','rev-list',local]
    if set(remote)!={'0'}: command.append('^'+remote)
    else: command += ['--not','--remotes']
    return subprocess.check_output(command,cwd=ROOT,text=True).splitlines()

def main():
    commits=set()
    for line in sys.stdin:
        fields=line.split()
        if len(fields)!=4: raise ValueError('Invalid pre-push input.')
        commits.update(outgoing(fields[1],fields[3]))
    for commit in sorted(commits):
        subprocess.run(['python3','-B','scripts/check-public-tree.py','--commit',commit],cwd=ROOT,check=True)
    print(f'PASS: inspected {len(commits)} outgoing commits.')

if __name__=='__main__': main()
