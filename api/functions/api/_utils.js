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
// por muito tempo. Erros (4xx/5xx) nunca são cacheados. A compressão
// (gzip/zstd) é feita pela borda do Cloudflare conforme o Accept-Encoding
// do cliente — verificada ao vivo; não comprimir à mão no Worker.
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

// Escapa curingas de LIKE p/ uso com ESCAPE '\': q="%" casa só "%" literal.
export function escapeLike(value) {
  return String(value ?? "").replace(/[\\%_]/g, (c) => `\\${c}`);
}

// Texto normalizado gravado em postos.nome_norm (busca ?q= sem acento):
// nome + município + bairro + endereço.
export function nomeNormFor({ nome, municipio, bairro, endereco } = {}) {
  return normalizeText([nome, municipio, bairro, endereco]
    .filter((v) => v != null && String(v).trim() !== "").join(" "));
}

// Expressão SQL equivalente (aproximada) a normalizeText p/ uma coluna:
// lower() do SQLite só cobre ASCII, então os acentos maiúsculos entram na
// cadeia de replace também. Usada no filtro ?bairro= (comparação exata
// sem acento/caixa).
const ACENTOS_SQL = [
  ["áàâãäÁÀÂÃÄ", "a"], ["éèêëÉÈÊË", "e"], ["íìîïÍÌÎÏ", "i"],
  ["óòôõöÓÒÔÕÖ", "o"], ["úùûüÚÙÛÜ", "u"], ["çÇ", "c"], ["ñÑ", "n"],
];
export function sqlNormalizeExpr(coluna) {
  let expr = `lower(trim(COALESCE(${coluna}, '')))`;
  for (const [chars, base] of ACENTOS_SQL) {
    for (const ch of chars) expr = `replace(${expr}, '${ch}', '${base}')`;
  }
  return expr;
}

// ISO YYYY-MM-DD de verdade (rejeita 2026-02-30).
export function isValidIsoDate(value) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value ?? "").trim());
  if (!m) return false;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

// Fim do período de fiscalização como ISO, a partir do texto da fonte.
// Formatos presentes no banco: "14/12 a 18/12/2026", "2 a 6/2/2026",
// "22/12/2025 a 09/01/2026", "30/3 a 2/4/2026". Também aceita data única
// "DD/MM/AAAA" e ISO. Sem parse -> null (periodo_fim fica NULL e o status
// corrente cai no desempate por id).
export function parsePeriodoFim(texto) {
  const t = String(texto ?? "").trim();
  if (!t) return null;
  if (isValidIsoDate(t)) return t;
  const m = /(\d{1,2})\/(\d{1,2})\/(\d{4})\s*$/.exec(t);
  if (!m) return null;
  const iso = `${m[3]}-${m[2].padStart(2, "0")}-${m[1].padStart(2, "0")}`;
  return isValidIsoDate(iso) ? iso : null;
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
  return pares.length ? { pares } : { vazio: true };
}

// Condição SQL + binds p/ um resultado de resolveMunicipio (alias p).
export function municipioWhere(resolvido) {
  if (!resolvido) return null;
  const conds = resolvido.pares.map(() => "(p.municipio = ? AND p.uf = ?)");
  const binds = resolvido.pares.flatMap((r) => [r.municipio, r.uf]);
  return { sql: `(${conds.join(" OR ")})`, binds };
}

// Linha de `postos` (+ status corrente) -> objeto da API.
// municipio/uf NULL (importação antiga sem cidade) vira Uberlândia/MG p/
// não quebrar cliente que espera string; importações novas gravam os dois.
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

// Status corrente = status da fiscalização com maior periodo_fim (data do
// evento, não ordem de importação); id só desempata (mesmo período ou
// periodo_fim NULL). Fallback p/ o status agregado gravado em postos.
export const STATUS_CORRENTE_EXPR = `
  COALESCE(
    (SELECT f.status FROM fiscalizacoes f
      WHERE f.cnpj = p.cnpj
      ORDER BY f.periodo_fim IS NULL, f.periodo_fim DESC, f.id DESC
      LIMIT 1),
    p.status, 'nao')`;
export const STATUS_CORRENTE_SQL = `${STATUS_CORRENTE_EXPR} AS status_corrente`;
