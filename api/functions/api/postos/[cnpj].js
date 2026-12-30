// GET /api/postos/:cnpj — detalhe + histórico de fiscalizações + série de preços.
import { json, options, normalizeCnpj, postoOut, STATUS_CORRENTE_SQL } from "../_utils.js";

export const onRequestOptions = options;

export async function onRequestGet({ params, env }) {
  const cnpj = normalizeCnpj(params.cnpj);
  if (!cnpj) return json({ erro: "CNPJ inválido" }, 400);

  const row = await env.DB.prepare(
    `SELECT p.*, ${STATUS_CORRENTE_SQL} FROM postos p WHERE p.cnpj = ?`
  ).bind(cnpj).first();
  if (!row) return json({ erro: "posto não encontrado" }, 404);

  const { results: fiscalizacoes } = await env.DB.prepare(`
    SELECT id, periodo, status, interdicao_cautelar, descricao, created_at
    FROM fiscalizacoes WHERE cnpj = ? ORDER BY id DESC`).bind(cnpj).all();

  const { results: precos } = await env.DB.prepare(`
    SELECT combustivel, preco, data_coleta, fonte
    FROM precos_anp WHERE cnpj = ?
    ORDER BY data_coleta ASC, combustivel ASC, id ASC`).bind(cnpj).all();

  const precosPorCombustivel = {};
  for (const pr of precos) {
    (precosPorCombustivel[pr.combustivel] ??= []).push({
      preco: pr.preco, data_coleta: pr.data_coleta, fonte: pr.fonte,
    });
  }

  return json({
    posto: postoOut(row),
    fiscalizacoes: fiscalizacoes.map((f) => ({
      ...f, interdicao_cautelar: Boolean(f.interdicao_cautelar),
    })),
    precos,
    precos_por_combustivel: precosPorCombustivel,
  }, 200, { cache: true });
}
