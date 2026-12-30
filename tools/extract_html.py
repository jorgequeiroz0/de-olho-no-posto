#!/usr/bin/env python3
"""Extrai os dados embutidos no HTML dos postos de Uberlândia (ANP 2026).

Lê, sem alterar valores (CNPJ, preços, status e descrições são copiados
verbatim), as constantes JS do HTML de origem:

  const postos=[{nome,cnpj,bandeira,endereco,bairro,lat,lon,status,
                 detalhes:[...], precos:{...}?}, ...]
  const ANP_REG={cnpj:{aut,vinc}}
  const BARATAO_INFO={cnpj:{nome,precos:'Gasolina R$ x · ...'}}
  const BANDEIRA_LOGOS={bandeira:'data:image/png;base64,...'}

Apps por posto (mesma regra do HTML):
  kmv      -> bandeira Ipiranga
  shellbox -> bandeira Raizen (Shell Box)
  baratao  -> CNPJ presente em BARATAO_INFO

Saídas:
  app/assets/data/postos_uberlandia_anp_2026.json
      {postos:[... + apps, anp_aut, bandeira_vinc],
       anp_reg:{}, baratao_info:{},
       meta:{fonte, extraido_em, baratao_consultado_em, precos_anp_coleta}}
  app/assets/images/brands/<slug>.png  (um por logo em BANDEIRA_LOGOS)

Uso:
  python3 tools/extract_html.py [--source HTML] [--out-json JSON]
                                [--out-brands DIR]
"""
from __future__ import annotations

import argparse
import base64
import collections
import json
import re
import sys
import unicodedata
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SOURCE = ROOT.parent / "user" / "files" / "postos_de_uberlandia_anp_2026__1__0_zmxi.html"
DEFAULT_JSON = ROOT / "app" / "assets" / "data" / "postos_uberlandia_anp_2026.json"
DEFAULT_BRANDS = ROOT / "app" / "assets" / "images" / "brands"


def extract_json_literal(html: str, name: str):
    """Extrai `const NAME = <literal JSON>` (postos/ANP_REG/BANDEIRA_LOGOS)."""
    m = re.search(rf"\bconst\s+{re.escape(name)}\s*=", html)
    if not m:
        raise ValueError(f"const {name} não encontrada no HTML")
    obj, _ = json.JSONDecoder().raw_decode(html[m.end():].lstrip())
    return obj


def extract_baratao_info(html: str) -> dict:
    """BARATAO_INFO usa aspas simples (JS, não JSON): parse por regex."""
    m = re.search(r"\bconst\s+BARATAO_INFO\s*=\s*\{", html)
    if not m:
        raise ValueError("const BARATAO_INFO não encontrada no HTML")
    # Bloco até o fechamento `};` no início de linha (formato do HTML fonte).
    end = html.index("\n    };", m.end())
    block = html[m.end():end]
    entry = re.compile(
        r"'(?P<cnpj>\d+)'\s*:\s*\{\s*nome:\s*'(?P<nome>(?:[^'\\]|\\.)*)'\s*,"
        r"\s*precos:\s*'(?P<precos>(?:[^'\\]|\\.)*)'\s*\}"
    )
    info = {}
    for e in entry.finditer(block):
        info[e.group("cnpj")] = {
            "nome": e.group("nome").replace("\\'", "'"),
            "precos": e.group("precos").replace("\\'", "'"),
        }
    if not info:
        raise ValueError("BARATAO_INFO encontrada, mas nenhuma entrada parseada")
    return info


def slugify(text: str) -> str:
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def br_date_to_iso(value: str | None) -> str | None:
    if not value:
        return None
    return datetime.strptime(value.strip(), "%d/%m/%Y").date().isoformat()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    ap.add_argument("--out-json", type=Path, default=DEFAULT_JSON)
    ap.add_argument("--out-brands", type=Path, default=DEFAULT_BRANDS)
    args = ap.parse_args()

    html = args.source.read_text(encoding="utf-8")
    postos_src = extract_json_literal(html, "postos")
    anp_reg = extract_json_literal(html, "ANP_REG")
    logos = extract_json_literal(html, "BANDEIRA_LOGOS")
    baratao_info = extract_baratao_info(html)

    postos = []
    for p in postos_src:
        posto = dict(p)  # cópia fiel; só acrescentamos campos derivados
        apps = []
        if posto.get("bandeira") == "Ipiranga":
            apps.append("kmv")
        if posto.get("cnpj") in baratao_info:
            apps.append("baratao")
        if posto.get("bandeira") == "Raizen":
            apps.append("shellbox")
        posto["apps"] = apps
        reg = anp_reg.get(posto.get("cnpj")) or {}
        posto["anp_aut"] = reg.get("aut")
        posto["bandeira_vinc"] = reg.get("vinc")
        postos.append(posto)

    # Datas declaradas na própria fonte (não inventadas):
    # - Baratão: comentário "consultada em DD/MM/AAAA" junto a BARATAO_INFO.
    # - Preços ANP: campo precos.coleta dos postos que têm preço.
    baratao_em = None
    m2 = re.search(r"consultada em (\d{2}/\d{2}/\d{4})", html)
    if m2:
        baratao_em = br_date_to_iso(m2.group(1))
    coletas = sorted({p["precos"]["coleta"] for p in postos if p.get("precos", {}).get("coleta")})
    precos_coleta = [br_date_to_iso(c) for c in coletas]

    data = {
        "postos": postos,
        "anp_reg": anp_reg,
        "baratao_info": baratao_info,
        "meta": {
            "fonte": args.source.name,
            "extraido_em": datetime.now(ZoneInfo("America/Sao_Paulo")).isoformat(timespec="seconds"),
            "baratao_consultado_em": baratao_em,
            "precos_anp_coleta": precos_coleta,
        },
    }

    args.out_json.parent.mkdir(parents=True, exist_ok=True)
    args.out_json.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    args.out_brands.mkdir(parents=True, exist_ok=True)
    logo_files = []
    for bandeira, data_uri in logos.items():
        header, _, b64 = data_uri.partition(",")
        if "base64" not in header:
            raise ValueError(f"logo de {bandeira!r} não é data URI base64: {header!r}")
        raw = base64.b64decode(b64, validate=True)
        if not raw.startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError(f"logo de {bandeira!r} não é PNG")
        path = args.out_brands / f"{slugify(bandeira)}.png"
        path.write_bytes(raw)
        logo_files.append(path.name)

    # Relatório com contagens computadas dos dados extraídos.
    print(f"fonte: {args.source}")
    print(f"postos: {len(postos)}")
    print(f"anp_reg: {len(anp_reg)} (postos sem registro ANP: "
          f"{sum(1 for p in postos if not p['anp_aut'])})")
    print(f"baratao_info: {len(baratao_info)}")
    print(f"logos: {len(logo_files)} -> {sorted(logo_files)}")
    print(f"status: {dict(collections.Counter(p.get('status') for p in postos))}")
    print(f"bandeiras: {dict(collections.Counter(p.get('bandeira') for p in postos))}")
    print(f"apps: {dict(collections.Counter(a for p in postos for a in p['apps']))}")
    print(f"lat/lon nulos: {sum(1 for p in postos if p.get('lat') is None or p.get('lon') is None)}")
    print(f"com precos ANP: {sum(1 for p in postos if p.get('precos'))} "
          f"(coleta: {precos_coleta})")
    print(f"detalhes (fiscalizações): {sum(len(p.get('detalhes') or []) for p in postos)}")
    print(f"baratao_consultado_em: {baratao_em}")
    print(f"json: {args.out_json}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
