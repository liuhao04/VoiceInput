#!/usr/bin/env python3
"""Own the audio snapshot outside the disposable test process."""
import argparse
import fcntl
import os
import re
from pathlib import Path
import signal
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--state-tool', required=True)
    parser.add_argument('--state-dir', required=True, type=Path)
    parser.add_argument('--timeout', type=float, default=90)
    parser.add_argument('--relaunch-app')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if not command or args.timeout <= 0:
        parser.error('a command and a positive timeout are required')
    args.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock = (args.state_dir/'lock').open('a')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        lock.close()
        print('Another audio route test is running', file=sys.stderr)
        return 1
    snapshot = args.state_dir/'snapshot.json'
    interrupted = 0
    def signal_received(signum, _frame):
        nonlocal interrupted
        if not interrupted:
            interrupted = signum
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal_received)

    def state(mode):
        subprocess.run([args.state_tool, mode, str(snapshot)], check=True, timeout=15)

    app_stopped = not bool(args.relaunch_app)

    def stop_app():
        nonlocal app_stopped
        if not args.relaunch_app:
            return
        app_stopped = False
        # Acquire the supervisor lock and save settings before touching a running app.
        executable = str(Path(args.relaunch_app)/'Contents/MacOS/VoiceInput')
        found = subprocess.run(['/usr/bin/pgrep', '-f', '^'+re.escape(executable)+'( |$)'],
                               text=True, capture_output=True, timeout=5)
        if found.returncode not in (0, 1):
            raise RuntimeError('Cannot inspect running app')
        pids = [int(pid) for pid in found.stdout.split()]
        for pid in pids:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        deadline = time.monotonic()+3
        while pids and time.monotonic() < deadline:
            alive = []
            for pid in pids:
                try:
                    os.kill(pid, 0)
                    alive.append(pid)
                except ProcessLookupError:
                    pass
            pids = alive
            if pids:
                time.sleep(.05)
        if pids:
            raise RuntimeError('App did not stop; refusing to start a second capture')
        app_stopped = True


    child = None
    result = 1
    restore_needed = snapshot.exists()
    try:
        # A failed restoration is retained, never overwritten by a new snapshot.
        if restore_needed:
            # A previous supervisor could have died while its worker was still alive.
            stop_app()
            state('restore')
            snapshot.unlink()
            restore_needed = False
        if not interrupted:
            state('snapshot')
            restore_needed = True
        if not interrupted:
            stop_app()
        if not interrupted:
            child = subprocess.Popen(command, start_new_session=True)
            deadline = time.monotonic() + args.timeout
            while child.poll() is None and not interrupted and time.monotonic() < deadline:
                time.sleep(.05)
            if interrupted:
                result = 128 + interrupted
            elif child.poll() is None:
                result = 124
                print('Audio route test timed out', file=sys.stderr)
            else:
                result = child.returncode if child.returncode >= 0 else 128-child.returncode
        else:
            result = 128 + interrupted
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(f'Audio route test failed: {error}', file=sys.stderr)
        result = 1
    finally:
        # Both the inherited app and our worker must be confirmed stopped.
        # Failure to inspect/stop the inherited app must never consume its snapshot.
        worker_stopped = child is None
        if child is not None:
            try:
                if child.poll() is None:
                    try:
                        os.killpg(child.pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                    try:
                        child.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        try:
                            os.killpg(child.pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                        child.wait(timeout=2)
                worker_stopped = child.poll() is not None
            except (OSError, subprocess.SubprocessError) as error:
                print(f'Worker stop failed: {error}', file=sys.stderr)
                result = 1
        safe_to_restore = app_stopped and worker_stopped
        if restore_needed and safe_to_restore:
            try:
                state('restore')
                snapshot.unlink()
                restore_needed = False
                print('Audio input device and sample rate restored', flush=True)
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                print(f'RESTORE FAILED; snapshot retained at {snapshot}: {error}', file=sys.stderr)
                result = 1
        elif restore_needed:
            print(f'Process stop unconfirmed; settings untouched, snapshot retained at {snapshot}', file=sys.stderr)
            result = 1
        if args.relaunch_app and safe_to_restore and not restore_needed:
            try:
                subprocess.run(['/usr/bin/open', args.relaunch_app], check=True, timeout=10)
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                print(f'App relaunch failed: {error}', file=sys.stderr)
                result = 1
    lock.close()
    return result


if __name__ == '__main__':
    sys.exit(main())
