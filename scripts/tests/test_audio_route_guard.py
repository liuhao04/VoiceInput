"""No CoreAudio/UI: exercise real supervisor processes and signals."""
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import importlib.util
import itertools
from unittest.mock import patch, Mock

GUARD = pathlib.Path(__file__).resolve().parents[1] / 'audio-route-guard.py'

class GuardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.settings = self.root / 'settings'
        self.settings.write_text('original')
        self.helper = self.root / 'helper'
        self.helper.write_text('''#!/usr/bin/env python3
import pathlib,sys
root=pathlib.Path(__file__).parent
mode,path=sys.argv[1:]
if (root/('fail-'+mode)).exists(): sys.exit(9)
if mode=='snapshot': pathlib.Path(path).write_text((root/'settings').read_text())
else: (root/'settings').write_text(pathlib.Path(path).read_text())
''')
        self.helper.chmod(0o755)
        self.worker = self.root / 'worker.py'
        self.worker.write_text('''import os,pathlib,signal,sys,time
root=pathlib.Path(__file__).parent
if sys.argv[1]=='stubborn': signal.signal(signal.SIGTERM, signal.SIG_IGN)
(root/'settings').write_text('44100')
(root/'ready').write_text(str(os.getpid()))
if sys.argv[1]=='crash': os.kill(os.getpid(), signal.SIGKILL)
if sys.argv[1] in ('wait','stubborn'): time.sleep(60)
sys.exit(int(sys.argv[1]))
''')
        self.processes = []
    def tearDown(self):
        for p in self.processes:
            if p.poll() is None:
                p.terminate()
                p.communicate(timeout=8)
        self.tmp.cleanup()
    def start(self, mode='0', timeout='5'):
        p = subprocess.Popen([sys.executable, str(GUARD), '--state-tool', str(self.helper),
            '--state-dir', str(self.root/'state'), '--timeout', timeout, '--',
            sys.executable, str(self.worker), mode], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.processes.append(p)
        return p
    def finish(self, p, expected):
        out, _ = p.communicate(timeout=10)
        self.assertEqual(p.returncode, expected, out)
        self.assertEqual(self.settings.read_text(), 'original', out)
        self.assertFalse((self.root/'state'/'snapshot.json').exists(), out)
    def ready(self, p):
        deadline = time.monotonic()+5
        while not (self.root/'ready').exists():
            if p.poll() is not None or time.monotonic()>deadline: self.fail('worker did not start')
            time.sleep(.01)
    def test_success(self): self.finish(self.start(), 0)
    def test_failure(self): self.finish(self.start('7'), 7)
    def test_child_sigkill(self): self.finish(self.start('crash'), 137)
    def test_timeout(self): self.finish(self.start('wait', '.2'), 124)
    def test_uncooperative_worker_is_killed_before_restore(self):
        p=self.start('stubborn', '.2'); self.ready(p)
        worker_pid=int((self.root/'ready').read_text())
        self.finish(p, 124)
        with self.assertRaises(ProcessLookupError): os.kill(worker_pid, 0)
    def test_supervisor_signals(self):
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            with self.subTest(sig=sig):
                (self.root/'ready').unlink(missing_ok=True)
                p = self.start('wait'); self.ready(p)
                worker_pid=int((self.root/'ready').read_text())
                p.send_signal(sig)
                self.finish(p, 128+sig)
                with self.assertRaises(ProcessLookupError): os.kill(worker_pid, 0)
    def test_snapshot_failure_never_runs_worker(self):
        (self.root/'fail-snapshot').touch()
        self.finish(self.start(), 1)
        self.assertFalse((self.root/'ready').exists())
    def test_restore_failure_preserves_snapshot_for_next_run(self):
        (self.root/'fail-restore').touch()
        p=self.start(); out,_=p.communicate(timeout=10)
        self.assertEqual(p.returncode, 1, out)
        self.assertTrue((self.root/'state'/'snapshot.json').exists())
        (self.root/'fail-restore').unlink()
        self.finish(self.start(), 0)
    def test_concurrent_run_does_not_change_snapshot(self):
        p=self.start('wait'); self.ready(p)
        second=self.start(); out,_=second.communicate(timeout=5)
        self.assertNotEqual(second.returncode, 0, out)
        self.assertEqual((self.root/'state'/'snapshot.json').read_text(), 'original')
        p.terminate(); self.finish(p, 143)

class StopFailureTests(unittest.TestCase):
    def test_refused_or_unknown_stop_keeps_snapshot_and_does_not_restore_or_open(self):
        for pending in (False, True):
            for inspect_failure in (False, True):
                with self.subTest(pending=pending, inspect_failure=inspect_failure), tempfile.TemporaryDirectory() as root:
                    spec = importlib.util.spec_from_file_location('guard_under_test', GUARD)
                    guard = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(guard)
                    snapshot = pathlib.Path(root)/'snapshot.json'
                    if pending: snapshot.write_text('original')
                    calls = []
                    def run(argv, **kwargs):
                        calls.append(argv)
                        if argv[0] == '/usr/bin/pgrep':
                            return Mock(returncode=2 if inspect_failure else 0, stdout='12345\n')
                        if argv[:2] == ['helper', 'snapshot']: snapshot.write_text('original')
                        return Mock(returncode=0)
                    ticks = itertools.count()
                    with patch.object(sys, 'argv', ['guard', '--state-tool', 'helper', '--state-dir', root,
                        '--relaunch-app', '/fake/VoiceInput.app', '--', 'worker']), \
                        patch.object(guard.subprocess, 'run', side_effect=run), \
                        patch.object(guard.subprocess, 'Popen') as child, \
                        patch.object(guard.os, 'kill'), patch.object(guard.time, 'sleep'), \
                        patch.object(guard.time, 'monotonic', side_effect=lambda: next(ticks)), \
                        patch.object(guard.signal, 'signal'):
                        self.assertEqual(guard.main(), 1)
                    self.assertTrue(snapshot.exists(), 'original settings must remain recoverable')
                    self.assertEqual(snapshot.read_text(), 'original')
                    self.assertFalse(child.called)
                    self.assertFalse(any(c[:2] == ['helper', 'restore'] for c in calls))
                    self.assertFalse(any(c[0] == '/usr/bin/open' for c in calls))

    def test_failed_restore_after_confirmed_stop_does_not_reopen_app(self):
        with tempfile.TemporaryDirectory() as root:
            spec=importlib.util.spec_from_file_location('guard_restore_test', GUARD)
            guard=importlib.util.module_from_spec(spec);spec.loader.exec_module(guard)
            snapshot=pathlib.Path(root)/'snapshot.json';snapshot.write_text('original')
            calls=[]
            def run(argv, **kwargs):
                calls.append(argv)
                if argv[0]=='/usr/bin/pgrep': return Mock(returncode=1,stdout='')
                if argv[:2]==['helper','restore']: raise subprocess.CalledProcessError(1,argv)
                return Mock(returncode=0)
            with patch.object(sys,'argv',['guard','--state-tool','helper','--state-dir',root,
                '--relaunch-app','/fake/VoiceInput.app','--','worker']), \
                patch.object(guard.subprocess,'run',side_effect=run), \
                patch.object(guard.subprocess,'Popen') as child, patch.object(guard.signal,'signal'):
                self.assertEqual(guard.main(),1)
            self.assertEqual(snapshot.read_text(),'original')
            self.assertFalse(child.called)
            self.assertFalse(any(c[0]=='/usr/bin/open' for c in calls))

if __name__=='__main__': unittest.main()
