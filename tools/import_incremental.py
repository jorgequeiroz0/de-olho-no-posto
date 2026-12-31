#!/usr/bin/env python3
"""Gera SQL de importação incremental (upsert) a partir de um payload JSON.

Mesmo formato aceito por POST /api/import (ver api/README.md):

  {"origem": "anp-semana-2027-01",
   "postos": [{"cnpj": "12.345.678/0001-90", "nome": "...", "bandeira": "...",
               "endereco": "...", "bairro": "...", "lat": null, "lon": null,
               "anp_aut": "...", "bandeira_vinc": "DD/MM/AAAA",
               "apps": ["kmv"], "status": "limpo",
               "detalhes": ["periodo: descricao", ...],
               "precos": {"gasolina": 6.57, "coleta": "15/12/2026"}}],
   "fiscalizacoes": [{"cnpj": "...", "periodo": "...", "descricao": "...",
                      "status": "grave"}],
   "precos": [{"cnpj": "...", "data_coleta": "2027-01-05",
               "combustivel": "gasolina", "preco": 6.49,
               "fonte": "anp_2027_01_05"}]}

Regras da rotina (ver tools/IMPORTACAO.md):
  - CNPJ normalizado para 14 dígitos; inválido aborta a geração.
  - Somente upserts; NUNCA DELETE — histórico de fiscalizações e preços
    de coletas anteriores é preservado.
  - Fiscalização deduplicada por hash_evento=sha256(cnpj|periodo|status); periodo_fim derivado do texto do período.
    preço por (cnpj, data_coleta, combustivel, fonte).
  - lat/lon (e anp_aut/bandeira_vinc) nulos NÃO apagam valor conhecido
    (COALESCE no UPDATE); posto novo sem coordenada entra com NULL.
  - Registra a importação em import_batches (batch_id determinístico do
    payload: reimportar o mesmo arquivo não cria batch novo).

Uso:
  python3 tools/import_incremental.py payload.json [--out import.sql]
  wrangler d1 execute postos-uberlandia-anp --remote --file=import.sql
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_seed import (  # noqa: E402
    STATUSES, br_date_to_iso, fiscalizacao_upsert, normalize_cnpj, preco_float,
    parse_detalhe, posto_upsert, preco_upsert, sql_literal,
)


def build_import(payload: dict, stamp: str) -> tuple[list[str], collections.Counter]:
    lines, counts = [], collections.Counter()
    postos = payload.get("postos") or []
    for p in postos:
        if p.get("status") is None:
            p = {**p, "status": "nao"}
        lines.append(posto_upsert(p, stamp))
        counts["postos"] += 1
        cnpj = normalize_cnpj(p["cnpj"])
        for detalhe in p.get("detalhes") or []:
            periodo, descricao = parse_detalhe(detalhe)
            lines.append(fiscalizacao_upsert(cnpj, periodo, descricao, p["status"], stamp))
            counts["fiscalizacoes"] += 1
        precos = p.get("precos") or {}
        if precos:
            if not precos.get("coleta"):
                raise ValueError(f"posto {cnpj}: precos sem campo coleta")
            data_coleta = br_date_to_iso(precos["coleta"])
            fonte = p.get("precos_fonte") or "anp_" + data_coleta.replace("-", "_")
            for combustivel, preco in precos.items():
                if combustivel == "coleta":
                    continue
                valor = preco_float(preco)
                if valor is None:
                    counts["precos_invalidos_ignorados"] += 1
                    continue
                lines.append(preco_upsert(cnpj, data_coleta, combustivel, valor, fonte))
                counts["precos"] += 1

    for f in payload.get("fiscalizacoes") or []:
        if f.get("status") not in STATUSES:
            raise ValueError(f"fiscalização com status inválido: {f.get('status')!r}")
        lines.append(fiscalizacao_upsert(normalize_cnpj(f["cnpj"]), f.get("periodo") or "",
                                         f["descricao"], f["status"], stamp))
        counts["fiscalizacoes"] += 1

    for pr in payload.get("precos") or []:
        valor = preco_float(pr["preco"])
        if valor is None:
            counts["precos_invalidos_ignorados"] += 1
            continue
        lines.append(preco_upsert(normalize_cnpj(pr["cnpj"]), pr["data_coleta"],
                                  pr["combustivel"], valor, pr["fonte"]))
        counts["precos"] += 1

    batch_id = "import-" + hashlib.sha256(
        json.dumps(payload, ensure_ascii=False, sort_keys=True).encode("utf-8")
    ).hexdigest()[:16]
    total = sum(counts.values())
    lines.append(
        "INSERT INTO import_batches (batch_id, origem, data_importacao,"
        " linhas_novas, linhas_atualizadas, status) VALUES ("
        + ", ".join(sql_literal(v) for v in [
            batch_id, payload.get("origem") or "import_incremental", stamp,
            total, 0, "concluido"])
        + ") ON CONFLICT(batch_id) DO NOTHING;"
    )
    counts["import_batches"] += 1
    return lines, counts


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("payload", type=Path)
    ap.add_argument("--out", type=Path, default=None, help="default: stdout")
    args = ap.parse_args()
    payload = json.loads(args.payload.read_text(encoding="utf-8"))
    stamp = datetime.now(ZoneInfo("America/Sao_Paulo")).isoformat(timespec="seconds")
    lines, counts = build_import(payload, stamp)
    sql = "\n".join(lines) + "\n"
    if args.out:
        args.out.write_text(sql, encoding="utf-8")
        print(f"import: {args.out}", file=sys.stderr)
    else:
        sys.stdout.write(sql)
    print("contagens: " + ", ".join(f"{k}={counts[k]}" for k in sorted(counts)),
          file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
