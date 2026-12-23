import os
from . import record
import sys
import time
import tomllib
import json
from .game import Game, Rejected
from .policy import select, PROMPT
from . import models
from .planner import Schedule, constant_model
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
    state["research"] = game.call("science")
    return with_warnings(game, state)


def with_warnings(game, state):
    if state.get("position"):
        from .survey import survey
        try:
            alerts = survey(game, "warnings", **state["position"])
        except (ValueError, Rejected) as exc:
            alerts = {"unavailable": str(exc)[:120]}
        return {"factory_warnings": alerts, **state}
    return state


def turn(game, cfg, state, book=None):
    return _turn(game, constant_model(cfg), cfg.get("decision"), state, book)


class _StaleTurn(Exception):
    pass


def _check_turn(game, state):
    latest = game.call("brief", after=state["chat_id"])
    if (
        not latest.get("players")
        or latest["chat_id"] != state["chat_id"]
        or latest.get("position") != state.get("position")
        or latest.get("surface") != state.get("surface")
    ):
        raise _StaleTurn


def _turn(game, planner, decision, state, book):
    if book is not None:
        state["tools"] = book.tools
    plan = models.complete(planner, PROMPT + (HELP if book is not None else ""), state)
    defining = book is not None and "define" in plan
    using = book is not None and "use" in plan
    if not defining and not using and plan.get("done") is True:
        return {"status": "done"}
    try:
        _check_turn(game, state)
    except _StaleTurn:
        if defining or using:
            return dict(status="interrupted")
        return _skipped()
    if defining:
        book.define(plan["define"], plan.get("steps"))
        game.call("say", message="Learned tool: " + plan["define"])
        return dict(defined=plan["define"])
    if using:
        return book.run(game, state, plan["use"], plan.get("x"), plan.get("y"))
    decide = None
    if decision is not None:

        def decide(payload, choices):
            _check_turn(game, state)
            previous = record.role
            try:
                record.role = "decision"
                return models.choose(decision, payload, choices)
            finally:
                record.role = previous

    try:
        action = select(game, state, plan, decide)
        _check_turn(game, state)
    except _StaleTurn:
        return _skipped()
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


def _skipped():
    return {
        "status": "skipped",
        "detail": "player left, new chat or character moved",
    }


def play(game, cfg, *, schedule=None):
    if schedule is None:
        schedule = Schedule(cfg)
    book = Book(Path(".local-game/play") / ("tools-" + game.world + ".json"))
    decision = cfg.get("decision")
    from .production import targets, report
    goals = targets(cfg)
    after = game.call("brief")["chat_id"]
    left = 0
    history = []
    requests = 0
    goal = ""
    explicit = False
    print(
        "Waiting. Type !bot followed by a goal in game. !bot stop pauses future turns.",
        flush=True,
    )
    while True:
        time.sleep(1)
        state = game.call("brief", after=after)
        after = state["chat_id"]
        if not state.get("players"):
            left = 0
            continue
        if state.get("messages"):
            goal = state["messages"][-1].strip()
            if goal.lower() == 'budget':
                game.call('say', message=schedule.budget.summary())
                continue
            history.clear()
            schedule.reset()
            explicit = False
            left = 0 if goal.lower() == "stop" or not goal else cfg["steps"]
            words = goal.split(maxsplit=1)
            if words and words[0].lower() == "heavy":
                if len(words) == 1:
                    game.call("say", message="Usage: !bot heavy <goal>")
                    left = 0
                elif not schedule.remaining:
                    game.call(
                        "say", message="Heavy planner unavailable or out of turns."
                    )
                    left = 0
                else:
                    explicit, goal = True, words[1]
        if not left or not state.get("position"):
            continue
        state = scene(game, after)
        if not state.get("players"):
            after = state["chat_id"]
            left = 0
            continue
        if state["chat_id"] != after or not state.get("position"):
            continue
        state.update(
            goal=goal, recent=history[-4:], style=cfg.get("style", ""), steps_left=left
        )
        if not explicit and goal == "tools":
            game.call("say", message="Tools: " + (", ".join(book.tools) or "none yet"))
            left = 0
            continue
        if not explicit and goal.startswith("run "):
            left = 0
            try:
                _, name, x, y = goal.split()
                print(book.run(game, state, name, float(x), float(y)), flush=True)
            except (ValueError, Rejected) as e:
                print("Tool stopped:", e, flush=True)
            continue
        try:
            if goals:
                state["production"] = report(game, goals, state["position"])
            planner, heavy = schedule.take(explicit and not history)
        except ValueError as exc:
            game.call('say', message=str(exc))
            left = 0
            continue
        state['call_budget'] = schedule.budget.snapshot()
        left -= 1
        requests += 1
        record.role = "heavy" if heavy else "constant"
        record.emit("turn", number=requests)
        try:
            result = _turn(game, planner, decision, state, book)
        except (ValueError, Rejected, models.ModelError) as e:
            result = {"error": str(e)[:200]}
            if isinstance(e, models.ModelError):
                left = 0
        if result.get("status") in (
            "done",
            "incomplete",
            "completed",
            "interrupted",
            "skipped",
        ):
            left = 0
        schedule.record(heavy, result)
        result["planner"] = "heavy" if heavy else "constant"
        record.emit(
            "outcome",
            number=requests,
            status="error"
            if "error" in result
            else result.get("status", result.get("receipt", {}).get("status")),
        )
        record.role = "agent"
        history.append(result)
        print(json.dumps(result), flush=True)
        if requests >= cfg["limit"]:
            game.call(
                "say", message="Turn budget reached. Restart the server to continue."
            )
            left = 0


def main(mode):
    cfg = {}
    if mode == "play":
        with open("partner.toml", "rb") as f:
            cfg = tomllib.load(f)
        schedule = Schedule(cfg)
    elif mode not in ("demo", "agent"):
        raise ValueError("Use demo or play")
    if os.environ.get("PARTNER_EVENTS") == "yes":
        record.start(".local-game/play/logs")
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
            play(game, cfg, schedule=schedule)
    finally:
        game.stop()


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except KeyboardInterrupt:
        pass
