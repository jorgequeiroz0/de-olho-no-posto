// GET /api/medias — média/mín/máx por combustível e fonte, calculados em SQL
// sobre a coleta mais recente de cada (combustível, fonte). ANP e Baratão
// ficam separados: são coletas de datas e naturezas diferentes.
// Escopo opcional: ?municipio=&uf= (sem acento/caixa) e/ou
// ?bbox=minLon,minLat,maxLon,maxLat. Sem parâmetros: tudo (compat).
// A "coleta mais recente" também é calculada dentro do escopo — média de
// Caldas Novas não usa a data da coleta de Belo Horizonte.
import { json, options, parseBbox, resolveMunicipio, municipioWhere } from "./_utils.js";

export const onRequestOptions = options;

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const municipio = url.searchParams.get("municipio");
  const uf = url.searchParams.get("uf");
  const bbox = parseBbox(url.searchParams.get("bbox"));
  if (bbox === null) {
    return json({ erro: "bbox inválido (esperado minLon,minLat,maxLon,maxLat)" }, 400);
  }
  if (uf && !/^[A-Za-z]{2}$/.test(uf.trim())) return json({ erro: "uf inválida" }, 400);

  const resolvido = await resolveMunicipio(env, municipio, uf);
  if (resolvido?.vazio) return json({ medias: [] }, 200, { cache: true });

  const where = [];
  const binds = [];
  if (bbox) {
    where.push("(p.lat BETWEEN ? AND ? AND p.lon BETWEEN ? AND ?)");
    binds.push(bbox.minLat, bbox.maxLat, bbox.minLon, bbox.maxLon);
  }
  const munWhere = municipioWhere(resolvido);
  if (munWhere) { where.push(munWhere.sql); binds.push(...munWhere.binds); }
  const whereSql = where.length ? "WHERE " + where.join(" AND ") : "";

  // O filtro (alias p) entra nas duas pontas: na CTE da coleta mais
  // recente e na agregação. Binds repetidos na mesma ordem.
  const { results } = await env.DB.prepare(`
    WITH latest AS (
      SELECT pr.combustivel, pr.fonte, MAX(pr.data_coleta) AS data_coleta
      FROM precos_anp pr
      JOIN postos p ON p.cnpj = pr.cnpj
      ${whereSql}
      GROUP BY pr.combustivel, pr.fonte
    )
    SELECT pr.combustivel, pr.fonte, pr.data_coleta,
           ROUND(AVG(pr.preco), 4) AS media,
           MIN(pr.preco) AS minimo,
           MAX(pr.preco) AS maximo,
           COUNT(*) AS postos
    FROM precos_anp pr
    JOIN postos p ON p.cnpj = pr.cnpj
    JOIN latest l
      ON l.combustivel = pr.combustivel
     AND l.fonte = pr.fonte
     AND l.data_coleta = pr.data_coleta
    ${whereSql}
    GROUP BY pr.combustivel, pr.fonte, pr.data_coleta
    ORDER BY pr.combustivel, pr.fonte`).bind(...binds, ...binds).all();
  return json({ medias: results }, 200, { cache: true });
}
