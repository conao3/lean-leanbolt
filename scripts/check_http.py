from concurrent.futures import ThreadPoolExecutor
import json
import os
import select
import socket
import subprocess
from difflib import unified_diff
from http.client import HTTPConnection
from pathlib import Path

from jsonschema import Draft202012Validator
from openapi_spec_validator import validate

DEMO = Path(
    os.environ.get(
        "LEANBOLT_DEMO",
        str(Path(__file__).resolve().parents[1] / ".lake/build/bin/leanbolt-demo"),
    )
)

ERROR_SCHEMA = {
    "type": "object",
    "required": ["detail"],
    "properties": {"detail": {"type": "string"}},
    "additionalProperties": False,
}


PAGE_METHODS = {"GET", "HEAD", "OPTIONS"}


def allow_set(headers):
    return set(map(str.strip, headers["Allow"].split(",")))


def check_methods(port):
    def bodyless(method, url):
        conn = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            conn.request(method, url)
            response = conn.getresponse()
            assert response.read() == b""
        finally:
            conn.close()
        print(method, url, response.status)
        return response

    for url, media in [
        ("/openapi.json", "application/json"),
        ("/docs", "text/html"),
        ("/items", "application/json"),
    ]:
        head = bodyless("HEAD", url)
        assert head.status == 200 and head.headers.get_content_type() == media
        assert int(head.headers["Content-Length"]) > 0
    assert bodyless("HEAD", "/items/999").status == 404
    for url, allow in [
        ("/openapi.json", PAGE_METHODS),
        ("/items", PAGE_METHODS | {"POST"}),
        ("*", PAGE_METHODS | {"POST"}),
    ]:
        options = bodyless("OPTIONS", url)
        assert options.status == 204 and allow_set(options.headers) == allow, options.headers
    assert bodyless("OPTIONS", "/items/1").status == 204


def check_early_replies(port):
    """The server answers before the body arrives and keeps the connection usable."""
    body = b"x" * 1024
    for path, media, status in [("/unknown", "application/json", b"404"), ("/items", "text/plain", b"415")]:
        with socket.create_connection(("127.0.0.1", port), timeout=10) as sock:
            stream = sock.makefile("rb")

            def reply():
                line = stream.readline()
                if not line:
                    raise EOFError(f"Missing HTTP status line for {path}")
                length = 0
                while (header := stream.readline()) != b"\r\n":
                    if not header:
                        raise EOFError(f"Incomplete HTTP headers for {path}")
                    name, _, value = header.partition(b":")
                    if name.lower() == b"content-length":
                        length = int(value)
                return line.split()[1], stream.read(length)

            sock.sendall(
                f"POST {path} HTTP/1.1\r\nHost: x\r\nContent-Type: {media}\r\n"
                f"Content-Length: {len(body)}\r\n\r\n".encode()
            )
            code, _ = reply()
            assert code == status, (path, code)
            sock.sendall(body + b"GET /items HTTP/1.1\r\nHost: x\r\n\r\n")
            code, content = reply()
            assert code == b"200" and json.loads(content) == [], (path, code, content)
        print("POST", path, status.decode(), "before the body")


def check_cli():
    usage = f"Usage: {DEMO.name} [port]"
    for flag in ["--help", "-h"]:
        res = subprocess.run([DEMO, flag], capture_output=True, text=True, timeout=10, check=False)
        assert res.returncode == 0, (flag, res.returncode, res.stderr)
        assert usage in res.stdout, res.stdout
    for bad_args, snippet in [
        (["8000", "9000"], usage),
        (["abc"], "0-65535"),
        (["70000"], "0-65535"),
    ]:
        res = subprocess.run([DEMO, *bad_args], capture_output=True, text=True, timeout=10, check=False)
        assert res.returncode != 0, bad_args
        assert snippet in res.stderr, (bad_args, res.stderr)


