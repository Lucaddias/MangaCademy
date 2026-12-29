#!/usr/bin/env python3
"""Auditoria de validade, detecção de tarefas atrasadas e comparação equivalente do NBR."""

import argparse
import json
import statistics
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

ORDERED_PHASES = [
    "1-explorar",
    "2-buscar",
    "3-abrir-obra",
    "4-ler-capitulo",
    "5-atualizar-biblioteca",
    "6-reabrir-explorar",
    "7-atualizar-biblioteca-de-novo",
]

EXPECTED_CATEGORIES = {
    "1-explorar": {"catalog", "cover"},
    "2-buscar": {"catalog", "cover"},
    "3-abrir-obra": {"catalog"},
    "4-ler-capitulo": {"catalog", "page"},
    "5-atualizar-biblioteca": {"catalog"},
    "6-reabrir-explorar": {"catalog", "cover"},
    "7-atualizar-biblioteca-de-novo": {"catalog"},
}


def fmt_bytes(value: Optional[float]) -> str:
    if value is None:
        return "-"
    v = float(value)
    if abs(v) >= 1024 * 1024:
        return f"{v / (1024 * 1024):.2f} MiB"
    if abs(v) >= 1024:
        return f"{v / 1024:.1f} KiB"
    return f"{int(round(v))} B"


def fmt_pct(baseline: Optional[float], candidate: Optional[float]) -> str:
    if baseline is None or candidate is None:
        return "-"
    if baseline == 0:
        return "0.0%" if candidate == 0 else "+100.0%"
    pct = (candidate - baseline) / baseline * 100.0
    return f"{pct:+.1f}%"


def jaccard(a: List[str], b: List[str]) -> float:
    sa, sb = set(a), set(b)
    if not sa and not sb:
        return 1.0
    union = sa | sb
    return len(sa & sb) / len(union) if union else 0.0


def source_distribution_l1(a: Dict[str, int], b: Dict[str, int]) -> float:
    sum_a = sum(a.values())
    sum_b = sum(b.values())
    if sum_a == 0 and sum_b == 0:
        return 0.0
    if sum_a == 0 or sum_b == 0:
        return 2.0
    keys = set(a.keys()) | set(b.keys())
    return sum(abs(a.get(k, 0) / sum_a - b.get(k, 0) / sum_b) for k in keys)


def max_source_delta(a: Dict[str, int], b: Dict[str, int]) -> Optional[Tuple[str, int]]:
    keys = sorted(set(a.keys()) | set(b.keys()))
    best: Optional[Tuple[str, int]] = None
    for k in keys:
        delta = b.get(k, 0) - a.get(k, 0)
        if best is None or abs(delta) > abs(best[1]):
            best = (k, delta)
    return best


def unexpected_categories(phase: Dict[str, Any]) -> List[str]:
    name = phase.get("name", "")
    expected = EXPECTED_CATEGORIES.get(name, set())
    found = set()
    for cat, totals in (phase.get("byCategory") or {}).items():
        total = totals.get("total")
        if total is None:
            total = totals.get("sent", 0) + totals.get("received", 0)
        reqs = totals.get("requests", 0)
        if cat not in expected and (total > 0 or reqs > 0):
            found.add(cat)
    delayed = phase.get("delayed") or {}
    for cat in delayed.get("unexpectedCategories") or []:
        found.add(cat)
    return sorted(found)


def load_report(path: Path) -> Dict[str, Any]:
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    phases = data.get("phases") or []
    total = data.get("total")
    if total is None:
        total = sum(p.get("total", 0) for p in phases)
    data["total"] = total
    data.setdefault("schemaVersion", 1)
    if "inPhaseTotal" not in data:
        data["inPhaseTotal"] = total
    for p in phases:
        p.setdefault("inPhaseTotal", p.get("total", 0))
    data["_path"] = str(path)
    data["_name"] = path.name
    return data


