import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postos_uberlandia_anp/models/posto.dart';
import 'package:postos_uberlandia_anp/widgets/detail_card.dart';

Posto postoLongo() => Posto(
      nome: 'Auto Posto Nome Muito Longo de Uberlândia Comércio de Combustíveis Ltda',
      status: 'grave', bandeira: 'Ipiranga',
      endereco: 'Avenida Professor José Inácio de Souza, 12345, Bloco B',
      bairro: 'Nossa Senhora das Graças', municipio: 'Uberlândia', uf: 'MG',
      cnpj: '12345678000199', lat: -18.91, lon: -48.26,
      precos: const {
        'gasolina': PrecoInfo(6.57, fonte: 'anp_lpc', dataColeta: '2026-12-21'),
        'etanol': PrecoInfo(4.47, fonte: 'anp_lpc', dataColeta: '2026-12-21'),
        'diesel_s10': PrecoInfo(6.88, fonte: 'baratao', dataColeta: '2026-12-27'),
      },
      fiscalizacoes: const [
        Fiscalizacao(status: 'grave', interdicao: true,
            periodo: '24/08 a 28/08/2026',
            motivo: 'Bomba Medidora - Aferição Irregular (bomba baixa). '
                'Planta simplificada: ausência ou em desacordo '
                'Aferição Irregular (bomba baixa).'),
      ],
    );

void main() {
  for (final largura in [320.0, 360.0, 412.0]) {
    for (final escuro in [false, true]) {
      testWidgets('DetailCard sem overflow ${largura}dp escuro=$escuro',
          (tester) async {
        tester.view.physicalSize = Size(largura, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          theme: escuro ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(body: SingleChildScrollView(
              child: DetailCard(posto: postoLongo(),
                  medias: const {'gasolina': 6.49, 'etanol': 4.42}, onClose: () {}))),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Google Maps'), findsOneWidget);
        expect(find.textContaining('Planta simplificada'), findsOneWidget);
      });
    }
  }
}
