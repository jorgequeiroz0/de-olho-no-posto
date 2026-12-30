// GET /api/postos — lista de postos com status corrente e último preço
// por combustível. Filtros opcionais: ?q=&bandeira=&bairro=&status=&app=
import { json, options, postoOut, STATUS_CORRENTE_SQL, STATUSES, APPS } from "./_utils.js";

export const onRequestOptions = options;

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const q = url.searchParams.get("q");
  const bandeira = url.searchParams.get("bandeira");
  const bairro = url.searchParams.get("bairro");
  const status = url.searchParams.get("status");
  const app = url.searchParams.get("app");
  if (status && !STATUSES.includes(status)) return json({ erro: "status inválido" }, 400);
  if (app && !APPS.includes(app)) return json({ erro: "app inválido" }, 400);

  const where = [];
  const binds = [];
  if (q) { where.push("(p.nome LIKE ? OR p.endereco LIKE ? OR p.cnpj LIKE ?)"); binds.push(`%${q}%`, `%${q}%`, `%${q.replace(/\D/g, "")}%`); }
  if (bandeira) { where.push("p.bandeira = ?"); binds.push(bandeira); }
  if (bairro) { where.push("p.bairro = ?"); binds.push(bairro); }
  if (app) { where.push("p.apps_json LIKE ?"); binds.push(`%"${app}"%`); }

  const sql = `
    SELECT p.*, ${STATUS_CORRENTE_SQL}
    FROM postos p
    ${where.length ? "WHERE " + where.join(" AND ") : ""}
    ORDER BY p.nome`;
  const { results: rows } = await env.DB.prepare(sql).bind(...binds).all();

  // Último preço por (cnpj, combustível): maior data_coleta, desempate id.
  const { results: precos } = await env.DB.prepare(`
    SELECT cnpj, combustivel, preco, data_coleta, fonte FROM (
      SELECT *, ROW_NUMBER() OVER (
        PARTITION BY cnpj, combustivel ORDER BY data_coleta DESC, id DESC
      ) AS rn FROM precos_anp
    ) WHERE rn = 1`).all();
  const precosPorPosto = new Map();
  for (const pr of precos) {
    if (!precosPorPosto.has(pr.cnpj)) precosPorPosto.set(pr.cnpj, {});
    precosPorPosto.get(pr.cnpj)[pr.combustivel] = {
      preco: pr.preco, data_coleta: pr.data_coleta, fonte: pr.fonte,
    };
  }

  // Fiscalizações com motivo (descricao) para o card de detalhe.
  const { results: fiscs } = await env.DB.prepare(`
    SELECT cnpj, periodo, status, interdicao_cautelar, descricao
    FROM fiscalizacoes ORDER BY id`).all();
  const fiscPorPosto = new Map();
  for (const f of fiscs) {
    if (!fiscPorPosto.has(f.cnpj)) fiscPorPosto.set(f.cnpj, []);
    fiscPorPosto.get(f.cnpj).push({
      periodo: f.periodo, status: f.status,
      interdicao_cautelar: !!f.interdicao_cautelar, motivo: f.descricao,
    });
  }

  let postos = rows.map((row) => ({ ...postoOut(row),
    precos: precosPorPosto.get(row.cnpj) ?? {},
    fiscalizacoes: fiscPorPosto.get(row.cnpj) ?? [] }));
  if (status) postos = postos.filter((p) => p.status === status);
  return json({ total: postos.length, postos });
}