def assess_validity(report: Dict[str, Any]) -> Dict[str, Any]:
    issues: List[str] = []
    warnings: List[str] = []
    delayed_phases: List[str] = []
    unexpected_by_phase: Dict[str, List[str]] = {}

    schema = report.get("schemaVersion", 1)
    is_complete = schema >= 2 and report.get("workload") is not None
    if not is_complete:
        warnings.append("Relatório legado (schema v1) sem identidade de carga nem telemetria completa de atraso.")

    phases = report.get("phases") or []
    by_name = {p.get("name"): p for p in phases}
    for req_name in ORDERED_PHASES:
        if req_name not in by_name:
            issues.append(f"Fase obrigatória ausente: {req_name}.")

    for phase in phases:
        pname = phase.get("name", "?")
        unexpected = unexpected_categories(phase)
        if unexpected:
            unexpected_by_phase[pname] = unexpected
            warnings.append(f"Categoria inesperada em {pname}: {', '.join(unexpected)}.")

        delayed = phase.get("delayed") or {}
        if delayed.get("hasDelayedTasks") or unexpected:
            if pname not in delayed_phases:
                delayed_phases.append(pname)
            if delayed:
                prior_t = delayed.get("priorPhaseTasks", 0)
                prior_b = delayed.get("priorPhaseBytes", 0)
                trail_t = delayed.get("trailingTasks", 0)
                active_end = delayed.get("activeURLSessionTasksAtPhaseEnd", 0)
                if prior_t or trail_t or active_end:
                    warnings.append(
                        f"{pname} teve tarefas atrasadas (anteriores={prior_t}/{fmt_bytes(prior_b)}, "
                        f"cauda={trail_t}, ativasFim={active_end})."
                    )

        w = phase.get("workload") or {}
        if not w:
            continue
        if pname == "1-explorar":
            if w.get("worksCount", 0) < 50:
                issues.append(f"1-explorar carregou apenas {w.get('worksCount', 0)} obras (mínimo esperado: 50).")
            req_c = w.get("coversRequested", 0)
            ok_c = w.get("coversSucceeded", 0)
            if req_c > 0 and (ok_c / req_c) < 0.85:
                issues.append(f"1-explorar teve sucesso baixo de capas ({ok_c}/{req_c} = {ok_c / req_c * 100:.1f}%).")
        elif pname == "2-buscar":
            if w.get("worksCount", 0) == 0:
                issues.append("2-buscar terminou sem resultados.")
            if w.get("coversRequested", 0) > 0 and w.get("coversSucceeded", 0) == 0:
                issues.append("2-buscar não exibiu nenhuma das capas solicitadas.")
        elif pname == "3-abrir-obra":
            if w.get("sourcesLoaded", 0) < 1 or w.get("chaptersFound", 0) <= 0:
                issues.append(
                    f"3-abrir-obra incompleto (fontes={w.get('sourcesLoaded', 0)}, capítulos={w.get('chaptersFound', 0)})."
                )
        elif pname == "4-ler-capitulo":
            req_p = w.get("pagesRequested", 0)
            ok_p = w.get("pagesSucceeded", 0)
            if req_p <= 0 or ok_p < req_p:
                issues.append(
                    f"4-ler-capitulo incompleto (páginas {ok_p}/{req_p}, falhas={w.get('pagesFailed', 0)})."
                )
        elif pname in ("5-atualizar-biblioteca", "7-atualizar-biblioteca-de-novo"):
            if w.get("worksCount", 0) <= 0 or w.get("sourcesLoaded", 0) <= 0:
                issues.append(
                    f"{pname} sem atualização efetiva (obras={w.get('worksCount', 0)}, fontes={w.get('sourcesLoaded', 0)})."
                )

    return {
        "isValid": len(issues) == 0,
        "isCompleteTelemetry": is_complete,
        "issues": issues,
        "warnings": warnings,
        "delayedPhases": delayed_phases,
        "unexpectedByPhase": unexpected_by_phase,
    }


