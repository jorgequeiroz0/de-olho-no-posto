# API — Postos MG + Caldas Novas/GO / ANP (Cloudflare Pages Functions + D1)

Deploy atual: Worker `postoanp` em https://postoanp.thermotime.workers.dev
(mesmos handlers via `worker-entry.js`; o Worker antigo
`postos-uberlandia-anp-api` segue no ar até ser desligado).

Functions em `functions/api/`, banco D1 `postos-uberlandia-anp` com binding `DB`
(ver `wrangler.jsonc`; o `wrangler.toml` descreve o Pages antigo). Leitura é pública e sem credenciais; escrita só via
`POST /api/import` com Bearer token de secret do servidor. CORS liberado
(`Access-Control-Allow-Origin: *`) para preview (`*.pages.dev`), produção e
dev local — CORS não substitui o token do import.

## Endpoints

### `GET /api/postos`
Lista de postos com **status corrente** (status da fiscalização com maior
`periodo_fim`, a data do evento — não a ordem de importação; fallback:
status agregado gravado em `postos`) e **último preço por combustível**
(maior `data_coleta`).

Filtros opcionais (combináveis):

- `?bbox=minLon,minLat,maxLon,maxLat` — só postos com lat/lon dentro da
  caixa (`400` se inválido: formato, fora do globo ou min ≥ max);
- `?municipio=&uf=` — cidade sem acento/caixa (`uberlandia` acha
  Uberlândia); sem match exato, aceita substring (`caldas` acha
  Caldas Novas);
- `?q=` (nome/município/bairro/endereço/CNPJ, sem acento/caixa via coluna
  `nome_norm`; `%`, `_` e `\` são literais, não curingas),
  `?bandeira=`, `?bairro=` (exato, sem acento/caixa),
  `?status=grave|formal|limpo|nao`, `?app=kmv|baratao|shellbox`;
- `?limit=N` (1..20000) — teto de resultados; resposta ganha
  `"truncado": true` quando corta.

Sem `bbox` nem `municipio` (e sem `limit` explícito), o teto padrão é
**2000** com `"truncado": true` quando corta — a chamada pública não
devolve mais o estado inteiro. Com `bbox`/`municipio` e sem `limit`, vem
tudo do escopo. Preços e fiscalizações são buscados com join no mesmo
filtro (escopados à área/cidade, não à tabela inteira). GETs respondem com
`Cache-Control: public, max-age=300, stale-while-revalidate=3600`; a
compressão (gzip/zstd) é da borda do Cloudflare, conforme o
`Accept-Encoding` do cliente.

```json
{ "total": 1, "postos": [{
  "cnpj": "63501651000185", "nome": "Auto Posto Baguari Ltda",
  "bandeira": "Ipiranga", "endereco": "...", "bairro": "Alto Umuarama",
  "municipio": "Uberlândia", "uf": "MG",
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
(mais recente primeiro por `periodo_fim`, `interdicao_cautelar` booleano)
+ série de preços (`precos`, cronológica).
`400` CNPJ inválido, `404` não encontrado.

### `GET /api/medias`
Média/mínimo/máximo por combustível **e fonte**, calculados em SQL sobre a
coleta mais recente de cada par (ANP e Baratão não são misturados: datas e
naturezas diferentes — preço de bomba pesquisado vs. preço no app).
Escopo opcional: `?municipio=&uf=` (mesma regra de acento/substring) e/ou
`?bbox=`; a coleta mais recente também é calculada dentro do escopo.
Sem parâmetros: tudo (compat).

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
  "fiscalizacoes": [{ "cnpj": "...", "periodo": "05/01 a 09/01/2027",
                      "periodo_fim": "2027-01-09", "descricao": "...", "status": "grave" }],
  "precos": [{ "cnpj": "...", "data_coleta": "2027-01-05",
               "combustivel": "gasolina", "preco": 6.49, "fonte": "anp_2027_01_05" }] }
```

Resposta: `{ "batch_id": "...", "linhas_novas": N, "linhas_atualizadas": M }`.
Validação: `lat` −90..90, `lon` −180..180, `preco` finito positivo,
`data_coleta`/`periodo_fim` ISO de verdade (`periodo_fim` é opcional —
sem ele, é derivado do texto de `periodo`); inválido responde `400` com a
causa, falha do D1 responde `500` em JSON. A escrita vai em fatias de 100
statements por `batch()`.
Chave do evento: `hash_evento = sha256(cnpj|periodo|status)` — redação
corrigida da `descricao` atualiza a linha; o status entra porque há
eventos legítimos do mesmo CNPJ+período com status diferentes.
Regras (CNPJ normalizado, nunca apagar histórico, chaves naturais,
lat/lon nulos seguros): `tools/IMPORTACAO.md`. Alternativa offline equivalente:
`tools/import_incremental.py`.

## Deploy

Worker `postoanp`, config em `wrangler.jsonc` (nome, `worker-entry.js`,
binding D1 `DB`). Redeploy a partir da raiz do repositório:

```bash
cd api
./deploy.sh   # node --check + testes + wrangler deploy + smoke de leitura
# equivalente manual: npx wrangler deploy --config wrangler.jsonc
```

Requer wrangler autenticado (`npx wrangler login`). O secret
`IMPORT_TOKEN` fica no Worker e é preservado pelo deploy; p/ definir ou
rotacionar: `npx wrangler secret put IMPORT_TOKEN --config wrangler.jsonc`
(valor nunca vai p/ o cliente/git). Testes da API (D1 mockado, sem
dependências): `npm test` em `api/`.

Setup original do zero (D1 + Pages antigo, referência histórica):

```bash
# 1. Criar o D1 e preencher database_id em api/wrangler.jsonc
wrangler d1 create postos-uberlandia-anp

# 2. Schema + seed (idempotentes; podem rodar de novo sem duplicar)
wrangler d1 execute postos-uberlandia-anp --remote --file=api/schema.sql
wrangler d1 execute postos-uberlandia-anp --remote --file=api/seed.sql

# 3. Secret do import
cd api && npx wrangler secret put IMPORT_TOKEN --config wrangler.jsonc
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
