import json
import select
import subprocess
from difflib import unified_diff
from http.client import HTTPConnection
from pathlib import Path

from jsonschema import Draft202012Validator
from openapi_spec_validator import validate

DEMO = Path(__file__).resolve().parents[1] / ".lake/build/bin/leanbolt-demo"


def check_api(port):
    paths = {}

    def request(method, url, expected, data=None, media="application/json", template=None):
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
        if expected == 405:
            assert set(map(str.strip, response.headers["Allow"].split(","))) == {"GET", "POST"}
        if expected == 422:
            assert value["detail"]
            assert all(set(e) == {"loc", "code", "msg"} for e in value["detail"])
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
    request("POST", "/items", 400, b"\xff")
    request("POST", "/items", 415, "{}", "text/plain")
    boundary = b'{"name":"limit"}'.ljust(1024 * 1024)
    third = request("POST", "/items", 201, boundary)
    assert third == {"id": 3, "name": "limit", "quantity": 1}
    request("POST", "/items", 413, boundary + b" ")
    request("POST", "/items", 413, iter([b" " * 65536] * 17))
    request("DELETE", "/items", 405)
    request("GET", "/unknown", 404)
    assert request("GET", "/items", 200) == [first, second, third]
    print("HTTP and OpenAPI checks passed")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    with subprocess.Popen([DEMO, "0"], stdout=subprocess.PIPE) as server:
        try:
            if not select.select([server.stdout], [], [], 10)[0]:
                raise TimeoutError("No port from leanbolt-demo")
            check_api(int(server.stdout.readline()))
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
