"""Exercise the UI entry without a real desktop or microphone."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

class DesktopTests(unittest.TestCase):
    def test_refusal_precedes_ui(self):
        with tempfile.TemporaryDirectory() as root:
            tools=Path(root)/'.local/bin'
            tools.mkdir(parents=True)
            (tools/'resource_policy.py').write_text("import os,sys; assert sys.argv[1]=='desktop-dev'; sys.exit(43 if os.getenv('MAC_DESKTOP_REQUEST') else 42)")
            for tool,cmd in [('uname','echo Darwin'),('desktop-queue','exit 43')]:
                file=tools/tool
                file.write_text('#!/bin/sh\n'+cmd+'\n')
                file.chmod(0o700)
            for ticket,rc in [('',42),('removed',43)]:
                env=dict(os.environ,HOME=root,PATH=str(tools)+':/usr/bin:/bin',MAC_DESKTOP_REQUEST=ticket)
                result=subprocess.run(['/bin/bash','-ec','source scripts/app-target.sh; voiceinput_reexec_on_host /bin/false; exit 77'],
                                      cwd=Path(__file__).resolve().parents[2],env=env)
                self.assertEqual(result.returncode,rc)
                for script in ['test-menu-recording','test-gemini-insert','test-iterm2-monitor',
                               'test-multi-monitor','paste-smoke-test','e2e-test-app','e2e-test-mic',
                               'test-panel-edit','test-iterm2-panel','test-e2e-recording',
                               'find-and-click-panel','test-paste','test-recording-interactive']:
                    flags = ['--skip-build'] if script.startswith('e2e-') or script=='test-recording-interactive' else []
                    result=subprocess.run(['/bin/bash', 'scripts/'+script+'.sh', *flags],
                                          cwd=Path(__file__).resolve().parents[2],env=env,
                                          timeout=5,capture_output=True)
                    self.assertEqual(result.returncode, rc, (script, result.stderr))
                for script in ['click-panel.py', 'visual-test.py']:
                    result=subprocess.run(['python3','scripts/'+script],
                                          cwd=Path(__file__).resolve().parents[2],env=env,
                                          timeout=5,capture_output=True)
                    self.assertEqual(result.returncode, rc, (script, result.stderr))
                probe=subprocess.run(['/bin/bash','-ec',
                                      'source scripts/app-target.sh; voiceinput_desktop_command /bin/false'],
                                     cwd=Path(__file__).resolve().parents[2],env=env)
                self.assertEqual(probe.returncode,rc)
