# Importação incremental — regras da rotina de upsert

Duas vias equivalentes, mesma semântica:

1. **API**: `POST /api/import` com `Authorization: Bearer <IMPORT_TOKEN>`
   (ver `api/README.md`).
2. **SQL gerado**: `python3 tools/import_incremental.py payload.json --out import.sql`
   e depois `wrangler d1 execute postos-uberlandia-anp --remote --file=import.sql`.

O seed inicial (`tools/build_seed.py` → `api/seed.sql`) segue as mesmas regras.

## Regras

- **CNPJ normalizado**: só dígitos, exatamente 14. Payload com CNPJ inválido
  é rejeitado inteiro (API: HTTP 400; script: aborta sem gerar SQL parcial).
- **Nunca apagar histórico**: a rotina só faz `INSERT ... ON CONFLICT DO UPDATE`.
  Nenhum `DELETE`, nenhum `DROP`, nenhuma limpeza de coletas antigas.
  Fiscalização ou preço que some de uma planilha nova continua no banco.
- **Chaves naturais de deduplicação**:
  - posto: `cnpj`;
  - fiscalização: `hash_evento = sha256("cnpj|periodo|descricao")` — reimportar
    o mesmo evento atualiza `status`/`interdicao_cautelar`, não duplica;
  - preço: `(cnpj, data_coleta, combustivel, fonte)` — corrigir o preço de uma
    coleta atualiza o valor; coleta nova (outra data/fonte) entra como linha nova,
    formando a série histórica.
- **lat/lon nulos são seguros**: posto novo sem coordenada entra com `NULL`
  (o app deve tratar: sem marcador no mapa, mas presente na lista). Em update,
  `lat/lon` (e `anp_aut`/`bandeira_vinc`) nulos **não apagam** o valor conhecido
  (`COALESCE(excluded.lat, postos.lat)`); coordenada nova não-nula substitui.
- **Status**: só `grave|formal|limpo|nao`. O status gravado em `postos` é o
  agregado da fonte; o status corrente exibido pela API é o da fiscalização
  mais recente (maior `id`), com fallback para `postos.status`.
- **Interdição cautelar**: flag derivada da descrição, com guarda de negação —
  "fiscalizado, sem auto/interdição/apreensão" não conta como interdição.
- **Auditoria**: toda importação grava uma linha em `import_batches`
  (`batch_id`, `origem`, `data_importacao`, linhas novas/atualizadas, `status`).
  No script/seed o `batch_id` é determinístico (hash do payload): reimportar o
  mesmo arquivo não cria batch duplicado. Na API é um UUID por chamada.
- **Sem contagens hardcoded**: nenhuma etapa assume quantidade de postos,
  fiscalizações ou preços; tudo é computado do payload/banco.
