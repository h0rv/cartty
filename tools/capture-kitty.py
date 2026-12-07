# /// script
# requires-python = ">=3.13"
# dependencies = ["pillow==13.0.0"]
# ///
"""After `zig build`, run `uv run tools/capture-kitty.py` on macOS or Linux.

Shows the raster transmitted by cartty, not a terminal GUI or desktop capture.
The private PTY advertises direct Kitty graphics but not shared memory. Keep
one frame in four from Moon Mail's 128-tick loop, without resizing the RGB.
"""

import base64
import os
import pty
import select
import struct
import subprocess
import termios
import time
import zlib
from collections.abc import Iterator
from contextlib import ExitStack
from fcntl import ioctl
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "assets/moon-mail-kitty.gif"
SIZE = (256, 256)
COUNT = 32


def take_tty() -> None:
    os.setsid()
    ioctl(0, termios.TIOCSCTTY, 0)  # cartty opens /dev/tty


def packets(fd: int) -> Iterator[bytes]:
    """Yield complete Kitty APCs regardless of PTY read boundaries."""
    buf = bytearray()
    deadline = time.monotonic() + 15
    while True:
        start = buf.find(b"\x1b_G")
        if start >= 0:
            end = buf.find(b"\x1b\\", start + 3)
            if end >= 0:
                packet = bytes(buf[start + 3 : end])
                del buf[: end + 2]
                yield packet
                continue
        else:
            del buf[:-2]
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            raise TimeoutError("Missing Kitty packet")
        if not (chunk := os.read(fd, 65536)):
            raise EOFError("cartty closed its PTY")
        buf.extend(chunk)


def frames(fd: int) -> Iterator[Image.Image]:
    stream = packets(fd)
    for packet in stream:
        if packet.startswith(b"a=q,i=31,"):
            os.write(fd, b"\x1b_Gi=31;OK\x1b\\\x1b[?62;c")
            break
    for packet in stream:
        header, _, chunk = packet.partition(b";")
        fields = dict(item.split(b"=", 1) for item in header.split(b","))
        if fields.get(b"a") == b"d":
            continue
        if (
            not {b"a": b"T", b"t": b"d", b"f": b"24", b"q": b"2"}.items()
            <= fields.items()
        ):
            raise ValueError(f"Unexpected image header: {header!r}")
        if (int(fields[b"s"]), int(fields[b"v"])) != SIZE:
            raise ValueError(f"Unexpected raster size: {header!r}")
        compression = fields.get(b"o")
        encoded = bytearray(chunk)
        more = fields[b"m"]
        while more == b"1":
            header, chunk = next(stream).split(b";", 1)
            if header not in (b"q=2,m=0", b"q=2,m=1"):
                raise ValueError(f"Unexpected continuation: {header!r}")
            more = header[-1:]
            encoded.extend(chunk)
        if more != b"0" or compression not in (None, b"z"):
            raise ValueError("Unsupported Kitty transfer")
        rgb = base64.b64decode(encoded, validate=True)
        if compression:
            rgb = zlib.decompress(rgb)
        if len(rgb) != SIZE[0] * SIZE[1] * 3:
            raise ValueError("Incomplete RGB raster")
        yield Image.frombytes("RGB", SIZE, rgb)


def capture() -> list[Image.Image]:
    with ExitStack() as stack:
        home = stack.enter_context(TemporaryDirectory())
        master, slave = pty.openpty()
        stack.callback(os.close, slave)
        ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 32, *SIZE))
        cmd = [
            ROOT / "zig-out/bin/cartty",
            "--backend",
            "kitty",
            "--no-audio",
            "--no-hud",
            "--data-dir",
            home,
            ROOT / "examples/moon-mail.p8",
        ]
        master_file = stack.enter_context(os.fdopen(master, "rb", buffering=0))
        proc = subprocess.Popen(
            cmd,
            stdin=slave,
            stdout=slave,
            stderr=slave,
            preexec_fn=take_tty,
            cwd=home,
            env={"TERM": "xterm-kitty", "HOME": home},
        )
        try:
            images = []
            for i, image in enumerate(frames(master)):
                if i % 4 == 0:
                    images.append(image)
                    if len(images) == COUNT:
                        break
            os.write(master, b"\x11")  # Ctrl-Q; let cartty restore the terminal
            # Keep draining. cartty may already be writing the next large frame.
            cleanup = b"\x1b[?1049l"
            tail = b""
            deadline = time.monotonic() + 5
            while cleanup not in tail:
                left = deadline - time.monotonic()
                if left <= 0 or not select.select([master], [], [], left)[0]:
                    raise TimeoutError("Missing alternate-screen cleanup")
                tail = tail[-len(cleanup) :] + os.read(master, 65536)
            if proc.wait(timeout=5) != 0:
                raise RuntimeError("cartty exited unsuccessfully")
        finally:
            if proc.poll() is None:
                proc.kill()
                master_file.close()
            proc.wait(timeout=5)
        return images


def main() -> None:
    images = capture()
    # GIF delays are centiseconds. Round cumulative time, not each delay.
    ticks = [round(i * 4 * 100 / 60) for i in range(COUNT + 1)]
    delays = [10 * (b - a) for a, b in zip(ticks, ticks[1:])]
    with TemporaryDirectory(dir=OUTPUT.parent) as tmp:
        path = Path(tmp) / OUTPUT.name
        images[0].save(
            path, save_all=True, append_images=images[1:], duration=delays, loop=0
        )
        with Image.open(path) as gif:
            if (
                gif.n_frames != COUNT
                or gif.size != SIZE
                or path.stat().st_size >= 256 * 1024
            ):
                raise ValueError(
                    "Unexpected preview dimensions, frame count or file size"
                )
            for i, image in enumerate(images):
                gif.seek(i)
                if gif.convert("RGB").tobytes() != image.tobytes():
                    raise ValueError(f"GIF differs from transmitted frame {i}")
        path.replace(OUTPUT)
    print(
        f"{OUTPUT.name}: {COUNT} frames, {SIZE[0]}x{SIZE[1]}, {OUTPUT.stat().st_size} bytes"
    )


if __name__ == "__main__":
    main()
