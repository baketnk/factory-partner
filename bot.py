"""Use from the checkout while server.py agent is running."""

import argparse, json, socket, sys
from partner.agent import SOCKET


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    ops = cli.add_subparsers(dest="op", required=True)
    ops.add_parser("look").add_argument("--after", type=int, default=0)
    ops.add_parser("research").add_argument("name", nargs="?")
    ops.add_parser("say").add_argument("message")
    ops.add_parser("act").add_argument("option", type=json.loads)
    from partner.survey import FIELDS

    for op, fields in FIELDS.items():
        cmd = ops.add_parser(op)
        for key in fields:
            cmd.add_argument(key, type=float if key in ("x", "y") else str)
    chart = ops.add_parser("map", help="observe charted chunks on Partner's surface")
    chart.add_argument("--center", nargs=2, type=float, metavar=("X", "Y"))
    chart.add_argument("--radius", type=int, choices=range(3), default=1)
    chart.add_argument("--svg", metavar="PATH", help="also write a new SVG image")
    ops.add_parser("targets")
    ops.add_parser("tools")
    ops.add_parser("shutdown")
    learn = ops.add_parser("learn")
    learn.add_argument("name")
    learn.add_argument("steps", type=json.loads)
    run = ops.add_parser("run")
    run.add_argument("name")
    run.add_argument("x", type=float)
    run.add_argument("y", type=float)
    req = vars(cli.parse_args())
    svg = None
    if req["op"] == "map":
        svg = req.pop("svg")
        center = req.pop("center")
        if center is not None:
            req["x"], req["y"] = center
    try:
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(1000)
            client.connect(SOCKET)
            client.sendall(json.dumps(req, allow_nan=False).encode() + b"\n")
            reply = json.loads(client.makefile("rb").readline())
    except (ValueError, OSError) as e:
        sys.exit(
            f"Cannot confirm outcome ({e}); check server.py agent and inspect state before retrying."
        )
    if "error" in reply:
        sys.exit(reply["error"])
    result = reply["result"]
    if svg is not None:
        from partner.charted_map import render_svg

        try:
            image = render_svg(result)
            with open(svg, "xb") as out:
                out.write(image)
        except OSError as e:
            sys.exit(f"Cannot write map SVG: {e}")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
