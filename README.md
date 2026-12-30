# De Olho no Posto

App para consultar os postos de combustível de **Minas Gerais e de
Caldas Novas/GO** com os dados públicos da **ANP (Agência Nacional do
Petróleo, Gás Natural e Biocombustíveis)**: fiscalização de 2026 (autos de
infração, interdições cautelares) e preços coletados no Levantamento de
Preços de Combustíveis (LPC). Nasceu em Uberlândia (152 postos) e expandiu
na v1.1.0 com carga por área: o app baixa só os postos da região visível
do mapa, nunca o estado inteiro.

## O que o app faz

- Mapa com os postos, marcadores por status de fiscalização
  (grave, formal, limpo, não fiscalizado), selo de preço ANP e
  agrupamento (clusters com contagem) em zoom aberto;
- Abre na sua localização (se a permissão já estiver concedida) ou em
  Uberlândia; pan/zoom carrega as células de 0,25° que faltam, com
  cache offline por área (TTL de 48h) — zoom aberto demais pede para
  aproximar em vez de baixar o estado;
- Busca unificada sem acento: digitar filtra o já carregado; enviar
  busca cidade na API (`Caldas Novas`, `Belo Horizonte/MG`, `caldas`)
  e move o mapa, ou posto por nome/endereço/CNPJ;
- Filtros combináveis (status, só com preço ANP, KMV, Baratão,
  Shell Box, bandeira) em painel lateral, valendo para os postos
  carregados na área (a nota de escopo no topo diz quantos são);
- Chips de preço médio da cidade/área atual com ranking dos postos;
- Card de detalhe com histórico de fiscalização, preços, regra dos 70%
  (etanol × gasolina), copiar CNPJ e abrir no Google Maps/Waze;
- Tema claro como padrão (escuro opcional), geolocalização, cache
  offline por área e seed embutido de Uberlândia como fallback.

## Stack

- **App:** Flutter (Android/APK e Web do mesmo código), `flutter_map`;
- **API:** Cloudflare Workers — `https://postoanp.thermotime.workers.dev`
  (`GET /api/postos`, `GET /api/postos/:cnpj`, `GET /api/medias`,
  `POST /api/import` protegido por token);
- **Banco:** Cloudflare D1 (SQLite), carga idempotente por UPSERT,
  histórico nunca apagado por ausência em importação.

## Estrutura

| Pasta | Conteúdo |
|---|---|
| `app/` | App Flutter (telas, estado, filtros, testes) |
| `api/` | Cloudflare Pages Functions/Worker, `schema.sql`, `seed.sql` |
| `tools/` | Extração do HTML original, geração de seed, importação incremental |

## Como rodar

Pré-requisitos: Flutter SDK (canal estável) e, para Android, Android SDK.

```bash
cd app
flutter pub get
flutter test
flutter run            # aparelho/emulador conectado
flutter build apk --release
flutter build web --release
```

A API publicada já vem configurada como base padrão do app
(`?bbox=`/`?municipio=&uf=` — ver `api/README.md`); o seed embutido
(`app/assets/data/postos_uberlandia_anp_2026.json`) permite abrir o app
mesmo sem rede.

## Fontes de dados e atribuição

- Cadastro de revendedores, fiscalização semanal e preços (LPC): **ANP** —
  dados públicos, com atribuição à agência como fonte.
- Coordenadas de postos sem lat/lon no cadastro ANP: geocodificação via
  Nominatim, dados © OpenStreetMap contributors (ODbL), marcadas com
  `coord_fonte='nominatim'` (as da ANP têm `coord_fonte='anp'`).
- Preços do app Baratão: coleta própria, identificados separadamente dos
  preços ANP.
- Tiles do mapa: Esri (escuro/satélite), OpenStreetMap.de (claro) e
  OpenTopoMap (relevo), cada um sob seus termos de uso e atribuição.

## Avisos importantes

- **Auto de infração e interdição cautelar são medidas em processo
  administrativo**, com direito a defesa — não são condenação definitiva.
- **Ausência de fiscalização não é aprovação** de qualidade: posto não
  fiscalizado em 2026 simplesmente não foi visitado no período.
- **Preços são amostra com data de coleta** (semana do LPC), não preço em
  tempo real, e não cobrem todos os postos.
- Logos e nomes de bandeiras (Ipiranga, Vibra, Raízen/Shell, Ale, Rio Branco
  etc.) são **marcas de seus respectivos donos**, usados apenas para
  identificação dos postos. Este projeto não é afiliado à ANP nem a nenhuma
  distribuidora.

## Licença

[GNU AGPL-3.0](LICENSE) — Copyright (C) 2026 Jorge Oliveira.
Quem distribuir uma versão modificada, ou oferecê-la como serviço de rede,
precisa disponibilizar o código-fonte sob a mesma licença.
