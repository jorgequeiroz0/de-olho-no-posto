// Utilidades compartilhadas das Pages Functions (arquivo com "_" não vira rota).

// CORS: leitura pública (sem credenciais) p/ preview (*.pages.dev), produção
// e dev local. O POST /api/import continua protegido pelo Bearer token —
// CORS não é autenticação.
export const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
  "Access-Control-Max-Age": "86400",
};

// Cache de leitura pública: dados mudam em importações semanais; 5 min de
// cache + stale-while-revalidate alivia o D1 sem esconder importação nova
// por muito tempo. Erros (4xx/5xx) nunca são cacheados.
export const CACHE_CONTROL = "public, max-age=300, stale-while-revalidate=3600";

export function json(data, status = 200, { cache = false } = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ...CORS_HEADERS,
      ...(cache && status === 200 ? { "Cache-Control": CACHE_CONTROL } : {}),
    },
  });
}

export function options() {
  return new Response(null, { status: 204, headers: CORS_HEADERS });
}

export function normalizeCnpj(value) {
  const digits = String(value ?? "").replace(/\D/g, "");
  return digits.length === 14 ? digits : null;
}

// Minúsculas, sem acento, espaços colapsados: "Uberlândia" -> "uberlandia".
export function normalizeText(value) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .trim()
    .replace(/\s+/g, " ");
}

// bbox=minLon,minLat,maxLon,maxLat -> {minLon,minLat,maxLon,maxLat};
// undefined se ausente, null se inválido (formato, NaN, fora do globo,
// min >= max).
export function parseBbox(value) {
  if (value == null || value === "") return undefined;
  const parts = String(value).split(",");
  if (parts.length !== 4) return null;
  const nums = parts.map((p) => Number(p.trim()));
  if (nums.some((n) => !Number.isFinite(n))) return null;
  const [minLon, minLat, maxLon, maxLat] = nums;
  if (minLon < -180 || maxLon > 180 || minLat < -90 || maxLat > 90) return null;
  if (minLon >= maxLon || minLat >= maxLat) return null;
  return { minLon, minLat, maxLon, maxLat };
}

export const STATUSES = ["grave", "formal", "limpo", "nao"];
export const APPS = ["kmv", "baratao", "shellbox"];

// As colunas municipio/uf entram por migração separada (schema.sql/import).
// Até lá o banco só tem Uberlândia/MG: a API precisa funcionar antes e
// depois, sem 500 por coluna inexistente. Checagem com cache curto por
// isolate (a migração é detectada em <= 60s sem redeploy).
let _colunasCache = { ts: 0, tem: null };
export async function temMunicipioUf(env) {
  const agora = Date.now();
  if (_colunasCache.tem !== null && agora - _colunasCache.ts < 60_000) {
    return _colunasCache.tem;
  }
  try {
    const { results } = await env.DB.prepare(
      "SELECT name FROM pragma_table_info('postos') WHERE name IN ('municipio','uf')"
    ).all();
    _colunasCache = { ts: agora, tem: results.length === 2 };
  } catch {
    _colunasCache = { ts: agora, tem: false };
  }
  return _colunasCache.tem;
}

