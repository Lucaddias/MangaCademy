#!/usr/bin/env python3
"""Gera Resources/work_graph.bin a partir do inventário (catalog_works.json).

O grafo liga cada obra a todas as fontes/idiomas onde ela existe, com o número do último
capítulo de cada uma. O app usa para:
- mostrar a mesma obra uma vez só, mesmo quando cada fonte a lista separadamente;
- escolher, em cada idioma, a fonte com mais capítulos como principal e as outras como reserva.

Só entram obras com duas referências ou mais (obra de fonte única não tem o que unificar)
e sem conteúdo adulto.

Formato: TSV comprimido em xz/LZMA sem checksum (lido por NSData.decompressed(using: .lzma)).
    linha 1:  id_fonte_0 \t id_fonte_1 \t ...
    demais:   ref \t ref ...   (uma obra por linha)
    ref:      índice_da_fonte | idioma | último_capítulo | endereço
O endereço vai por último e pode conter "|". Último capítulo vazio = desconhecido.

Uso: python3 tools/WorkGraph/build_work_graph.py [catalog_works.json] [saída]
"""
import json
import lzma
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "tools/CatalogInventory/out/catalog_works.json"
OUT = Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "Resources/work_graph.bin"
NUMBER = re.compile(r"(\d+(?:\.\d+)?)")


def chapter_number(source: dict) -> str:
    match = NUMBER.search(source.get("latestChapter") or "")
    if not match:
        return ""
    value = float(match.group(1))
    # Anos e números absurdos não são contagem de capítulos.
    if value <= 0 or value >= 5000:
        return ""
    return match.group(1).rstrip("0").rstrip(".") if "." in match.group(1) else match.group(1)


def main() -> None:
    data = json.loads(SRC.read_text())
    source_ids: list[str] = []
    source_index: dict[str, int] = {}
    lines = []
    refs_total = 0
    for work in data["works"]:
        if work.get("isAdult"):
            continue
        refs = []
        seen = set()
        for source in work.get("sources", []):
            sid, url = source.get("sourceId") or "", source.get("remoteUrl") or ""
            if not sid or not url or "\t" in url or "\n" in url or (sid, url) in seen:
                continue
            seen.add((sid, url))
            if sid not in source_index:
                source_index[sid] = len(source_ids)
                source_ids.append(sid)
            lang = (source.get("language") or "all").replace("|", "")
            refs.append(f"{source_index[sid]}|{lang}|{chapter_number(source)}|{url}")
        if len(refs) < 2:
            continue
        refs_total += len(refs)
        lines.append("\t".join(refs))

    text = "\t".join(source_ids) + "\n" + "\n".join(lines)
    raw = text.encode("utf-8")
    packed = lzma.compress(raw, format=lzma.FORMAT_XZ, check=lzma.CHECK_NONE, preset=9 | lzma.PRESET_EXTREME)
    OUT.write_bytes(packed)
    print(f"{len(lines)} obras · {refs_total} referências · {len(raw) / 1e6:.1f} MB → {len(packed) / 1e6:.2f} MB em {OUT}")


if __name__ == "__main__":
    main()
