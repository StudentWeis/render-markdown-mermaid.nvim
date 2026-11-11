"""Verify real terminal cells and mode/toggle cleanup using only the stdlib."""

import errno
import fcntl
import json
import os
import pty
import select
import struct
import subprocess
import tempfile
import termios
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    with tempfile.TemporaryDirectory(prefix="mermaid-screen-") as directory:
        report = Path(directory) / "screen.json"
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        process = subprocess.Popen(
            [
                os.environ.get("NVIM", "nvim"),
                "-u",
                str(ROOT / "tests/terminal.lua"),
                "-i",
                "NONE",
                "-n",
                str(ROOT / "tests/fixtures/sequence.md"),
            ],
            cwd=ROOT,
            stdin=slave,
            stdout=slave,
            stderr=slave,
            env={
                **os.environ,
                "TERM": "xterm-256color",
                "MERMAID_SCREEN_REPORT": str(report),
            },
        )
        os.close(slave)
        output = bytearray()
        pending = b""
        replies = {
            b"\x1b]11;?": b"\x1b]11;rgb:ffff/ffff/ffff\x1b\\",
            b"\x1b[5n": b"\x1b[0n",
            b"\x1b[c": b"\x1b[?1;2c",
        }
        try:
            deadline = time.monotonic() + 15
            while process.poll() is None and time.monotonic() < deadline:
                if not select.select([master], [], [], 0.05)[0]:
                    continue
                try:
                    chunk = os.read(master, 65536)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    break
                if not chunk:
                    break
                output.extend(chunk)
                data = pending + chunk
                for query, reply in replies.items():
                    for _ in range(data.count(query)):
                        os.write(master, reply)
                # Queries can straddle reads. Retain only an incomplete prefix.
                pending = b""
                for query in replies:
                    for size in range(1, len(query)):
                        if data.endswith(query[:size]) and size > len(pending):
                            pending = data[-size:]
            process.wait(timeout=max(0.1, deadline - time.monotonic()))
            assert process.returncode == 0, output.decode(errors="replace")[-6000:]
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            os.close(master)
        data = json.loads(report.read_text())
        for key in ("preview", "reenabled"):
            screen = data[key]
            assert "┌───┴──┐ ┌───┴──┐" in screen, screen
            assert screen.count("用户") == 3, screen
            assert screen.count("服务") == 3, screen
            assert "请求" in screen and "返回" in screen, screen
        for key in ("disabled", "insert"):
            screen = data[key]
            assert "┌───┴──┐" not in screen, screen
            assert screen.count("用户") == 1, screen
            assert screen.count("服务") == 1, screen
        assert data["source_unchanged"], "Preview or mode change modified source"
        print(
            "PASS real terminal: Chinese footer, global toggle, insert mode, unchanged source"
        )


if __name__ == "__main__":
    main()
