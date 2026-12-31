// Testes da API com D1 mockado (sem dependências): node --test test/
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  escapeLike, normalizeText, nomeNormFor, parsePeriodoFim, isValidIsoDate,
  sqlNormalizeExpr, STATUS_CORRENTE_EXPR,
} from "../functions/api/_utils.js";
import { onRequestGet as postosGet } from "../functions/api/postos.js";
import {
  onRequestPost as importPost, validaCoordenada, validaPreco, chunk,
  resolvePeriodoFim, hashEvento,
} from "../functions/api/import.js";
import worker from "../worker-entry.js";

test("escapeLike escapa %, _ e barra", () => {
  assert.equal(escapeLike("%"), "\\%");
  assert.equal(escapeLike("a_b\\c%"), "a\\_b\\\\c\\%");
  assert.equal(escapeLike("uberlandia"), "uberlandia");
});

test("parsePeriodoFim cobre os formatos do banco", () => {
  assert.equal(parsePeriodoFim("14/12 a 18/12/2026"), "2026-12-18");
  assert.equal(parsePeriodoFim("2 a 6/2/2026"), "2026-02-06");
  assert.equal(parsePeriodoFim("22/12/2025 a 09/01/2026"), "2026-01-09");
  assert.equal(parsePeriodoFim("30/3 a 2/4/2026"), "2026-04-02");
  assert.equal(parsePeriodoFim("05/01/2027"), "2027-01-05");
  assert.equal(parsePeriodoFim("2027-01-05"), "2027-01-05");
  assert.equal(parsePeriodoFim("sem data"), null);
  assert.equal(parsePeriodoFim(""), null);
  assert.equal(parsePeriodoFim("1 a 32/13/2026"), null);
});

test("isValidIsoDate rejeita data inexistente", () => {
  assert.equal(isValidIsoDate("2026-02-28"), true);
  assert.equal(isValidIsoDate("2026-02-30"), false);
  assert.equal(isValidIsoDate("28/02/2026"), false);
});

test("status corrente ordena por periodo_fim, id desempata", () => {
  assert.match(STATUS_CORRENTE_EXPR,
    /ORDER BY f\.periodo_fim IS NULL, f\.periodo_fim DESC, f\.id DESC/);
});

test("nomeNormFor e sqlNormalizeExpr tiram acento/caixa", () => {
  assert.equal(
    nomeNormFor({ nome: "Posto São João", municipio: "Uberlândia",
                  bairro: "Aliança", endereco: "Av. Açúcar, 10" }),
    "posto sao joao uberlandia alianca av. acucar, 10");
  assert.match(sqlNormalizeExpr("p.bairro"), /replace\(.*'ç', 'c'\)/);
  assert.equal(normalizeText("São Geraldo"), "sao geraldo");
});

test("validação de coordenada/preço/período", () => {
  assert.equal(validaCoordenada(null, -90, 90, "lat", "x"), null);
  assert.equal(validaCoordenada("-18.9", -90, 90, "lat", "x"), -18.9);
  assert.throws(() => validaCoordenada(999, -90, 90, "lat", "x"), /lat inválido/);
  assert.throws(() => validaCoordenada("", -90, 90, "lat", "x"), /lat inválido/);
  assert.throws(() => validaPreco(0, "p"), /preco inválido/);
  assert.throws(() => validaPreco("abc", "p"), /preco inválido/);
  assert.equal(validaPreco("6.11", "p"), 6.11);
  assert.equal(resolvePeriodoFim("2 a 6/2/2026", null, "f"), "2026-02-06");
  assert.equal(resolvePeriodoFim("2 a 6/2/2026", "2026-02-07", "f"), "2026-02-07");
  assert.throws(() => resolvePeriodoFim("x", "07/02/2026", "f"), /periodo_fim inválido/);
  assert.deepEqual(chunk([1, 2, 3, 4, 5], 2), [[1, 2], [3, 4], [5]]);
});

// ---- D1 mockado -----------------------------------------------------------

function mockDbPostos(rows) {
  const chamadas = [];
  return {
    chamadas,
    prepare(sql) {
      const stmt = {
        binds: [],
        bind(...b) { stmt.binds = b; chamadas.push({ sql, binds: b }); return stmt; },
        async all() {
          if (sql.includes("SELECT p.*")) return { results: rows };
          return { results: [] };
        },
        async first() { return null; },
      };
      return stmt;
    },
  };
}

const linha = (i) => ({
  cnpj: String(i).padStart(14, "0"), nome: `Posto ${i}`, bandeira: null,
  endereco: null, bairro: null, municipio: "Uberlândia", uf: "MG",
  lat: null, lon: null, anp_aut: null, bandeira_vinc: null,
  apps_json: "[]", status: "nao", status_corrente: "nao",
  updated_at: "2026-12-31T00:00:00Z",
});

const get = (db, qs) => postosGet({
  request: new Request(`https://x.test/api/postos${qs}`), env: { DB: db },
});

test("GET /api/postos sem escopo: limite padrão 2000 + truncado", async () => {
  const db = mockDbPostos(Array.from({ length: 2001 }, (_, i) => linha(i)));
  const res = await get(db, "");
  const body = await res.json();
  assert.equal(body.total, 2000);
  assert.equal(body.truncado, true);
  assert.equal(db.chamadas[0].binds.at(-1), 2001); // LIMIT+1
});

