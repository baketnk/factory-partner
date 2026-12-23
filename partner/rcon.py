"""Factorio RCON framing, with exact reads across TCP packet boundaries."""

import socket
import struct


class RconError(RuntimeError):
    pass


def packet(request_id, kind, text):
    body = struct.pack("<ii", request_id, kind) + text.encode("utf-8") + b"\0\0"
    if len(body) > 65535:
        raise RconError("RCON command too large")
    return struct.pack("<i", len(body)) + body


def receive_exact(sock, size):
    chunks = bytearray()
    while len(chunks) < size:
        part = sock.recv(size - len(chunks))
        if not part:
            raise RconError("RCON connection closed before a complete reply")
        chunks.extend(part)
    return bytes(chunks)


def receive(sock):
    size = struct.unpack("<i", receive_exact(sock, 4))[0]
    if not 10 <= size <= 4 * 1024 * 1024:
        raise RconError("Invalid RCON packet length")
    body = receive_exact(sock, size)
    if body[-2:] != b"\0\0":
        raise RconError("Invalid RCON terminator")
    request_id, kind = struct.unpack("<ii", body[:8])
    return request_id, kind, body[8:-2]


class Rcon:
    def __init__(self, host, port, password, timeout=10):
        self.host, self.port, self.password, self.timeout = (
            host,
            port,
            password,
            timeout,
        )

    def command(self, text):
        # No automatic mutation retry: the caller must reconcile uncertain results.
        with socket.create_connection(
            (self.host, self.port), timeout=self.timeout
        ) as sock:
            sock.settimeout(self.timeout)
            sock.sendall(packet(1, 3, self.password))
            while True:
                request_id, kind, _ = receive(sock)
                if request_id == -1:
                    raise RconError("RCON authentication failed")
                if request_id == 1 and kind == 2:
                    break
            sock.sendall(packet(2, 2, text))
            request_id, kind, result = receive(sock)
            if request_id != 2 or kind != 0:
                raise RconError("Unexpected RCON response ID/type")
            return result.decode("utf-8").strip()
