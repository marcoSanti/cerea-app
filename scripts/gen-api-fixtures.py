#!/usr/bin/env python3
"""Examples of every response and stream event of Cerea's public API, from its openapi-v3.json.

    scripts/gen-api-fixtures.py path/to/openapi-v3.json

Writes Core/Tests/CereaCoreTests/Fixtures/api-examples.json: each shape once with every property
("full") and once with the required ones only ("minimal"). APIContractTests decodes them all.
"""
import json
import pathlib
import sys

spec = json.loads(pathlib.Path(sys.argv[1]).read_text())
schemas = spec["components"]["schemas"]
# Answered by the sign-in code, which has its own tests, or not a JSON document.
skip = ("/auth/", "/openapi.json")


def example(schema, full, seen=()):
    if "$ref" in schema:
        name = schema["$ref"].rsplit("/", 1)[1]
        if seen.count(name) > 1:
            return {}
        return example(schemas[name], full, seen + (name,))
    for key in ("anyOf", "oneOf"):
        if key in schema:
            return example(schema[key][0], full, seen)
    if "const" in schema:
        return schema["const"]
    for key in ("enum", "x-extensible-enum"):
        if key in schema:
            return next(v for v in schema[key] if v is not None)
    kind = schema.get("type")
    if isinstance(kind, list):
        kind = next(k for k in kind if k != "null") if full else "null"
    if kind == "object" or "properties" in schema:
        if "properties" in schema:
            required = schema.get("required", [])
            return {k: example(v, full, seen) for k, v in schema["properties"].items() if full or k in required}
        extra = schema.get("additionalProperties")
        return {"k": example(extra, full, seen) if isinstance(extra, dict) and extra else "v"} if full else {}
    if kind == "array":
        return [example(schema.get("items", {}), full, seen)]
    return {"string": "s", "integer": 7, "number": 7.5, "boolean": True, "null": None, None: "any"}[kind]


out = {}


def add(key, schema):
    if "$ref" in schema:
        key = schema["$ref"].rsplit("/", 1)[1]
    out[key] = {"full": example(schema, True), "minimal": example(schema, False)}


for path, operations in spec["paths"].items():
    if any(s in path for s in skip):
        continue
    for method, operation in operations.items():
        if not isinstance(operation, dict):
            continue
        for status, response in operation.get("responses", {}).items():
            content = response.get("content", {}).get("application/json") if status.startswith("2") else None
            if content:
                add(f"{method.upper()} {path}", content["schema"])
for name in schemas:
    if name.startswith("Event_"):
        out[name] = {"full": example(schemas[name], True), "minimal": example(schemas[name], False)}
for name in ("Problem", "Message", "Part", "Update", "Upload", "ReplyState", "PartStart"):
    out.setdefault(name, {"full": example(schemas[name], True), "minimal": example(schemas[name], False)})
# Each payload of an update, as its own update.
for name, schema in schemas["Update"]["properties"].items():
    if "$ref" in schema:
        payload = schema["$ref"].rsplit("/", 1)[1]
        out[f"payload {name}"] = {
            v: {"type": name, "id": "u", "afterPart": 1, name: example(schemas[payload], v == "full")}
            for v in ("full", "minimal")
        }

target = pathlib.Path(__file__).resolve().parent.parent / "Core/Tests/CereaCoreTests/Fixtures/api-examples.json"
target.write_text(json.dumps(out, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
print(f"{len(out)} shapes to {target}")
