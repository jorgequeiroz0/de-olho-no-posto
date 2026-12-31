// GET /api/postos — lista de postos com status corrente e último preço
// por combustível.
// Filtros opcionais (combináveis):
//   ?bbox=minLon,minLat,maxLon,maxLat  só postos com lat/lon dentro da caixa
//   ?municipio=&uf=                    cidade (sem acento/caixa; substring
//                                      se não houver match exato)
//   ?q=&bandeira=&bairro=&status=&app= filtros originais (?q= e ?bairro=
//                                      sem acento/caixa; curingas de LIKE
//                                      no ?q= são literais)
//   ?limit=N                           teto de resultados (1..20000)
// Sem bbox nem municipio o limite padrão é 2000 (resposta ganha
// "truncado": true quando corta) — não devolver o estado inteiro numa
// chamada pública. Com bbox/municipio e sem limit, vem tudo do escopo.
import {
  json, options, postoOut, parseBbox, resolveMunicipio, municipioWhere,
  normalizeText, escapeLike, sqlNormalizeExpr,
  STATUS_CORRENTE_SQL, STATUS_CORRENTE_EXPR, STATUSES, APPS,
} from "./_utils.js";

export const onRequestOptions = options;

export const LIMITE_PADRAO_SEM_ESCOPO = 2000;

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const q = url.searchParams.get("q");
  const bandeira = url.searchParams.get("bandeira");
  const bairro = url.searchParams.get("bairro");
  const status = url.searchParams.get("status");
  const app = url.searchParams.get("app");
  const municipio = url.searchParams.get("municipio");
  const uf = url.searchParams.get("uf");
  const bbox = parseBbox(url.searchParams.get("bbox"));
  const limitRaw = url.searchParams.get("limit");
  if (status && !STATUSES.includes(status)) return json({ erro: "status inválido" }, 400);
  if (app && !APPS.includes(app)) return json({ erro: "app inválido" }, 400);
  if (bbox === null) {
    return json({ erro: "bbox inválido (esperado minLon,minLat,maxLon,maxLat)" }, 400);
  }
  let limit = null;
  if (limitRaw != null && limitRaw !== "") {
    limit = Number(limitRaw);
    if (!Number.isInteger(limit) || limit < 1 || limit > 20000) {
      return json({ erro: "limit inválido (1..20000)" }, 400);
    }
  } else if (!bbox && !municipio) {
    limit = LIMITE_PADRAO_SEM_ESCOPO;
  }
  if (uf && !/^[A-Za-z]{2}$/.test(uf.trim())) return json({ erro: "uf inválida" }, 400);

  const resolvido = await resolveMunicipio(env, municipio, uf);
  if (resolvido?.vazio) return json({ total: 0, postos: [] }, 200, { cache: true });

  const where = [];
  const binds = [];
  if (bbox) {
    where.push("(p.lat BETWEEN ? AND ? AND p.lon BETWEEN ? AND ?)");
    binds.push(bbox.minLat, bbox.maxLat, bbox.minLon, bbox.maxLon);
  }
  const munWhere = municipioWhere(resolvido);
  if (munWhere) { where.push(munWhere.sql); binds.push(...munWhere.binds); }
  if (q) {
    // Busca sem acento em nome_norm (nome+município+bairro+endereço);
    // nome/endereço crus como fallback p/ linha sem nome_norm (importação
    // antiga). Curingas escapados: q="%" não casa tudo. CNPJ só entra se
    // a busca tem dígitos.
    const termoNorm = `%${escapeLike(normalizeText(q))}%`;
    const termoCru = `%${escapeLike(q)}%`;
    const digitos = q.replace(/\D/g, "");
    const conds = [
      "p.nome_norm LIKE ? ESCAPE '\\'",
      "p.nome LIKE ? ESCAPE '\\'",
      "p.endereco LIKE ? ESCAPE '\\'",
    ];
    binds.push(termoNorm, termoCru, termoCru);
    if (digitos) {
      conds.push("p.cnpj LIKE ? ESCAPE '\\'");
      binds.push(`%${escapeLike(digitos)}%`);
    }
    where.push(`(${conds.join(" OR ")})`);
  }
  if (bandeira) { where.push("p.bandeira = ?"); binds.push(bandeira); }
  if (bairro) {
    where.push(`${sqlNormalizeExpr("p.bairro")} = ?`);
    binds.push(normalizeText(bairro));
  }
  if (app) { where.push("p.apps_json LIKE ?"); binds.push(`%"${app}"%`); }
  // Status corrente no WHERE (antes era filtro em JS depois de carregar
  // preços/fiscalizações de todo mundo).
  if (status) { where.push(`${STATUS_CORRENTE_EXPR} = ?`); binds.push(status); }

  const whereSql = where.length ? "WHERE " + where.join(" AND ") : "";
  // LIMIT+1 p/ sinalizar truncamento sem uma segunda query de contagem.
  const sql = `
    SELECT p.*, ${STATUS_CORRENTE_SQL}
    FROM postos p
    ${whereSql}
    ORDER BY p.nome
    ${limit ? "LIMIT ?" : ""}`;
  const stmt = env.DB.prepare(sql);
  const { results: rowsAll } = await (limit
    ? stmt.bind(...binds, limit + 1)
    : stmt.bind(...binds)).all();
  const truncado = limit != null && rowsAll.length > limit;
  const rows = truncado ? rowsAll.slice(0, limit) : rowsAll;

  // Preços e fiscalizações ESCOPADOS ao filtro (join com o mesmo WHERE,
  // alias p), em vez de varrer as tabelas inteiras. Com limit, o escopo
  // é o conjunto filtrado (superset dos retornados) — ainda proporcional
  // à área/cidade, nunca ao estado inteiro quando há bbox/municipio.
  const precosPorPosto = new Map();
  const fiscPorPosto = new Map();
  if (rows.length) {
    // Último preço por (cnpj, combustível): maior data_coleta, desempate id.
    const { results: precos } = await env.DB.prepare(`
      SELECT cnpj, combustivel, preco, data_coleta, fonte FROM (
        SELECT pr.*, ROW_NUMBER() OVER (
          PARTITION BY pr.cnpj, pr.combustivel
          ORDER BY pr.data_coleta DESC, pr.id DESC
        ) AS rn
        FROM precos_anp pr
        JOIN postos p ON p.cnpj = pr.cnpj
        ${whereSql}
      ) WHERE rn = 1`).bind(...binds).all();
    for (const pr of precos) {
      if (!precosPorPosto.has(pr.cnpj)) precosPorPosto.set(pr.cnpj, {});
      precosPorPosto.get(pr.cnpj)[pr.combustivel] = {
        preco: pr.preco, data_coleta: pr.data_coleta, fonte: pr.fonte,
      };
    }

    // Fiscalizações com motivo (descricao) para o card de detalhe, em
    // ordem cronológica do período (id desempata).
    const { results: fiscs } = await env.DB.prepare(`
      SELECT f.cnpj, f.periodo, f.periodo_fim, f.status,
             f.interdicao_cautelar, f.descricao
      FROM fiscalizacoes f
      JOIN postos p ON p.cnpj = f.cnpj
      ${whereSql}
      ORDER BY f.periodo_fim IS NULL, f.periodo_fim, f.id`).bind(...binds).all();
    for (const f of fiscs) {
      if (!fiscPorPosto.has(f.cnpj)) fiscPorPosto.set(f.cnpj, []);
      fiscPorPosto.get(f.cnpj).push({
        periodo: f.periodo, periodo_fim: f.periodo_fim, status: f.status,
        interdicao_cautelar: !!f.interdicao_cautelar, motivo: f.descricao,
      });
    }
  }

  const postos = rows.map((row) => ({ ...postoOut(row),
    precos: precosPorPosto.get(row.cnpj) ?? {},
    fiscalizacoes: fiscPorPosto.get(row.cnpj) ?? [] }));
  return json(
    { total: postos.length, ...(truncado ? { truncado: true } : {}), postos },
    200, { cache: true });
}