def assess_equivalence(base: Dict[str, Any], cand: Dict[str, Any]) -> Dict[str, Any]:
    if base.get("schemaVersion", 1) < 2 or cand.get("schemaVersion", 1) < 2 or not base.get("workload") or not cand.get("workload"):
        return {
            "status": "notEquivalent",
            "reasons": ["Relatório legado (schema v1) sem identidade de carga; impossível provar equivalência."],
            "distanceScore": 100.0,
            "exploreOverlap": 0.0,
            "libraryOverlap": 0.0,
            "sourceL1": 2.0,
            "delayedPhases": [],
        }

    bw = base["workload"]
    cw = cand["workload"]
    not_eq: List[str] = []
    partial: List[str] = []

    if not bw.get("openedWorkId") or not cw.get("openedWorkId") or bw.get("openedWorkId") != cw.get("openedWorkId"):
        not_eq.append(f"Obra aberta na fase 3 difere ({bw.get('openedWorkId')} vs {cw.get('openedWorkId')}).")
    if not bw.get("readChapterId") or not cw.get("readChapterId") or bw.get("readChapterId") != cw.get("readChapterId"):
        not_eq.append(f"Capítulo lido na fase 4 difere ({bw.get('readChapterId')} vs {cw.get('readChapterId')}).")

    bp = {p["name"]: p for p in base.get("phases", [])}
    cp = {p["name"]: p for p in cand.get("phases", [])}

    b4 = (bp.get("4-ler-capitulo") or {}).get("workload") or {}
    c4 = (cp.get("4-ler-capitulo") or {}).get("workload") or {}
    if b4 and c4:
        if b4.get("pagesRequested") != c4.get("pagesRequested") or b4.get("pagesSucceeded") != c4.get("pagesSucceeded"):
            not_eq.append(
                f"Páginas da fase 4 diferem ({b4.get('pagesSucceeded')}/{b4.get('pagesRequested')} vs "
                f"{c4.get('pagesSucceeded')}/{c4.get('pagesRequested')})."
            )
    else:
        not_eq.append("Telemetria da fase 4 ausente.")

    cover_penalty = 0.0
    for pname in ("1-explorar", "2-buscar"):
        bw_p = (bp.get(pname) or {}).get("workload") or {}
        cw_p = (cp.get(pname) or {}).get("workload") or {}
        if bw_p and cw_p:
            b_req, b_ok = bw_p.get("coversRequested", 0), bw_p.get("coversSucceeded", 0)
            c_req, c_ok = cw_p.get("coversRequested", 0), cw_p.get("coversSucceeded", 0)
            b_rate = (b_ok / b_req) if b_req > 0 else 1.0
            c_rate = (c_ok / c_req) if c_req > 0 else 1.0
            diff = abs(b_rate - c_rate)
            cover_penalty = max(cover_penalty, diff)
            if diff > 0.10 or abs(c_ok - b_ok) > 6:
                not_eq.append(
                    f"Sucesso de capas em {pname} divergiu ({b_ok}/{b_req} [{b_rate*100:.0f}%] vs "
                    f"{c_ok}/{c_req} [{c_rate*100:.0f}%])."
                )

    b_src = bw.get("exploreWorksBySource") or {}
    c_src = cw.get("exploreWorksBySource") or {}
    l1 = source_distribution_l1(b_src, c_src)
    m_delta = max_source_delta(b_src, c_src)
    if l1 > 0.35 or (m_delta is not None and abs(m_delta[1]) > 6):
        detail = f"{m_delta[0]} {m_delta[1]:+d} obras" if m_delta else "sem detalhes"
        not_eq.append(f"Mix de fontes no explorar divergiu (L1={l1:.2f}, maior variação: {detail}).")

    explore_overlap = jaccard(bw.get("exploreWorkIds") or [], cw.get("exploreWorkIds") or [])
    if explore_overlap < 0.35:
        not_eq.append(f"Sobreposição de obras no explorar muito baixa (Jaccard={explore_overlap:.2f} < 0.35).")
    elif explore_overlap < 0.60:
        partial.append(f"Sobreposição moderada de obras no explorar (Jaccard={explore_overlap:.2f} < 0.60).")

    library_overlap = jaccard(bw.get("libraryWorkIds") or [], cw.get("libraryWorkIds") or [])
    if library_overlap < 0.50:
        not_eq.append(f"Biblioteca das fases 5/7 divergiu muito (Jaccard={library_overlap:.2f} < 0.50).")
    elif library_overlap < 1.0:
        partial.append(f"Biblioteca das fases 5/7 parcialmente diferente (Jaccard={library_overlap:.2f}).")

    delayed_phases: List[str] = []
    for phase in base.get("phases", []) + cand.get("phases", []):
        d = phase.get("delayed") or {}
        if d.get("priorPhaseTasks", 0) > 0 or d.get("activeURLSessionTasksAtPhaseEnd", 0) > 0 or unexpected_categories(phase):
            if phase["name"] not in delayed_phases:
                delayed_phases.append(phase["name"])
    if delayed_phases:
        partial.append(f"Tarefas atrasadas/vazamento em: {', '.join(delayed_phases)}; use inPhaseTotal.")

    if not_eq:
        status = "notEquivalent"
    elif partial:
        status = "partiallyComparable"
    else:
        status = "equivalent"

    score = (
        (1.0 - explore_overlap) * 2.0
        + (1.0 - library_overlap) * 2.0
        + l1
        + cover_penalty * 2.0
        + len(delayed_phases) * 0.05
    )

    return {
        "status": status,
        "reasons": not_eq + partial,
        "distanceScore": score,
        "exploreOverlap": explore_overlap,
        "libraryOverlap": library_overlap,
        "sourceL1": l1,
        "delayedPhases": delayed_phases,
    }


