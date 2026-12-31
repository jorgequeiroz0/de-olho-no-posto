#!/usr/bin/env python3
"""Expansão MG + Caldas Novas/GO — importação idempotente p/ o D1.

Fontes oficiais (downloads crus em data-raw/, fora do git):
  1. Postos: API de Revendedores da ANP
     https://revendedoresapi.anp.gov.br/v1/combustivel?uf=MG (paginado,
     5.000/página) + ?uf=GO&municipio=CALDAS NOVAS.
     Nomes de município com acento via API de localidades do IBGE.
  2. Fiscalização 2026: notícias semanais da ANP (subtítulo "Fiscalização",
     a partir de 20/12/2025 p/ cobrir a semana 22/12/2025–09/01/2026),
     planilha "tabela completa de todos os agentes econômicos fiscalizados"
     de cada notícia. Semanas sem notícia/planilha ficam como lacuna
     (conhecidas: 17–20/02, 05–09/10, 26/10–06/11/2026).
  3. Preços: LPC ANP, arquivo nacional "revendas" da semana pedida
     (--lpc 2026-12-20_2026-12-26), casado por CNPJ.

Classificação por evento (mesmo critério do mapa de Uberlândia):
  grave  = interdição cautelar, apreensão, ou auto por qualidade/quantidade
           (fora de especificação, aferição irregular/bomba baixa,
           armazenamento fora de tanque, destinação indevida, adulteração);
  formal = auto de infração sem os itens acima (identificação, quadro de
           avisos, painel de preços, cadastro, termodensímetro, planta…);
  limpo  = fiscalizado sem auto/interdição/apreensão.
postos.status = pior status dos eventos do posto (agregado, como no seed);
a API exibe o status da fiscalização mais recente.

Idempotência / preservação:
  - só upserts, nunca DELETE; fiscalização por hash_evento
    sha256(cnpj|periodo|status), preço por (cnpj,data,combustível,fonte);
  - evento já existente p/ o mesmo CNPJ+período (datas) não é reimportado,
    mesmo se o texto do período/descrição diferir do seed original;
  - update de posto preserva nome/bandeira/endereço/bairro/apps/status/
    lat/lon já gravados (COALESCE/CASE) — reimportar Uberlândia não apaga
    apps, status nem coordenadas; municipio/uf são preenchidos.

Aplicação no D1 remoto via CLI do conector Cloudflare
(/opt/hatch/bin/cloudflare execute -> POST .../d1/database/<id>/query),
em lotes de SQL. Sem o conector, use --sql-only e aplique os .sql gerados
com wrangler d1 execute --remote --file=...

Uso:
  python3 tools/import_mg.py [--lpc 2026-12-20_2026-12-26] [--sql-only]
                             [--skip-download]
Requer: openpyxl. Token de import da API não é usado aqui.
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
import time
import re
import subprocess
import sys
import unicodedata
import urllib.parse
import urllib.request
from datetime import date, datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
RAW = Path(os.environ.get("POSTOS_DATA_RAW", ROOT / "data-raw"))
D1_ID = os.environ.get("POSTOS_D1_ID", "ca78616c-0486-41b4-ad36-6a15f9691ecb")
UA = {"User-Agent": "Mozilla/5.0 (postos-uberlandia-anp import_mg)"}
sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_seed import hash_evento, nome_norm, periodo_fim_iso, preco_float, sql_literal  # noqa: E402

GRAVE_RE = re.compile(
    r"fora d[ae] especifica|aferi[cç][aã]o irregular|bomba baixa|"
    r"armazenamento fora|destina[cç][aã]o a produto|adulter|"
    r"produto n[aã]o[- ]conforme|quantidade.*(inferior|menor)|"
    r"volume.*(inferior|menor)|n[aã]o conformidade|qualidade.*n[aã]o",
    re.I)
FUEL_MAP = {"GASOLINA": "gasolina", "GASOLINA COMUM": "gasolina",
            "GASOLINA ADITIVADA": "aditivada", "ETANOL": "etanol",
            "DIESEL": "diesel_s500", "DIESEL S500": "diesel_s500",
            "DIESEL S10": "diesel_s10", "GNV": "gnv"}
WORST = {"nao": 0, "limpo": 1, "formal": 2, "grave": 3}


def fetch(url: str, dest: Path | None = None, tentativas: int = 3) -> bytes:
    ultimo = None
    for i in range(tentativas):
        try:
            req = urllib.request.Request(url, headers=UA)
            with urllib.request.urlopen(req, timeout=120) as r:
                data = r.read()
            break
        except Exception as e:  # falha temporária de rede/portal
            ultimo = e
            if i + 1 < tentativas:
                time.sleep(2 ** i)
    else:
        raise ultimo
    time.sleep(0.3)  # pausa entre requisições ao portal
    if dest:
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
    return data


def norm(s: str) -> str:
    return unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().upper().strip()


def title(s: str | None) -> str | None:
    if not s:
        return None
    small = {"de", "da", "do", "das", "dos", "e", "em", "a", "o"}
    out = []
    for i, w in enumerate(str(s).strip().lower().split()):
        out.append(w if (i and w in small) else w.capitalize())
    t = " ".join(out)
    return (t.replace("Ltda", "Ltda").replace("S.a.", "S.A.")
             .replace("Eireli", "Eireli").replace("Me ", "ME "))


# ---------------------------------------------------------------- D1 via CLI
def d1(sql: str):
    code = (
        "async () => { const r = await cloudflare.request({method:'POST',"
        f"path:`/accounts/${{accountId}}/d1/database/{D1_ID}/query`,"
        f"body:{{sql:{json.dumps(sql)}}}}}); return r.result; }}")
    r = subprocess.run([os.environ.get("CLOUDFLARE_CLI", "/opt/hatch/bin/cloudflare"), "execute",
                        "--arguments-json",
                        json.dumps({"code": code, "truncate": False})],
                       capture_output=True, text=True, timeout=300)
    if r.returncode:
        raise RuntimeError(f"cloudflare execute falhou: {r.stdout[-800:]} {r.stderr[-800:]}")
    payload = json.loads(r.stdout)
    text = payload["content"][0]["text"]
    return json.loads(text)


def d1_apply(statements: list[str], label: str) -> None:
    batch, size = [], 0
    done = 0
    for st in statements:
        batch.append(st)
        size += len(st)
        if size > 90_000 or len(batch) >= 250:
            d1("\n".join(batch)); done += len(batch); batch, size = [], 0
            print(f"  {label}: {done}/{len(statements)}", flush=True)
    if batch:
        d1("\n".join(batch)); done += len(batch)
    print(f"  {label}: {done}/{len(statements)} aplicados")


# ------------------------------------------------------------------- fontes
def download_postos(skip: bool) -> list[dict]:
    rows = []
    for uf, mun in (("MG", None), ("GO", "CALDAS NOVAS")):
        page = 1
        while True:
            name = f"revendedores_{uf}_{(mun or 'todos').replace(' ', '_')}_p{page}.json"
            dest = RAW / name
            if skip and dest.exists():
                data = dest.read_bytes()
            else:
                q = {"uf": uf, "numeropagina": page}
                if mun:
                    q["municipio"] = mun
                url = "https://revendedoresapi.anp.gov.br/v1/combustivel?" + urllib.parse.urlencode(q)
                print(f"GET {url}", flush=True)
                data = fetch(url, dest)
            payload = json.loads(data)
            batch = payload.get("data") or []
            rows += batch
            print(f"  {uf} {mun or ''} p{page}: {len(batch)}")
            if len(batch) < 5000:
                break
            page += 1
    return rows


def ibge_municipios(skip: bool) -> dict[tuple[str, str], str]:
    out = {}
    for uf in ("MG", "GO"):
        dest = RAW / f"ibge_municipios_{uf}.json"
        if skip and dest.exists():
            data = dest.read_bytes()
        else:
            data = fetch(f"https://servicodados.ibge.gov.br/api/v1/localidades/estados/{uf}/municipios", dest)
        for m in json.loads(data):
            out[(uf, norm(m["nome"]))] = m["nome"]
    return out


def download_fiscalizacao(skip: bool) -> list[Path]:
    """Crawl das notícias de fiscalização; baixa a planilha de cada uma."""
    base = "https://www.gov.br/anp/pt-br/canais_atendimento/imprensa/noticias-comunicados"
    news = []  # (data, url)
    start = 0
    while True:
        dest = RAW / f"noticias_b{start}.html"
        if skip and dest.exists():
            html = dest.read_text(encoding="utf-8", errors="ignore")
        else:
            html = fetch(f"{base}?b_start:int={start}", dest).decode("utf-8", "ignore")
        items = []
        for block in re.split(r"<li>", html):
            m = re.search(r'<h2 class="titulo">\s*<a href="([^"]+)">([^<]+)</a>', block)
            d = re.search(r'<span class="data">\s*(\d{2}/\d{2}/\d{4})', block)
            if not (m and d):
                continue
            sub = re.search(r'<div class="subtitulo-noticia">([^<]*)</div>', block)
            items.append(((sub.group(1) if sub else "") + " " + m.group(2),
                          m.group(1), d.group(1)))
        if not items:
            break
        dates = [datetime.strptime(d, "%d/%m/%Y").date() for _, _, d in items]
        for sub, url, d in items:
            dt = datetime.strptime(d, "%d/%m/%Y").date()
            if dt >= date(2025, 12, 20) and re.search(
                    r"fiscaliz|apreende|autua|interdi", norm(sub), re.I):
                news.append((dt, url))
        print(f"  notícias b_start={start}: {len(items)} ({min(dates)}..{max(dates)})")
        if min(dates) < date(2025, 12, 20):
            break
        start += 30
    sheets, seen = [], set()
    # Planilha semanal existente no diretório oficial mas sem link na
    # notícia da semana (21–25/09/2026; notícia de 21/09 linka a anterior).
    extra = ["https://www.gov.br/anp/pt-br/canais_atendimento/imprensa/"
             "planilha-postos-fiscalizados/"
             "agentes-fiscalizados-planilha-semanal-21-09-a-25-09-26.xlsx"]
    for xurl in extra:
        fname = "fisc_" + xurl.rstrip("/").split("/")[-1]
        seen.add(fname)
        fdest = RAW / fname
        if not (skip and fdest.exists()):
            fetch(xurl, fdest)
        sheets.append(fdest)
    for dt, url in sorted(set(news)):
        slug = url.rstrip("/").split("/")[-1]
        dest = RAW / f"noticia_{dt}_{slug}.html"
        if skip and dest.exists():
            html = dest.read_text(encoding="utf-8", errors="ignore")
        else:
            html = fetch(url, dest).decode("utf-8", "ignore")
        links = [h for h in re.findall(r'href="([^"]+\.xlsx)"', html)]
        links = [h for h in links if "fiscaliz" in h.lower()]
        if not links:
            print(f"  SEM planilha: {dt} {slug}")
            continue
        for xurl in links:
            fname = "fisc_" + xurl.rstrip("/").split("/")[-1]
            if fname in seen:
                continue
            seen.add(fname)
            fdest = RAW / fname
            if not (skip and fdest.exists()):
                print(f"GET {xurl}", flush=True)
                fetch(xurl, fdest)
            sheets.append(fdest)
    return sheets


def parse_periodo(text: str) -> tuple[str, tuple[date, date] | None]:
    """'... período de 14/12 a 18/12/2026 ...' -> ('14/12 a 18/12/2026', (ini,fim))"""
    m = re.search(r"(\d{1,2}(?:/\d{1,2})?(?:/\d{4})?)\s+a\s+(\d{1,2}/\d{1,2}/\d{4})", text or "")
    if not m:
        return (text or "").strip(), None
    a, b = m.group(1), m.group(2)
    try:
        fim = datetime.strptime(b, "%d/%m/%Y").date()
    except ValueError:
        return (text or "").strip(), None
    parts = a.split("/")
    try:
        return _periodo_span(a, b, fim, parts)
    except ValueError:
        return (text or "").strip(), None


def _periodo_span(a, b, fim, parts):
    if len(parts) == 1:
        ini = date(fim.year, fim.month, int(parts[0]))
    elif len(parts) == 2:
        ini = date(fim.year, int(parts[1]), int(parts[0]))
        if ini > fim:
            ini = date(fim.year - 1, ini.month, ini.day)
    else:
        ini = datetime.strptime(a, "%d/%m/%Y").date()
    return f"{a} a {b}", (ini, fim)


def classify(auto: str, motivo: str, interd: str, apreensao: str) -> str:
    sim = lambda v: norm(v or "").startswith("SIM")  # noqa: E731
    if sim(interd) or sim(apreensao):
        return "grave"
    if sim(auto):
        return "grave" if GRAVE_RE.search(motivo or "") else "formal"
    return "limpo"


def _colunas(header, nomes: dict, fallback: dict) -> dict:
    """Índice por nome do cabeçalho (sem acento/caixa); fallback posicional."""
    heads = [norm(c or "") for c in header]
    out = {}
    for key, candidatos in nomes.items():
        idx = next((i for i, h in enumerate(heads)
                    if any(h == c or h.startswith(c) for c in candidatos)), None)
        out[key] = idx if idx is not None else fallback.get(key)
    return out


def parse_fiscalizacao(sheets: list[Path], cnpjs: set[str]):
    import openpyxl
    events, periods, skipped = {}, [], collections.Counter()
    for sheet in sheets:
        wb = openpyxl.load_workbook(sheet, read_only=True, data_only=True)
        ws = wb.active
        rows = list(ws.iter_rows(values_only=True))
        wb.close()
        title_row = str(rows[0][0] or "") if rows else ""
        periodo, span = parse_periodo(title_row)
        if span is None:  # ex.: título com typo '60/07'; período vai no nome
            m = re.search(r"(\d{2})-(\d{2})-a-(\d{2})-(\d{2})-(\d{2})", sheet.name)
            if m:
                d1, m1, d2, m2, yy = (int(x) for x in m.groups())
                span = (date(2000 + yy, m1, d1), date(2000 + yy, m2, d2))
                periodo = f"{d1:02d}/{m1:02d} a {d2:02d}/{m2:02d}/{2000 + yy}"
        if span is None or span[1] < date(2026, 1, 1):
            skipped[f"planilha_fora_do_periodo:{sheet.name}"] += 1
            continue
        hdr = next((i for i, r in enumerate(rows)
                    if r and any(c and "CNPJ" == str(c).strip() for c in r)), None)
        if hdr is None:
            print(f"  planilha sem cabeçalho CNPJ: {sheet.name}")
            continue
        periods.append((periodo, sheet.name))
        col = _colunas(rows[hdr], {
            "cnpj": ("CNPJ",), "cidade": ("MUNICIPIO", "CIDADE"),
            "uf": ("UF", "ESTADO"), "tipo": ("TIPO", "SEGMENTO", "ATIVIDADE"),
            "auto": ("AUTO",), "motivo": ("MOTIVO DO AUTO", "MOTIVO AUTO"),
            "interd": ("INTERDICAO",), "motivo_i": ("MOTIVO DA INTERDICAO",),
            "apre": ("APREENSAO",), "motivo_a": ("MOTIVO DA APREENSAO",)},
            {"cnpj": 1, "cidade": 3, "uf": 4, "tipo": 5, "auto": 6,
             "motivo": 7, "interd": 8, "motivo_i": 9, "apre": 10, "motivo_a": 11})
        def cell(r, key):
            i = col[key]
            return r[i] if i is not None and i < len(r) else None
        for r in rows[hdr + 1:]:
            if not r or not cell(r, "cnpj"):
                continue
            cnpj = re.sub(r"\D", "", str(cell(r, "cnpj")))
            if len(cnpj) != 14:
                continue
            uf, cidade, tipo = norm(cell(r, "uf") or ""), norm(cell(r, "cidade") or ""), norm(cell(r, "tipo") or "")
            if not (uf == "MG" or (uf == "GO" and cidade == "CALDAS NOVAS")):
                continue
            if "POSTO" not in tipo:
                skipped["tipo_nao_posto"] += 1
                continue
            if cnpj not in cnpjs:
                skipped["cnpj_fora_do_cadastro"] += 1
                continue
            auto, motivo, interd, motivo_i, apre, motivo_a = (
                str(cell(r, k) or "").strip() for k in
                ("auto", "motivo", "interd", "motivo_i", "apre", "motivo_a"))
            status = classify(auto, motivo, interd, apre)
            if status == "limpo":
                descricao = "fiscalizado, sem auto/interdição/apreensão"
            else:
                parts = [motivo] if motivo else []
                if norm(interd).startswith("SIM"):
                    if motivo_i and norm(motivo_i) not in norm(motivo):
                        parts.append(motivo_i)
                    descricao = ". ".join(p.rstrip(".") for p in parts) + " [interdição cautelar]"
                else:
                    descricao = ". ".join(parts)
                if norm(apre).startswith("SIM") and motivo_a:
                    descricao += f" [apreensão: {motivo_a}]"
                descricao = descricao.strip() or "auto de infração (motivo não publicado)"
            h = hash_evento(cnpj, periodo, status)
            events[h] = {"cnpj": cnpj, "periodo": periodo, "span": span,
                         "status": status, "descricao": descricao,
                         "interdicao": 1 if norm(interd).startswith("SIM") else 0,
                         "hash": h, "sheet": sheet.name}
    return list(events.values()), periods, skipped


def parse_precos(lpc: str, skip: bool, cnpjs: set[str]):
    import openpyxl
    ini, fim = lpc.split("_")
    fname = f"revendas_lpc_{ini.replace('-', '_')}-{fim.replace('-', '_')}.xlsx"
    dest = RAW / fname
    url = ("https://www.gov.br/anp/pt-br/assuntos/precos-e-defesa-da-concorrencia"
           f"/precos/arquivos-lpc/{ini[:4]}/{fname}")
    if not (skip and dest.exists()):
        print(f"GET {url}", flush=True)
        fetch(url, dest)
    wb = openpyxl.load_workbook(dest, read_only=True, data_only=True)
    ws = wb.active
    rows = list(ws.iter_rows(values_only=True))
    wb.close()
    hdr = next(i for i, r in enumerate(rows)
               if r and any(c and str(c).strip() == "CNPJ" for c in r))
    col = _colunas(rows[hdr], {
        "cnpj": ("CNPJ",), "cidade": ("MUNICIPIO", "CIDADE"),
        "estado": ("ESTADO", "UF"), "produto": ("PRODUTO", "COMBUSTIVEL"),
        "preco": ("PRECO", "VALOR"), "coleta": ("DATA DA COLETA", "DATA COLETA", "COLETA")},
        {"cnpj": 0, "cidade": 8, "estado": 9, "produto": 11, "preco": 13, "coleta": 14})
    def cell(r, key):
        i = col[key]
        return r[i] if i is not None and i < len(r) else None
    precos, skipped = {}, collections.Counter()
    for r in rows[hdr + 1:]:
        if not r or not cell(r, "cnpj"):
            continue
        estado, cidade = norm(cell(r, "estado") or ""), norm(cell(r, "cidade") or "")
        if not (estado == "MINAS GERAIS" or
                (estado == "GOIAS" and cidade == "CALDAS NOVAS")):
            continue
        cnpj = re.sub(r"\D", "", str(cell(r, "cnpj")))
        if cnpj not in cnpjs:
            skipped["cnpj_fora_do_cadastro"] += 1
            continue
        fuel = FUEL_MAP.get(norm(cell(r, "produto") or ""))
        if not fuel:
            skipped[f"produto_{norm(cell(r, 'produto') or '')}"] += 1
            continue
        coleta = str(cell(r, "coleta"))[:10]
        fonte = "anp_" + coleta.replace("-", "_")
        valor = preco_float(cell(r, "preco"))
        if valor is None:
            skipped["preco_invalido"] += 1
            continue
        precos[(cnpj, coleta, fuel, fonte)] = valor
    return precos, skipped, url


# ---------------------------------------------------------------------- main
def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--lpc", default="2026-12-20_2026-12-26")
    ap.add_argument("--sql-only", action="store_true", help="não aplica no D1")
    ap.add_argument("--skip-download", action="store_true", help="usa data-raw/")
    args = ap.parse_args()
    RAW.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(ZoneInfo("America/Sao_Paulo")).isoformat(timespec="seconds")

    raw_postos = download_postos(args.skip_download)
    ibge = ibge_municipios(args.skip_download)
    postos = {}
    for p in raw_postos:
        cnpj = re.sub(r"\D", "", p.get("cnpj") or "")
        if len(cnpj) != 14:
            continue
        uf = (p.get("uf") or "").upper()
        mun_raw = p.get("municipio") or ""
        municipio = ibge.get((uf, norm(mun_raw))) or title(mun_raw)
        lat = preco_float(p.get("latitude")) if p.get("latitude") not in (None, "") else None
        lon = preco_float(p.get("longitude")) if p.get("longitude") not in (None, "") else None
        if lat is not None and not (-90 <= lat <= 90):
            lat = None
        if lon is not None and not (-180 <= lon <= 180):
            lon = None
        if lat == 0 or lon == 0:
            lat = lon = None
        postos[cnpj] = {
            "cnpj": cnpj, "nome": title(p.get("razaoSocial")),
            "bandeira": title(p.get("distribuidora")),
            "endereco": title(p.get("endereco")), "bairro": title(p.get("bairro")),
            "municipio": municipio, "uf": uf, "lat": lat, "lon": lon,
            "anp_aut": p.get("autorizacao") or None,
            "bandeira_vinc": p.get("dataVinculacao") or None,
            "coord_fonte": "anp" if lat is not None else None,
            "status": "nao"}
    cnpjs = set(postos)
    counts = collections.Counter()
    counts["postos_MG"] = sum(1 for p in postos.values() if p["uf"] == "MG")
    counts["postos_CaldasNovas"] = sum(1 for p in postos.values() if p["uf"] == "GO")
    counts["com_coordenadas"] = sum(1 for p in postos.values() if p["lat"] is not None)
    counts["sem_coordenadas"] = len(postos) - counts["com_coordenadas"]

    sheets = download_fiscalizacao(args.skip_download)
    events, periods, fskip = parse_fiscalizacao(sheets, cnpjs)
    counts["planilhas_fiscalizacao"] = len(sheets)
    counts["periodos"] = len({p for p, _ in periods})
    for e in events:
        counts[f"fisc_{e['status']}"] += 1
        p = postos[e["cnpj"]]
        if WORST[e["status"]] > WORST[p["status"]]:
            p["status"] = e["status"]
    counts["fisc_total"] = len(events)

    precos, pskip, lpc_url = parse_precos(args.lpc, args.skip_download, cnpjs)
    counts["precos"] = len(precos)
    counts["precos_postos"] = len({k[0] for k in precos})

    # Eventos já no D1 (mesmo CNPJ+período) não entram de novo.
    existing_spans = set()
    if not args.sql_only:
        res = d1("SELECT cnpj, periodo FROM fiscalizacoes")
        for row in res[0]["results"]:
            _, span = parse_periodo(row["periodo"] or "")
            if span:
                existing_spans.add((row["cnpj"], span))
    before = len(events)
    events = [e for e in events if (e["cnpj"], e["span"]) not in existing_spans]
    counts["fisc_ja_existentes_omitidas"] = before - len(events)
    counts["fisc_a_importar"] = len(events)

    # ------------------------------------------------------------ SQL gerado
    posto_sql = []
    for p in sorted(postos.values(), key=lambda x: (x["uf"], x["municipio"] or "", x["nome"] or "")):
        vals = [p["cnpj"], p["nome"], p["bandeira"], p["endereco"], p["bairro"],
                p["municipio"], p["uf"], p["lat"], p["lon"], p["anp_aut"],
                p["bandeira_vinc"], "[]", p["status"], stamp, p["coord_fonte"],
                nome_norm(p["nome"], p["municipio"], p["bairro"], p["endereco"])]
        posto_sql.append(
            "INSERT INTO postos (cnpj, nome, bandeira, endereco, bairro, municipio, uf,"
            " lat, lon, anp_aut, bandeira_vinc, apps_json, status, updated_at,"
              " coord_fonte, nome_norm) VALUES ("
            + ", ".join(sql_literal(v) for v in vals)
            + ") ON CONFLICT(cnpj) DO UPDATE SET"
              " nome=COALESCE(postos.nome, excluded.nome),"
              " bandeira=COALESCE(postos.bandeira, excluded.bandeira),"
              " endereco=COALESCE(postos.endereco, excluded.endereco),"
              " bairro=COALESCE(postos.bairro, excluded.bairro),"
              " municipio=COALESCE(excluded.municipio, postos.municipio),"
              " uf=COALESCE(excluded.uf, postos.uf),"
              " lat=CASE WHEN excluded.lat IS NOT NULL THEN excluded.lat ELSE postos.lat END,"
              " lon=CASE WHEN excluded.lon IS NOT NULL THEN excluded.lon ELSE postos.lon END,"
              " anp_aut=COALESCE(postos.anp_aut, excluded.anp_aut),"
              " bandeira_vinc=COALESCE(postos.bandeira_vinc, excluded.bandeira_vinc),"
              " apps_json=CASE WHEN postos.apps_json IS NOT NULL AND postos.apps_json<>'[]'"
              " THEN postos.apps_json ELSE excluded.apps_json END,"
              " status=excluded.status,"
              " nome_norm=excluded.nome_norm,"
              " coord_fonte=CASE WHEN excluded.lat IS NOT NULL THEN excluded.coord_fonte"
              " ELSE postos.coord_fonte END,"
              " updated_at=excluded.updated_at;")
    fisc_sql = []
    for e in sorted(events, key=lambda x: (x["span"] or (date.min, date.min), x["cnpj"])):
        vals = [e["cnpj"], e["periodo"],
                e["span"][1].isoformat() if e["span"] else periodo_fim_iso(e["periodo"]),
                e["status"], e["interdicao"], e["descricao"], e["hash"], stamp]
        fisc_sql.append(
            "INSERT INTO fiscalizacoes (cnpj, periodo, periodo_fim, status,"
            " interdicao_cautelar, descricao, hash_evento, created_at) VALUES ("
            + ", ".join(sql_literal(v) for v in vals)
            + ") ON CONFLICT(hash_evento) DO UPDATE SET"
              " status=excluded.status, descricao=excluded.descricao,"
              " periodo_fim=COALESCE(excluded.periodo_fim, fiscalizacoes.periodo_fim),"
              " interdicao_cautelar=excluded.interdicao_cautelar;")
    preco_sql = []
    for (cnpj, coleta, fuel, fonte), preco in sorted(precos.items()):
        vals = [cnpj, coleta, fuel, preco, fonte]
        preco_sql.append(
            "INSERT INTO precos_anp (cnpj, data_coleta, combustivel, preco, fonte) VALUES ("
            + ", ".join(sql_literal(v) for v in vals)
            + ") ON CONFLICT(cnpj, data_coleta, combustivel, fonte)"
              " DO UPDATE SET preco=excluded.preco;")
    batch_id = "mg-" + hashlib.sha256(
        json.dumps([sorted(cnpjs), [e["hash"] for e in events],
                    sorted(precos)], sort_keys=True).encode()).hexdigest()[:16]
    batch_sql = [
        "INSERT INTO import_batches (batch_id, origem, data_importacao,"
        " linhas_novas, linhas_atualizadas, status) VALUES ("
        + ", ".join(sql_literal(v) for v in [
            batch_id, f"import_mg:lpc_{args.lpc}", stamp,
            len(posto_sql) + len(fisc_sql) + len(preco_sql), 0, "concluido"])
        + ") ON CONFLICT(batch_id) DO NOTHING;"]

    for name, stmts in (("import_mg_postos.sql", posto_sql),
                        ("import_mg_fiscalizacoes.sql", fisc_sql),
                        ("import_mg_precos.sql", preco_sql)):
        (RAW / name).write_text("\n".join(stmts) + "\n", encoding="utf-8")

    print(json.dumps({"counts": dict(counts), "fisc_skip": dict(fskip),
                      "preco_skip": dict(pskip), "lpc_url": lpc_url,
                      "periodos": sorted({p for p, _ in periods})},
                     ensure_ascii=False, indent=1))
    if args.sql_only:
        print("SQL em data-raw/import_mg_*.sql (não aplicado)")
        return 0

    # ---------------------------------------------- migração + aplicação D1
    cols = {r["name"] for r in d1("PRAGMA table_info(postos)")[0]["results"]}
    mig = []
    if "municipio" not in cols:
        mig.append("ALTER TABLE postos ADD COLUMN municipio TEXT;")
    if "uf" not in cols:
        mig.append("ALTER TABLE postos ADD COLUMN uf TEXT;")
    if "coord_fonte" not in cols:
        mig.append("ALTER TABLE postos ADD COLUMN coord_fonte TEXT;")
    fcols = {r["name"] for r in d1("PRAGMA table_info(fiscalizacoes)")[0]["results"]}
    if "periodo_fim" not in fcols:
        mig.append("ALTER TABLE fiscalizacoes ADD COLUMN periodo_fim TEXT;")
    if "nome_norm" not in cols:
        mig.append("ALTER TABLE postos ADD COLUMN nome_norm TEXT;")
    mig += ["CREATE INDEX IF NOT EXISTS idx_postos_lat_lon ON postos (lat, lon);",
            "CREATE INDEX IF NOT EXISTS idx_postos_municipio_uf ON postos (municipio, uf);",
            "UPDATE postos SET municipio='Uberlândia', uf='MG'"
            " WHERE municipio IS NULL AND uf IS NULL;",
            "UPDATE postos SET coord_fonte='anp'"
            " WHERE coord_fonte IS NULL AND lat IS NOT NULL;"]
    d1("\n".join(mig))
    print("migração aplicada:", mig)
    d1_apply(posto_sql, "postos")
    d1_apply(fisc_sql, "fiscalizacoes")
    d1_apply(preco_sql + batch_sql, "precos+batch")

    res = d1(
        "SELECT (SELECT COUNT(*) FROM postos) postos,"
        " (SELECT COUNT(*) FROM postos WHERE uf='MG') mg,"
        " (SELECT COUNT(*) FROM postos WHERE uf='GO') go_caldas,"
        " (SELECT COUNT(*) FROM postos WHERE lat IS NOT NULL) com_coords,"
        " (SELECT COUNT(*) FROM postos WHERE lat IS NULL) sem_coords,"
        " (SELECT COUNT(*) FROM fiscalizacoes) fisc,"
        " (SELECT COUNT(*) FROM precos_anp) precos;"
        "SELECT status, COUNT(*) n FROM fiscalizacoes GROUP BY status;"
        "SELECT status, COUNT(*) n FROM postos GROUP BY status;")
    print("D1 depois:", json.dumps([r["results"] for r in res], ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
