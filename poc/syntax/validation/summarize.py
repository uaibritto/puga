#!/usr/bin/env python3
"""Resumo da validação final da PoC-4 a partir das séries brutas (CSV).

Percentil pelo método do posto mais próximo: índice = ceil(p·n) − 1 na série
ordenada. Estatística só é reportada com amostras suficientes:
p50 com n ≥ 5, p95 com n ≥ 20, p99 com n ≥ 100; abaixo disso, "máx de n".
Um critério que dependa de percentil sem amostras suficientes é INCONCLUSIVO.

Uso: python3 -I summarize.py <pasta com os CSVs>   (imprime Markdown)
"""

import csv
import math
import sys
from collections import defaultdict
from pathlib import Path

BUDGET_MS = 8.3
MIN_N = {0.50: 5, 0.95: 20, 0.99: 100}


def pct(values, p):
    values = sorted(values)
    n = len(values)
    if n < MIN_N[p]:
        return None
    return values[max(0, math.ceil(p * n) - 1)]


def fmt_ms(value):
    if value is None:
        return "—"
    return f"{value / 1000:.2f} ms" if value >= 1000 else f"{value:.1f} µs"


def stat_cells(values, ps=(0.50, 0.95, 0.99)):
    cells = []
    for p in ps:
        v = pct(values, p)
        cells.append(fmt_ms(v) if v is not None else f"máx de {len(values)}: {fmt_ms(max(values)) if values else '—'}")
    cells.append(fmt_ms(max(values)) if values else "—")
    cells.append(str(len(values)))
    return cells


def read(folder, name):
    path = Path(folder) / name
    if not path.exists():
        return []
    with open(path, newline="") as handle:
        return list(csv.DictReader(handle))


def table(header, rows):
    out = ["| " + " | ".join(header) + " |", "| " + " | ".join("---" for _ in header) + " |"]
    out += ["| " + " | ".join(str(c) for c in row) + " |" for row in rows]
    return "\n".join(out)


def verdict_c42(by_position, pooled):
    p95, p99 = pct(pooled, 0.95), pct(pooled, 0.99)
    if p95 is None or p99 is None:
        return "INCONCLUSIVO (amostras insuficientes)"
    budget = BUDGET_MS * 1000
    positions_over = [k for k, v in by_position.items() if (pct(v, 0.95) or max(v)) > budget]
    if p99 <= budget and not positions_over:
        return "APROVADO"
    if p95 <= budget and (p99 > budget or len(positions_over) <= 1):
        return "PARCIAL" + (f" (posição fora: {', '.join(positions_over)})" if positions_over else "")
    return "REPROVADO"