def check_api(port):
    paths = {}
    error_validator = Draft202012Validator(ERROR_SCHEMA)

    def request(
        method,
        url,
        expected,
        data=None,
        media="application/json",
        template=None,
        allow=None,
        return_codes=False,
    ):
        headers = {"Content-Type": media} if data is not None else {}
        conn = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            conn.request(method, url, data, headers)
            response = conn.getresponse()
            raw = response.read()
        finally:
            conn.close()
        print(method, url, response.status)
        assert response.status == expected, raw[:300]
        assert response.headers.get_content_type() == "application/json"
        value = json.loads(raw)
        path = template or url.partition("?")[0]
        if path in paths and method.lower() in paths[path]:
            responses = paths[path][method.lower()]["responses"]
            entry = responses.get(str(expected)) or responses["default"]
            schema = entry["content"]["application/json"]["schema"]
            Draft202012Validator(schema).validate(value)
        elif expected >= 400 and expected != 422:
            error_validator.validate(value)
        if expected == 405:
            assert allow is not None, f"Missing allow expectation for 405 on {method} {url}"
        if allow is not None:
            assert allow_set(response.headers) == set(allow)
        if expected == 422:
            assert value["detail"]
            assert all(set(e) == {"loc", "code", "msg"} for e in value["detail"])
            if return_codes:
                return [e["code"] for e in value["detail"]]
            return [e["loc"] for e in value["detail"]]
        return value

    spec = request("GET", "/openapi.json", 200)
    validate(spec)
    snapshot = Path(__file__).with_name("inventory.openapi.json")
    expected = json.loads(snapshot.read_text())
    if spec != expected:
        diff = unified_diff(
            json.dumps(expected, indent=2, sort_keys=True).splitlines(),
            json.dumps(spec, indent=2, sort_keys=True).splitlines(),
            fromfile=snapshot.name, tofile="/openapi.json", lineterm="",
        )
        raise AssertionError("Inventory OpenAPI contract changed\n" + "\n".join(diff))
    assert spec["openapi"] == "3.1.0"
    request("POST", "/openapi.json", 405, allow=PAGE_METHODS)
    for url, script in [
        ("/docs", "swagger-ui-dist@"),
        ("/redoc", "redoc@"),
        ("/scalar", "@scalar/api-reference@"),
    ]:
        conn = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            conn.request("GET", url)
            page = conn.getresponse()
            html = page.read().decode()
        finally:
            conn.close()
        print("GET", url, page.status)
        assert page.status == 200, html[:300]
        assert page.headers["Content-Type"] == "text/html; charset=utf-8", page.headers["Content-Type"]
        assert "<title>Inventory</title>" in html and '"/openapi.json"' in html
        assert f"https://cdn.jsdelivr.net/npm/{script}" in html
        request("POST", url, 405, allow=PAGE_METHODS)
    paths = spec["paths"]
    by_id = "/items/{id}"
    assert set(paths["/items"]) == {"get", "post"}
    path_param, = paths[by_id]["get"]["parameters"]
    assert path_param["name"] == "id" and path_param["in"] == "path" and path_param["required"]
    assert path_param["schema"] == {"type": "integer", "minimum": 0}
    query, = paths["/items"]["get"]["parameters"]
    assert query["name"] == "q" and query["in"] == "query" and not query["required"]
    create = paths["/items"]["post"]
    assert "201" in create["responses"] and create["requestBody"]["required"]
    schema = create["requestBody"]["content"]["application/json"]["schema"]
    assert schema["properties"]["quantity"]["default"] == 1
    inputs = Draft202012Validator(schema)

    def insert(data):
        inputs.validate(data)
        return request("POST", "/items", 201, json.dumps(data, ensure_ascii=False).encode())

    first = insert({"name": "お茶"})
    assert first == {"id": 1, "name": "お茶", "quantity": 1}
    assert request("GET", "/items/1", 200, template=by_id) == first
    second = insert({"name": "green tea", "quantity": 3})
    assert second == {"id": 2, "name": "green tea", "quantity": 3}
    assert request("GET", "/items?q=een%20te", 200) == [second]
    assert request("GET", "/items?q=zzz", 200) == []
    request("GET", "/items/999", 404, template=by_id)
    assert request("GET", "/items/abc", 422, template=by_id) == [["path", "id"]]
    assert request("GET", "/items/01", 422, template=by_id) == [["path", "id"]]
    assert request("GET", "/items?q=a&q=b", 422) == [["query", "q"]]
    for bad, fields in [
        ({}, ["name"]),
        ({"name": "", "quantity": 0}, ["name", "quantity"]),
        ({"name": "x", "quantity": "2"}, ["quantity"]),
        ({"name": "x", "size": 5}, ["size"]),
    ]:
        assert not inputs.is_valid(bad)
        locs = request("POST", "/items", 422, json.dumps(bad))
        assert locs == [["body", field] for field in fields], locs
    for raw in ["", "{oops", '{"name":"a","name":"b"}']:
        request("POST", "/items", 422, raw)
    assert request("POST", "/items", 422, "[" * 129 + "]" * 129, return_codes=True) == ["json_too_deep"]
    assert request(
        "POST", "/items", 422, '{"name":"x","quantity":1e401}', return_codes=True
    ) == ["json_exponent_too_large"]
    request("POST", "/items", 400, b"\xff")
    request("POST", "/items", 415, "{}", "text/plain")
    request("POST", "/items", 415, "{}", "application/json; charset=iso-8859-1")
    boundary = b'{"name":"limit"}'.ljust(1024 * 1024)
    third = request("POST", "/items", 201, boundary)
    assert third == {"id": 3, "name": "limit", "quantity": 1}
    request("POST", "/items", 413, boundary + b" ")
    request("POST", "/items", 413, iter([b" " * 65536] * 17))
    request("DELETE", "/items", 405, allow=PAGE_METHODS | {"POST"})
    request("DELETE", "/items/1", 405, template=by_id, allow=PAGE_METHODS)
    request("GET", "/unknown", 404)
    assert request("GET", "/items", 200) == [first, second, third]

    # Keep-alive connection state after a 413 response
    conn = HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        conn.request("POST", "/items", boundary + b" ", {"Content-Type": "application/json"})
        post_socket = conn.sock
        assert post_socket is not None
        too_large = conn.getresponse()
        too_large_body = json.loads(too_large.read())
        assert too_large.status == 413
        assert too_large.headers.get_content_type() == "application/json"
        error_validator.validate(too_large_body)
        conn.request("GET", "/items/1")
        assert conn.sock is post_socket, "GET reconnected after 413"
        follow_up = conn.getresponse()
        follow_up_body = json.loads(follow_up.read())
        assert follow_up.status == 200
        assert follow_up_body == first
    finally:
        conn.close()

    # Concurrent POST /items across worker threads
    def post_concurrent(idx):
        c = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            payload = json.dumps({"name": f"batch-{idx}", "quantity": idx}).encode()
            c.request("POST", "/items", payload, {"Content-Type": "application/json"})
            resp = c.getresponse()
            body = json.loads(resp.read())
            assert resp.status == 201, body
            return body
        finally:
            c.close()

    with ThreadPoolExecutor(max_workers=6) as pool:
        created = list(pool.map(post_concurrent, range(1, 13)))
    created_ids = [item["id"] for item in created]
    assert set(created_ids) == set(range(4, 16)), created_ids
    all_items = request("GET", "/items", 200)
    assert len(all_items) == 15
    assert [item["id"] for item in all_items] == list(range(1, 16))
    print("HTTP and OpenAPI checks passed")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    if not DEMO.is_file():
        raise SystemExit(f"{DEMO} not found. Build {DEMO.name} first.")
    check_cli()
    with subprocess.Popen([DEMO, "0"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as server:
        try:
            if not select.select([server.stdout], [], [], 10)[0]:
                code = server.poll()
                err = server.stderr.read() if code is not None else ""
                raise TimeoutError(f"No port from {DEMO.name} (exit={code}): {err.strip()}")
            line = server.stdout.readline().strip()
            if not line:
                code = server.poll()
                err = server.stderr.read()
                raise RuntimeError(f"{DEMO.name} exited before printing port (exit={code}): {err.strip()}")
            port = int(line)
            banner = server.stderr.readline()
            assert f"http://127.0.0.1:{port} " in banner, banner
            check_methods(port)
            check_early_replies(port)
            check_api(port)
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
