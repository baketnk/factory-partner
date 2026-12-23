from . import record
import json
import os
import time
import uuid

from .rcon import Rcon


class Rejected(RuntimeError):
    """The game refused an operation. Transport errors are handled separately."""


class Game:
    world = None

    def __init__(self, transport=None):
        self.transport = transport or Rcon(
            "127.0.0.1",
            int(os.environ.get("PARTNER_RCON_PORT", "27015")),
            os.environ["PARTNER_RCON_PASSWORD"],
        )
        self.lease = uuid.uuid4().hex

    def call(self, method, **params):
        key = uuid.uuid4().hex
        request = dict(
            id=key,
            lease=self.lease,
            method=method,
            params=params,
            expected_world_id=self.world,
        )
        response = json.loads(
            self.transport.command(
                "/partner-rpc " + json.dumps(request, allow_nan=False)
            )
        )
        if record.path:
            record.rpc(method,params,response.get('result') if response['ok'] else {'status':'rejected'})
        if not response["ok"]:
            raise Rejected(response["error"])
        return response["result"]

    def start(self, label):
        info = self.call("ping")
        if info.get("mod_version") != "0.2.2":
            raise RuntimeError("Expected factory-partner 0.2.2")
        self.world = self.call("enable", enabled=True, label=label)["world_id"]

    def stop(self):
        self.call("enable", enabled=False)

    def act(self, action, timeout=195):
        from .survey import FIELDS, survey

        if action["action"] == "watch":
            return dict(status="observed", data=self.call("watch", x=action["x"], y=action["y"]))
        if action["action"] in FIELDS:
            return dict(status="observed", data=survey(self, **action))
        end = time.monotonic() + timeout
        result = self.call("action", **action)
        while result["status"] == "running":
            if time.monotonic() > end:
                raise TimeoutError("No terminal receipt; stopping controller")
            time.sleep(0.2)
            result = self.call("result", id=result["id"])
        if result["status"] == "unknown":
            raise RuntimeError("Lost receipt; check the save before resuming")
        return result
