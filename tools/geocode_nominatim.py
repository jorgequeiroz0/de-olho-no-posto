#!/usr/bin/env python3
"""Geocodifica postos sem lat/lon via Nominatim/OSM (política de uso:
máx. 1 req/s, User-Agent identificando o app, cache local p/ não repetir
consulta). Nunca sobrescreve coordenada da ANP: o UPDATE só atinge
lat IS NULL e grava coord_fonte='nominatim'.

Validação: resultado precisa cair na bbox do município (postos com
coordenada ANP, margem de 0,15°) ou, sem bbox municipal, na bbox da UF
(MG/GO) e a <=0,6° do centroide municipal/estadual conhecido.
Fora disso = outlier rejeitado (fica no cache, não é gravado).

Ordem: Caldas Novas, Uberlândia, Belo Horizonte, depois municípios com
mais postos sem coordenada. Cache: data-raw/geocode_cache.json
(chave = consulta; valor = resultado bruto ou null). Reexecutar retoma
do cache sem nova consulta ao Nominatim.

Atribuição: dados © OpenStreetMap contributors (ODbL) — ver README.

Uso: python3 tools/geocode_nominatim.py [--limit N] [--sql-only]
"""
from __future__ import annotations

import argparse
import collections
import json
import os
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data-raw"
CACHE = RAW / "geocode_cache.json"
sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_seed import sql_literal  # noqa: E402
from import_mg import d1, d1_apply  # noqa: E402

UA = "DeOlhoNoPosto/1.0 (postos-uberlandia-anp; geocodificacao de postos sem coordenada ANP)"
UF_BBOX = {"MG": (-22.92, -14.23, -51.05, -39.86),   # lat_min, lat_max, lon_min, lon_max
           "GO": (-19.50, -12.39, -53.25, -45.90)}
PRIORITY = {"Caldas Novas": 0, "Uberlândia": 1, "Belo Horizonte": 2}


def nominatim(query: str, cache: dict) -> list | None:
    if query in cache:
        return cache[query]
    url = ("https://nominatim.openstreetmap.org/search?format=jsonv2&limit=1"
           "&countrycodes=br&q=" + urllib.parse.quote(query))
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    time.sleep(1.05)  # política Nominatim: máx. 1 req/s
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            result = json.loads(r.read())
    except Exception as e:  # rede/HTTP: não cacheia, tenta de novo depois
        print(f"  erro Nominatim ({e}): {query}")
        return None
    cache[query] = result
    CACHE.write_text(json.dumps(cache, ensure_ascii=False), encoding="utf-8")
    return result


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--limit", type=int, default=None)
    ap.add_argument("--sql-only", action="store_true")
    args = ap.parse_args()
    RAW.mkdir(parents=True, exist_ok=True)
    cache = json.loads(CACHE.read_text(encoding="utf-8")) if CACHE.exists() else {}

    # Leitura pela API pública via curl (resposta grande; urllib truncava).
    import subprocess as _sp
    out = _sp.run(["curl", "-s", "--retry", "5", "-A", UA,
                   os.environ.get("POSTOANP_API_URL", "https://postoanp.thermotime.workers.dev/api/postos?limit=10000")],
                  capture_output=True, timeout=300, check=True).stdout
    rows = json.loads(out)["postos"]
    missing = [p for p in rows if p["lat"] is None]
    boxes = {}
    for p in rows:
        if p["lat"] is None:
            continue
        b = boxes.setdefault((p["municipio"], p["uf"]),
                             {"la1": p["lat"], "la2": p["lat"], "lo1": p["lon"],
                              "lo2": p["lon"], "lac": 0.0, "loc": 0.0, "n": 0})
        b["la1"] = min(b["la1"], p["lat"]); b["la2"] = max(b["la2"], p["lat"])
        b["lo1"] = min(b["lo1"], p["lon"]); b["lo2"] = max(b["lo2"], p["lon"])
        b["lac"] += p["lat"]; b["loc"] += p["lon"]; b["n"] += 1
    for b in boxes.values():
        b["lac"] /= b["n"]; b["loc"] /= b["n"]
    per_mun = collections.Counter(p["municipio"] for p in missing)
    missing.sort(key=lambda p: (PRIORITY.get(p["municipio"], 3),
                                -per_mun[p["municipio"]], p["municipio"] or ""))
    if args.limit:
        missing = missing[:args.limit]
    print(f"sem coordenadas: {len(missing)} (cache: {len(cache)} consultas)")

    counts = collections.Counter()
    updates = []
    for p in missing:
        queries = []
        if p["endereco"]:
            queries.append(", ".join(x for x in [
                p["endereco"], p["bairro"], p["municipio"], p["uf"], "Brasil"] if x))
        queries.append(", ".join(x for x in [
            p["nome"], p["municipio"], p["uf"], "Brasil"] if x))
        found = None
        for q in queries:
            counts["consultas"] += 1
            res = nominatim(q, cache)
            if res:
                found = res[0]
                break
        if not found:
            counts["falha_sem_resultado"] += 1
            continue
        try:
            lat, lon = float(found["lat"]), float(found["lon"])
        except (TypeError, ValueError, KeyError):
            counts["falha_coordenada_invalida"] += 1
            continue
        box = boxes.get((p["municipio"], p["uf"]))
        ok = False
        if box:
            m = 0.15
            ok = (box["la1"] - m <= lat <= box["la2"] + m
                  and box["lo1"] - m <= lon <= box["lo2"] + m)
        if not ok:
            la1, la2, lo1, lo2 = UF_BBOX.get(p["uf"], (-34, 6, -74, -34))
            ok = la1 <= lat <= la2 and lo1 <= lon <= lo2 and (
                not box or (abs(lat - box["lac"]) <= 0.6
                            and abs(lon - box["loc"]) <= 0.6))
        if not ok:
            counts["rejeitado_outlier"] += 1
            print(f"  outlier: {p['nome']} ({p['municipio']}/{p['uf']}) -> {lat},{lon}")
            continue
        counts["sucesso"] += 1
        updates.append(
            "UPDATE postos SET lat=" + sql_literal(lat) + ", lon=" + sql_literal(lon)
            + ", coord_fonte='nominatim' WHERE cnpj=" + sql_literal(p["cnpj"])
            + " AND lat IS NULL;")
    counts["tentados"] = len(missing)
    counts["restantes_sem_coord"] = counts["tentados"] - counts["sucesso"]
    print(json.dumps(dict(counts), ensure_ascii=False))
    (RAW / "geocode_updates.sql").write_text("\n".join(updates) + "\n", encoding="utf-8")
    if updates and not args.sql_only:
        d1_apply(updates, "geocode")
        res = d1("UPDATE postos SET coord_fonte='anp'"
                 " WHERE coord_fonte IS NULL AND lat IS NOT NULL;"
                 "SELECT coord_fonte, COUNT(*) n FROM postos GROUP BY coord_fonte;"
                 "SELECT COUNT(*) sem FROM postos WHERE lat IS NULL;")
        print("D1 depois:", json.dumps([r["results"] for r in res], ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
