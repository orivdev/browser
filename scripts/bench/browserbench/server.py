"""Loopback server for suites and fixtures, with one-time run tokens.

A page claims its token synchronously before the suite loads; a restored or
duplicate tab gets 409 and the reporter sends it to about:blank.
"""
import json
import secrets
import threading
import time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse


class State:
    def __init__(self):
        self.lock = threading.Condition()
        self.tokens, self.claimed, self.results, self.env, self.logs = {}, set(), {}, {}, []
        self.first_request = {}  # token -> wall time of the first page request (warm launch timing)

    def issue(self, label):
        token = secrets.token_hex(8)
        with self.lock:
            self.tokens[token] = label
        return token

    def wait(self, predicate, timeout):
        end = time.monotonic() + timeout
        with self.lock:
            while not predicate():
                left = end - time.monotonic()
                if left <= 0:
                    return False
                self.lock.wait(min(left, 2))
            return True


class Handler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map, ".mjs": "text/javascript",
                      ".wasm": "application/wasm", ".js": "text/javascript", ".mp4": "video/mp4"}

    def __init__(self, *args, state, **kwargs):
        self.state = state
        super().__init__(*args, **kwargs)

    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_GET(self):
        url = urlparse(self.path)
        page_token = parse_qs(url.query).get("harnessToken", [None])[0]
        if page_token:
            with self.state.lock:
                self.state.first_request.setdefault(page_token, time.time())
        if url.path == "/harness/claim":
            token = parse_qs(url.query).get("token", [""])[0]
            s = self.state
            with s.lock:
                ok = token in s.tokens and token not in s.claimed
                if ok:
                    s.claimed.add(token)
                    s.lock.notify_all()
            self.send_response(200 if ok else 409)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        super().do_GET()

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            body = {}
        s = self.state
        with s.lock:
            token = body.get("token")
            if self.path == "/harness/result":
                s.results.setdefault(token, body)
            elif self.path == "/harness/env":
                body["_received"] = time.time()
                s.env.setdefault(token, []).append(body)
            else:
                s.logs.append({"t": time.time(), "path": self.path, **body})
            s.lock.notify_all()
        self.send_response(204)
        self.end_headers()


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # A browser closing a connection mid-response (tab closed, suite navigated) is normal.
        import sys
        if isinstance(sys.exc_info()[1], (BrokenPipeError, ConnectionResetError)):
            return
        super().handle_error(request, client_address)


def start(directory):
    state = State()
    server = Server(("127.0.0.1", 0), partial(Handler, directory=str(directory), state=state))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, state
