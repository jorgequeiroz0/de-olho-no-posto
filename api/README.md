# API — Postos de Uberlândia / ANP (Cloudflare Pages Functions + D1)

Deploy atual: Worker `postoanp` em https://postoanp.thermotime.workers.dev
(mesmos handlers via `worker-entry.js`; o Worker antigo
`postos-uberlandia-anp-api` segue no ar até ser desligado).

Functions em `functions/api/`, banco D1 `postos-uberlandia-anp` com binding `DB`
(ver `wrangler.toml`). Leitura é pública e sem credenciais; escrita só via
`POST /api/import` com Bearer token de secret do servidor. CORS liberado
(`Access-Control-Allow-Origin: *`) para preview (`*.pages.dev`), produção e
dev local — CORS não substitui o token do import.

## Endpoints

### `GET /api/postos`
Lista de postos com **status corrente** (status da fiscalização mais recente;
fallback: status agregado gravado em `postos`) e **último preço por
combustível** (maior `data_coleta`).

Filtros opcionais: `?q=` (nome/endereço/CNPJ), `?bandeira=`, `?bairro=`,
`?status=grave|formal|limpo|nao`, `?app=kmv|baratao|shellbox`.

```json
{ "total": 1, "postos": [{
  "cnpj": "63501651000185", "nome": "Auto Posto Baguari Ltda",
  "bandeira": "Ipiranga", "endereco": "...", "bairro": "Alto Umuarama",
  "lat": -18.8832332, "lon": -48.2504622,
  "anp_aut": "PR/MG0252157", "bandeira_vinc": "23/02/2026",
  "apps": ["kmv", "baratao"], "status": "formal",
  "updated_at": "2026-12-26T22:44:20-03:00",
  "precos": { "gasolina": { "preco": 5.85, "data_coleta": "2026-12-27",
                            "fonte": "baratao_2026_12_27" } }
}]}
```

`lat`/`lon` podem ser `null` (fonte sem coordenada): o cliente deve listar o
posto sem marcador no mapa.

### `GET /api/postos/:cnpj`
Detalhe (CNPJ com ou sem pontuação) + histórico de fiscalizações
(mais recente primeiro, `interdicao_cautelar` booleano) + série de preços
(`precos` cronológica e `precos_por_combustivel` agrupada).
`400` CNPJ inválido, `404` não encontrado.

### `GET /api/medias`
Média/mínimo/máximo por combustível **e fonte**, calculados em SQL sobre a
coleta mais recente de cada par (ANP e Baratão não são misturados: datas e
naturezas diferentes — preço de bomba pesquisado vs. preço no app).

```json
{ "medias": [{ "combustivel": "gasolina", "fonte": "anp_2026_12_15",
               "data_coleta": "2026-12-15", "media": 6.5029,
               "minimo": 5.97, "maximo": 6.59, "postos": 21 }] }
```

Combustíveis do Baratão mantêm a variante da fonte (`diesel_comum`,
`diesel_s10_ad`, `etanol_aditivado`, ...), sem fusão presumida com os da ANP
(`gasolina`, `etanol`, `aditivada`, `diesel_s10`, `diesel_s500`).

### `POST /api/import`
Importação incremental por upsert. Header obrigatório:
`Authorization: Bearer <IMPORT_TOKEN>` (secret do Pages; sem secret
configurado o endpoint responde `503`, token errado `401`).

```json
{ "origem": "anp-semana-2027-01",
  "postos": [{ "cnpj": "57.295.590/0001-44", "nome": "...", "bandeira": "Ipiranga",
               "endereco": "...", "bairro": "...", "lat": null, "lon": null,
               "anp_aut": "PR/MG...", "bandeira_vinc": "DD/MM/AAAA",
               "apps": ["kmv", "baratao"], "status": "limpo",
               "detalhes": ["05/01 a 09/01/2027: fiscalizado, sem auto/interdição/apreensão"],
               "precos": { "gasolina": 6.11, "coleta": "05/01/2027" } }],
  "fiscalizacoes": [{ "cnpj": "...", "periodo": "...", "descricao": "...", "status": "grave" }],
  "precos": [{ "cnpj": "...", "data_coleta": "2027-01-05",
               "combustivel": "gasolina", "preco": 6.49, "fonte": "anp_2027_01_05" }] }
```

Resposta: `{ "batch_id": "...", "linhas_novas": N, "linhas_atualizadas": M }`.
Regras (CNPJ normalizado, nunca apagar histórico, chaves naturais,
lat/lon nulos seguros): `tools/IMPORTACAO.md`. Alternativa offline equivalente:
`tools/import_incremental.py`.

## Deploy

Pré-requisitos: conta Cloudflare + `wrangler` autenticado. **Nada aqui foi
publicado ainda** — os passos abaixo são para executar quando decidir.

```bash
cd postos-uberlandia-anp

# 1. Criar o D1 e preencher database_id em api/wrangler.toml
wrangler d1 create postos-uberlandia-anp

# 2. Schema + seed (idempotentes; podem rodar de novo sem duplicar)
wrangler d1 execute postos-uberlandia-anp --remote --file=api/schema.sql
wrangler d1 execute postos-uberlandia-anp --remote --file=api/seed.sql

# 3. Secret do import (valor definido por você; nunca vai p/ o cliente/git)
wrangler pages secret put IMPORT_TOKEN --project-name postos-uberlandia-anp

# 4. Publicar o Pages (ajustar pages_build_output_dir no wrangler.toml
#    para a pasta de build do app ao integrar o frontend)
cd api && wrangler pages deploy
```

Dev local:

```bash
wrangler d1 execute postos-uberlandia-anp --local --file=api/schema.sql
wrangler d1 execute postos-uberlandia-anp --local --file=api/seed.sql
cd api && wrangler pages dev   # IMPORT_TOKEN via .dev.vars (não commitar)
```

Regenerar dados a partir do HTML fonte:

```bash
python3 tools/extract_html.py   # HTML -> app/assets/data/*.json + logos
python3 tools/build_seed.py     # JSON -> api/seed.sql
```