def edits_section(folder, prefix, title):
    rows = read(folder, f"{prefix}-edicoes.csv")
    if not rows:
        return f"### {title}\n\nSem dados.\n"
    out = [f"### {title}\n"]
    keys = [r for r in rows if r["tipo"] == "tecla" and r["aquecimento"] == "false"]
    groups = defaultdict(list)
    positions = defaultdict(lambda: defaultdict(list))
    runs = defaultdict(lambda: defaultdict(list))
    main = defaultdict(list)
    for r in keys:
        k = (r["linguagem"], r["documento"], r["modo"])
        v = float(r["edicao_estilos_us"])
        groups[k].append(v)
        positions[k][r["posicao"]].append(v)
        runs[k][r["execucao"]].append(v)
        main[k].append(float(r["thread_principal_us"]))
    body = []
    for k in sorted(groups):
        per_run = "; ".join(
            f"e{run}: p95 {fmt_ms(pct(v, 0.95))}, p99 {fmt_ms(pct(v, 0.99)) if pct(v, 0.99) else 'máx ' + fmt_ms(max(v))}"
            for run, v in sorted(runs[k].items())
        )
        worst_position = max(positions[k].items(), key=lambda kv: pct(kv[1], 0.95) or max(kv[1]))
        verdict = verdict_c42(positions[k], groups[k]) if k[2] == "com_pares" else "(insumo, sem critério)"
        body.append([*k, *stat_cells(groups[k]), f"{worst_position[0]}: p95 {fmt_ms(pct(worst_position[1], 0.95))}", per_run, verdict])
    out.append("**Edição → estilos, por tecla** (sem aquecimento; 3 execuções juntas):\n")
    out.append(table(["Linguagem", "Documento", "Modo", "p50", "p95", "p99", "máx", "n", "Pior posição", "Por execução", "Critério C4.2"], body))
    body = [[*k, *stat_cells(main[k])] for k in sorted(main)]
    out.append("\n**Thread principal por tecla (C4.1, edição sequencial):**\n")
    out.append(table(["Linguagem", "Documento", "Modo", "p50", "p95", "p99", "máx", "n"], body))
    # Apagar linha, limpeza, delimitadores.
    other = defaultdict(list)
    for r in rows:
        if r["tipo"] in ("apagar_linha", "apagar_delimitador", "desfazer_delimitador"):
            other[(r["linguagem"], r["documento"], r["tipo"])].append(float(r["edicao_estilos_us"]))
    if other:
        body = [[*k, *stat_cells(v)] for k, v in sorted(other.items())]
        out.append("\n**Outras edições (insumo, sem critério):**\n")
        out.append(table(["Linguagem", "Documento", "Tipo", "p50", "p95", "p99", "máx", "n"], body))
    # Primeira edição depois de abrir (aquecimento).
    first = [r for r in rows if r["seq"] == "1"]
    if first:
        body = [[r["execucao"], r["linguagem"], r["documento"], fmt_ms(float(r["edicao_estilos_us"])), fmt_ms(float(r["reparse_us"]))] for r in first]
        out.append("\n**Primeira edição depois de abrir (fora dos percentis):**\n")
        out.append(table(["Execução", "Linguagem", "Documento", "Edição → estilos", "Reparse"], body))
    # Resultados destrutivos na digitação típica.
    destructive = defaultdict(lambda: [0, 0])
    previous = {}
    for r in rows:
        k = (r["execucao"], r["linguagem"], r["documento"], r["modo"], r["linha"])
        styled = int(r["bytes_com_estilo"])
        if r["tipo"] == "tecla":
            g = (r["linguagem"], r["documento"], r["modo"])
            destructive[g][1] += 1
            before = previous.get(k)
            if styled == 0 or (before and styled < 0.5 * before):
                destructive[g][0] += 1
        previous[k] = styled
    body = [[*k, v[0], v[1], f"{100 * v[0] / v[1]:.2f}%"] for k, v in sorted(destructive.items()) if v[1]]
    out.append("\n**Resultados destrutivos na digitação (zero spans ou queda > 50% dos bytes com estilo do viewport):**\n")
    out.append(table(["Linguagem", "Documento", "Modo", "Teclas destrutivas", "Teclas", "Fração"], body))
    # Linhas usadas.
    lines = read(folder, f"{prefix}-linhas.csv")
    if lines:
        agg = defaultdict(lambda: [0, 0, 0, 0])
        for r in lines:
            a = agg[(r["linguagem"], r["documento"])]
            a[0] += 1
            a[1] += r["erro_antes"] == "true"
            a[2] += r["texto_restaurado"] == "true"
            a[3] += r["valida_depois"] == "true"
        body = [[*k, *v] for k, v in sorted(agg.items())]
        out.append("\n**Linhas redigitadas:**\n")
        out.append(table(["Linguagem", "Documento", "Linhas × modos", "Documento com erro antes", "Texto restaurado", "Válido depois"], body))
    return "\n".join(out) + "\n"


