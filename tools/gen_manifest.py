#!/usr/bin/env python3
"""Gera manifest.json: itens de manifest.src.json (com SHA256) + capas de covers/<estilo>/*."""
import hashlib, json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
SCREENSHOTS = "/mnt/us/screenshots"
EXTS = {".jpg", ".jpeg", ".png"}
SAFE = re.compile(r"^[A-Za-z0-9._ -]+$")  # o plugin recusa qualquer outro caractere

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

src = json.loads((root / "manifest.src.json").read_text())
for item in src["items"]:
    f = root / item["path"]
    if not f.is_file():
        sys.exit(f"arquivo nao encontrado: {item['path']}")
    if b"\r\n" in f.read_bytes() and f.suffix in {".sh", ".lua"}:
        sys.exit(f"{item['path']} tem final de linha CRLF; converta para LF")
    item["sha256"] = sha(f)

covers, bad = [], []
cdir = root / "covers"
if cdir.is_dir():
    for style in sorted(p for p in cdir.iterdir() if p.is_dir()):
        for img in sorted(style.iterdir()):
            if not img.is_file() or img.suffix.lower() not in EXTS:
                continue
            if not SAFE.match(style.name) or not SAFE.match(img.name):
                bad.append(str(img.relative_to(root)))
                continue
            covers.append({
                "style": style.name,
                "name": img.name,
                "path": f"covers/{style.name}/{img.name}",
                "dest": f"{SCREENSHOTS}/{style.name}/{img.name}",
                "sha256": sha(img),
            })
if bad:
    sys.exit("nomes com caracteres nao permitidos (renomeie):\n  " + "\n  ".join(bad))

src["covers"] = covers
(root / "manifest.json").write_text(json.dumps(src, indent=2, ensure_ascii=False) + "\n")
styles = {c["style"] for c in covers}
print(f"manifest.json: {len(src['items'])} item(ns), {len(covers)} capa(s) em {len(styles)} estilo(s)")
