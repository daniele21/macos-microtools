"""Real macOS guard process test with a synthetic tunnel executable, no network."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

app = Path(sys.argv[1]).resolve()

with tempfile.TemporaryDirectory(prefix="pausio worker ") as temp:
    root = Path(temp)
    fake = root / "fake tunnel-client"
    fake.write_text(
        '#!/bin/sh\n'
        'test "$1" = run && test "$2" = --profile && test "$3" = pausio || exit 65\n'
        'test "$5" = 127.0.0.1:0 || exit 65\n'
        'test "$CONTROL_PLANE_API_KEY" = fixture-only || exit 65\n'
        'printf "%s" "http://127.0.0.1:32123" > "$7"\n'
        'trap "exit 0" TERM\n'
        'while :; do /bin/sleep 0.1; done\n'
    )
    fake.chmod(0o700)
    env = dict(os.environ, CONTROL_PLANE_API_KEY="fixture-only")
    for attempt in range(2):
        health = root / f"health-{attempt}.url"
        command = [str(app), "--worker", str(fake), "pausio", str(health)]
        worker = subprocess.Popen(command, stdin=subprocess.PIPE, env=env)
        try:
            until = time.monotonic() + 8
            while not health.exists() and worker.poll() is None and time.monotonic() < until:
                time.sleep(0.05)
            assert health.read_text() == "http://127.0.0.1:32123"
            duplicate = subprocess.run(command, input=b"", env=env, timeout=8)
            assert duplicate.returncode == 75, duplicate.returncode
            # Closing the parent's pipe is also what happens on UI process death.
            worker.stdin.close()
            assert worker.wait(timeout=8) == 0
        finally:
            if worker.stdin and not worker.stdin.closed:
                worker.stdin.close()
            if worker.poll() is None:
                worker.wait(timeout=8)
    broken = root / "nonexistent"
    result = subprocess.run([str(app), "--worker", str(broken), "pausio", str(root / "failed")],
                            input=b"", env=env, timeout=8)
    assert result.returncode == 64
print("Worker lifecycle: launch, duplicate denial, disconnect, restart and bad executable passed.")
