#!/usr/bin/env python3
"""Lightweight OpenAI-compatible aggregating router for local Tailnet AI nodes.

Exposes a single localhost endpoint that aggregates GET /v1/models from all
configured upstream nodes (skipping offline ones) and proxies inference
requests to whichever node serves the requested model.

Uses only the Python standard library so it runs identically on Linux and macOS.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import http.client
import json
import logging
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import urlparse

logger = logging.getLogger("local-ai-router")

MAX_POST_BODY_BYTES = 100 * 1024 * 1024
FORCE_REFRESH_MIN_INTERVAL = 2.0

HOP_BY_HOP_HEADERS = frozenset(
    {
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
        "host",
        "content-length",
    }
)


def _open_upstream(url: str, timeout: float) -> tuple[http.client.HTTPConnection, str]:
    """Open an HTTP(S) connection to an upstream URL and return (conn, base_path)."""
    parsed = urlparse(url)
    if not parsed.hostname:
        raise ValueError(f"Invalid upstream URL (missing hostname): {url!r}")
    conn_cls = http.client.HTTPSConnection if parsed.scheme == "https" else http.client.HTTPConnection
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    base_path = parsed.path.rstrip("/")
    return conn_cls(parsed.hostname, port, timeout=timeout), base_path


class NodeRegistry:
    def __init__(
        self,
        nodes: list[dict[str, str]],
        *,
        discovery_timeout: float = 2.0,
        cache_ttl: float = 15.0,
    ) -> None:
        self.nodes = [
            {
                "name": str(n["name"]),
                "url": str(n["url"]).rstrip("/"),
            }
            for n in nodes
        ]
        self.discovery_timeout = discovery_timeout
        self.cache_ttl = cache_ttl
        self._lock = threading.Lock()
        self._refresh_lock = threading.Lock()
        self._last_refresh = 0.0
        self._models: list[dict[str, Any]] = []
        self._model_to_node: dict[str, dict[str, str]] = {}

    def _fetch_node_models(self, node: dict[str, str]) -> list[tuple[dict[str, Any], dict[str, str]]]:
        conn = None
        try:
            conn, base_path = _open_upstream(node["url"], self.discovery_timeout)
            path = f"{base_path}/models" if base_path.endswith("/v1") else f"{base_path}/v1/models"
            conn.request("GET", path, headers={"Accept": "application/json"})
            resp = conn.getresponse()
            if not (200 <= resp.status < 300):
                logger.debug("Node %s returned HTTP %s for %s", node["name"], resp.status, path)
                return []
            raw = resp.read()
            payload = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            logger.debug("Node %s unreachable (%s): %s", node["name"], node["url"], exc)
            return []
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass

        entries: list[tuple[dict[str, Any], dict[str, str]]] = []
        if isinstance(payload, dict):
            raw_data = payload.get("data")
            if isinstance(raw_data, list):
                for item in raw_data:
                    if isinstance(item, dict) and item.get("id"):
                        entries.append((item, node))
            elif isinstance(payload.get("models"), list):
                for item in payload["models"]:
                    if isinstance(item, dict):
                        mid = item.get("id") or item.get("model") or item.get("name")
                        if mid:
                            normalized = dict(item)
                            normalized.setdefault("id", mid)
                            normalized.setdefault("object", "model")
                            entries.append((normalized, node))
        return entries

    def _is_cache_fresh(self, now: float, *, force: bool) -> bool:
        if self._last_refresh <= 0:
            return False
        age = now - self._last_refresh
        if force:
            return age < FORCE_REFRESH_MIN_INTERVAL
        return age < self.cache_ttl

    def refresh(self, *, force: bool = False) -> list[dict[str, Any]]:
        now = time.monotonic()
        with self._lock:
            if self._is_cache_fresh(now, force=force):
                return list(self._models)

        with self._refresh_lock:
            now = time.monotonic()
            with self._lock:
                if self._is_cache_fresh(now, force=force):
                    return list(self._models)

            models: list[dict[str, Any]] = []
            mapping: dict[str, dict[str, str]] = {}
            seen: set[str] = set()

            with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(self.nodes))) as pool:
                futures = [pool.submit(self._fetch_node_models, node) for node in self.nodes]
                for fut in futures:
                    for item, node in fut.result():
                        mid = str(item["id"]).strip()
                        if not mid or mid in seen:
                            continue
                        seen.add(mid)
                        models.append(item)
                        mapping[mid] = node

            with self._lock:
                self._models = models
                self._model_to_node = mapping
                self._last_refresh = time.monotonic()
                return list(self._models)

    def resolve(self, model_id: str) -> tuple[dict[str, str], str] | None:
        with self._lock:
            node = self._model_to_node.get(model_id)
        if node is not None:
            return node, model_id
        for node in self.nodes:
            prefix = f"{node['name']}/"
            if model_id.startswith(prefix):
                stripped = model_id[len(prefix) :]
                if stripped:
                    return node, stripped
        self.refresh(force=True)
        with self._lock:
            node = self._model_to_node.get(model_id)
        if node is not None:
            return node, model_id
        return None

    def has_any_models(self) -> bool:
        with self._lock:
            return bool(self._models)


def make_handler(
    registry: NodeRegistry,
    proxy_timeout: float,
    stt_nodes: list[dict[str, str]] | None = None,
    stt_connect_timeout: float = 2.0,
) -> type[BaseHTTPRequestHandler]:
    ordered_stt_nodes = [
        {"name": str(n["name"]), "url": str(n["url"]).rstrip("/")}
        for n in (stt_nodes or [])
    ]

    class RouterHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            logger.info("%s - %s", self.address_string(), format % args)

        def _send_json(self, status: int, payload: dict[str, Any]) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _send_error_json(self, status: int, message: str, err_type: str = "invalid_request_error") -> None:
            self._send_json(
                status,
                {
                    "error": {
                        "message": message,
                        "type": err_type,
                        "param": None,
                        "code": status,
                    }
                },
            )

        def _write_chunk(self, data: bytes) -> None:
            if not data:
                return
            self.wfile.write(f"{len(data):x}\r\n".encode("ascii"))
            self.wfile.write(data)
            self.wfile.write(b"\r\n")
            self.wfile.flush()

        def do_GET(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/")
            if path in ("/health", "/healthz"):
                self._send_json(200, {"status": "ok"})
                return
            if path in ("/v1/models", "/models"):
                models = registry.refresh(force=False)
                self._send_json(200, {"object": "list", "data": models})
                return
            if path.startswith("/v1/models/") or path.startswith("/models/"):
                model_id = path.split("/models/", 1)[1]
                resolved = registry.resolve(model_id)
                if resolved is None:
                    self._send_error_json(404, f"Model '{model_id}' not found on any reachable node.")
                    return
                node, upstream_model_id = resolved
                node_base = urlparse(node["url"]).path.rstrip("/")
                subpath = f"/models/{upstream_model_id}" if node_base.endswith("/v1") else f"/v1/models/{upstream_model_id}"
                self._proxy(node, "GET", subpath, None, query=parsed.query)
                return
            self._send_error_json(404, f"Unknown endpoint: {path}")

        def do_POST(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            path = parsed.path
            if path.startswith("/v1/"):
                subpath = path[3:]
            else:
                subpath = path

            raw_length = self.headers.get("Content-Length")
            if raw_length is None:
                self._send_error_json(400, "Missing Content-Length header.")
                return
            try:
                length = int(raw_length)
            except ValueError:
                self._send_error_json(400, "Invalid Content-Length header.")
                return
            if length < 0:
                self._send_error_json(400, "Invalid Content-Length header.")
                return
            if length > MAX_POST_BODY_BYTES:
                self._send_error_json(
                    413,
                    f"Request body exceeds maximum size of {MAX_POST_BODY_BYTES} bytes.",
                )
                return
            body = self.rfile.read(length) if length > 0 else b""

            if subpath.rstrip("/") == "/audio/transcriptions":
                self._proxy_stt(subpath, body, query=parsed.query)
                return

            model_id = ""
            parsed_body: Any = None
            if body:
                try:
                    parsed_body = json.loads(body.decode("utf-8"))
                    if isinstance(parsed_body, dict):
                        model_id = str(parsed_body.get("model") or "").strip()
                except Exception:
                    pass

            if not model_id:
                self._send_error_json(400, "Missing 'model' field in request body.")
                return

            resolved = registry.resolve(model_id)
            if resolved is None:
                status = 404 if registry.has_any_models() else 503
                msg = (
                    f"Model '{model_id}' not found on any reachable node."
                    if status == 404
                    else f"No local AI nodes are currently reachable for model '{model_id}'."
                )
                self._send_error_json(status, msg, "service_unavailable" if status == 503 else "model_not_found")
                return

            node, upstream_model_id = resolved
            if upstream_model_id != model_id and isinstance(parsed_body, dict):
                parsed_body["model"] = upstream_model_id
                body = json.dumps(parsed_body).encode("utf-8")

            node_base = urlparse(node["url"]).path.rstrip("/")
            upstream_subpath = subpath if node_base.endswith("/v1") else f"/v1{subpath}"
            self._proxy(node, "POST", upstream_subpath, body, model_id=model_id, query=parsed.query)

        def _proxy_stt(self, subpath: str, body: bytes, *, query: str = "") -> None:
            if not ordered_stt_nodes:
                self._send_error_json(503, "No STT nodes configured.", "service_unavailable")
                return

            fwd_headers = {
                k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP_HEADERS
            }
            fwd_headers["Content-Length"] = str(len(body))
            last_err = "no nodes reachable"

            for node in ordered_stt_nodes:
                conn = None
                try:
                    conn, base_path = _open_upstream(node["url"], stt_connect_timeout)
                    conn.connect()
                    if conn.sock is not None:
                        conn.sock.settimeout(min(proxy_timeout, 60.0))
                    target_subpath = subpath if base_path.endswith("/v1") else f"/v1{subpath}"
                    target_path = f"{base_path}{target_subpath}"
                    if query:
                        target_path = f"{target_path}?{query}"
                    conn.request("POST", target_path, body=body, headers=fwd_headers)
                    resp = conn.getresponse()

                    if resp.status == 429 or resp.status >= 500:
                        last_err = f"{node['name']} returned HTTP {resp.status}"
                        logger.warning("STT node %s busy/failing (HTTP %s), trying next", node["name"], resp.status)
                        resp.read()
                        continue

                    data = resp.read()
                    self.send_response(resp.status, resp.reason)
                    for k, v in resp.getheaders():
                        if k.lower() in HOP_BY_HOP_HEADERS:
                            continue
                        self.send_header(k, v)
                    self.send_header("X-Local-AI-Node", node["name"])
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    self.wfile.flush()
                    return
                except Exception as exc:
                    last_err = f"{node['name']}: {exc}"
                    logger.warning("STT node %s unavailable (%s), trying next", node["name"], exc)
                finally:
                    if conn is not None:
                        try:
                            conn.close()
                        except Exception:
                            pass

            self._send_error_json(503, f"All STT nodes unavailable ({last_err}).", "service_unavailable")

        def _proxy(
            self,
            node: dict[str, str],
            method: str,
            subpath: str,
            body: bytes | None,
            *,
            model_id: str = "",
            query: str = "",
        ) -> None:
            fwd_headers = {
                k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP_HEADERS
            }
            if body is not None:
                fwd_headers["Content-Length"] = str(len(body))

            conn = None
            headers_sent = False
            try:
                conn, base_path = _open_upstream(node["url"], proxy_timeout)
                target_path = f"{base_path}{subpath}"
                if query:
                    target_path = f"{target_path}?{query}"
                conn.request(method, target_path, body=body, headers=fwd_headers)
                resp = conn.getresponse()

                content_length = resp.getheader("Content-Length")
                self.send_response(resp.status, resp.reason)
                for k, v in resp.getheaders():
                    if k.lower() in HOP_BY_HOP_HEADERS:
                        continue
                    self.send_header(k, v)
                self.send_header("X-Local-AI-Node", node["name"])
                if model_id:
                    prefix = f"{node['name']}/"
                    served = model_id if model_id.startswith(prefix) else f"{prefix}{model_id}"
                    self.send_header("X-Served-Model", served)
                    self.send_header("X-LiteLLM-Model-Name", served)

                if content_length is not None:
                    self.send_header("Content-Length", content_length)
                    self.end_headers()
                    headers_sent = True
                    while True:
                        chunk = resp.read(16384)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                    self.wfile.flush()
                else:
                    self.send_header("Transfer-Encoding", "chunked")
                    self.end_headers()
                    headers_sent = True
                    while True:
                        chunk = resp.read1(4096)
                        if not chunk:
                            break
                        self._write_chunk(chunk)
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
            except BrokenPipeError:
                pass
            except Exception as exc:
                logger.warning("Proxy error to %s (%s): %s", node["name"], node["url"], exc)
                if headers_sent:
                    self.close_connection = True
                    return
                try:
                    self._send_error_json(502, f"Upstream node '{node['name']}' failed: {exc}", "upstream_error")
                except Exception:
                    pass
            finally:
                if conn is not None:
                    try:
                        conn.close()
                    except Exception:
                        pass

    return RouterHandler


def main() -> int:
    parser = argparse.ArgumentParser(description="Local AI OpenAI-compatible aggregating router")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--nodes-json", required=True, help='JSON list of {"name": ..., "url": ...}')
    parser.add_argument("--stt-nodes-json", default="[]", help='Priority-ordered JSON list of STT {"name": ..., "url": ...}')
    parser.add_argument("--discovery-timeout", type=float, default=2.0)
    parser.add_argument("--cache-ttl", type=float, default=15.0)
    parser.add_argument("--proxy-timeout", type=float, default=300.0)
    parser.add_argument("--log-level", default="INFO")
    args = parser.parse_args()

    logging.basicConfig(
        level=getattr(logging, args.log_level.upper(), logging.INFO),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )

    nodes = json.loads(args.nodes_json)
    stt_nodes = json.loads(args.stt_nodes_json)
    registry = NodeRegistry(
        nodes,
        discovery_timeout=args.discovery_timeout,
        cache_ttl=args.cache_ttl,
    )
    server = ThreadingHTTPServer(
        (args.host, args.port),
        make_handler(registry, args.proxy_timeout, stt_nodes=stt_nodes),
    )
    server.daemon_threads = True
    logger.info(
        "Listening on http://%s:%d/v1 with %d LLM node(s) and %d STT node(s)",
        args.host,
        args.port,
        len(nodes),
        len(stt_nodes),
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
