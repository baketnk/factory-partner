import contextlib
from concurrent.futures import ThreadPoolExecutor
import io
import json
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import Mock, patch
import xml.etree.ElementTree as ET

import bot
from partner.agent import handle
from partner.game import Game

SVG = {"s": "http://www.w3.org/2000/svg"}


def snapshot(chunks):
    return dict(version=1, tick=42, surface="Nauvis & <test>", center={"x": -0.5, "y": 0},
                bounds=dict(left=-2, right=1, top=-1, bottom=2), chunk_size=32,
                terrain_step=4, resource_step=8, chunks=chunks)


class MapCommand(unittest.TestCase):
    def test_rpc_rejects_unbounded_and_unexpected_inputs(self):
        for params in ({"x": 0}, {"x": float("nan"), "y": 0}, {"x": 0, "y": float("inf")},
                       {"x": False, "y": 0}, {"radius": True}, {"radius": -1}, {"radius": 3},
                       {"radius": 1.5}, {"radius": None}, {"force": "enemy"}, {"lua": "return game"}):
            with self.subTest(params=params):
                game = Mock()
                with self.assertRaises((ValueError, TypeError)):
                    handle(game, None, dict(op="map", **params), None)
                game.call.assert_not_called()

    def test_empty_chart_is_a_successful_empty_array(self):
        game = Mock()
        game.call.return_value = snapshot({})
        result = handle(game, None, {"op": "map"}, None)
        game.call.assert_called_once_with("map", radius=1)
        self.assertEqual(result["chunks"], [])

    def test_cli_prints_json_and_writes_svg_from_the_same_snapshot(self):
        chunks = [dict(cx=-1, cy=0, visible=True, pollution=20, terrain=["water"] + ["grass-1"] * 63,
                       natural={}, buildings=[dict(x=-4, y=5, type="furnace", name="stone-furnace")],
                       threats=[dict(x=-2, y=3, type="unit-spawner", name="known<spawner>")],
                       resources=[dict(x=-8, y=0, name="iron-ore", count=5, amount=125)],
                       limited=dict(buildings=True)),
                  dict(cx=0, cy=0, visible=False, pollution=0, terrain=["dirt-1"] * 64,
                       natural={}, buildings={}, threats={}, resources={}, limited={})]
        transport = Mock()
        transport.command.return_value = json.dumps(dict(ok=True, result=snapshot(chunks)))
        game = Game(transport)

        with tempfile.TemporaryDirectory() as tmp, socket.socket(socket.AF_UNIX) as server:
            sock, image = Path(tmp) / "agent.sock", Path(tmp) / "overview.svg"
            server.bind(str(sock))
            server.listen()
            server.settimeout(2)

            def reply():
                with server.accept()[0] as conn:
                    conn.settimeout(2)
                    with conn.makefile("rb") as stream:
                        req = json.loads(stream.readline())
                    result = handle(game, None, req, None)
                    conn.sendall(json.dumps({"result": result}).encode() + b"\n")
                return req

            args = ["bot.py", "map", "--center", "-0.5", "0", "--radius", "2", "--svg", str(image)]
            out = io.StringIO()
            with ThreadPoolExecutor(max_workers=1) as pool, patch.object(bot, "SOCKET", str(sock)), \
                    patch("sys.argv", args), contextlib.redirect_stdout(out):
                request = pool.submit(reply)
                bot.main()
                self.assertEqual(request.result(), dict(op="map", x=-0.5, y=0.0, radius=2))
            root = ET.parse(image).getroot()

        data = json.loads(out.getvalue())
        self.assertEqual(data["chunks"][1]["threats"], [])
        self.assertEqual(data["chunks"][0]["resources"][0]["amount"], 125)
        cmd, payload = transport.command.call_args.args[0].split(" ", 1)
        self.assertEqual(cmd, "/partner-rpc")
        rpc = json.loads(payload)
        self.assertEqual((rpc["method"], rpc["params"]), ("map", dict(x=-0.5, y=0.0, radius=2)))
        panels = root.findall("s:g/s:svg", SVG)
        self.assertEqual([pane.get("x") for pane in panels], ["-32", "0"])
        charted, fog = panels
        self.assertIsNotNone(charted.find("s:rect[@fill='#296c9b']", SVG))
        self.assertIsNotNone(charted.find("s:rect[@fill='#fd503f']", SVG))
        self.assertEqual(charted.find("s:circle[@fill='#ff54b7']/s:title", SVG).text, "known<spawner>")
        self.assertEqual(charted.find("s:circle[@fill='#aadfff']/s:title", SVG).text, "iron-ore: 125 across 5 entities")
        self.assertEqual(charted.find("s:rect[@fill='#f1f4f6']/s:title", SVG).text, "stone-furnace")
        self.assertIsNotNone(fog.find("s:rect[@stroke-dasharray]", SVG))
        self.assertIsNone(fog.find("s:circle[@fill='#ff54b7']", SVG))
        self.assertEqual(root.find("s:title", SVG).text, "Nauvis & <test> · tick 42 · charted map")
