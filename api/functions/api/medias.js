// GET /api/medias — média/mín/máx por combustível e fonte, calculados em SQL
// sobre a coleta mais recente de cada (combustível, fonte). ANP e Baratão
// ficam separados: são coletas de datas e naturezas diferentes.
import { json, options } from "./_utils.js";

export const onRequestOptions = options;

export async function onRequestGet({ env }) {
  const { results } = await env.DB.prepare(`
    WITH latest AS (
      SELECT combustivel, fonte, MAX(data_coleta) AS data_coleta
      FROM precos_anp GROUP BY combustivel, fonte
    )
    SELECT pr.combustivel, pr.fonte, pr.data_coleta,
           ROUND(AVG(pr.preco), 4) AS media,
           MIN(pr.preco) AS minimo,
           MAX(pr.preco) AS maximo,
           COUNT(*) AS postos
    FROM precos_anp pr
    JOIN latest l
      ON l.combustivel = pr.combustivel
     AND l.fonte = pr.fonte
     AND l.data_coleta = pr.data_coleta
    GROUP BY pr.combustivel, pr.fonte, pr.data_coleta
    ORDER BY pr.combustivel, pr.fonte`).all();
  return json({ medias: results });
}
