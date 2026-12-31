#!/usr/bin/env python3
"""Gera api/seed.sql a partir do JSON extraído (tools/extract_html.py).

Regras:
  - Somente INSERT ... ON CONFLICT (upsert): rodar o seed duas vezes não
    duplica linhas nem apaga histórico (fiscalizações/preços antigos ficam).
  - fiscalizacoes vêm de postos[].detalhes: "periodo: descricao" (split no
    primeiro ": "). O status gravado é o status agregado do posto na fonte
    (a fonte não classifica cada evento isoladamente). interdicao_cautelar=1
    quando a descrição indica interdição cautelar — com guarda de negação:
    "fiscalizado, sem auto/interdição/apreensão" NÃO é interdição.
    hash_evento = sha256("cnpj|periodo|status") (descricao corrigida atualiza via upsert; status no hash preserva eventos distintos na mesma semana).
  - precos_anp (ANP): postos[].precos, exceto o campo `coleta`
    (DD/MM/AAAA -> data_coleta ISO; fonte = anp_AAAA_MM_DD).
  - precos_anp (Baratão): strings de baratao_info[].precos
    ("Gasolina R$ 5,85 · Etanol R$ 3,89 · ...") parseadas para
    combustivel em slug (gasolina, etanol, aditivada, diesel_s10,
    diesel_comum, etanol_aditivado, diesel_s10_ad, diesel_comum_ad —
    variantes aditivadas/comum NÃO são fundidas com as da ANP, pois a
    fonte não declara equivalência). Data/fonte vêm de
    meta.baratao_consultado_em (comentário do HTML): fonte = baratao_AAAA_MM_DD.
  - lat/lon/anp_aut/bandeira_vinc nulos no upsert preservam o valor já
    gravado (COALESCE), para uma reimportação sem coordenada não apagar
    coordenada conhecida.

Uso: python3 tools/build_seed.py [--json JSON] [--out api/seed.sql]
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import re
import sys
import unicodedata
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_JSON = ROOT / "app" / "assets" / "data" / "postos_uberlandia_anp_2026.json"
DEFAULT_OUT = ROOT / "api" / "seed.sql"
STATUSES = ("grave", "formal", "limpo", "nao")


def sql_literal(value) -> str:
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, (int, float)):
        return repr(value)
    return "'" + str(value).replace("'", "''") + "'"


def normalize_cnpj(value) -> str:
    digits = re.sub(r"\D", "", str(value or ""))
    if len(digits) != 14:
        raise ValueError(f"CNPJ inválido (esperados 14 dígitos): {value!r}")
    return digits


def slugify(text: str) -> str:
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", "_", text.lower()).strip("_")


def br_date_to_iso(value: str) -> str:
    return datetime.strptime(value.strip(), "%d/%m/%Y").date().isoformat()


def parse_detalhe(detalhe: str) -> tuple[str, str]:
    periodo, sep, descricao = detalhe.partition(": ")
    if not sep:
        return "", detalhe.strip()
    return periodo.strip(), descricao.strip()


def has_interdicao(descricao: str) -> bool:
    text = unicodedata.normalize("NFKD", descricao.lower()).encode("ascii", "ignore").decode()
    if "interdicao cautelar" in text:
        return True
    if "interdi" not in text:
        return False
    # Negação explícita da fonte: "sem auto/interdição/apreensão".
    if re.search(r"\bsem\b[^.]*interdi", text):
        return False
    return True


def hash_evento(cnpj: str, periodo: str, status: str) -> str:
    return hashlib.sha256(f"{cnpj}|{periodo}|{status}".encode("utf-8")).hexdigest()


def periodo_fim_iso(periodo: str) -> str | None:
    """'14/12 a 18/12/2026' -> '2026-12-18'; None se não parsear."""
    m = re.search(r"a\s+(\d{1,2}/\d{1,2}/\d{4})", periodo or "")
    if not m:
        m = re.search(r"(\d{1,2}/\d{1,2}/\d{4})\s*$", periodo or "")
    if not m:
        return None
    try:
        return datetime.strptime(m.group(1), "%d/%m/%Y").date().isoformat()
    except ValueError:
        return None


def nome_norm(*parts) -> str:
    text = " ".join(str(x) for x in parts if x)
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"\s+", " ", text.lower()).strip()


def preco_float(value) -> float | None:
    try:
        v = float(str(value).replace(",", "."))
    except (TypeError, ValueError):
        return None
    return v if v > 0 else None


BARATAO_ITEM = re.compile(r"^(.+?)\s+R\$\s*([\d.]+,\d{2})$")


def parse_baratao_precos(text: str) -> list[tuple[str, float]]:
    """'Gasolina R$ 5,85 · Diesel S10 R$ 6,79' -> [(gasolina, 5.85), ...]"""
    out = []
    for item in text.split("·"):
        item = item.strip()
        if not item:
            continue
        m = BARATAO_ITEM.match(item)
        if not m:
            raise ValueError(f"item de preço Baratão não parseado: {item!r}")
        preco = float(m.group(2).replace(".", "").replace(",", "."))
        out.append((slugify(m.group(1)), preco))
    return out


def posto_upsert(p: dict, updated_at: str) -> str:
    cnpj = normalize_cnpj(p["cnpj"])
    status = p.get("status")
    if status not in STATUSES:
        raise ValueError(f"status inválido para {cnpj}: {status!r}")
    values = [
        cnpj, p.get("nome"), p.get("bandeira"), p.get("endereco"), p.get("bairro"),
        p.get("lat"), p.get("lon"), p.get("anp_aut"), p.get("bandeira_vinc"),
        json.dumps(p.get("apps") or [], ensure_ascii=False), status, updated_at,
        nome_norm(p.get("nome"), p.get("municipio"), p.get("bairro"), p.get("endereco")),
    ]
    return (
        "INSERT INTO postos (cnpj, nome, bandeira, endereco, bairro, lat, lon,"
        " anp_aut, bandeira_vinc, apps_json, status, updated_at, nome_norm) VALUES ("
        + ", ".join(sql_literal(v) for v in values)
        + ") ON CONFLICT(cnpj) DO UPDATE SET"
          " nome=excluded.nome, bandeira=excluded.bandeira,"
          " endereco=excluded.endereco, bairro=excluded.bairro,"
          " lat=COALESCE(excluded.lat, postos.lat),"
          " lon=COALESCE(excluded.lon, postos.lon),"
          " anp_aut=COALESCE(excluded.anp_aut, postos.anp_aut),"
          " bandeira_vinc=COALESCE(excluded.bandeira_vinc, postos.bandeira_vinc),"
          " apps_json=excluded.apps_json, status=excluded.status,"
          " nome_norm=excluded.nome_norm, updated_at=excluded.updated_at;"
    )


def fiscalizacao_upsert(cnpj: str, periodo: str, descricao: str, status: str,
                        created_at: str) -> str:
    values = [cnpj, periodo, periodo_fim_iso(periodo), status,
              1 if has_interdicao(descricao) else 0,
              descricao, hash_evento(cnpj, periodo, status), created_at]
    return (
        "INSERT INTO fiscalizacoes (cnpj, periodo, periodo_fim, status,"
        " interdicao_cautelar, descricao, hash_evento, created_at) VALUES ("
        + ", ".join(sql_literal(v) for v in values)
        + ") ON CONFLICT(hash_evento) DO UPDATE SET"
          " status=excluded.status, descricao=excluded.descricao,"
          " periodo_fim=COALESCE(excluded.periodo_fim, fiscalizacoes.periodo_fim),"
          " interdicao_cautelar=excluded.interdicao_cautelar;"
    )


def preco_upsert(cnpj: str, data_coleta: str, combustivel: str, preco: float,
                 fonte: str) -> str:
    values = [cnpj, data_coleta, combustivel, preco, fonte]
    return (
        "INSERT INTO precos_anp (cnpj, data_coleta, combustivel, preco, fonte) VALUES ("
        + ", ".join(sql_literal(v) for v in values)
        + ") ON CONFLICT(cnpj, data_coleta, combustivel, fonte)"
          " DO UPDATE SET preco=excluded.preco;"
    )


def build_seed(data: dict) -> tuple[list[str], collections.Counter]:
    meta = data.get("meta") or {}
    stamp = meta.get("extraido_em") or datetime.now(ZoneInfo("America/Sao_Paulo")).isoformat(timespec="seconds")
    lines = [
        "-- Seed gerado por tools/build_seed.py a partir de "
        f"{meta.get('fonte', 'JSON extraído')} (extraído em {stamp}).",
        "-- Idempotente: somente upserts; histórico nunca é apagado.",
        "",
    ]
    counts = collections.Counter()

    for p in data["postos"]:
        lines.append(posto_upsert(p, stamp))
        counts["postos"] += 1
    lines.append("")

    for p in data["postos"]:
        cnpj = normalize_cnpj(p["cnpj"])
        for detalhe in p.get("detalhes") or []:
            periodo, descricao = parse_detalhe(detalhe)
            lines.append(fiscalizacao_upsert(cnpj, periodo, descricao, p["status"], stamp))
            counts["fiscalizacoes"] += 1
            if has_interdicao(descricao):
                counts["interdicoes_cautelares"] += 1
    lines.append("")

    for p in data["postos"]:
        precos = p.get("precos") or {}
        if not precos:
            continue
        coleta = precos.get("coleta")
        if not coleta:
            raise ValueError(f"posto {p['cnpj']} tem precos sem campo coleta")
        data_coleta = br_date_to_iso(coleta)
        fonte = "anp_" + data_coleta.replace("-", "_")
        for combustivel, preco in precos.items():
            if combustivel == "coleta":
                continue
            valor = preco_float(preco)
            if valor is None:
                counts["precos_invalidos_ignorados"] += 1
                continue
            lines.append(preco_upsert(normalize_cnpj(p["cnpj"]), data_coleta,
                                      combustivel, valor, fonte))
            counts["precos_anp"] += 1
            counts[f"precos:{fonte}:{combustivel}"] += 1

    baratao_em = meta.get("baratao_consultado_em")
    if data.get("baratao_info"):
        if not baratao_em:
            raise ValueError("baratao_info presente, mas meta.baratao_consultado_em ausente")
        fonte = "baratao_" + baratao_em.replace("-", "_")
        for cnpj_raw, info in data["baratao_info"].items():
            for combustivel, preco in parse_baratao_precos(info["precos"]):
                lines.append(preco_upsert(normalize_cnpj(cnpj_raw), baratao_em,
                                          combustivel, preco, fonte))
                counts["precos_baratao"] += 1
                counts[f"precos:{fonte}:{combustivel}"] += 1
    lines.append("")

    total = counts["postos"] + counts["fiscalizacoes"] + counts["precos_anp"] + counts["precos_baratao"]
    # Hash do conteúdo (sem extraido_em): reextrair os mesmos dados gera o
    # mesmo batch_id e não duplica a linha de auditoria.
    conteudo = {k: v for k, v in data.items() if k != "meta"}
    batch_id = "seed-" + hashlib.sha256(
        json.dumps(conteudo, ensure_ascii=False, sort_keys=True).encode("utf-8")
    ).hexdigest()[:16]
    lines.append(
        "INSERT INTO import_batches (batch_id, origem, data_importacao,"
        " linhas_novas, linhas_atualizadas, status) VALUES ("
        + ", ".join(sql_literal(v) for v in [
            batch_id, f"seed:{meta.get('fonte', 'json')}", stamp, total, 0, "concluido"])
        + ") ON CONFLICT(batch_id) DO NOTHING;"
    )
    counts["import_batches"] += 1
    return lines, counts


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--json", type=Path, default=DEFAULT_JSON)
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = ap.parse_args()
    data = json.loads(args.json.read_text(encoding="utf-8"))
    lines, counts = build_seed(data)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"seed: {args.out} ({len(lines)} linhas)")
    for key in sorted(counts):
        print(f"  {key}: {counts[key]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
