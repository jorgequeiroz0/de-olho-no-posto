import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../logic/filters.dart';
import '../models/posto.dart';
import 'glass.dart';
class DetailCard extends StatelessWidget {
  final Posto posto; final Map<String, double> medias; final VoidCallback onClose;
  const DetailCard({super.key, required this.posto, required this.medias, required this.onClose});
  @override Widget build(BuildContext context) {
    final p = posto; final r70 = regra70Info(p);
    final cs = Theme.of(context).colorScheme;
    final txt = cs.onSurface; final txt2 = cs.onSurfaceVariant;
    return Glass(child: SingleChildScrollView(child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
      children: [
        Center(child: Container(width: 44, height: 5, margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(color: txt2.withValues(alpha: .45), borderRadius: BorderRadius.circular(99)))),
        Row(children: [_brandBadge(p), const SizedBox(width: 10),
          Expanded(child: Text(p.nome, style: TextStyle(
            fontSize: 17, fontWeight: FontWeight.w800, color: txt))),
          IconButton(onPressed: onClose, tooltip: 'Fechar', constraints: const BoxConstraints(minWidth: 48, minHeight: 48), icon: Icon(Icons.close, color: txt2))]),
        Text('${p.bandeira} · ${p.bairro}'
            '${p.cidadeUf != null ? ' · ${p.cidadeUf}' : ''}',
            style: TextStyle(color: txt2)),
        Text(p.endereco, style: TextStyle(color: txt2, fontSize: 13)),
        const SizedBox(height: 6),
        Chip(label: Text(statusLabels[p.status] ?? p.status),
          backgroundColor: (statusColors[p.status] ?? Colors.grey).withValues(alpha: .25),
          labelStyle: TextStyle(color: txt)),
        if (p.anpAut != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text('Cadastro ANP: ${p.anpAut} · vínculo ${p.bandeiraVinc ?? '-'}',
            style: TextStyle(color: txt2, fontSize: 13))),
        if (p.apps.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6),
          child: Wrap(spacing: 6, children: p.apps.map((a) => Chip(
            label: Text({'kmv':'KMV','baratao':'Baratão','shellbox':'Shell Box'}[a] ?? a),
            visualDensity: VisualDensity.compact)).toList())),
        // Preço por fonte, com a data da coleta de cada um: ANP é
        // amostra do levantamento, Baratão é o preço no app — nunca
        // um sob o título do outro.
        if (p.precosAnp.isNotEmpty)
          _secaoPrecos('Preços ANP (levantamento)', p.precosAnp,
              txt, txt2, comMedia: true),
        if (p.precosBaratao.isNotEmpty)
          _secaoPrecos('Preço no app Baratão', p.precosBaratao, txt, txt2),
        if (p.precosOutros.isNotEmpty)
          _secaoPrecos('Outros preços', p.precosOutros, txt, txt2),
        if (r70 != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Regra dos 70% (${r70.fonteLabel}): etanol/gasolina = '
            '${(r70.ratio * 100).toStringAsFixed(0)}% — '
            '${r70.ratio <= 0.70 ? 'etanol compensa' : 'gasolina compensa'}',
            style: TextStyle(color: Color(0xFF1FA463), fontWeight: FontWeight.w600))),
        if (p.motivos.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Fiscalização ANP 2026 — motivo da autuação/interdição',
            style: TextStyle(color: txt, fontWeight: FontWeight.w700)),
          ...p.motivos.map((f) => Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text([
                if (f.periodo != null) f.periodo!,
                statusLabels[f.status] ?? f.status,
                if (f.interdicao) 'INTERDIÇÃO CAUTELAR',
              ].join(' · '), style: TextStyle(
                color: f.interdicao ? const Color(0xFFE5483F)
                    : (statusColors[f.status] ?? txt2),
                fontWeight: FontWeight.w800, fontSize: 12)),
              Text(f.motivo, style: TextStyle(color: txt2, fontSize: 13)),
            ]))),
          Padding(padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Auto de infração e interdição são medidas em processo '
              'administrativo, com direito a defesa — não são condenação definitiva.',
              style: TextStyle(color: txt2, fontSize: 11,
                fontStyle: FontStyle.italic))),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(
            onPressed: () { Clipboard.setData(ClipboardData(text: p.cnpj));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('CNPJ copiado'))); },
            icon: const Icon(Icons.copy, size: 16), label: Text(fmtCnpj(p.cnpj))),
          if (p.temCoords) ...[
            OutlinedButton.icon(
              onPressed: () => launchUrl(Uri.parse(
                'https://www.google.com/maps/search/?api=1&query=${p.lat},${p.lon}')),
              icon: const Icon(Icons.map, size: 16), label: const Text('Google Maps')),
            OutlinedButton.icon(
              onPressed: () => launchUrl(Uri.parse(
                'https://waze.com/ul?ll=${p.lat},${p.lon}&navigate=yes')),
              icon: const Icon(Icons.navigation, size: 16), label: const Text('Waze')),
          ],
        ]),
      ])));
  }
  Widget _secaoPrecos(String titulo, Map<String, PrecoInfo> precos,
      Color txt, Color txt2, {bool comMedia = false}) {
    const ordem = ['gasolina', 'aditivada', 'etanol', 'diesel_s10', 'diesel_s500'];
    final chaves = precos.keys.toList()
      ..sort((a, b) {
        final ia = ordem.indexOf(a), ib = ordem.indexOf(b);
        if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
        if (ia >= 0) return -1;
        if (ib >= 0) return 1;
        return a.compareTo(b);
      });
    return Padding(padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(titulo, style: TextStyle(color: txt, fontWeight: FontWeight.w700)),
        for (final k in chaves) Text(_linhaPreco(k, precos[k]!, comMedia),
            style: TextStyle(color: txt2)),
      ]));
  }
  String _linhaPreco(String comb, PrecoInfo info, bool comMedia) {
    final data = fmtDataColeta(info.dataColeta);
    final m = comMedia ? medias[comb] : null;
    final diff = m == null ? '' :
      ' (${info.preco <= m ? '-' : '+'}${brl((info.preco - m).abs())} vs média)';
    return '${fuelLabels[comb] ?? comb}: ${brl(info.preco)}'
        '${data != null ? ' · coleta $data' : ''}$diff';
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