def print_inspect(paths: List[Path]) -> int:
    had_invalid = False
    for path in paths:
        report = load_report(path)
        val = assess_validity(report)
        if not val["isValid"]:
            had_invalid = True
        schema = report.get("schemaVersion", 1)
        env = report.get("environment") or {}
        wl = report.get("workload") or {}
        print(f"=== {path} ===")
        print(
            f"Schema: v{schema} | Validade: {'VÁLIDA' if val['isValid'] else 'INVÁLIDA'} | "
            f"Total bruto: {fmt_bytes(report['total'])} | Em fase (limpo): {fmt_bytes(report['inPhaseTotal'])}"
        )
        if env:
            print(
                f"Ambiente: query={env.get('query')!r}, filtro={env.get('languageFilter')}, "
                f"manifesto={env.get('manifestMode')}, settle={env.get('settleQuietSeconds')}s/{env.get('settleMaxSeconds')}s"
            )
        if wl:
            print(
                f"Carga: explorar={len(wl.get('exploreWorkIds', []))} obras, "
                f"reabertura Jaccard={wl.get('reopenOverlapWithExplore', 0):.2f}, "
                f"obra={wl.get('openedWorkId')}, capítulo={wl.get('readChapterId')}, "
                f"biblioteca={len(wl.get('libraryWorkIds', []))} obras"
            )
            src_mix = ", ".join(f"{k}:{v}" for k, v in sorted((wl.get("exploreWorksBySource") or {}).items()))
            if src_mix:
                print(f"Mix explorar: {src_mix}")
        for phase in report.get("phases", []):
            pw = phase.get("workload") or {}
            dl = phase.get("delayed") or {}
            extras = []
            if pw.get("worksCount"):
                extras.append(f"obras={pw['worksCount']}")
            if pw.get("coversRequested"):
                extras.append(f"capas={pw.get('coversSucceeded', 0)}/{pw['coversRequested']} (cache={pw.get('coversCacheHits', 0)})")
            if pw.get("pagesRequested"):
                extras.append(f"págs={pw.get('pagesSucceeded', 0)}/{pw['pagesRequested']}")
            if pw.get("bytesPerWork") is not None:
                extras.append(f"B/obra={fmt_bytes(pw['bytesPerWork'])}")
            if pw.get("bytesPerCoverSucceeded") is not None:
                extras.append(f"B/capa={fmt_bytes(pw['bytesPerCoverSucceeded'])}")
            if pw.get("bytesPerPageSucceeded") is not None:
                extras.append(f"B/pág={fmt_bytes(pw['bytesPerPageSucceeded'])}")
            unexp = unexpected_categories(phase)
            if dl.get("priorPhaseTasks", 0) or unexp:
                extras.append(
                    f"ATRASO(ant={dl.get('priorPhaseTasks', 0)}/{fmt_bytes(dl.get('priorPhaseBytes', 0))}, unexp={unexp})"
                )
            extra_str = f" | {'; '.join(extras)}" if extras else ""
            print(
                f"  - {phase['name']}: total={fmt_bytes(phase['total'])}, "
                f"limpo={fmt_bytes(phase['inPhaseTotal'])}, req={phase.get('requests', 0)}, "
                f"cache={phase.get('cacheHits', 0)}{extra_str}"
            )
        for issue in val["issues"]:
            print(f"  [ERRO] {issue}")
        for warn in val["warnings"]:
            print(f"  [AVISO] {warn}")
        print()
    return 1 if had_invalid else 0


