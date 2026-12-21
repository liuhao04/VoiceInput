"""Exercise the real shell launcher; stub compiler/signing/host bridge, no desktop."""
import fcntl
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root/'bin'; self.bin.mkdir()
        self.env = dict(os.environ, HOME=str(self.root), PATH=str(self.bin)+':'+os.environ['PATH'],
                        VOICEINPUT_TEST_SIGNING_IDENTITY='test identity')
        # Run the macOS branch with a temporary HOME. Reexec is therefore unnecessary.
        self.stub('uname', '#!/bin/sh\necho Darwin\n')
        self.stub('swiftc', '''#!/usr/bin/env python3
import pathlib,sys,os,time
time.sleep(float(os.environ.get("COMPILE_DELAY", "0")))
out=pathlib.Path(sys.argv[sys.argv.index('-o')+1])
out.write_text('#!/bin/sh\\nexit 0\\n')
out.chmod(0o755)
with open(pathlib.Path(os.environ['HOME'])/'compiles','a') as f: f.write(str(out)+'\\n')
''')
        self.stub('codesign', '''#!/usr/bin/env python3
import pathlib,sys,os
if os.environ.get('FAIL_SIGN'): sys.exit(9)
p=pathlib.Path(sys.argv[-1])
with p.open('a') as f: f.write('# signature\\n')
with open(pathlib.Path(os.environ['HOME'])/'signs','a') as f: f.write(str(p)+'\\n')
''')
        # Copy the launcher unchanged but replace its platform-specific app lookup.
        scripts=self.root/'scripts';scripts.mkdir()
        (scripts/'e2e-test-audio-route.sh').write_bytes((ROOT/'scripts/e2e-test-audio-route.sh').read_bytes())
        (scripts/'audio-device-state.swift').write_bytes((ROOT/'scripts/audio-device-state.swift').read_bytes())
        (scripts/'audio-route-guard.py').write_bytes((ROOT/'scripts/audio-route-guard.py').read_bytes())
        (scripts/'app-target.sh').write_text('''voiceinput_reexec_on_host() { :; }
voiceinput_configure_target() { VOICEINPUT_APP_PATH=/fake/VoiceInput.app; VOICEINPUT_EXE=/usr/bin/true; }
voiceinput_require_installed() { :; }
''')
        self.launcher=scripts/'e2e-test-audio-route.sh'
        self.cache=self.root/'.cache/voiceinput-audio-route'
        state=self.cache/'state';state.mkdir(parents=True)
        self.lock=(state/'lock').open('a')
        fcntl.flock(self.lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        self.addCleanup(self.lock.close)
    def stub(self,name,source):
        p=self.bin/name;p.write_text(source);p.chmod(0o755)
    def launch(self):
        return subprocess.run(['/bin/bash',str(self.launcher)],env=self.env,text=True,capture_output=True,timeout=10)
    def test_rejected_second_run_never_resigns_existing_tool(self):
        first=self.launch()
        self.assertIn('Another audio route test is running',first.stderr)
        tools=[p for p in self.cache.glob('audio-device-state*') if p.is_file()]
        self.assertEqual(len(tools),1)
        tool=tools[0]; before=(tool.read_bytes(),tool.stat().st_ino,tool.stat().st_mtime_ns)
        second=self.launch()
        self.assertIn('Another audio route test is running',second.stderr)
        self.assertEqual(before,(tool.read_bytes(),tool.stat().st_ino,tool.stat().st_mtime_ns))
        self.assertEqual(len((self.root/'signs').read_text().splitlines()),1)
    def test_changed_source_publishes_new_tool_without_touching_old_one(self):
        self.launch()
        old=next(p for p in self.cache.glob('audio-device-state*') if p.is_file())
        original=old.read_bytes()
        with (self.launcher.parent/'audio-device-state.swift').open('a') as f:f.write('\n// new source\n')
        self.launch()
        self.assertEqual(old.read_bytes(),original)
        self.assertEqual(len([p for p in self.cache.glob('audio-device-state*') if p.is_file()]),2)

    def test_concurrent_publication_never_exposes_partial_or_resigned_tool(self):
        self.env['COMPILE_DELAY']='0.2'
        processes=[subprocess.Popen(['/bin/bash',str(self.launcher)], env=self.env,
            text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE) for _ in range(2)]
        for process in processes:
            out,err=process.communicate(timeout=10)
            self.assertNotEqual(process.returncode,0,out+err)
            self.assertIn('Another audio route test is running',err)
        tools=[p for p in self.cache.glob('audio-device-state*') if p.is_file()]
        self.assertEqual(len(tools),1)
        self.assertEqual(tools[0].read_text().count('# signature'),1)
        self.assertFalse(list(self.cache.glob('preparing.*')))

    def test_signing_failure_preserves_published_tool(self):
        self.launch()
        old=next(p for p in self.cache.glob('audio-device-state*') if p.is_file())
        original=old.read_bytes()
        self.env.update(VOICEINPUT_TEST_SIGNING_IDENTITY='another identity', FAIL_SIGN='1')
        result=self.launch()
        self.assertNotEqual(result.returncode,0)
        self.assertEqual(old.read_bytes(),original)
        self.assertEqual(len([p for p in self.cache.glob('audio-device-state*') if p.is_file()]),1)
        self.assertFalse(list(self.cache.glob('preparing.*')))

if __name__=='__main__': unittest.main()
