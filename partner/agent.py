"""Single-controller, same-user IPC. The caller supplies data, not commands."""

import json
import socket
from pathlib import Path
from .game import Rejected
from .policy import select

SOCKET = ".local-game/play/partner.sock"


def handle(game, book, req, scene):
    op = req["op"]
    from .survey import FIELDS, survey

    if op in FIELDS:
        return survey(game, op, **{k: v for k, v in req.items() if k != "op"})
    if op == "map":
        from .charted_map import observe

        return observe(game, **{k: v for k, v in req.items() if k != "op"})
    if op == "targets":
        import tomllib
        from .production import targets, report

        cfg = Path("partner.toml")
        goals = targets(tomllib.loads(cfg.read_text()) if cfg.exists() else {})
        return report(game, goals, game.call("brief").get("position"))
    if op == "look":
        return scene(game, req.get("after", 0))
    if op == "research":
        if req.get("name"):
            game.call("select_research", technology=req["name"], if_idle=True)
        return game.call("science")
    if op == "say":
        text = req["message"]
        if (
            not isinstance(text, str)
            or not 1 <= len(text) <= 150
            or not text.isprintable()
            or set("[]") & set(text)
        ):
            raise ValueError("plain text only (1..150)")
        return game.call("say", message=text)
    if op == "tools":
        return book.tools
    if op == "learn":
        book.define(req["name"], req["steps"])
        return {"learned": req["name"]}
    if op == "act":
        action = select(game, scene(game, 0), {"options": [req["option"]]})
        return game.act(action)
    if op == "run":
        return book.run(
            game, game.call("brief"), req["name"], req["x"], req["y"], headless=True
        )
    raise ValueError("Unknown command")


def serve(game, book, scene):
    path = Path(SOCKET)
    if path.is_socket():
        path.unlink()
    with socket.socket(socket.AF_UNIX) as server:
        server.bind(SOCKET)
        path.chmod(0o600)
        server.listen(2)
        print("Agent ready. Run python3 bot.py look", flush=True)
        try:
            while True:
                with server.accept()[0] as conn:
                    conn.settimeout(5)
                    try:
                        line = conn.makefile("rb").readline(8193)
                        if not line.endswith(b"\n") or len(line) > 8192:
                            raise ValueError("invalid frame")
                        data = json.loads(line)
                        if data.get("op") == "shutdown":
                            conn.sendall(b'{"result":"stopping"}\n')
                            return
                        answer = {"result": handle(game, book, data, scene)}
                    except (
                        Rejected,
                        ValueError,
                        TypeError,
                        KeyError,
                        AttributeError,
                        RecursionError,
                    ) as exc:
                        answer = {"error": str(exc)}
                    except socket.timeout:
                        continue
                    try:
                        conn.sendall(json.dumps(answer).encode() + b"\n")
                    except OSError:
                        pass
        finally:
            path.unlink(missing_ok=True)
