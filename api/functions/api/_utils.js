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

export function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...CORS_HEADERS },
  });
}

export function options() {
  return new Response(null, { status: 204, headers: CORS_HEADERS });
}

export function normalizeCnpj(value) {
  const digits = String(value ?? "").replace(/\D/g, "");
  return digits.length === 14 ? digits : null;
}

export const STATUSES = ["grave", "formal", "limpo", "nao"];
export const APPS = ["kmv", "baratao", "shellbox"];

// Linha de `postos` (+ status corrente) -> objeto da API.
export function postoOut(row) {
  let apps = [];
  try { apps = JSON.parse(row.apps_json || "[]"); } catch { apps = []; }
  return {
    cnpj: row.cnpj,
    nome: row.nome,
    bandeira: row.bandeira,
    endereco: row.endereco,
    bairro: row.bairro,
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
export const STATUS_CORRENTE_SQL = `
  COALESCE(
    (SELECT f.status FROM fiscalizacoes f
      WHERE f.cnpj = p.cnpj ORDER BY f.id DESC LIMIT 1),
    p.status, 'nao') AS status_corrente`;
