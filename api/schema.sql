-- Postos de Uberlândia / ANP 2026 — schema D1 (SQLite).
-- Aplicar:  wrangler d1 execute postos-uberlandia-anp --remote --file=api/schema.sql
-- Idempotente: CREATE ... IF NOT EXISTS em tudo; nenhum dado é apagado aqui.
-- Banco antigo sem municipio/uf: ALTER TABLE postos ADD COLUMN municipio TEXT;
-- ALTER TABLE postos ADD COLUMN uf TEXT; ALTER TABLE postos ADD COLUMN
-- coord_fonte TEXT; (SQLite não tem ADD COLUMN IF NOT
-- EXISTS — tools/import_mg.py confere o PRAGMA table_info antes de alterar.)

CREATE TABLE IF NOT EXISTS postos (
  cnpj          TEXT PRIMARY KEY,          -- somente dígitos (14)
  nome          TEXT NOT NULL,
  bandeira      TEXT,
  endereco      TEXT,
  bairro        TEXT,
  municipio     TEXT,                      -- ex.: 'Uberlândia' (NULL em bases antigas)
  uf            TEXT,                      -- ex.: 'MG'
  lat           REAL,                      -- NULL quando a fonte não tem coordenada
  lon           REAL,                      -- NULL quando a fonte não tem coordenada
  coord_fonte   TEXT CHECK (coord_fonte IN ('anp', 'nominatim')),
  anp_aut       TEXT,                      -- autorização ANP (ex.: PR/MG0218572)
  bandeira_vinc TEXT,                      -- data de vinculação à bandeira (DD/MM/AAAA, como na fonte)
  apps_json     TEXT NOT NULL DEFAULT '[]',-- JSON array: subconjunto de ["kmv","baratao","shellbox"]
  -- Status agregado da fonte (pior ocorrência do período). A API prefere o
  -- status da fiscalização mais recente e usa este como fallback (ex.: 'nao',
  -- posto sem nenhuma fiscalização registrada).
  status        TEXT CHECK (status IN ('grave', 'formal', 'limpo', 'nao')),
  updated_at    TEXT NOT NULL              -- ISO 8601
);

CREATE TABLE IF NOT EXISTS fiscalizacoes (
  id                   INTEGER PRIMARY KEY AUTOINCREMENT,
  cnpj                 TEXT NOT NULL REFERENCES postos (cnpj),
  periodo              TEXT,               -- texto original (ex.: '2 a 6/2/2026')
  status               TEXT NOT NULL CHECK (status IN ('grave', 'formal', 'limpo', 'nao')),
  interdicao_cautelar  INTEGER NOT NULL DEFAULT 0 CHECK (interdicao_cautelar IN (0, 1)),
  descricao            TEXT NOT NULL,      -- texto original, sem reescrita
  -- sha256(cnpj|periodo|descricao): chave natural do evento; reimportar a
  -- mesma fiscalização não duplica nem apaga histórico.
  hash_evento          TEXT NOT NULL UNIQUE,
  created_at           TEXT NOT NULL        -- ISO 8601
);

-- Preços coletados (ANP e Baratão; a origem vai em `fonte`, ex.:
-- 'anp_2026_12_15', 'baratao_2026_12_27').
CREATE TABLE IF NOT EXISTS precos_anp (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  cnpj        TEXT NOT NULL REFERENCES postos (cnpj),
  data_coleta TEXT NOT NULL,               -- ISO YYYY-MM-DD
  combustivel TEXT NOT NULL,               -- gasolina|etanol|aditivada|diesel_s10|diesel_s500|...
  preco       REAL NOT NULL,
  fonte       TEXT NOT NULL,
  UNIQUE (cnpj, data_coleta, combustivel, fonte)
);

CREATE TABLE IF NOT EXISTS import_batches (
  batch_id         TEXT PRIMARY KEY,
  origem           TEXT NOT NULL,
  data_importacao  TEXT NOT NULL,          -- ISO 8601
  linhas_novas     INTEGER NOT NULL DEFAULT 0,
  linhas_atualizadas INTEGER NOT NULL DEFAULT 0,
  status           TEXT NOT NULL           -- ex.: 'concluido' | 'erro'
);

CREATE INDEX IF NOT EXISTS idx_postos_bairro        ON postos (bairro);
CREATE INDEX IF NOT EXISTS idx_postos_lat_lon       ON postos (lat, lon);
CREATE INDEX IF NOT EXISTS idx_postos_municipio_uf  ON postos (municipio, uf);
CREATE INDEX IF NOT EXISTS idx_fiscalizacoes_status ON fiscalizacoes (status);
CREATE INDEX IF NOT EXISTS idx_fiscalizacoes_cnpj   ON fiscalizacoes (cnpj, id);
CREATE INDEX IF NOT EXISTS idx_precos_data_coleta   ON precos_anp (data_coleta);
CREATE INDEX IF NOT EXISTS idx_precos_cnpj_comb     ON precos_anp (cnpj, combustivel);