def t2_section(folder):
    out = [edits_section(folder, "t2", "T2 — Arquivos reais (Rust, Markdown, Swift)")]
    files = read(folder, "t2-arquivos.csv")
    if files:
        agg = defaultdict(list)
        info = {}
        for r in files:
            k = (r["linguagem"], r["documento"])
            info[k] = r
            if r["parse_inicial_us"]:
                agg[k].append(float(r["parse_inicial_us"]))
        body = []
        for k, r in sorted(info.items()):
            parse = sorted(agg[k])
            body.append([*k, r["bytes"], r["status"], fmt_ms(parse[len(parse) // 2]) if parse else "—", f"{int(r['memoria_arvore_bytes'] or 0) / 2**20:.1f} MiB" if r["memoria_arvore_bytes"] else "—", r["fator_memoria"], r["itens_nivel_superior"], f"{100 * float(r['fracao_em_erro'] or 0):.2f}%"])
        out.append("**Arquivos (C4.4):**\n")
        out.append(table(["Linguagem", "Arquivo", "Bytes", "Status", "Parse inicial (mediana)", "Árvore", "Fator", "Itens no nível superior", "Bytes em ERROR"], body))
    scroll = read(folder, "t2-rolagem.csv")
    if scroll:
        agg = defaultdict(list)
        for r in scroll:
            agg[(r["linguagem"], r["documento"])].append(float(r["rolar_estilos_us"]))
        out.append("\n**Rolagem (rolar → estilos):**\n")
        out.append(table(["Linguagem", "Arquivo", "p50", "p95", "p99", "máx", "n"], [[*k, *stat_cells(v)] for k, v in sorted(agg.items())]))
    return "\n".join(out) + "\n"


def median(values):
    values = sorted(values)
    return values[len(values) // 2] if values else None


def t4_section(folder):
    rows = read(folder, "t4-memoria.csv")
    if not rows:
        return "### T4\n\nSem dados.\n"
    mib = lambda b: f"{b / 2**20:.1f} MiB"
    out = ["### T4 — Memória\n"]
    by = defaultdict(lambda: defaultdict(list))
    for r in rows:
        by[(r["documento"], r["cenario"])][r["evento"]].append(r)
    body = []
    checks = []
    for (doc, scenario), events in sorted(by.items()):
        def m(event, field):
            return median([float(r[field]) for r in events.get(event, []) if r[field] != ""])
        text = int(next(iter(events.values()))[0]["bytes_texto"])
        base = m("linha_de_base", "phys_footprint")
        base_in_use = m("linha_de_base", "malloc_em_uso")
        end_peak = m("fim", "pico_vida_kernel")
        sampled = max(int(r["max_amostrado_1ms"]) for rs in events.values() for r in rs)
        row = [doc, scenario, mib(text), mib(base)]
        row.append(f"{mib(end_peak - base)} ({(end_peak - base) / text:.1f}×)")
        row.append(f"{mib(sampled - base)}" if sampled else "—")
        if "aberto" in events:
            row.append(f"{(m('aberto', 'phys_footprint') - base) / text:.1f}× / árvore {m('aberto', 'arvores_vivas_ts') / text:.1f}×")
            row.append(fmt_ms(m("aberto", "duracao_us") or 0))
        else:
            row += ["—", "—"]
        if "fechado" in events:
            retained = m("fechado", "phys_footprint") - base
            held = m("fechado", "malloc_obtido_do_sistema") - m("fechado", "malloc_em_uso")
            live_ts = m("fechado", "arvores_vivas_ts") - m("linha_de_base", "arvores_vivas_ts")
            after = m("apos_liberacao", "phys_footprint") - base
            later = m("apos_2s", "phys_footprint") - base if "apos_2s" in events else None
            returned = m("apos_liberacao", "devolvido_pela_chamada")
            peak = end_peak - base
            row += [mib(retained), mib(held), mib(live_ts), f"{mib(after)} ({100 * after / peak:.1f}% do pico)", mib(later) if later is not None else "—", mib(returned)]
            final = later if later is not None else after
            checks.append(f"- {doc}: retido depois da chamada de liberação e de 2 s = {100 * final / peak:.1f}% do pico → {'APROVADO' if final <= 0.10 * peak else 'LIMITAÇÃO (> 10%)'}; alocações vivas do Tree-sitter depois de fechar = {mib(live_ts)} acima da base.")
        else:
            row += ["—"] * 6
        if scenario == "C":
            row.append(f"abrir {fmt_ms(m('reparse_abrir', 'duracao_us'))}, desfazer {fmt_ms(m('reparse_desfazer', 'duracao_us'))}")
        else:
            row.append("—")
        body.append(row)
        if scenario == "E":
            base_ts = m("linha_de_base", "arvores_vivas_ts")
            cycles = [m(f"ciclo{c}_apos_liberacao", "arvores_vivas_ts") - base_ts for c in range(1, 6)]
            footprints = [m(f"ciclo{c}_apos_2s", "phys_footprint") - base for c in range(1, 6)]
            leak = cycles[-1] - cycles[0]
            peak = end_peak - base
            checks.append(
                f"- {doc} ciclos (E): alocações vivas do Tree-sitter acima da base depois de cada ciclo = {', '.join(mib(c) for c in cycles)}; "
                f"footprint acima da base 2 s depois de cada ciclo = {', '.join(mib(f) for f in footprints)}; "
                f"crescimento das alocações vivas do 1º ao 5º ciclo = {mib(leak)} → "
                f"{'APROVADO (sem vazamento)' if leak <= 0.05 * peak else 'BLOQUEIO (vazamento)'}"
            )
    out.append(table(["Doc", "Cenário", "Texto", "Base", "Pico do kernel − base", "Máx amostrado 1 ms − base", "Regime / árvore (× texto)", "Parse", "Retido ao fechar", "Obtido − em uso (malloc, ver ressalva)", "Alocações vivas do Tree-sitter − base", "Retido após a chamada", "Retido após +2 s", "Devolvido pela chamada", "Reparse total"], body))
    out.append("\n**Critérios:**\n")
    out += checks
    return "\n".join(out) + "\n"


def t5_section(folder):
    out = ["### T5 — Ritmo humano\n"]
    keys = read(folder, "t5-teclas.csv")
    groups = defaultdict(list)
    main = defaultdict(list)
    for r in keys:
        k = (r["linguagem"], r["documento"], r["cadencia_ms"])
        groups[k].append(float(r["tecla_estilos_visiveis_us"]))
        main[k].append(float(r["thread_principal_us"]))
    body = []
    for k in sorted(groups):
        v = groups[k]
        p95, p99 = pct(v, 0.95), pct(v, 0.99)
        if "1MiB" in k[1]:
            verdict = "INCONCLUSIVO" if p95 is None or p99 is None else ("APROVADO" if p95 <= 16700 and p99 <= 25000 else "REPROVADO")
        else:
            verdict = "(medido)"
        mp99 = pct(main[k], 0.99)
        c41 = "INCONCLUSIVO" if mp99 is None else ("APROVADO" if mp99 <= 50 else "REPROVADO")
        body.append([*k, *stat_cells(v), verdict, fmt_ms(mp99) if mp99 else "—", c41])
    out.append("**Tecla → estilos visíveis (no quadro) e thread principal:**\n")
    out.append(table(["Linguagem", "Documento", "Cadência (ms)", "p50", "p95", "p99", "máx", "n", "Critério (p95 ≤ 16,7; p99 ≤ 25 ms)", "Thread principal p99", "C4.1 revisto (≤ 50 µs)"], body))
    frames = read(folder, "t5-quadros.csv")
    agg = defaultdict(lambda: {"cost": [], "frac": [], "any_missing": 0, "saved": 0})
    for r in frames:
        a = agg[(r["linguagem"], r["documento"], r["cadencia_ms"])]
        a["cost"].append(float(r["custo_quadro_us"]))
        if r["salvo"] == "true" and int(r["bytes_avaliados"]) > 0:
            a["saved"] += 1
            a["frac"].append(int(r["bytes_desatualizados"]) / int(r["bytes_avaliados"]))
            a["any_missing"] += int(r["bytes_sem_estilo_indevido"]) > 0
    body = []
    for k, a in sorted(agg.items()):
        frac = sorted(a["frac"])
        body.append([*k, a["saved"], f"{100 * sum(frac) / max(len(frac), 1):.2f}%", f"{100 * (pct(frac, 0.95) or max(frac or [0])):.2f}%", f"{100 * max(frac or [0]):.2f}%", f"{100 * a['any_missing'] / max(a['saved'], 1):.1f}%", fmt_ms(pct(a["cost"], 0.99))])
    out.append("\n**Desatualização por quadro (1 em cada 5 quadros, contra o destaque correto da revisão):**\n")
    out.append(table(["Linguagem", "Documento", "Cadência", "Quadros avaliados", "Média desatualizada", "p95", "máx", "Quadros com bytes sem estilo indevido", "Custo do quadro p99"], body))
    utf = read(folder, "t5-utf16.csv")
    if utf:
        agg = defaultdict(list)
        keycost = defaultdict(list)
        worker = defaultdict(list)
        equal = all(r["iguais_entre_si"] == "true" for r in utf)
        reference = all(r["igual_referencia"] == "true" for r in utf)
        for r in utf:
            agg[(r["linguagem"], r["edicoes_pendentes"], r["alternativa"])].append(float(r["custo_quadro_us"]))
            if r["alternativa"] == "a":
                keycost[r["linguagem"]].append(float(r["custo_tecla_us"]))
                worker[r["linguagem"]].append(float(r["custo_worker_us"]))
        out.append(f"\n**UTF-16: montagem completa do quadro** (saídas idênticas entre (a) e (b): {equal}; iguais à referência lenta: {reference}):\n")
        body = [[k[0], k[1], k[2], *stat_cells(v)] for k, v in sorted(agg.items(), key=lambda kv: (kv[0][0], int(kv[0][1]), kv[0][2]))]
        out.append(table(["Linguagem", "Edições pendentes", "Alternativa", "p50", "p95", "p99", "máx", "n"], body))
        body = [[k, *stat_cells(keycost[k]), fmt_ms(median(worker[k]))] for k in sorted(keycost)]
        out.append("\n**Custo extra da alternativa (a): por tecla (converter a edição) e no worker (converter o resultado):**\n")
        out.append(table(["Linguagem", "Tecla p50", "p95", "p99", "máx", "n", "Worker (mediana)"], body))
        b_ok = []
        for lang in sorted({k[0] for k in agg}):
            worst = max(pct(agg[(lang, p, "b")], 0.99) or max(agg[(lang, p, "b")]) for p in ("0", "1", "5"))
            b_ok.append(f"- {lang}: (b) quadro completo, p99 com até 5 edições pendentes = {fmt_ms(worst)} → {'cumpre' if worst <= 50 else 'não cumpre'} ≤ 50 µs")
        out.append("\n" + "\n".join(b_ok))
    return "\n".join(out) + "\n"


def t6_section(folder):
    out = ["### T6 — Atualização do viewport (modelo de 60 linhas no harness, não o AppKit)\n"]
    frames = read(folder, "t6-quadros.csv")
    intervals = defaultdict(list)
    counts = defaultdict(lambda: [0, 0])
    current = {}
    for r in frames:
        k = (r["linguagem"], r["documento"], r["evento"])
        rep = (r["execucao"], r["repeticao"])
        key = (k, rep)
        missing = int(r["bytes_sem_estilo_indevido"]) > 0
        counts[k][0] += 1
        counts[k][1] += missing
        run = current.get(key, [0, 0])
        if missing:
            run[0] += 1
            run[1] = max(run[1], run[0])
        else:
            run[0] = 0
        current[key] = run
    for (k, rep), run in current.items():
        intervals[k].append(run[1])
    body = []
    for k in sorted(counts):
        worst = max(intervals[k]) if intervals[k] else 0
        p95 = pct(intervals[k], 0.95)
        if "1MiB" in k[1] and (k[2].startswith("a_") or k[2].startswith("c_")):
            verdict = "APROVADO" if worst <= 1 else "REPROVADO"
        else:
            verdict = "(medido)"
        body.append([*k, counts[k][0], counts[k][1], len(intervals[k]), worst, p95 if p95 is not None else "—", verdict])
    out.append("**Quadros com bytes sem estilo indevido (o destaque correto da revisão tem estilo e o exibido não):**\n")
    out.append(table(["Linguagem", "Documento", "Evento", "Quadros", "Quadros afetados", "Repetições", "Maior intervalo (quadros)", "p95 do intervalo", "Critério (1 MiB, a e c: ≤ 1 quadro)"], body))
    results = read(folder, "t6-resultados.csv")
    destructive = defaultdict(lambda: [0, 0])
    for r in results:
        k = (r["linguagem"], r["documento"], r["evento"])
        destructive[k][1] += 1
        before = int(r["bytes_com_estilo_anterior"]) if r["bytes_com_estilo_anterior"] else None
        styled = int(r["bytes_com_estilo"])
        if int(r["spans"]) == 0 or (before and styled < 0.5 * before):
            destructive[k][0] += 1
    body = [[*k, v[0], v[1]] for k, v in sorted(destructive.items()) if k[2].startswith("d_")]
    out.append("\n**Resultados destrutivos nos gatilhos do cenário (d):**\n")
    out.append(table(["Linguagem", "Documento", "Evento", "Resultados destrutivos", "Resultados"], body))
    return "\n".join(out) + "\n"


def main():
    folder = sys.argv[1]
    print("# Resumo calculado das séries brutas\n")
    print("Percentil: posto mais próximo (índice = ⌈p·n⌉ − 1). p50 com n ≥ 5, p95 com n ≥ 20, p99 com n ≥ 100; abaixo disso, \"máx de n\".\n")
    print(edits_section(folder, "t1", "T1 — Edição em posições válidas (sintético, 4 linguagens)"))
    print(t2_section(folder))
    print(t4_section(folder))
    print(t5_section(folder))
    print(t6_section(folder))


if __name__ == "__main__":
    main()
