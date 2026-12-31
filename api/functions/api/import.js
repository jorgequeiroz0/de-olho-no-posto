// POST /api/import — importação incremental (upsert), protegida por
// Authorization: Bearer <IMPORT_TOKEN> (secret do Worker, nunca no cliente).
// Payload e regras: api/README.md e tools/IMPORTACAO.md.
// Somente upserts: histórico nunca é apagado; lat/lon nulos não apagam
// coordenada conhecida.
import {
  json, options, normalizeCnpj, nomeNormFor, parsePeriodoFim, isValidIsoDate,
  STATUSES, APPS,
} from "./_utils.js";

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

export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// Chave natural do evento: sha256(cnpj|periodo|status). Sem a descricao,
// p/ redação corrigida pela ANP atualizar a linha em vez de duplicar.
// O status entra porque há eventos legítimos do mesmo CNPJ+período com
// status diferentes (auto numa visita, "sem auto" em outra na mesma
// semana) — chave só cnpj|periodo apagaria um deles.
export function hashEvento(cnpj, periodo, status) {
  return sha256Hex(`${cnpj}|${periodo}|${status}`);
}

export function hasInterdicao(descricao) {
  const text = String(descricao ?? "").toLowerCase().normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "");
  if (text.includes("interdicao cautelar")) return true;
  if (!text.includes("interdi")) return false;
  return !/\bsem\b[^.]*interdi/.test(text); // "sem auto/interdição/apreensão" não conta
}

export function brDateToIso(value) {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(String(value ?? "").trim());
  if (!m) return null;
  const iso = `${m[3]}-${m[2]}-${m[1]}`;
  return isValidIsoDate(iso) ? iso : null;
}

// Número finito dentro da faixa, ou null se ausente; lança se presente e
// inválido (string vazia/não-numérica não vira 0 em silêncio).
export function validaCoordenada(value, min, max, campo, cnpj) {
  if (value == null) return null;
  const n = typeof value === "string" && value.trim() === "" ? NaN : Number(value);
  if (!Number.isFinite(n) || n < min || n > max) {
    throw new Error(`posto ${cnpj}: ${campo} inválido (${value}); esperado ${min}..${max}`);
  }
  return n;
}

export function validaPreco(value, contexto) {
  const n = typeof value === "string" && value.trim() === "" ? NaN : Number(value);
  if (!Number.isFinite(n) || n <= 0) {
    throw new Error(`${contexto}: preco inválido (${value}); esperado número finito positivo`);
  }
  return n;
}

// periodo_fim explícito (ISO válido) ou derivado do texto do período.
export function resolvePeriodoFim(periodo, periodoFim, contexto) {
  if (periodoFim != null && periodoFim !== "") {
    if (!isValidIsoDate(periodoFim)) {
      throw new Error(`${contexto}: periodo_fim inválido (YYYY-MM-DD): ${periodoFim}`);
    }
    return periodoFim;
  }
  return parsePeriodoFim(periodo);
}

export function chunk(items, tamanho) {
  const fatias = [];
  for (let i = 0; i < items.length; i += tamanho) fatias.push(items.slice(i, i + tamanho));
  return fatias;
}

const POSTO_SQL = `
  INSERT INTO postos (cnpj, nome, bandeira, endereco, bairro, municipio, uf,
                      lat, lon, anp_aut, bandeira_vinc, apps_json, status,
                      updated_at, nome_norm)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
    updated_at=excluded.updated_at, nome_norm=excluded.nome_norm`;

