#!/usr/bin/env python3
"""Runs tst_backend.qml: the widget's logic with its real helpers, against a pretend player on a
private D-Bus session. Needs package/contents/ui/tools/lyricBridge (built by install.sh).

Run:  python3 -m unittest tests/test_backend.py -v
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent / "package/contents/ui/tools"
# The plain "qmltestrunner" in the PATH may be the one of Qt 5
RUNNER = next((p for p in ("/usr/lib/qt6/bin/qmltestrunner", "/usr/lib64/qt6/bin/qmltestrunner",
                           shutil.which("qmltestrunner6"), shutil.which("qmltestrunner")) if p and os.path.exists(p)), "")
SONG = {"title": "Waiting", "artist": ["Singer"], "album": "Album", "status": "Paused", "length_ms": 60000,
        "step_ms": 1000}


def missing():
    if not RUNNER or not shutil.which("dbus-run-session"):
        return "qmltestrunner or dbus-run-session missing"
    if not (TOOLS / "lyricBridge").exists():
        return "run ./install.sh first"
    if subprocess.run([sys.executable, "-c", "import dbus, gi"], capture_output=True).returncode:
        return "python-dbus or python-gobject missing"
    return ""


class BackendTests(unittest.TestCase):
    @unittest.skipIf(missing(), missing())
    def test_backend(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d / "lyrics").mkdir()
            (d / "lyrics/Singer - Song.lrc").write_text(
                "[00:05.00]First line here\n[00:15.00]Second line here\n[00:28.00]Third line here\n")
            (d / "lyrics/Singer - Other.lrc").write_text("[00:00.20]Another song\n[00:20.00]What the fuck\n")
            os.mkfifo(d / "fifo")
            env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_FORCE_STDERR_LOGGING="1",
                       **{k: str(d / v) for k, v in (("XDG_CACHE_HOME", "cache"), ("XDG_DATA_HOME", "data"),
                                                     ("XDG_CONFIG_HOME", "config"))})
            # fd 3 keeps the fifo open, so that the player does not see the end of it after one line
            script = ('exec 3<>"$1/fifo"; "$2" "$3" spotty "$4" <&3 & P=$!; sleep 1; '
                      '"$5" -input "$6"; R=$?; kill $P; exit $R')
            r = subprocess.run(["dbus-run-session", "--", "bash", "-c", script, "_", tmp, sys.executable,
                                str(HERE / "fake_player.py"), json.dumps(SONG), RUNNER, str(HERE / "tst_backend.qml")],
                               env=env, capture_output=True, text=True, timeout=180)
            self.assertFalse((d / "pwned").exists(), "a stranger could run a command")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