def phase_map(report: Dict[str, Any]) -> Dict[str, Dict[str, Any]]:
    return {p["name"]: p for p in report.get("phases", [])}


def category_total(report: Dict[str, Any], cat: str) -> int:
    total = 0
    for p in report.get("phases", []):
        entry = (p.get("byCategory") or {}).get(cat)
        if not entry:
            continue
        t = entry.get("total")
        if t is None:
            t = entry.get("sent", 0) + entry.get("received", 0)
        total += t
    return total


def print_comparison(base_paths: List[Path], cand_paths: List[Path]) -> int:
    bases = [load_report(p) for p in base_paths]
    cands = [load_report(p) for p in cand_paths]

    def usable_reports(reports: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        eligible = []
        for report in reports:
            validity = assess_validity(report)
            if validity["isValid"] and validity["isCompleteTelemetry"]:
                eligible.append(report)
            else:
                reasons = validity["issues"] or validity["warnings"]
                print(f"- {report['_name']}: amostra excluída ({' '.join(reasons)}).")
        return eligible

    bases = usable_reports(bases)
    cands = usable_reports(cands)
    pairs = []
    for b in bases:
        for c in cands:
            eq = assess_equivalence(b, c)
            pairs.append((b, c, eq))

    rank = {"equivalent": 0, "partiallyComparable": 1, "notEquivalent": 2}
    pairs.sort(key=lambda item: (rank[item[2]["status"]], item[2]["distanceScore"]))

    print("=== Avaliação dos pares (base x candidato) ===")
    for b, c, eq in pairs:
        status_pt = {
            "equivalent": "EQUIVALENTE",
            "partiallyComparable": "PARCIALMENTE COMPARÁVEL",
            "notEquivalent": "NÃO EQUIVALENTE",
        }[eq["status"]]
        print(
            f"- {b['_name']} x {c['_name']}: {status_pt} "
            f"(dist={eq['distanceScore']:.2f}, explorarJ={eq['exploreOverlap']:.2f}, "
            f"bibJ={eq['libraryOverlap']:.2f}, L1={eq['sourceL1']:.2f}, "
            f"bruto={fmt_pct(b['total'], c['total'])}, limpo={fmt_pct(b['inPhaseTotal'], c['inPhaseTotal'])})"
        )
        for r in eq["reasons"]:
            print(f"    * {r}")
    print()

    comparable = [p for p in pairs if p[2]["status"] in ("equivalent", "partiallyComparable")]
    strict = [p for p in pairs if p[2]["status"] == "equivalent"]
    chosen = strict if strict else comparable

    if not chosen:
        print("Nenhum par válido e comparável. Os resultados não sustentam uma mediana comparativa.")
        return 1
    used_bases = list({id(b): b for b, _, _ in chosen}.values())
    used_cands = list({id(c): c for _, c, _ in chosen}.values())
    label = "pares estritamente equivalentes" if strict else "pares comparáveis (incluindo parciais)"

    print(f"=== Medianas ({label}: {len(used_bases)} base x {len(used_cands)} candidato) ===")
    b_tot = statistics.median(r["total"] for r in used_bases)
    c_tot = statistics.median(r["total"] for r in used_cands)
    b_clean = statistics.median(r["inPhaseTotal"] for r in used_bases)
    c_clean = statistics.median(r["inPhaseTotal"] for r in used_cands)
    print(f"Total bruto:   base={fmt_bytes(b_tot)} -> cand={fmt_bytes(c_tot)} ({fmt_pct(b_tot, c_tot)})")
    print(f"Total em fase: base={fmt_bytes(b_clean)} -> cand={fmt_bytes(c_clean)} ({fmt_pct(b_clean, c_clean)})")
    print()

    print("Por categoria:")
    for cat in ("catalog", "cover", "page"):
        bc = statistics.median(category_total(r, cat) for r in used_bases)
        cc = statistics.median(category_total(r, cat) for r in used_cands)
        print(f"  - {cat:8s}: {fmt_bytes(bc)} -> {fmt_bytes(cc)} ({fmt_pct(bc, cc)})")
    print()

    print("Por fase (mediana em fase / limpa + eficiência por unidade):")
    for pname in ORDERED_PHASES:
        b_phases = [phase_map(r).get(pname) for r in used_bases if pname in phase_map(r)]
        c_phases = [phase_map(r).get(pname) for r in used_cands if pname in phase_map(r)]
        if not b_phases or not c_phases:
            continue
        b_p = statistics.median(p["inPhaseTotal"] for p in b_phases)
        c_p = statistics.median(p["inPhaseTotal"] for p in c_phases)
        unit_parts = []
        for field, unit_label in (
            ("bytesPerWork", "B/obra"),
            ("bytesPerCoverSucceeded", "B/capa"),
            ("bytesPerPageSucceeded", "B/pág"),
        ):
            bv = [p["workload"][field] for p in b_phases if (p.get("workload") or {}).get(field) is not None]
            cv = [p["workload"][field] for p in c_phases if (p.get("workload") or {}).get(field) is not None]
            if bv and cv:
                bm, cm = statistics.median(bv), statistics.median(cv)
                unit_parts.append(f"{unit_label}: {fmt_bytes(bm)}->{fmt_bytes(cm)} ({fmt_pct(bm, cm)})")
        units_str = f" | {'; '.join(unit_parts)}" if unit_parts else ""
        print(f"  - {pname:32s}: {fmt_bytes(b_p)} -> {fmt_bytes(c_p)} ({fmt_pct(b_p, c_p)}){units_str}")

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Inspeciona e compara relatórios JSON do benchmark NBR."
    )
    parser.add_argument("--inspect", nargs="+", type=Path, help="Inspeciona um ou mais JSONs.")
    parser.add_argument("--baseline", nargs="+", type=Path, help="JSON(s) da linha de base.")
    parser.add_argument("--candidate", nargs="+", type=Path, help="JSON(s) do candidato.")
    args = parser.parse_args()

    if args.inspect:
        return print_inspect(args.inspect)
    if args.baseline and args.candidate:
        return print_comparison(args.baseline, args.candidate)

    parser.print_help(sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
