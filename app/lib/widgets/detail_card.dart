import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../logic/filters.dart';
import '../models/posto.dart';
import 'glass.dart';

// ---------------------------------------------------------------------------
// Helpers de fiscalização (top-level p/ teste)
// ---------------------------------------------------------------------------

bool _motivoLimpo(Fiscalizacao f) {
  if (f.status == 'limpo') return true;
  final m = semAcento(f.motivo);
  return m.contains('sem auto') ||
      m.contains('sem autuacao') ||
      m.contains('nenhuma autuacao') ||
      m.contains('sem interdicao') ||
      m.contains('fiscalizado, sem');
}

/// Posto sem autuação: status limpo, ou todos os motivos registrados
/// são de fiscalização limpa/sem autuação.
bool postoSemAutuacao(Posto p) =>
    p.status == 'limpo' ||
    (p.motivos.isNotEmpty && p.motivos.every(_motivoLimpo));

/// Título da seção de fiscalização: quem foi fiscalizado e não teve
/// autuação não vê "motivo da autuação/interdição" (não houve nenhuma).
String tituloFiscalizacao(Posto p) => postoSemAutuacao(p)
    ? 'Fiscalização ANP 2026 — nenhuma autuação registrada'
    : 'Fiscalização ANP 2026 — motivo da autuação/interdição';

/// Período da fiscalização mais recente (pela data final do período,
/// ex.: "13/07 a 17/07/2026"), ou null se nenhum motivo traz período.
String? ultimaFiscalizacao(Posto p) {
  String? melhor;
  var melhorChave = -1;
  for (final f in p.motivos) {
    final periodo = f.periodo;
    if (periodo == null || periodo.isEmpty) continue;
    // Última data do período é a data final da fiscalização.
    final datas = RegExp(r'(\d{1,2})/(\d{1,2})(?:/(\d{4}))?')
        .allMatches(periodo).toList();
    var chave = 0;
    if (datas.isNotEmpty) {
      final d = datas.last;
      final ano = int.tryParse(d.group(3) ?? '') ?? 2026;
      chave = ano * 10000 +
          int.parse(d.group(2)!) * 100 +
          int.parse(d.group(1)!);
    }
    if (chave >= melhorChave) {
      melhorChave = chave;
      melhor = periodo;
    }
  }
  return melhor;
}

/// Remove o sufixo redundante "[interdição cautelar]" do motivo — a
/// interdição já vai na linha do período, em caixa normal.
String motivoSemInterdicao(String motivo) => motivo
    .replaceAll(
        RegExp(r'\s*\[interdi[çc][ãa]o cautelar\]\s*$', caseSensitive: false),
        '')
    .trim();


/// Quebra o motivo bruto da ANP em itens, removendo fragmentos
/// duplicados (a planilha concatena categoria + detalhe e repete o
/// trecho, ex.: "Bomba Medidora - Aferição Irregular (bomba baixa).
/// Planta simplificada: ausência ou em desacordo Aferição Irregular
/// (bomba baixa)."). Sem perder informação: fragmento só cai se já
/// apareceu (normalizado, sem acento/caixa) ou se é sufixo repetido
/// de um item anterior.
List<String> motivoItens(String motivo) {
  final limpo = motivoSemInterdicao(motivo);
  if (limpo.isEmpty) return const [];
  // Separa por ". " e "; " mantendo frases com sentido.
  final partes = limpo
      .split(RegExp(r'(?<=[.;])\s+'))
      .map((s) => s.trim().replaceAll(RegExp(r'[.;]+$'), '').trim())
      .where((s) => s.isNotEmpty)
      .toList();
  String norm(String s) => semAcento(s).toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ').trim();
  final itens = <String>[];
  final vistos = <String>[];
  for (var parte in partes) {
    var n = norm(parte);
    // Remove sufixo que repete trecho já visto (ex.: "... em desacordo
    // Aferição Irregular (bomba baixa)" após item com esse trecho).
    for (final v in vistos) {
      // maior sufixo de n que aparece em v, com >= 3 palavras
      final palavras = n.split(' ');
      for (var i = 0; i <= palavras.length - 3; i++) {
        final sufixo = palavras.sublist(i).join(' ');
        if (v.contains(sufixo)) {
          parte = parte.split(RegExp(r'\s+')).take(i).join(' ');
          parte = parte.replaceAll(RegExp(r'[:\-–—]+$'), '').trim();
          n = norm(parte);
          break;
        }
      }
      if (n.isEmpty) break;
    }
    if (n.isEmpty) continue;
    if (vistos.any((v) => v == n || v.contains(n))) continue;
    itens.add(parte);
    vistos.add(n);
  }
  return itens;
}

