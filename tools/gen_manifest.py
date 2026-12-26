#!/usr/bin/env python3
"""Le manifest.src.json, calcula o SHA256 de cada 'path' e escreve manifest.json."""
import hashlib, json, pathlib, sys

root = pathlib.Path(__file__).resolve().parent.parent
src = json.loads((root / "manifest.src.json").read_text())
for item in src["items"]:
    f = root / item["path"]
    if not f.is_file():
        sys.exit(f"arquivo nao encontrado: {item['path']}")
    data = f.read_bytes()
    if b"\r\n" in data:
        sys.exit(f"{item['path']} tem final de linha CRLF; converta para LF")
    item["sha256"] = hashlib.sha256(data).hexdigest()
(root / "manifest.json").write_text(json.dumps(src, indent=2, ensure_ascii=False) + "\n")
print(f"manifest.json gerado com {len(src['items'])} item(ns)")