test("GET /api/postos com bbox e sem limit: sem LIMIT", async () => {
  const db = mockDbPostos([linha(1), linha(2)]);
  const body = await (await get(db, "?bbox=-49,-19,-48,-18")).json();
  assert.equal(body.total, 2);
  assert.equal(body.truncado, undefined);
  assert.doesNotMatch(db.chamadas[0].sql, /LIMIT \?/);
});

test("GET /api/postos?q=% escapa o curinga", async () => {
  const db = mockDbPostos([]);
  await get(db, "?q=%25");
  const { sql, binds } = db.chamadas[0];
  assert.match(sql, /ESCAPE '\\'/);
  assert.ok(binds.includes("%\\%%"), `binds: ${JSON.stringify(binds)}`);
});

test("GET /api/postos?q= com acento busca normalizado; bairro idem", async () => {
  const db = mockDbPostos([]);
  await get(db, `?q=${encodeURIComponent("Uberlândia")}&bairro=${encodeURIComponent("São Geraldo")}`);
  const { binds } = db.chamadas[0];
  assert.ok(binds.includes("%uberlandia%"));
  assert.ok(binds.includes("sao geraldo"));
});

function mockDbImport({ batchErro = null } = {}) {
  const capturado = { statements: [], batches: [], counts: [] };
  const db = {
    capturado,
    prepare(sql) {
      const stmt = {
        sql, binds: [],
        bind(...b) { stmt.binds = b; return stmt; },
        async all() { capturado.counts.push({ sql, binds: stmt.binds }); return { results: [] }; },
      };
      capturado.statements.push(stmt);
      return stmt;
    },
    async batch(fatia) {
      if (batchErro) throw batchErro;
      capturado.batches.push(fatia.length);
      return [];
    },
  };
  return db;
}

const post = (db, payload) => importPost({
  request: new Request("https://x.test/api/import", {
    method: "POST",
    headers: { Authorization: "Bearer segredo", "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  }),
  env: { DB: db, IMPORT_TOKEN: "segredo" },
});

test("import rejeita lat/preço/data inválidos com 400", async () => {
  const casos = [
    { postos: [{ cnpj: "12345678000190", nome: "P", lat: 999, lon: 0 }] },
    { postos: [{ cnpj: "12345678000190", nome: "P", lat: 0, lon: -999 }] },
    { precos: [{ cnpj: "12345678000190", data_coleta: "2026-01-05",
                 combustivel: "gasolina", preco: -1, fonte: "anp" }] },
    { precos: [{ cnpj: "12345678000190", data_coleta: "2026-02-30",
                 combustivel: "gasolina", preco: 6, fonte: "anp" }] },
    { fiscalizacoes: [{ cnpj: "12345678000190", periodo: "2 a 6/2/2026",
                        periodo_fim: "06/02/2026", status: "limpo",
                        descricao: "ok" }] },
  ];
  for (const payload of casos) {
    const res = await post(mockDbImport(), payload);
    assert.equal(res.status, 400, JSON.stringify(payload));
    assert.ok((await res.json()).erro);
  }
});

test("import grava periodo_fim derivado e hash cnpj|periodo|status", async () => {
  const db = mockDbImport();
  const res = await post(db, { fiscalizacoes: [{
    cnpj: "12345678000190", periodo: "2 a 6/2/2026", status: "grave",
    descricao: "auto lavrado",
  }] });
  assert.equal(res.status, 200);
  const stmt = db.capturado.statements.find((s) => s.sql.includes("fiscalizacoes"));
  assert.equal(stmt.binds[2], "2026-02-06");
  assert.equal(stmt.binds[6], await hashEvento("12345678000190", "2 a 6/2/2026", "grave"));
  assert.match(stmt.sql, /ON CONFLICT\(hash_evento\) DO UPDATE SET[\s\S]*descricao=excluded\.descricao/);
});

test("import fatia o batch em 100 e counts em 90 binds", async () => {
  const db = mockDbImport();
  const precos = Array.from({ length: 250 }, (_, i) => ({
    cnpj: String(i).padStart(14, "0"), data_coleta: "2026-01-05",
    combustivel: "gasolina", preco: 6.1, fonte: "anp_2026_01_05",
  }));
  const res = await post(db, { precos });
  assert.equal(res.status, 200);
  assert.deepEqual(db.capturado.batches, [100, 100, 51]); // + import_batches
  assert.ok(db.capturado.counts.every((c) => c.binds.length <= 90));
});

test("import devolve JSON 500 se o D1 falhar", async () => {
  const db = mockDbImport({ batchErro: new Error("D1 fora do ar") });
  const res = await post(db, { precos: [{
    cnpj: "12345678000190", data_coleta: "2026-01-05",
    combustivel: "gasolina", preco: 6.1, fonte: "anp",
  }] });
  assert.equal(res.status, 500);
  assert.match((await res.json()).erro, /D1 fora do ar/);
});

test("worker-entry: % malformado no CNPJ vira 400, não 500", async () => {
  const res = await worker.fetch(
    new Request("https://x.test/api/postos/%E0%A4%A"), { DB: mockDbPostos([]) });
  assert.equal(res.status, 400);
});
