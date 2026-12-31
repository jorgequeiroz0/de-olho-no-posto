#!/usr/bin/env bash
# Deploy do Worker `postoanp` a partir do repositório.
# Requer wrangler autenticado na conta (npx wrangler login). O secret
# IMPORT_TOKEN e o binding D1 (wrangler.jsonc) são preservados pelo
# deploy; o valor do secret nunca passa por aqui.
set -euo pipefail
cd "$(dirname "$0")"

for f in worker-entry.js functions/api/_utils.js functions/api/postos.js \
         functions/api/medias.js functions/api/import.js \
         "functions/api/postos/[cnpj].js"; do
  node --check "$f"
done
node --test test/*.test.js

npx wrangler deploy --config wrangler.jsonc

# Smoke pós-deploy (somente leitura).
base="https://postoanp.thermotime.workers.dev"
curl -fsS "$base/api/postos?q=%25" | head -c 200; echo
curl -fsS "$base/api/medias?municipio=uberlandia" | head -c 200; echo
