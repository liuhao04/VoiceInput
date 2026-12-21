"""Use the same optional desktop queue as the shell UI tests."""
import os
from pathlib import Path
import subprocess
import sys


def guard_ui():
    host_home = Path(os.environ.get('MAC_HOME') or '/Users/' + os.environ.get('USER', ''))
    if subprocess.check_output(['uname','-s']).strip() == b'Linux' and (host_home / '.local/bin/desktop-queue').exists():
        os.execvp('hostexec', ['hostexec', '/usr/bin/env',
                  'MAC_DESKTOP_REQUEST='+os.getenv('MAC_DESKTOP_REQUEST',''),
                  'CODEX_THREAD_ID='+(os.getenv('CODEX_THREAD_ID') or os.getenv('CLAUDE_SESSION_ID','')),
                  'python3', *sys.argv])
    tools = Path.home()/'.local/bin'
    if not (tools/'desktop-queue').is_file():
        return
    ticket = os.environ.get('MAC_DESKTOP_REQUEST')
    if ticket:
        code = subprocess.call([tools/'desktop-queue', 'check', 'dev', ticket])
        if code:
            sys.exit(code)
        return
    os.execv(sys.executable, [sys.executable, '-B', str(tools/'resource_policy.py'),
                            'desktop-dev', 'VoiceInput · '+Path(sys.argv[0]).stem,
                            sys.executable, *sys.argv])
