import contextlib
import http.server
import json
import os
import socket
import threading
import traceback
import unittest
from unittest.mock import patch

from partner.models import ModelError, choose, complete


@contextlib.contextmanager
def endpoint(reply, *, status=200, headers=None, gate=None, ipv6=False):
    requests = []
    body = reply if isinstance(reply, bytes) else json.dumps(reply).encode()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            requests.append((self.command, self.path, self.headers, data))
            if gate is not None:
                gate.wait(2)
                return
            self.send_response(status)
            self.send_header(
                "Content-Length", str((headers or {}).get("Content-Length", len(body)))
            )
            for name, value in (headers or {}).items():
                if name != "Content-Length":
                    self.send_header(name, value)
            self.end_headers()
            self.wfile.write(body)

        do_GET = do_POST

        def log_message(self, *args):
            pass

    class Server(http.server.HTTPServer):
        address_family = socket.AF_INET6 if ipv6 else socket.AF_INET

    with Server(("::1" if ipv6 else "127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(
            target=server.serve_forever, kwargs={"poll_interval": 0.01}
        )
        thread.start()
        try:
            host = "[::1]" if ipv6 else "localhost"
            yield (
                {
                    "model": "fake",
                    "url": f"http://{host}:{server.server_port}/api?version=1",
                },
                requests,
            )
        finally:
            if gate is not None:
                gate.set()
            server.shutdown()
            thread.join()


def chat(content, **message_fields):
    return {
        "choices": [
            {
                "finish_reason": "stop",
                "message": {
                    "content": content,
                    **message_fields,
                },
            }
        ]
    }


def d3(name, probabilities):
    return {
        "answers": {"next_action": {"choice": name, "probabilities": probabilities}}
    }


class ModelTests(unittest.TestCase):
    def test_complete_posts_json_without_tools_or_proxy(self):
        with endpoint(chat('{"answer":"鉄"}')) as (config, requests):
            config["key_env"] = "FACTORY_TEST_TOKEN"
            with patch.dict(
                os.environ,
                {
                    "FACTORY_TEST_TOKEN": "fake-token",
                    "http_proxy": config["url"],
                    "no_proxy": "",
                },
            ):
                self.assertEqual(
                    complete(config, "Describe the inventory.", {"item": "鉄"}),
                    {"answer": "鉄"},
                )
        [(method, path, headers, body)] = requests
        self.assertEqual((method, path), ("POST", "/api?version=1"))
        self.assertEqual(headers["Authorization"], "Bearer fake-token")
        self.assertEqual(headers["Content-Type"], "application/json")
        data = json.loads(body)
        self.assertEqual(set(data), {"model", "messages"})
        self.assertEqual(data["model"], "fake")
        system, user = data["messages"]
        self.assertEqual(system["role"], "system")
        self.assertIn("Describe the inventory.", system["content"])
        self.assertEqual(user["role"], "user")
        self.assertEqual(json.loads(user["content"]), {"item": "鉄"})

    def test_ipv6_loopback(self):
        with contextlib.ExitStack() as stack:
            try:
                config, _ = stack.enter_context(endpoint(chat("{}"), ipv6=True))
            except OSError as error:
                self.skipTest(f"IPv6 loopback unavailable: {error}")
            self.assertEqual(complete(config, "Describe.", {}), {})

    def test_chat_choice(self):
        with endpoint(chat('{"choice":"smelt"}')) as (config, requests):
            self.assertEqual(choose(config, {"ore": 4}, ["wait", "smelt"]), "smelt")
        [(_, _, headers, body)] = requests
        self.assertNotIn("Authorization", headers)
        self.assertEqual(
            json.loads(json.loads(body)["messages"][1]["content"]),
            {"context": {"ore": 4}, "choices": ["wait", "smelt"]},
        )

    def test_native_d3_choice(self):
        with endpoint(d3("smelt", {"wait": 0.1, "smelt": 0.9})) as (config, requests):
            self.assertEqual(
                choose({**config, "kind": "d3"}, {"ore": 4}, ["wait", "smelt"]), "smelt"
            )
        [(_, _, _, body)] = requests
        data = json.loads(body)
        self.assertEqual(set(data), {"model", "state", "questions"})
        self.assertEqual(data["state"], {"ore": 4})
        question = data["questions"]["next_action"]
        self.assertEqual(question["type"], "choice")
        self.assertEqual(question["criteria"], {"wait": "wait", "smelt": "smelt"})

    def test_invalid_choice_inputs_do_not_send_requests(self):
        with endpoint(chat('{"choice":"wait"}')) as (config, requests):
            for choices in ([], ["wait", "wait"], [" "], [1], "wait"):
                with (
                    self.subTest(choices=choices),
                    self.assertRaisesRegex(ModelError, "Choices"),
                ):
                    choose(config, {}, choices)
            with self.assertRaisesRegex(ModelError, "backend kind"):
                choose({**config, "kind": "typo"}, {}, ["wait"])
        self.assertEqual(requests, [])

    def test_invalid_chat_choices(self):
        for answer in (
            '{"choice":"other"}',
            '{"choice":"WAIT"}',
            '{"choice":[]}',
            '{"choice":"wait","extra":1}',
            "{}",
        ):
            with self.subTest(answer=answer), endpoint(chat(answer)) as (config, _):
                with self.assertRaisesRegex(ModelError, "offered choice"):
                    choose(config, {}, ["wait"])

    def test_invalid_chat_responses(self):
        for reply in (
            b"not JSON",
            b"\xff",
            [],
            {"choices": []},
            {"choices": [None]},
            chat(None),
            chat("{}", refusal="declined"),
            chat("{}", tool_calls=[{}]),
            {"choices": [{"finish_reason": "length", "message": {"content": "{}"}}]},
            chat("```json\n{}\n```"),
            chat("[]"),
            chat('{"x":NaN}'),
            chat('{"x":1e999}'),
            chat('{"x":1,"x":2}'),
        ):
            with self.subTest(reply=reply), endpoint(reply) as (config, _):
                with self.assertRaises(ModelError):
                    complete(config, "Describe.", {})

    def test_invalid_d3_responses(self):
        for reply in (
            {"answers": []},
            d3("wait", {"wait": 1}),
            d3("wait", {"wait": 0.8, "smelt": 0.1, "other": 0.1}),
            d3("wait", {"wait": True, "smelt": 0}),
            d3("wait", {"wait": 1.1, "smelt": -0.1}),
            d3("wait", {"wait": 0.5, "smelt": 0.2}),
            d3("wait", {"wait": 0.2, "smelt": 0.8}),
            d3("other", {"wait": 0.5, "smelt": 0.5}),
            d3([], {"wait": 0.5, "smelt": 0.5}),
        ):
            with self.subTest(reply=reply), endpoint(reply) as (config, _):
                with self.assertRaises(ModelError):
                    choose({**config, "kind": "d3"}, {}, ["wait", "smelt"])

    def test_rejects_unsafe_url_before_connecting(self):
        with patch(
            "socket.create_connection",
            side_effect=AssertionError("unexpected connection"),
        ):
            for url in (
                "http://192.0.2.1/api",
                "http://localhost.example/api",
                "http://[::]/api",
                "ftp://localhost/api",
                "https://user:secret@localhost/api",
                "http://localhost:99999/api",
                "http://localhost/api#fragment",
                "\nhttp://localhost/api",
            ):
                with self.subTest(url=url), self.assertRaises(ModelError):
                    complete({"model": "fake", "url": url}, "Describe.", {})

    def test_rejects_invalid_config_and_payload_before_post(self):
        with endpoint(chat("{}")) as (config, requests):
            for override in (
                {"model": ""},
                {"timeout": 0},
                {"timeout": True},
                {"timeout": float("inf")},
                {"timeout": float("nan")},
                {"timeout": 301},
                {"key_env": ""},
            ):
                with self.subTest(override=override), self.assertRaises(ModelError):
                    complete({**config, **override}, "Describe.", {})
            for env in (
                {},
                {"FACTORY_TEST_TOKEN": ""},
                {"FACTORY_TEST_TOKEN": "a\r\nb"},
            ):
                with (
                    patch.dict(os.environ, env, clear=True),
                    self.assertRaisesRegex(ModelError, "credential"),
                ):
                    complete(
                        {**config, "key_env": "FACTORY_TEST_TOKEN"}, "Describe.", {}
                    )
            with self.assertRaisesRegex(ModelError, "not JSON serializable"):
                complete(config, "Describe.", {"quantity": float("nan")})
        self.assertEqual(requests, [])

    def test_redirect_is_not_followed_and_error_does_not_echo_secrets(self):
        for status in (302, 307, 401):
            with (
                self.subTest(status=status),
                endpoint(
                    b"fake-token echoed by server",
                    status=status,
                    headers={"Location": "/new?secret=fake-token"},
                ) as (config, requests),
                patch.dict(os.environ, {"FACTORY_TEST_TOKEN": "fake-token"}),
            ):
                with self.assertRaisesRegex(ModelError, f"HTTP {status}") as failure:
                    complete(
                        {**config, "key_env": "FACTORY_TEST_TOKEN"}, "Describe.", {}
                    )
                self.assertNotIn(
                    "fake-token", "".join(traceback.format_exception(failure.exception))
                )
                self.assertEqual(
                    [request[1] for request in requests], ["/api?version=1"]
                )

    def test_timeout_waiting_for_response(self):
        with endpoint(b"", gate=threading.Event()) as (config, requests):
            with self.assertRaisesRegex(ModelError, "timed out"):
                complete({**config, "timeout": 0.15}, "Describe.", {})
            self.assertEqual(len(requests), 1)

    def test_oversized_and_truncated_responses(self):
        with endpoint(b" " * (1024 * 1024 + 1)) as (config, _):
            with self.assertRaisesRegex(ModelError, "too large"):
                complete(config, "Describe.", {})
        with endpoint(chat("{}"), headers={"Content-Length": "2048"}) as (config, _):
            with self.assertRaisesRegex(ModelError, "declared length"):
                complete(config, "Describe.", {})


if __name__ == "__main__":
    unittest.main()