const FISCALIZACAO_SQL = `
  INSERT INTO fiscalizacoes (cnpj, periodo, periodo_fim, status,
                             interdicao_cautelar, descricao, hash_evento,
                             created_at)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(hash_evento) DO UPDATE SET
    periodo=excluded.periodo,
    periodo_fim=COALESCE(excluded.periodo_fim, fiscalizacoes.periodo_fim),
    status=excluded.status,
    interdicao_cautelar=excluded.interdicao_cautelar,
    descricao=excluded.descricao`;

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
      if (!p.nome || String(p.nome).trim() === "") {
        throw new Error(`posto ${cnpj}: nome é obrigatório`);
      }
      const status = p.status ?? "nao";
      if (!STATUSES.includes(status)) throw new Error(`status inválido: ${status}`);
      const lat = validaCoordenada(p.lat, -90, 90, "lat", cnpj);
      const lon = validaCoordenada(p.lon, -180, 180, "lon", cnpj);
      const apps = (p.apps ?? []).filter((a) => APPS.includes(a));
      statements.push(env.DB.prepare(POSTO_SQL).bind(
        cnpj, p.nome, p.bandeira ?? null, p.endereco ?? null,
        p.bairro ?? null, p.municipio ?? null, p.uf ?? null,
        lat, lon,
        p.anp_aut ?? null, p.bandeira_vinc ?? null,
        JSON.stringify(apps), status, stamp, nomeNormFor(p)));
      chaves.postos.add(cnpj);

      for (const detalhe of p.detalhes ?? []) {
        const texto = String(detalhe);
        const idx = texto.indexOf(": ");
        const periodo = idx >= 0 ? texto.slice(0, idx).trim() : "";
        const descricao = idx >= 0 ? texto.slice(idx + 2).trim() : texto.trim();
        const hash = await hashEvento(cnpj, periodo, status);
        statements.push(env.DB.prepare(FISCALIZACAO_SQL).bind(
          cnpj, periodo, parsePeriodoFim(periodo), status,
          hasInterdicao(descricao) ? 1 : 0, descricao, hash, stamp));
        chaves.fiscalizacoes.add(hash);
      }

      const precos = p.precos ?? {};
      const { coleta, ...fuels } = precos;
      if (Object.keys(fuels).length) {
        const dataColeta = brDateToIso(coleta ?? "");
        if (!dataColeta) throw new Error(`posto ${cnpj}: precos sem coleta DD/MM/AAAA válida`);
        const fonte = p.precos_fonte ?? `anp_${dataColeta.replaceAll("-", "_")}`;
        for (const [combustivel, preco] of Object.entries(fuels)) {
          statements.push(env.DB.prepare(PRECO_SQL).bind(
            cnpj, dataColeta, combustivel,
            validaPreco(preco, `posto ${cnpj} ${combustivel}`), fonte));
          chaves.precos.add(`${cnpj}|${dataColeta}|${combustivel}|${fonte}`);
        }
      }
    }

    for (const f of payload.fiscalizacoes ?? []) {
      const cnpj = normalizeCnpj(f.cnpj);
      if (!cnpj) throw new Error(`CNPJ inválido: ${f.cnpj}`);
      if (!STATUSES.includes(f.status)) throw new Error(`status inválido: ${f.status}`);
      if (!f.descricao || String(f.descricao).trim() === "") {
        throw new Error(`fiscalização ${cnpj}: descricao é obrigatória`);
      }
      const periodo = f.periodo ?? "";
      const periodoFim = resolvePeriodoFim(periodo, f.periodo_fim, `fiscalização ${cnpj}`);
      const hash = await hashEvento(cnpj, periodo, f.status);
      statements.push(env.DB.prepare(FISCALIZACAO_SQL).bind(
        cnpj, periodo, periodoFim, f.status,
        hasInterdicao(f.descricao) ? 1 : 0, f.descricao, hash, stamp));
      chaves.fiscalizacoes.add(hash);
    }

    for (const pr of payload.precos ?? []) {
      const cnpj = normalizeCnpj(pr.cnpj);
      if (!cnpj) throw new Error(`CNPJ inválido: ${pr.cnpj}`);
      if (!isValidIsoDate(pr.data_coleta ?? "")) {
        throw new Error(`data_coleta inválida (YYYY-MM-DD): ${pr.data_coleta}`);
      }
      if (!pr.combustivel || !pr.fonte) {
        throw new Error(`preço ${cnpj}: combustivel e fonte são obrigatórios`);
      }
      statements.push(env.DB.prepare(PRECO_SQL).bind(
        cnpj, pr.data_coleta, pr.combustivel,
        validaPreco(pr.preco, `preço ${cnpj} ${pr.combustivel}`), pr.fonte));
      chaves.precos.add(`${cnpj}|${pr.data_coleta}|${pr.combustivel}|${pr.fonte}`);
    }
  } catch (e) {
    return json({ erro: e.message }, 400);
  }

  if (!statements.length) return json({ erro: "payload vazio" }, 400);

  try {
    // Novas vs. atualizadas: o que já existia antes do batch. IN (...) em
    // fatias p/ não estourar o teto de binds do D1 em payload grande.
    const contar = async (sqlDe, chavesSet) => {
      let n = 0;
      for (const fatia of chunk([...chavesSet], 90)) {
        const { results } = await env.DB.prepare(sqlDe(fatia.length))
          .bind(...fatia).all();
        n += results.length;
      }
      return n;
    };
    const placeholders = (n) => Array(n).fill("?").join(",");
    const existentes = {
      postos: await contar(
        (n) => `SELECT cnpj FROM postos WHERE cnpj IN (${placeholders(n)})`,
        chaves.postos),
      fiscalizacoes: await contar(
        (n) => `SELECT hash_evento FROM fiscalizacoes WHERE hash_evento IN (${placeholders(n)})`,
        chaves.fiscalizacoes),
      precos: await contar(
        (n) => `SELECT cnpj || '|' || data_coleta || '|' || combustivel || '|' || fonte AS chave
                FROM precos_anp
                WHERE cnpj || '|' || data_coleta || '|' || combustivel || '|' || fonte
                      IN (${placeholders(n)})`,
        chaves.precos),
    };
    const total = chaves.postos.size + chaves.fiscalizacoes.size + chaves.precos.size;
    const atualizadas = existentes.postos + existentes.fiscalizacoes + existentes.precos;
    const novas = total - atualizadas;

    const batchId = crypto.randomUUID();
    statements.push(env.DB.prepare(`
      INSERT INTO import_batches (batch_id, origem, data_importacao,
                                  linhas_novas, linhas_atualizadas, status)
      VALUES (?, ?, ?, ?, ?, 'concluido')`
    ).bind(batchId, payload.origem ?? "api-import", stamp, novas, atualizadas));

    // Fatias de 100: payload grande não vai num batch() só. Cada fatia é
    // atômica no D1; entre fatias não há transação (upserts idempotentes,
    // reimportar o mesmo payload completa o que faltar).
    for (const fatia of chunk(statements, 100)) {
      await env.DB.batch(fatia);
    }
    return json({ batch_id: batchId, linhas_novas: novas, linhas_atualizadas: atualizadas });
  } catch (e) {
    return json({ erro: `falha na importação: ${e.message}` }, 500);
  }
}
