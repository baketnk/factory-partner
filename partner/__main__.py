import sys
import time
import tomllib
import json
from .game import Game, Rejected
from .policy import select, PROMPT
from . import models
from .routines import Book, HELP
from pathlib import Path


def demo(game):
    before = game.call("brief")
    print("Spawned:", before, flush=True)
    action = select(
        game,
        before,
        {"options": [{"action": "craft", "recipe": "iron-gear-wheel", "count": 1}]},
    )
    receipt = game.act(action)
    after = game.call("brief")
    print("Receipt:", receipt, "Inventory:", after["inventory"], flush=True)
    if not (
        receipt["status"] == "completed"
        and after["tick"] > before["tick"]
        and after["inventory"]["iron-gear-wheel"] == 1
        and after["inventory"]["iron-plate"] == before["inventory"]["iron-plate"] - 2
    ):
        raise RuntimeError("Craft did not finish as expected")
    scene(game, 0)
    book = Book()
    book.define("hold", [dict(action="wait", seconds=1)])
    test = book.run(game, after, "hold", 0, 0, headless=True)
    if test["status"] != "completed":
        raise RuntimeError("routine failed")
    print("PASS: registered and ran a new routine without restarting")
    game.call("say", message="One gear made. Ready to play.")
    print("PASS: real craft, elapsed ticks, inventory debit, game chat", flush=True)


def scene(game, after):
    state = game.call("brief", after=after)
    state["targets"] = []
    if state.get("position"):
        for kind in ("resource", "tree"):
            result = game.call(
                "query",
                name="find_entities",
                params={"force": "any", "type": kind, "radius": 40, "limit": 5},
            )
            state["targets"].extend(result.get("entities") or [])
    return state


def turn(game, cfg, state, book=None):
    if book is not None:
        state["tools"] = book.tools
    plan = models.complete(
        cfg["primary"], PROMPT + (HELP if book is not None else ""), state
    )
    if book is not None and "define" in plan:
        now = game.call("brief", after=state["chat_id"])
        if not now.get("players") or now["chat_id"] != state["chat_id"]:
            return dict(status="interrupted")
        book.define(plan["define"], plan.get("steps"))
        game.call("say", message="Learned tool: " + plan["define"])
        return dict(defined=plan["define"])
    if book is not None and "use" in plan:
        return book.run(game, state, plan["use"], plan.get("x"), plan.get("y"))
    if plan.get("done") is True:
        return {"status": "done"}
    decide = None
    if "decision" in cfg:

        def decide(payload, choices):
            return models.choose(cfg["decision"], payload, choices)

    action = select(game, state, plan, decide)
    latest = game.call("brief", after=state["chat_id"])
    if (
        not latest.get("players")
        or latest["chat_id"] != state["chat_id"]
        or latest.get("position") != state.get("position")
    ):
        return {
            "status": "skipped",
            "detail": "player left, new chat or character moved",
        }
    speech = plan.get("say")
    if (
        isinstance(speech, str)
        and speech
        and speech.isprintable()
        and not set("[]") & set(speech)
    ):
        game.call("say", message=speech[:150])
    result = dict(selected=action, receipt=game.act(action))
    if action["action"] == "construct":
        details = game.call("construction_status", job_id=action["job_id"], limit=1)
        result["start"] = details["entries"][0]["placement"]
    return result


def play(game, cfg):
    book = Book(Path(".local-game/play") / ("tools-" + game.world + ".json"))
    after = game.call("brief")["chat_id"]
    left = 0
    history = []
    requests = 0
    goal = ""
    print(
        "Waiting. Type !bot followed by a goal in game. !bot stop pauses future turns.",
        flush=True,
    )
    while True:
        time.sleep(1)
        state = game.call("brief", after=after)
        if not state.get("players"):
            left = 0
            continue
        if state.get("messages"):
            after = state["chat_id"]
            goal = state["messages"][-1].strip()
            history = []
            left = 0 if goal.lower() == "stop" or not goal else cfg["steps"]
        if not left or not state.get("position"):
            continue
        state = scene(game, after)
        if state["chat_id"] != after:
            after = state["chat_id"] if not state.get("messages") else after
            continue
        state.update(
            goal=goal, recent=history[-4:], style=cfg.get("style", ""), steps_left=left
        )
        if goal == "tools":
            game.call("say", message="Tools: " + (", ".join(book.tools) or "none yet"))
            left = 0
            continue
        if goal.startswith("run "):
            left = 0
            try:
                _, name, x, y = goal.split()
                print(book.run(game, state, name, float(x), float(y)), flush=True)
            except (ValueError, Rejected) as e:
                print("Tool stopped:", e, flush=True)
            continue
        left -= 1
        requests += 1
        try:
            result = turn(game, cfg, state, book)
        except (ValueError, Rejected, models.ModelError) as e:
            result = {"error": str(e)[:200]}
            if isinstance(e, models.ModelError):
                left = 0
        if result.get("status") in ("done", "incomplete", "completed", "interrupted"):
            left = 0
        history.append(result)
        print(json.dumps(result), flush=True)
        if requests >= cfg["limit"]:
            game.call(
                "say", message="Turn budget reached. Restart the server to continue."
            )
            return


def main(mode):
    cfg = {}
    if mode == "play":
        with open("partner.toml", "rb") as f:
            cfg = tomllib.load(f)
        if not (
            1 <= cfg["steps"] <= 20
            and 1 <= cfg["limit"] <= 200
            and cfg["primary"]["model"]
        ):
            raise ValueError("Check partner.toml")
    elif mode not in ("demo", "agent"):
        raise ValueError("Use demo or play")
    game = Game()
    game.start(cfg.get("name", "Partner"))
    try:
        if mode == "agent":
            from .agent import serve

            serve(
                game,
                Book(Path(".local-game/play") / ("tools-" + game.world + ".json")),
                scene,
            )
        elif mode == "demo":
            demo(game)
        else:
            play(game, cfg)
    finally:
        game.stop()


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except KeyboardInterrupt:
        pass