/// Resumo em texto p/ compartilhar (copiado p/ a área de transferência;
/// sem dependência nova de share). Nome, status, preço e cidade.
String resumoCompartilhavel(Posto p) {
  final linhas = <String>[
    p.nome,
    'Status: ${statusLabels[p.status] ?? p.status}',
  ];
  // Gasolina de preferência; senão etanol; senão o primeiro preço.
  String? comb;
  for (final c in ['gasolina', 'etanol', ...p.precos.keys]) {
    if (p.precos.containsKey(c)) { comb = c; break; }
  }
  if (comb != null) {
    final info = p.precos[comb]!;
    final data = fmtDataColeta(info.dataColeta);
    linhas.add('${fuelLabels[comb] ?? comb}: ${brl(info.preco)} '
        '(${info.fonteLabel}${data != null ? ', coleta $data' : ''})');
  }
  final cidade = p.cidadeUf ?? (p.bairro.isEmpty ? null : p.bairro);
  if (cidade != null) linhas.add(cidade);
  return linhas.join('\n');
}

// ---------------------------------------------------------------------------
// Gauge da regra dos 70%
// ---------------------------------------------------------------------------

/// Barra 0–100% da razão etanol/gasolina, com marcador nos 70%,
/// preenchimento até a razão (clamp 0..1), veredito e fonte.
class Regra70Gauge extends StatelessWidget {
  final double ratio;
  final String fonteLabel;
  const Regra70Gauge({super.key, required this.ratio, required this.fonteLabel});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final txt = cs.onSurface;
    final txt2 = cs.onSurfaceVariant;
    final clamped = ratio.clamp(0.0, 1.0);
    final pct = (ratio * 100).toStringAsFixed(0);
    final veredito = regra70Veredito(ratio);
    final cor = ratio <= 0.70
        ? const Color(0xFF1FA463)
        : const Color(0xFFF08A1D);
    return Semantics(
      label: 'Regra dos 70%: etanol/gasolina = $pct%, $veredito, '
          'fonte $fonteLabel',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 4, runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('Regra dos 70%',
              style: TextStyle(color: txt, fontWeight: FontWeight.w700)),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Se o etanol custar até 70% do preço da gasolina, '
                'ele compensa; acima disso, a gasolina rende mais por real.',
            child: Icon(Icons.help_outline, size: 18, color: txt2),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: cor.withValues(alpha: .18),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(veredito,
                style: TextStyle(
                    color: cor, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        ]),
        const SizedBox(height: 4),
        Text('Etanol/gasolina = $pct% · fonte $fonteLabel',
            style: TextStyle(color: txt2, fontSize: 13)),
        const SizedBox(height: 8),
        LayoutBuilder(builder: (context, constraints) {
          final w = constraints.maxWidth;
          return Column(children: [
            SizedBox(
              height: 16,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned(
                  left: 0, right: 0, top: 3,
                  child: Container(
                    height: 10,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                Positioned(
                  left: 0, top: 3,
                  child: Container(
                    width: math.max(10.0, w * clamped),
                    height: 10,
                    decoration: BoxDecoration(
                      color: cor,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                // Marcador dos 70%.
                Positioned(
                  left: w * 0.70 - 1, top: 0,
                  child: Container(width: 2, height: 16, color: txt),
                ),
              ]),
            ),
            SizedBox(
              height: 16,
              child: Stack(children: [
                Positioned(
                    left: 0,
                    child: Text('0%',
                        style: TextStyle(color: txt2, fontSize: 11))),
                Positioned(
                  left: w * 0.70 - 14, width: 28,
                  child: Text('70%',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: txt, fontSize: 11,
                          fontWeight: FontWeight.w700)),
                ),
                Positioned(
                    right: 0,
                    child: Text('100%',
                        style: TextStyle(color: txt2, fontSize: 11))),
              ]),
            ),
          ]);
        }),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Card de detalhe
// ---------------------------------------------------------------------------

/// Header fixo (handle, badge da bandeira, nome, chip de status e
/// fechar 48dp); o corpo rola abaixo, com Scrollbar e respiro de
/// SafeArea embaixo. O pai limita a altura (ConstrainedBox).
class DetailCard extends StatefulWidget {
  final Posto posto;
  final Map<String, double> medias;
  final VoidCallback onClose;
  const DetailCard(
      {super.key, required this.posto, required this.medias,
      required this.onClose});

  @override
  State<DetailCard> createState() => _DetailCardState();
}

class _DetailCardState extends State<DetailCard> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.posto;
    final cs = Theme.of(context).colorScheme;
    final txt = cs.onSurface;
    final txt2 = cs.onSurfaceVariant;
    return Glass(
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---- Header fixo ----
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 44, height: 5,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: txt2.withValues(alpha: .45),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                Row(children: [
                  _brandBadge(p),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.nome,
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w800,
                                color: txt)),
                        const SizedBox(height: 4),
                        _statusChip(p, txt),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: widget.onClose,
                    tooltip: 'Fechar',
                    constraints: const BoxConstraints(
                        minWidth: 48, minHeight: 48),
                    icon: Icon(Icons.close, color: txt2),
                  ),
                ]),
              ],
            ),
          ),
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: .5)),
          // ---- Corpo rolável ----
          Flexible(
            child: SafeArea(
              top: false,
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                  child: _corpo(context, p, txt, txt2),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(Posto p, Color txt) {
    final label = statusLabels[p.status] ?? p.status;
    return Semantics(
      container: true,
      label: 'Status de fiscalização: $label',
      child: ExcludeSemantics(
        child: Chip(
          label: Text(label),
          backgroundColor:
              (statusColors[p.status] ?? Colors.grey).withValues(alpha: .25),
          labelStyle: TextStyle(color: txt, fontWeight: FontWeight.w600),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  Widget _corpo(BuildContext context, Posto p, Color txt, Color txt2) {
    final cs = Theme.of(context).colorScheme;
    final r70 = regra70Info(p);
    final semAutuacao = postoSemAutuacao(p);
    final mostrarFiscalizacao = p.motivos.isNotEmpty || semAutuacao;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // Bandeira (preenchido/tonal, ícone de loja) x apps (contorno,
      // ícone de celular): natureza diferente, visual diferente.
      Wrap(spacing: 6, runSpacing: 6, children: [
        Chip(
          avatar: Icon(Icons.storefront, size: 16,
              color: cs.onSecondaryContainer),
          label: Text(p.bandeira),
          backgroundColor: cs.secondaryContainer,
          labelStyle: TextStyle(
              color: cs.onSecondaryContainer, fontWeight: FontWeight.w600),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        for (final a in p.apps)
          Chip(
            avatar: Icon(Icons.smartphone, size: 16, color: txt2),
            label: Text(
                {'kmv': 'KMV', 'baratao': 'Baratão', 'shellbox': 'Shell Box'}[a] ?? a),
            backgroundColor: Colors.transparent,
            side: BorderSide(color: cs.outlineVariant),
            labelStyle: TextStyle(color: txt2),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
      ]),
      const SizedBox(height: 8),
      Text(
          [p.bairro, if (p.cidadeUf != null) p.cidadeUf!]
              .where((s) => s.isNotEmpty).join(' · '),
          style: TextStyle(color: txt2)),
      if (p.endereco.isNotEmpty)
        Text(p.endereco, style: TextStyle(color: txt2, fontSize: 13)),
      const SizedBox(height: 8),
      if (p.anpAut != null)
        Text('Cadastro ANP: ${p.anpAut} · vínculo ${p.bandeiraVinc ?? '-'}',
            style: TextStyle(color: txt2, fontSize: 13)),
      Text('CNPJ: ${fmtCnpj(p.cnpj)}',
          style: TextStyle(color: txt2, fontSize: 13)),
      // Preço por fonte, com a data da coleta de cada um: ANP é
      // amostra do levantamento, Baratão é o preço no app — nunca
      // um sob o título do outro.
      if (p.precosAnp.isNotEmpty)
        _secaoPrecos(context, 'Preços ANP (levantamento)', 'ANP',
            p.precosAnp, txt, txt2, comMedia: true),
      if (p.precosBaratao.isNotEmpty)
        _secaoPrecos(context, 'Preço no app Baratão', 'Baratão',
            p.precosBaratao, txt, txt2),
      if (p.precosOutros.isNotEmpty)
        _secaoPrecos(context, 'Outros preços', 'outra fonte',
            p.precosOutros, txt, txt2),
      if (r70 != null) ...[
        const SizedBox(height: 14),
        Regra70Gauge(ratio: r70.ratio, fonteLabel: r70.fonteLabel),
      ],
      if (mostrarFiscalizacao) ...[
        const SizedBox(height: 14),
        Text(tituloFiscalizacao(p),
            style: TextStyle(color: txt, fontWeight: FontWeight.w700)),
        if (semAutuacao) ...[
          if (ultimaFiscalizacao(p) != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Última fiscalização: ${ultimaFiscalizacao(p)}',
                  style: TextStyle(color: txt2, fontSize: 13)),
            ),
        ] else ...[
          for (final f in p.motivos)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        if (f.periodo != null && f.periodo!.isNotEmpty)
                          f.periodo!,
                        if (f.interdicao)
                          'Interdição cautelar'
                        else
                          statusLabels[f.status] ?? f.status,
                      ].join(' · '),
                      style: TextStyle(
                        color: f.interdicao
                            ? const Color(0xFFE5483F)
                            : (statusColors[f.status] ?? txt2),
                        fontWeight: FontWeight.w700, fontSize: 12.5,
                      ),
                    ),
                    for (final item in motivoItens(f.motivo))
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('• ',
                                  style: TextStyle(color: txt2, fontSize: 13)),
                              Expanded(
                                  child: Text(item,
                                      style: TextStyle(
                                          color: txt2, fontSize: 13))),
                            ]),
                      ),
                  ]),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 14, color: txt2),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      'Auto de infração e interdição são medidas em processo '
                      'administrativo, com direito a defesa — não são '
                      'condenação definitiva.',
                      style: TextStyle(
                          color: txt2, fontSize: 11,
                          fontStyle: FontStyle.italic),
                    ),
                  ),
                ]),
          ),
        ],
      ],
      const SizedBox(height: 16),
      // Hierarquia de ações: rotas (preenchidos) primeiro, utilidades
      // (contorno) depois.
      if (p.temCoords) ...[
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: () => _abrir(
                  context,
                  Uri.parse('https://www.google.com/maps/search/?api=1'
                      '&query=${p.lat},${p.lon}'),
                  'Google Maps'),
              icon: const Icon(Icons.map, size: 18),
              label: const Text('Google Maps'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.tonalIcon(
              onPressed: () => _abrir(
                  context,
                  Uri.parse(
                      'https://waze.com/ul?ll=${p.lat},${p.lon}&navigate=yes'),
                  'Waze'),
              icon: const Icon(Icons.navigation, size: 18),
              label: const Text('Waze'),
            ),
          ),
        ]),
        const SizedBox(height: 8),
      ],
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: p.cnpj));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('CNPJ copiado')));
              }
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copiar CNPJ'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(
                  ClipboardData(text: resumoCompartilhavel(p)));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Resumo copiado para compartilhar')));
              }
            },
            icon: const Icon(Icons.share, size: 16),
            label: const Text('Compartilhar'),
          ),
        ),
      ]),
    ]);
  }

  Future<void> _abrir(BuildContext context, Uri uri, String nome) async {
    // URLs https universais: com o app instalado abre o app; sem ele,
    // o próprio sistema cai para o navegador (fallback web). Se o
    // modo externo falhar, tenta o modo padrão antes de desistir.
    var ok = false;
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) ok = await launchUrl(uri);
    } catch (_) {
      try { ok = await launchUrl(uri); } catch (_) { ok = false; }
    }
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não foi possível abrir o $nome')));
    }
  }

  /// Data de coleta mais recente da seção, formatada DD/MM/AAAA.
  String? _dataMaisRecente(Map<String, PrecoInfo> precos) {
    final datas = precos.values
        .map((i) => i.dataColeta).whereType<String>()
        .where((d) => d.isNotEmpty).toList()
      ..sort();
    return datas.isEmpty ? null : fmtDataColeta(datas.last);
  }

  Widget _secaoPrecos(BuildContext context, String titulo, String fonte,
      Map<String, PrecoInfo> precos, Color txt, Color txt2,
      {bool comMedia = false}) {
    const ordem = ['gasolina', 'aditivada', 'etanol', 'diesel_s10', 'diesel_s500'];
    final chaves = precos.keys.toList()
      ..sort((a, b) {
        final ia = ordem.indexOf(a), ib = ordem.indexOf(b);
        if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
        if (ia >= 0) return -1;
        if (ib >= 0) return 1;
        return a.compareTo(b);
      });
    final data = _dataMaisRecente(precos);
    // ANP é coleta do levantamento; Baratão é o preço visto no app.
    final chipFonte = data == null
        ? 'Fonte: $fonte'
        : (fonte == 'ANP'
            ? 'Fonte: ANP · coleta $data'
            : 'Fonte: $fonte · $data');
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
          spacing: 8, runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(titulo,
                style: TextStyle(color: txt, fontWeight: FontWeight.w700)),
            Chip(
              label: Text(chipFonte),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              labelStyle: TextStyle(color: txt2, fontSize: 11.5),
            ),
          ],
        ),
        if (data != null)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
                'Preço de $data — pode ter mudado desde a coleta.',
                style: TextStyle(color: txt2, fontSize: 11.5)),
          ),
        const SizedBox(height: 6),
        // Mini-tabela: combustível | preço | vs média (só ANP).
        _linhaTabela(txt2, 'Combustível', 'Preço',
            comMedia ? 'vs média' : null,
            cabecalho: true),
        for (final k in chaves)
          _linhaTabela(
            txt,
            fuelLabels[k] ?? k,
            brl(precos[k]!.preco),
            null,
            badge: comMedia ? _badgeMedia(k, precos[k]!.preco) : null,
          ),
      ]),
    );
  }

  Widget _linhaTabela(Color cor, String combustivel, String preco,
      String? rotuloMedia,
      {bool cabecalho = false, Widget? badge}) {
    final estilo = TextStyle(
      color: cor,
      fontSize: cabecalho ? 11.5 : 13.5,
      fontWeight: cabecalho ? FontWeight.w600 : FontWeight.w400,
    );
    return Padding(
      padding: EdgeInsets.symmetric(vertical: cabecalho ? 2 : 3),
      child: Row(children: [
        Expanded(child: Text(combustivel, style: estilo)),
        SizedBox(
          width: 84,
          child: Text(preco,
              textAlign: TextAlign.right,
              style: estilo.copyWith(
                  fontWeight:
                      cabecalho ? FontWeight.w600 : FontWeight.w700)),
        ),
        SizedBox(
          width: 96,
          child: Align(
            alignment: Alignment.centerRight,
            child: badge ??
                (rotuloMedia == null
                    ? const SizedBox.shrink()
                    : Text(rotuloMedia, style: estilo)),
          ),
        ),
      ]),
    );
  }

  /// Badge "+R$ 0,08" (acima da média, avermelhado) / "−R$ 0,05"
  /// (abaixo, verde). Sem média conhecida, nada.
  Widget? _badgeMedia(String combustivel, double preco) {
    final media = widget.medias[combustivel];
    if (media == null) return null;
    final diff = preco - media;
    final (rotulo, cor) = diff.abs() < 0.005
        ? ('= média', const Color(0xFF8A97A8))
        : diff > 0
            ? ('+${brl(diff)}', const Color(0xFFE5483F))
            : ('−${brl(-diff)}', const Color(0xFF1FA463));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: cor.withValues(alpha: .15),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(rotulo,
          style: TextStyle(
              color: cor, fontSize: 11.5, fontWeight: FontWeight.w700)),
    );
  }

  Widget _brandBadge(Posto p) {
    // Logos em assets/images/brands/; chave normalizada p/ casar
    // "Raízen"/"RAIZEN"/"Rio Branco" com o arquivo. Sem logo, iniciais.
    const slugs = {'ipiranga':'ipiranga','vibra':'vibra','raizen':'raizen',
      'ale':'ale','rio branco':'rio-branco','nexta':'nexta',
      'ciapetro':'ciapetro','petrobahia':'petrobahia'};
    final slug = slugs[semAcento(p.bandeira.trim())];
    if (slug != null) {
      return ClipRRect(borderRadius: BorderRadius.circular(10),
        child: Image.asset('assets/images/brands/$slug.png', width: 44, height: 44,
          fit: BoxFit.contain, errorBuilder: (_, __, ___) => _initials(p)));
    }
    if (semAcento(p.bandeira.trim()) == 'bandeira branca') {
      return const SizedBox(width: 44, height: 44,
        child: Icon(Icons.local_gas_station, color: Colors.grey, size: 32));
    }
    return _initials(p);
  }
  Widget _initials(Posto p) {
    final ini = p.bandeira.split(' ').map((w) => w.isEmpty ? '' : w[0]).take(2).join();
    return CircleAvatar(radius: 22, backgroundColor: Colors.grey.shade300,
      child: Text(ini, style: TextStyle(color: Color(0xFF334155), fontWeight: FontWeight.w800)));
  }
}
