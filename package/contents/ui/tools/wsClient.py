"""Minimal RFC 6455 WebSocket client (stdlib only), shared by lyricsFetch.py and spotifyDirect.py."""
import base64
import os
import select
import socket
import struct
import time
import urllib.parse


class SimpleWS:
    def __init__(self, url: str, stopped=None):
        """`stopped` is an optional callable; poll_messages() returns early once it is true."""
        self.stopped = stopped or (lambda: False)
        u = urllib.parse.urlparse(url)
        host = u.hostname or "127.0.0.1"
        port = u.port or 80
        path = u.path or "/"
        # The widget puts a secret in the path; helpers send it back in their first message.
        self.key = path.strip("/")
        if u.query:
            path += "?" + u.query

        self.sock = socket.create_connection((host, port), timeout=5)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n"
        ).encode("ascii")
        self.sock.sendall(req)

        # One byte at a time: anything after the blank line already belongs to the first frame.
        buf = b""
        while not buf.endswith(b"\r\n\r\n") and len(buf) < 4096:
            chunk = self.sock.recv(1)
            if not chunk:
                raise ConnectionError("WebSocket handshake closed")
            buf += chunk
        if b" 101 " not in buf.split(b"\r\n", 1)[0]:
            raise ConnectionError("WebSocket handshake rejected")
        self.sock.settimeout(None)

    @staticmethod
    def _mask(payload: bytes, mask: bytes) -> bytes:
        n = len(payload)
        if not n:
            return b""
        key = (mask * (n // 4 + 1))[:n]
        return (int.from_bytes(payload, "big") ^ int.from_bytes(key, "big")).to_bytes(n, "big")

    def send_text(self, text: str):
        self._send_frame(0x1, text.encode("utf-8"))

    def _send_frame(self, opcode: int, payload: bytes):
        n = len(payload)
        hdr = bytearray([0x80 | (opcode & 0x0F)])
        if n < 126:
            hdr.append(0x80 | n)
        elif n <= 0xFFFF:
            hdr.append(0x80 | 126)
            hdr.extend(struct.pack("!H", n))
        else:
            hdr.append(0x80 | 127)
            hdr.extend(struct.pack("!Q", n))
        mask = os.urandom(4)
        hdr.extend(mask)
        self.sock.sendall(bytes(hdr) + self._mask(payload, mask))

    def _recv_exact(self, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("WebSocket closed")
            buf.extend(chunk)
        return bytes(buf)

    def poll_messages(self, timeout_s: float):
        msgs = []
        deadline = time.monotonic() + timeout_s
        while not self.stopped():
            rem = max(0.0, deadline - time.monotonic())
            r, _, _ = select.select([self.sock], [], [], rem)
            if not r:
                break
            hdr = self._recv_exact(2)
            opcode = hdr[0] & 0x0F
            masked = (hdr[1] & 0x80) != 0
            plen = hdr[1] & 0x7F
            if plen == 126:
                plen = struct.unpack("!H", self._recv_exact(2))[0]
            elif plen == 127:
                plen = struct.unpack("!Q", self._recv_exact(8))[0]
            mask = self._recv_exact(4) if masked else b""
            payload = self._recv_exact(plen) if plen else b""
            if masked:
                payload = self._mask(payload, mask)
            if opcode == 0x8:
                raise ConnectionError("WebSocket closed by server")
            elif opcode == 0x9:
                self._send_frame(0xA, payload)
            elif opcode == 0x1:
                msgs.append(payload.decode("utf-8", errors="replace"))
            deadline = 0.0  # drain any already-buffered frames without sleeping again
        return msgs

    def close(self):
        """Finish the close handshake: every queued message reaches the widget before the socket dies."""
        try:
            self._send_frame(0x8, struct.pack("!H", 1000))
            self.sock.settimeout(0.5)
            while self.sock.recv(4096):
                pass
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass
