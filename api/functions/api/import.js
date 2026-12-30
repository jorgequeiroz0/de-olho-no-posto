// POST /api/import — importação incremental (upsert), protegida por
// Authorization: Bearer <IMPORT_TOKEN> (secret do Pages, nunca no cliente).
// Payload e regras: api/README.md e tools/IMPORTACAO.md.
// Somente upserts: histórico nunca é apagado; lat/lon nulos não apagam
// coordenada conhecida.
import { json, options, normalizeCnpj, STATUSES, APPS } from "./_utils.js";

export const onRequestOptions = options;

function tokenOk(request, env) {
  const expected = env.IMPORT_TOKEN;
  if (!expected) return false; // sem secret configurado, import fica fechado
  const header = request.headers.get("Authorization") || "";
  const given = header.startsWith("Bearer ") ? header.slice(7) : "";
  if (given.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= given.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function hasInterdicao(descricao) {
  const text = descricao.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  if (text.includes("interdicao cautelar")) return true;
  if (!text.includes("interdi")) return false;
  return !/\bsem\b[^.]*interdi/.test(text); // "sem auto/interdição/apreensão" não conta
}

function brDateToIso(value) {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(String(value).trim());
  return m ? `${m[3]}-${m[2]}-${m[1]}` : null;
}

const POSTO_SQL = `
  INSERT INTO postos (cnpj, nome, bandeira, endereco, bairro, municipio, uf,
                      lat, lon, anp_aut, bandeira_vinc, apps_json, status,
                      updated_at)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(cnpj) DO UPDATE SET
    nome=excluded.nome, bandeira=excluded.bandeira,
    endereco=excluded.endereco, bairro=excluded.bairro,
    municipio=COALESCE(excluded.municipio, postos.municipio),
    uf=COALESCE(excluded.uf, postos.uf),
    lat=COALESCE(excluded.lat, postos.lat),
    lon=COALESCE(excluded.lon, postos.lon),
    anp_aut=COALESCE(excluded.anp_aut, postos.anp_aut),
    bandeira_vinc=COALESCE(excluded.bandeira_vinc, postos.bandeira_vinc),
    apps_json=excluded.apps_json, status=excluded.status,
    updated_at=excluded.updated_at`;

const FISCALIZACAO_SQL = `
  INSERT INTO fiscalizacoes (cnpj, periodo, status, interdicao_cautelar,
                             descricao, hash_evento, created_at)
  VALUES (?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(hash_evento) DO UPDATE SET
    status=excluded.status, interdicao_cautelar=excluded.interdicao_cautelar`;

const PRECO_SQL = `
  INSERT INTO precos_anp (cnpj, data_coleta, combustivel, preco, fonte)
  VALUES (?, ?, ?, ?, ?)
  ON CONFLICT(cnpj, data_coleta, combustivel, fonte)
  DO UPDATE SET preco=excluded.preco`;

export async function onRequestPost({ request, env }) {
  if (!env.IMPORT_TOKEN) return json({ erro: "IMPORT_TOKEN não configurado no servidor" }, 503);
  if (!tokenOk(request, env)) return json({ erro: "não autorizado" }, 401);

  let payload;
  try { payload = await request.json(); }
  catch { return json({ erro: "JSON inválido" }, 400); }

  const stamp = new Date().toISOString();
  const statements = [];
  const chaves = { postos: new Set(), fiscalizacoes: new Set(), precos: new Set() };

  try {
    for (const p of payload.postos ?? []) {
      const cnpj = normalizeCnpj(p.cnpj);
      if (!cnpj) throw new Error(`CNPJ inválido: ${p.cnpj}`);
      const status = p.status ?? "nao";
      if (!STATUSES.includes(status)) throw new Error(`status inválido: ${status}`);
      const apps = (p.apps ?? []).filter((a) => APPS.includes(a));
      statements.push(env.DB.prepare(POSTO_SQL).bind(
        cnpj, p.nome ?? null, p.bandeira ?? null, p.endereco ?? null,
        p.bairro ?? null, p.municipio ?? null, p.uf ?? null,
        p.lat ?? null, p.lon ?? null,
        p.anp_aut ?? null, p.bandeira_vinc ?? null,
        JSON.stringify(apps), status, stamp));
      chaves.postos.add(cnpj);

      for (const detalhe of p.detalhes ?? []) {
        const idx = detalhe.indexOf(": ");
        const periodo = idx >= 0 ? detalhe.slice(0, idx).trim() : "";
        const descricao = idx >= 0 ? detalhe.slice(idx + 2).trim() : detalhe.trim();
        const hash = await sha256Hex(`${cnpj}|${periodo}|${descricao}`);
        statements.push(env.DB.prepare(FISCALIZACAO_SQL).bind(
          cnpj, periodo, status, hasInterdicao(descricao) ? 1 : 0, descricao, hash, stamp));
        chaves.fiscalizacoes.add(hash);
      }

      const precos = p.precos ?? {};
      const { coleta, ...fuels } = precos;
      if (Object.keys(fuels).length) {
        const dataColeta = brDateToIso(coleta ?? "");
        if (!dataColeta) throw new Error(`posto ${cnpj}: precos sem coleta DD/MM/AAAA`);
        const fonte = p.precos_fonte ?? `anp_${dataColeta.replaceAll("-", "_")}`;
        for (const [combustivel, preco] of Object.entries(fuels)) {
          statements.push(env.DB.prepare(PRECO_SQL).bind(cnpj, dataColeta, combustivel, Number(preco), fonte));
          chaves.precos.add(`${cnpj}|${dataColeta}|${combustivel}|${fonte}`);
        }
      }
    }

    for (const f of payload.fiscalizacoes ?? []) {
      const cnpj = normalizeCnpj(f.cnpj);
      if (!cnpj) throw new Error(`CNPJ inválido: ${f.cnpj}`);
      if (!STATUSES.includes(f.status)) throw new Error(`status inválido: ${f.status}`);
      const periodo = f.periodo ?? "";
      const hash = await sha256Hex(`${cnpj}|${periodo}|${f.descricao}`);
      statements.push(env.DB.prepare(FISCALIZACAO_SQL).bind(
        cnpj, periodo, f.status, hasInterdicao(f.descricao) ? 1 : 0, f.descricao, hash, stamp));
      chaves.fiscalizacoes.add(hash);
    }

    for (const pr of payload.precos ?? []) {
      const cnpj = normalizeCnpj(pr.cnpj);
      if (!cnpj) throw new Error(`CNPJ inválido: ${pr.cnpj}`);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(pr.data_coleta ?? "")) {
        throw new Error(`data_coleta inválida (YYYY-MM-DD): ${pr.data_coleta}`);
      }
      statements.push(env.DB.prepare(PRECO_SQL).bind(
        cnpj, pr.data_coleta, pr.combustivel, Number(pr.preco), pr.fonte));
      chaves.precos.add(`${cnpj}|${pr.data_coleta}|${pr.combustivel}|${pr.fonte}`);
    }
  } catch (e) {
    return json({ erro: e.message }, 400);
  }

  if (!statements.length) return json({ erro: "payload vazio" }, 400);

  // Novas vs. atualizadas: o que já existia antes do batch.
  const existentes = { postos: 0, fiscalizacoes: 0, precos: 0 };
  if (chaves.postos.size) {
    const { results } = await env.DB.prepare(
      `SELECT cnpj FROM postos WHERE cnpj IN (${[...chaves.postos].map(() => "?").join(",")})`
    ).bind(...chaves.postos).all();
    existentes.postos = results.length;
  }
  if (chaves.fiscalizacoes.size) {
    const { results } = await env.DB.prepare(
      `SELECT hash_evento FROM fiscalizacoes WHERE hash_evento IN (${[...chaves.fiscalizacoes].map(() => "?").join(",")})`
    ).bind(...chaves.fiscalizacoes).all();
    existentes.fiscalizacoes = results.length;
  }
  if (chaves.precos.size) {
    const { results } = await env.DB.prepare(
      `SELECT cnpj || '|' || data_coleta || '|' || combustivel || '|' || fonte AS chave
       FROM precos_anp
       WHERE cnpj || '|' || data_coleta || '|' || combustivel || '|' || fonte
             IN (${[...chaves.precos].map(() => "?").join(",")})`
    ).bind(...chaves.precos).all();
    existentes.precos = results.length;
  }
  const total = chaves.postos.size + chaves.fiscalizacoes.size + chaves.precos.size;
  const atualizadas = existentes.postos + existentes.fiscalizacoes + existentes.precos;
  const novas = total - atualizadas;

  const batchId = crypto.randomUUID();
  statements.push(env.DB.prepare(`
    INSERT INTO import_batches (batch_id, origem, data_importacao,
                                linhas_novas, linhas_atualizadas, status)
    VALUES (?, ?, ?, ?, ?, 'concluido')`
  ).bind(batchId, payload.origem ?? "api-import", stamp, novas, atualizadas));

  await env.DB.batch(statements); // atômico no D1
  return json({ batch_id: batchId, linhas_novas: novas, linhas_atualizadas: atualizadas });
}
