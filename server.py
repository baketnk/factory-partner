#!/usr/bin/env python3
"""Run a local Space Age server or package the Factory Partner mod (Linux)."""

import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
from partner.fetch import BINARY, fetch
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parent
MOD = "factory-partner"
VERSION = "0.2.2"
ARCHIVE = f"{MOD}_{VERSION}"
LOCAL = "127.0.0.1"


def pack(target):
    source = ROOT / "mod"
    info = json.loads((source / "info.json").read_text())
    if (info["name"], info["version"]) != (MOD, VERSION):
        raise RuntimeError(f"mod/info.json must identify {MOD} {VERSION}")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            with ZipFile(stream, "w", ZIP_DEFLATED) as archive:
                for path in sorted(source.rglob("*")):
                    relative = path.relative_to(source)
                    if (
                        path.is_file()
                        and not path.is_symlink()
                        and not any(part.startswith(".") for part in relative.parts)
                    ):
                        archive.write(path, f"{ARCHIVE}/{relative.as_posix()}")
            stream.close()
            temporary.replace(target)
        finally:
            temporary.unlink(missing_ok=True)


def installation(override):
    if not override and BINARY.is_file():
        override = BINARY
    home = Path.home()
    steam = Path(os.environ.get("XDG_DATA_HOME") or home / ".local/share") / "Steam"
    candidates = (
        [override]
        if override
        else [
            root / "steamapps/common/Factorio/bin/x64/factorio"
            for root in (
                steam,
                home / ".local/share/Steam",
                home / ".steam/steam",
                home / ".var/app/com.valvesoftware.Steam/data/Steam",
            )
        ]
    )
    for path in candidates:
        binary = path.expanduser().resolve()
        data = binary.parents[2] / "data" if len(binary.parents) >= 3 else None
        if (
            binary.is_file()
            and os.access(binary, os.X_OK)
            and data is not None
            and (data / "space-age/info.json").is_file()
        ):
            return binary, data
    raise RuntimeError(
        "Factorio with Space Age not found; use --factorio /path/to/bin/x64/factorio"
    )


@contextmanager
def state_directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        yield fd
    finally:
        os.close(fd)


def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as sock:
        sock.bind((LOCAL, 0))
        return sock.getsockname()[1]


