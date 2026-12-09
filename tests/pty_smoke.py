"""Run after `zig build`: python3 tests/pty_smoke.py (macOS or Linux)."""

from __future__ import annotations

import fcntl
import os
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import termios
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / "zig-out/bin/cartty"
BLOCK = "▀".encode()


def take_terminal() -> None:
    # cartty opens /dev/tty, not just stdin. Make the slave its controlling TTY.
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


def take_terminal_ignoring_hup() -> None:
    take_terminal()
    signal.signal(signal.SIGHUP, signal.SIG_IGN)  # Survives exec, like nohup.


def supervise(args: list[str]) -> int:
    # macOS revokes the slave when its session leader exits. Keep the session
    # alive until cartty is reaped and we have checked the actual slave modes.
    before = termios.tcgetattr(0)
    with subprocess.Popen(args) as cartty:
        Path("cartty.pid").write_text(str(cartty.pid))
        status = cartty.wait()
    after = termios.tcgetattr(0)
    if after != before:
        raise AssertionError(f"TTY not restored: {before!r} -> {after!r}")
    return status


class PtySmoke(unittest.TestCase):
    def setUp(self) -> None:
        if not BINARY.is_file():
            self.fail(f"Missing {BINARY}. Run zig build first.")
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.master, self.slave = pty.openpty()
        self.addCleanup(self.close_master)
        self.addCleanup(os.close, self.slave)
        self.resize(24, 80)
        self.pending = bytearray()

    def close_master(self) -> None:
        if self.master != -1:
            os.close(self.master)
            self.master = -1

    def resize(self, rows: int, cols: int, xpixel: int = 0, ypixel: int = 0) -> None:
        # The kernel also delivers SIGWINCH to the foreground process group.
        fcntl.ioctl(
            self.slave,
            termios.TIOCSWINSZ,
            struct.pack("HHHH", rows, cols, xpixel, ypixel),
        )

    def launch(
        self,
        suffix: str,
        *options: str,
        fixture: str = "pulse",
        auto: bool = False,
        kitty: bool = False,
        ignore_hup: bool = False,
        supervised: bool = True,
        audio: bool = False,
        stdout: int | None = None,
        stderr: int | None = None,
    ) -> Path:
        self.fixture = ROOT / "tests/fixtures" / f"{fixture}.{suffix}"
        cart = self.home / self.fixture.name
        shutil.copyfile(self.fixture, cart)
        supervisor = [sys.executable, Path(__file__).resolve(), "--supervise"]
        self.proc = subprocess.Popen(
            [
                *(supervisor if supervised else []),
                BINARY,
                *([] if auto else ["--backend", "halfblock"]),
                *([] if audio else ["--no-audio"]),
                "--hud",
                "--data-dir",
                self.home,
                *options,
                cart,
            ],
            stdin=self.slave,
            stdout=self.slave if stdout is None else stdout,
            stderr=self.slave if stderr is None else stderr,
            preexec_fn=take_terminal_ignoring_hup if ignore_hup else take_terminal,
            cwd=self.home,
            env={**os.environ, "TERM": "xterm-256color", "HOME": str(self.home)},
        )
        self.addCleanup(self.reap)
        self.expect(b"\x1b[?1049h")
        self.expect(b"\x1b[?25l")
        self.assertFalse(
            termios.tcgetattr(self.slave)[3] & (termios.ECHO | termios.ICANON)
        )
        if kitty:
            # Simulate a graphics terminal that supports direct RGB, not shm.
            self.expect(b"\x1b_Ga=q,i=31")
            os.write(self.master, b"\x1b_Gi=31;OK\x1b\\\x1b[?62;c")
        else:
            self.expect(b"\x1b[38;2;")
            if not auto:
                self.expect(BLOCK)
        return cart

    def reap(self) -> None:
        if self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGKILL)
        self.proc.wait(timeout=5)

    def expect(self, token: bytes) -> None:
        deadline = time.monotonic() + 8
        while (index := self.pending.find(token)) == -1:
            self.pending = self.pending[-max(512, len(token)) :]
            remaining = deadline - time.monotonic()
            # The test owns a slave descriptor, so do not rely on EOF.
            if remaining <= 0 or not select.select([self.master], [], [], remaining)[0]:
                self.fail(
                    f"Expected {token!r}, exit={self.proc.poll()}, last output={self.pending[-500:]!r}"
                )
            self.pending.extend(os.read(self.master, 65536))
        del self.pending[: index + len(token)]

    def hud(self, row: int, console: bytes) -> None:
        self.expect(f"\x1b[{row};1H".encode())
        self.expect(console + b" | halfblock | ")
        self.expect(b"muted")
        self.expect(BLOCK)  # The moving fixture produced another frame after its HUD.

    def restored(self) -> None:
        self.expect(b"\x1b[?25h")
        self.expect(b"\x1b[?1049l")
        self.assertEqual(self.proc.wait(timeout=5), 0)

    def test_auto_kitty_on_non_aligned_terminal(self) -> None:
        # Cell dimensions do not divide either the native or doubled PICO-8 size.
        self.resize(20, 50, 301, 281)
        self.launch("p8", auto=True, kitty=True)
        self.expect(b"\x1b_Ga=T,")
        self.expect(b"s=256,v=256,")
        self.expect(b"pico8 | kitty | ")
        os.write(self.master, b"\x11")
        self.restored()

    def test_text_terminal_defaults_to_quadrants_without_display_flags(self) -> None:
        self.launch("p8", auto=True)
        self.expect(b"pico8 | quadrant | ")
        self.resize(32, 96)
        self.expect(b"\x1b[32;1H")
        self.expect(b"pico8 | quadrant | ")
        os.write(self.master, b"\x11")
        self.restored()

    def test_pico_resize_ctrl_q(self) -> None:
        self.launch("p8")
        self.hud(24, b"pico8")
        self.resize(32, 96)
        self.hud(32, b"pico8")
        os.write(self.master, b"\x11")
        self.restored()

    def test_pico_c_reaches_cart_as_o_not_quit(self) -> None:
        self.launch("p8", fixture="input-check")
        self.expect(b"pico8 | halfblock | ")
        os.write(self.master, b"c")
        # The cartridge paints an indicator PICO-8 green only when btn() is true.
        self.expect(b"2;0;228;54")
        os.write(self.master, b"\x11")
        self.restored()

    def test_pico_watch_with_redirected_streams(self) -> None:
        out = self.home / "stdout"
        err = self.home / "stderr"
        with out.open("wb") as stdout, err.open("wb") as stderr:
            self.launch(
                "p8", "--watch", fixture="stream-check",
                stdout=stdout.fileno(), stderr=stderr.fileno(),
            )
        self.assertEqual(out.read_bytes(), b"host message\nscreen message\n")
        self.assertEqual(err.read_bytes(), b"")
        os.write(self.master, b"c")
        self.expect(b"Error in main loop")
        os.write(self.master, b"\x11")
        self.restored()
        (diagnostic,) = err.read_bytes().splitlines()
        self.assertIn(b"missing_after_input", diagnostic)
        self.assertNotIn(b"\x1b", diagnostic)

    def test_inherited_ignored_sighup_restores_terminal(self) -> None:
        self.launch("p8", ignore_hup=True)
        os.kill(int((self.home / "cartty.pid").read_text()), signal.SIGHUP)
        self.restored()

    def test_master_close_with_audio_terminates_cartty(self) -> None:
        # Wait on cartty itself. A session supervisor could die on hangup while
        # cartty remained stuck shutting down audio with no terminal attached.
        self.launch("p8", supervised=False, audio=True, ignore_hup=True)
        self.assertIsNone(self.proc.poll())
        self.close_master()
        self.proc.wait(timeout=5)  # A disconnected slave may return an I/O error.

    def test_tic_watch_recovers_sigterm(self) -> None:
        cart = self.launch("tic", "--watch")
        self.hud(24, b"tic80")
        cart.unlink()
        self.expect(b"FileNotFound")
        staging = cart.with_suffix(".tmp")
        shutil.copyfile(self.fixture, staging)
        staging.replace(cart)
        self.hud(24, b"tic80")
        os.kill(int((self.home / "cartty.pid").read_text()), signal.SIGTERM)
        self.restored()


if __name__ == "__main__":
    if sys.argv[1:2] == ["--supervise"]:
        sys.exit(supervise(sys.argv[2:]))
    unittest.main(verbosity=2)
