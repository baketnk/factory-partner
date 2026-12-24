"""Supported synchronous Python client for the local Factory Partner agent socket."""

import json
import socket
from pathlib import Path

from .agent import SOCKET
from .survey import FIELDS


class AgentError(RuntimeError):
    """The agent returned an error instead of a result."""


class OutcomeUnknown(RuntimeError):
    """No trustworthy reply after sending began. Inspect before issuing another action."""


class Client:
    def __init__(self, path=SOCKET, *, timeout=1000):
        self.path = Path(path).absolute()
        self.timeout = timeout

    def _request(self, op, **params):
        frame = json.dumps(dict(op=op, **params), allow_nan=False).encode() + b"\n"
        if len(frame) > 8192:
            raise ValueError("agent request exceeds 8192 bytes")
        with socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(self.timeout)
            conn.connect(str(self.path))  # An OS error here means nothing was sent.
            try:
                conn.sendall(frame)
                with conn.makefile("rb") as stream:
                    line = stream.readline()
                if not line.endswith(b"\n"):
                    raise ValueError("incomplete reply")
                reply = json.loads(line)
                if not isinstance(reply, dict) or set(reply) not in ({"error"}, {"result"}):
                    raise ValueError("invalid reply envelope")
            except (OSError, ValueError) as exc:
                raise OutcomeUnknown(f"No confirmed {op} reply; inspect before retrying") from exc
        if "error" in reply:
            raise AgentError(reply["error"])
        return reply["result"]

    def look(self, *, after=0):
        return self._request("look", after=after)

    def act(self, action, **fields):
        """Issue one policy-checked action and return its receipt, including failures."""
        return self._request("act", option=dict(action=action, **fields))

    def survey(self, action, **fields):
        if action not in FIELDS or set(fields) != set(FIELDS[action]):
            raise ValueError("unexpected survey action or fields")
        return self._request(action, **fields)

    def research(self, name=None):
        return self._request("research", name=name)

    def say(self, message):
        return self._request("say", message=message)

    def targets(self):
        return self._request("targets")

    def tools(self):
        return self._request("tools")

    def learn(self, name, steps):
        return self._request("learn", name=name, steps=steps)

    def run(self, name, x, y):
        return self._request("run", name=name, x=x, y=y)

    def shutdown(self):
        return self._request("shutdown")