def stop(process, timeout, sig=signal.SIGTERM):
    if process.poll() is None:
        process.send_signal(sig)
        try:
            return process.wait(timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise RuntimeError("A child process did not shut down cleanly") from None
    return process.returncode


def run_game(mode, binary, data, run, state, game_port, *, replay=False, log=False):
    from partner.rcon import Rcon, RconError

    mods = run / "mods"
    pack(mods / f"{ARCHIVE}.zip")
    enabled = ["base", "elevated-rails", "quality", "space-age", MOD]
    if (data / "recycler/info.json").is_file():
        enabled.append("recycler")
    (mods / "mod-list.json").write_text(
        json.dumps({"mods": [{"name": name, "enabled": True} for name in enabled]})
    )
    config = run / "config.ini"
    config.write_text(f"[path]\nread-data={data}\nwrite-data={state}\n")
    settings = run / "server-settings.json"
    defaults = json.loads((data / "server-settings.example.json").read_text())
    defaults.update(
        name="Factory Partner",
        description="",
        tags=[],
        visibility={"public": False, "lan": False},
        require_user_verification=False,
        auto_pause=False,
        autosave_interval=5 if mode != "demo" else 0,
        autosave_slots=3,
        autosave_only_on_server=True,
    )
    settings.write_text(json.dumps(defaults))
    engine = [str(binary), "--config", str(config), "--mod-directory", str(mods)]
    options = dict(
        cwd=run,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    password = secrets.token_urlsafe(32)

    def failure(message):
        log = state / "factorio-current.log"
        if log.is_file():
            tail = log.read_text(errors="replace").splitlines()[-12:]
            message += "\n" + "\n".join(tail).replace(password, "<redacted>")
        return RuntimeError(message)

    save = state / "saves/world.zip"
    with state_directory(save.parent):
        if save.is_symlink():
            raise RuntimeError(f"Refusing a symlinked save: {save}")
        if replay and save.exists():
            from zipfile import ZipFile

            with ZipFile(save) as archive:
                if not any(n.endswith("/replay.dat") for n in archive.namelist()):
                    raise RuntimeError(
                        "Replay must be enabled at world creation; use a new checkout"
                    )
        if not save.exists():
            fresh = run / "new-world.zip"
            creator = subprocess.Popen(
                engine
                + ["--create", str(fresh)]
                + (["--enable-replay"] if replay else []),
                **options,
            )
            try:
                if creator.wait():
                    raise failure("Factorio could not create a fresh Space Age save")
            finally:
                stop(creator, 10)
            fresh.replace(save)

    game_port = game_port or (34197 if mode != "demo" else free_port(socket.SOCK_DGRAM))
    rcon_port = free_port(socket.SOCK_STREAM)
    server = subprocess.Popen(
        engine
        + [
            "--start-server",
            str(save),
            "--server-settings",
            str(settings),
            "--bind",
            LOCAL,
            "--port",
            str(game_port),
            "--rcon-bind",
            f"{LOCAL}:{rcon_port}",
            "--rcon-password",
            password,
        ],
        **options,
    )
    partner = None
    ready = False
    try:
        rcon = Rcon(LOCAL, rcon_port, password, timeout=1)
        deadline = time.monotonic() + 90
        while True:
            if server.poll() is not None:
                raise failure("Factorio stopped during startup")
            try:
                rcon.command("/help")
                break
            except (OSError, RconError):
                if time.monotonic() >= deadline:
                    raise failure("Timed out waiting for Factorio RCON") from None
                time.sleep(0.1)
        ready = True
        if mode != "demo":
            print(
                f"Join {LOCAL}:{game_port} via Multiplayer → Connect to address. Ctrl-C saves and stops.",
                flush=True,
            )
        env = dict(
            os.environ,
            PARTNER_EVENTS="yes" if log else "no",
            PARTNER_RCON_HOST=LOCAL,
            PARTNER_RCON_PORT=str(rcon_port),
            PARTNER_RCON_PASSWORD=password,
        )
        partner = subprocess.Popen(
            [sys.executable, "-m", "partner", mode],
            cwd=ROOT,
            env=env,
            start_new_session=True,
        )
        while server.poll() is None:
            result = partner.poll()
            if result is not None and (mode != "play" or result != 0):
                return result if result >= 0 else 128 - result
            time.sleep(0.1)
        raise failure("Factorio stopped unexpectedly")
    finally:
        # Factorio handles SIGTERM by saving the named world and exiting.
        try:
            if partner is not None:
                stop(partner, 5, signal.SIGINT)
        finally:
            was_running = server.poll() is None
            result = stop(server, 60)
            if ready and was_running and result:
                raise failure("Factorio did not shut down cleanly")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("demo", "play", "pack", "agent", "setup"))
    parser.add_argument("--factorio", type=Path, help="path to the Factorio executable")
    parser.add_argument(
        "--port", type=int, help="loopback game UDP port (play: 34197; demo: automatic)"
    )
    parser.add_argument(
        "--replay",
        action="store_true",
        help="enable Factorio replay on a fresh agent/play world",
    )
    parser.add_argument(
        "--event-log",
        action="store_true",
        help="write private JSONL action metadata to .local-game/play/logs",
    )
    args = parser.parse_args()
    if (args.replay or args.event_log) and args.command not in ("agent", "play"):
        parser.error("recording requires agent or play")
    if args.port is not None and not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")
    try:
        if args.command == "setup":
            if args.factorio is None:
                args.factorio = fetch()
            pack(ROOT / "dist" / f"{ARCHIVE}.zip")
            args.command = "demo"
        if args.command == "pack":
            target = Path("dist") / f"{ARCHIVE}.zip"
            pack(ROOT / target)
            print(target)
            return 0
        if args.command == "play" and not (ROOT / "partner.toml").is_file():
            raise RuntimeError(
                "Copy partner.example.toml to partner.toml and configure your planner first."
            )
        binary, data = installation(args.factorio)
        local = ROOT / ".local-game"
        with (
            state_directory(local),
            tempfile.TemporaryDirectory(
                prefix=f"{args.command}-", dir=local
            ) as directory,
        ):
            run = Path(directory)
            if args.command == "demo":
                return run_game("demo", binary, data, run, run, args.port)
            state = local / "play"
            with state_directory(state) as fd:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise RuntimeError(
                        "A Factory Partner play server is already running"
                    ) from None
                return run_game(
                    args.command,
                    binary,
                    data,
                    run,
                    state,
                    args.port,
                    replay=args.replay,
                    log=args.event_log,
                )
    except KeyboardInterrupt:
        return 130
    except (OSError, RuntimeError, ValueError) as error:
        print(f"server: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
