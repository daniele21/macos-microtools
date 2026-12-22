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
        'if test "$1" = run && test "$2" = --help; then\n'
        '  test -z "$CONTROL_PLANE_API_KEY" || exit 66\n'
        '  printf "%s\\n" --profile --health.listen-addr --health.url-file --health.show-details --allow-remote-ui --open-web-ui\n'
        '  exit 0\n'
        'fi\n'
        'test "$1" = run && test "$2" = --profile && test "$3" = pausio || exit 65\n'
        'test "$5" = 127.0.0.1:0 || exit 65\n'
        'test "$CONTROL_PLANE_API_KEY" = fixture-only || exit 65\n'
        'for arg in "$@"; do case "$arg" in --admin-ui.*) exit 67;; esac; done\n'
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
            assert health.exists(), f"worker exited or timed out before fixture URL (exit={worker.poll()})"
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
    unsupported = root / "unsupported-client"
    unsupported.write_text('#!/bin/sh\nprintf "%s\\n" --profile\n')
    unsupported.chmod(0o700)
    result = subprocess.run([str(app), "--worker", str(unsupported), "pausio", str(root / "unsupported")],
                            input=b"", env=env, timeout=8)
    assert result.returncode == 78
    broken = root / "nonexistent"
    result = subprocess.run([str(app), "--worker", str(broken), "pausio", str(root / "failed")],
                            input=b"", env=env, timeout=8)
    assert result.returncode == 64
print("Worker lifecycle: launch, duplicate denial, disconnect, restart and bad executable passed.")

