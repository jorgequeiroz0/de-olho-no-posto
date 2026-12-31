// Adapter: expõe as Pages Functions como Worker (mesmos handlers).
import { onRequestGet as postosGet } from "./functions/api/postos.js";
import { onRequestGet as postoGet } from "./functions/api/postos/[cnpj].js";
import { onRequestGet as mediasGet } from "./functions/api/medias.js";
import { onRequestPost as importPost } from "./functions/api/import.js";
import { options, json } from "./functions/api/_utils.js";
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (request.method === "OPTIONS") return options();
    const ctx = { request, env, params: {} };
    if (url.pathname === "/api/postos" && request.method === "GET") return postosGet(ctx);
    const m = url.pathname.match(/^\/api\/postos\/([^/]+)$/);
    if (m && request.method === "GET") {
      try { ctx.params.cnpj = decodeURIComponent(m[1]); }
      catch { return json({ erro: "CNPJ inválido" }, 400); }
      return postoGet(ctx);
    }
    if (url.pathname === "/api/medias" && request.method === "GET") return mediasGet(ctx);
    if (url.pathname === "/api/import" && request.method === "POST") return importPost(ctx);
    if (url.pathname === "/") return json({ servico: "postos-uberlandia-anp", rotas: ["/api/postos", "/api/postos/:cnpj", "/api/medias", "/api/import"] });
    return json({ erro: "rota não encontrada" }, 404);
  },
};
