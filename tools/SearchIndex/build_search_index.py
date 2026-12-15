#!/usr/bin/env python3
"""Gera Resources/search_index.bin a partir do inventário (catalog_works.json).

O app usa esse índice para sugerir obras enquanto o usuário digita na busca do Explorar.
Formato: TSV comprimido em xz/LZMA sem checksum (lido por NSData.decompressed(using: .lzma)).
Uma obra por linha, já ordenada da mais presente nas fontes para a menos:

    fontes \t idiomas(separados por vírgula) \t título \t alt1 \x1f alt2 ...

Uso: python3 tools/SearchIndex/build_search_index.py [catalog_works.json] [saída]
"""
import json
import re
import sys
import unicodedata
import lzma
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "tools/CatalogInventory/out/catalog_works.json"
OUT = Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "Resources/search_index.bin"
MAX_ALTS = 10
MAX_LEN = 120


def key(text: str) -> str:
    text = unicodedata.normalize("NFKD", text.casefold())
    text = "".join(c for c in text if not unicodedata.combining(c))
    return " ".join(re.sub(r"[\W_]+", " ", text).split())


def clean(text: str) -> str:
    return " ".join(str(text).replace("\t", " ").replace("\x1f", " ").split())[:MAX_LEN]


def main() -> None:
    works = json.loads(SRC.read_text())["works"]
    rows = []
    for work in works:
        if work.get("isAdult"):
            continue
        title = clean(work.get("title") or "")
        main_key = key(title)
        if not main_key:
            continue
        seen = {main_key}
        alts = []
        # Títulos das próprias fontes primeiro (é o que o usuário viu), depois os alternativos
        candidates = [s.get("title") or "" for s in work.get("sources", [])] + list(work.get("altTitles", []))
        for alt in candidates:
            alt = clean(alt)
            k = key(alt)
            if len(k) < 2 or k in seen:
                continue
            seen.add(k)
            alts.append(alt)
            if len(alts) >= MAX_ALTS:
                break
        sources = len({s.get("sourceId") for s in work.get("sources", [])})
        langs = ",".join(work.get("languages", []))
        rows.append((sources, title, langs, alts))

    rows.sort(key=lambda r: (-r[0], r[1].casefold()))
    text = "\n".join(f"{s}\t{l}\t{t}\t{chr(0x1f).join(a)}" for s, t, l, a in rows)
    raw = text.encode("utf-8")
    data = lzma.compress(raw, format=lzma.FORMAT_XZ, check=lzma.CHECK_NONE, preset=9 | lzma.PRESET_EXTREME)
    OUT.write_bytes(data)
    print(f"{len(rows)} obras · {len(raw) / 1e6:.1f} MB → {len(data) / 1e6:.1f} MB em {OUT}")


if __name__ == "__main__":
    main()