// Resolve o filtro ?municipio=&uf= para os valores canônicos gravados no
// banco, comparando sem acento/caixa em JS (o SQLite não tem unaccent e o
// lower() dele só cobre ASCII). A lista distinta de municípios é pequena
// (MG inteiro ~853 + Caldas Novas/GO), então a varredura é barata e o
// filtro principal vira um IN (...) indexável.
// Retorna:
//   null              -> sem filtro de município/uf
//   { vazio: true }   -> filtro não casa nada (responder lista vazia)
//   { pares: [{municipio, uf}, ...] } -> valores canônicos que casam
// Match exato (normalizado) tem preferência; sem exato, aceita substring
// ("caldas" acha "Caldas Novas"). uf, quando dado, é exato (maiúsculas).
export async function resolveMunicipio(env, municipio, uf) {
  const mun = municipio ? normalizeText(municipio) : "";
  const ufNorm = uf ? String(uf).trim().toUpperCase() : "";
  if (!mun && !ufNorm) return null;

  if (!(await temMunicipioUf(env))) {
    // Banco pré-migração: só existe Uberlândia/MG.
    const casaUberlandia = !mun || "uberlandia".includes(mun);
    const casaUf = !ufNorm || ufNorm === "MG";
    return casaUberlandia && casaUf
      ? { pares: [{ municipio: "Uberlândia", uf: "MG" }], preMigracao: true }
      : { vazio: true };
  }

  const { results } = await env.DB.prepare(
    "SELECT DISTINCT municipio, uf FROM postos WHERE municipio IS NOT NULL"
  ).all();
  let pares = results.filter((r) => !ufNorm || (r.uf || "").toUpperCase() === ufNorm);
  if (mun) {
    const exatos = pares.filter((r) => normalizeText(r.municipio) === mun);
    pares = exatos.length
      ? exatos
      : pares.filter((r) => normalizeText(r.municipio).includes(mun));
  }
  // Linhas legadas (pré-migração) ficam com municipio NULL e são todas de
  // Uberlândia/MG: entram no filtro dessa cidade até o backfill rodar.
  const casaLegado = (!mun || "uberlandia".includes(mun)) && (!ufNorm || ufNorm === "MG");
  if (casaLegado) {
    const legado = await env.DB.prepare(
      "SELECT COUNT(*) AS n FROM postos WHERE municipio IS NULL").first();
    if (legado?.n > 0) pares = [...pares, { municipio: null, uf: null }];
  }
  return pares.length ? { pares } : { vazio: true };
}

// Condição SQL + binds p/ um resultado de resolveMunicipio (alias p).
// Pré-migração não há coluna p/ filtrar: tudo no banco já é Uberlândia/MG.
export function municipioWhere(resolvido) {
  if (!resolvido || resolvido.preMigracao) return null;
  const conds = resolvido.pares.map((r) =>
    r.municipio == null ? "(p.municipio IS NULL)" : "(p.municipio = ? AND p.uf = ?)");
  const binds = resolvido.pares
    .filter((r) => r.municipio != null)
    .flatMap((r) => [r.municipio, r.uf]);
  return { sql: `(${conds.join(" OR ")})`, binds };
}

// Linha de `postos` (+ status corrente) -> objeto da API.
// municipio/uf: undefined (coluna ainda não existe) ou null (linha legada
// pré-migração) vira Uberlândia/MG, que é tudo o que o banco tinha antes
// da expansão; importações novas sempre gravam municipio/uf.
export function postoOut(row) {
  let apps = [];
  try { apps = JSON.parse(row.apps_json || "[]"); } catch { apps = []; }
  return {
    cnpj: row.cnpj,
    nome: row.nome,
    bandeira: row.bandeira,
    endereco: row.endereco,
    bairro: row.bairro,
    municipio: row.municipio ?? "Uberlândia",
    uf: row.uf ?? "MG",
    lat: row.lat,
    lon: row.lon,
    anp_aut: row.anp_aut,
    bandeira_vinc: row.bandeira_vinc,
    apps,
    status: row.status_corrente ?? row.status ?? "nao",
    updated_at: row.updated_at,
  };
}

// Status corrente = status da fiscalização mais recente (maior id = último
// evento importado); fallback p/ o status agregado gravado em postos.
export const STATUS_CORRENTE_EXPR = `
  COALESCE(
    (SELECT f.status FROM fiscalizacoes f
      WHERE f.cnpj = p.cnpj ORDER BY f.id DESC LIMIT 1),
    p.status, 'nao')`;
export const STATUS_CORRENTE_SQL = `${STATUS_CORRENTE_EXPR} AS status_corrente`;
