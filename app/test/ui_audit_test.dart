import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postos_uberlandia_anp/logic/clustering.dart';
import 'package:postos_uberlandia_anp/logic/filters.dart';
import 'package:postos_uberlandia_anp/models/posto.dart';
import 'package:postos_uberlandia_anp/widgets/detail_card.dart';
import 'package:postos_uberlandia_anp/widgets/glass.dart';
import 'package:postos_uberlandia_anp/screens/home_screen.dart';

Posto mk(
  String nome,
  String status, {
  Map<String, PrecoInfo> precos = const {},
  List<Fiscalizacao> fiscalizacoes = const [],
  List<String> apps = const [],
  String bandeira = 'Vibra',
  double? lat = -18.91,
  double? lon = -48.26,
}) =>
    Posto(
      nome: nome,
      cnpj: '12345678000199',
      bandeira: bandeira,
      endereco: 'Av. Exemplo, 100',
      bairro: 'Centro',
      status: status,
      lat: lat,
      lon: lon,
      apps: apps,
      fiscalizacoes: fiscalizacoes,
      precos: precos,
      anpAut: 'PR/MG0000001',
      bandeiraVinc: '01/01/2020',
      municipio: 'Uberlândia',
      uf: 'MG',
    );

PrecoInfo anp(double preco, [String data = '2026-12-21']) =>
    PrecoInfo(preco, fonte: 'anp_2026_12_21', dataColeta: data);
PrecoInfo baratao(double preco, [String data = '2026-12-27']) =>
    PrecoInfo(preco, fonte: 'baratao_2026_12_27', dataColeta: data);

Widget card(Posto p, {Map<String, double> medias = const {}}) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 560,
          child: DetailCard(posto: p, medias: medias, onClose: () {}),
        ),
      ),
    );

void main() {
  group('rótulos de status', () {
    test('padronizados + curtos', () {
      expect(statusLabels, {
        'grave': 'Grave / interdição',
        'formal': 'Formal',
        'limpo': 'Fiscalizado limpo',
        'nao': 'Sem fiscalização',
      });
      expect(statusLabelsCurtos, {
        'grave': 'Grave',
        'formal': 'Formal',
        'limpo': 'Limpo',
        'nao': 'Sem fisc.',
      });
    });
  });

  group('contagensStatus', () {
    test('sempre as 4 chaves, zero inclusive', () {
      final ps = [
        mk('A', 'grave'), mk('B', 'grave'), mk('C', 'limpo'),
        mk('D', 'nao'),
      ];
      expect(contagensStatus(ps),
          {'grave': 2, 'formal': 0, 'limpo': 1, 'nao': 1});
      expect(contagensStatus(const []),
          {'grave': 0, 'formal': 0, 'limpo': 0, 'nao': 0});
    });
  });

  group('PostoCluster severidade', () {
    test('grave vence formal; sem alerta é null', () {
      final grave = PostoCluster(0, 0,
          [mk('A', 'limpo'), mk('B', 'formal'), mk('C', 'grave')]);
      expect(grave.temGrave, isTrue);
      expect(grave.temFormal, isTrue);
      expect(grave.severidade, 'grave');
      expect(grave.contagemStatus('grave'), 1);
      expect(grave.contagemStatus('nao'), 0);

      final formal = PostoCluster(0, 0, [mk('A', 'limpo'), mk('B', 'formal')]);
      expect(formal.temGrave, isFalse);
      expect(formal.severidade, 'formal');

      final calmo = PostoCluster(0, 0, [mk('A', 'limpo'), mk('B', 'nao')]);
      expect(calmo.severidade, isNull);
    });
  });

  group('Filtros json / limpar / temFiltroAtivo', () {
    test('roundtrip sem persistir a busca', () {
      const f = Filtros(
        busca: 'sao jose',
        status: {'grave', 'limpo'},
        soPreco: true,
        apps: {'kmv', 'baratao'},
        bandeira: 'Vibra',
        combustivel: 'etanol',
      );
      final json = f.toJson();
      expect(json.containsKey('busca'), isFalse);
      final volta = Filtros.fromJson(json);
      expect(volta.busca, '');
      expect(volta.status, {'grave', 'limpo'});
      expect(volta.soPreco, isTrue);
      expect(volta.apps, {'kmv', 'baratao'});
      expect(volta.bandeira, 'Vibra');
      expect(volta.combustivel, 'etanol');
      expect(volta.toJson(), json);
    });

    test('fromJson tolerante: vazio é padrão, lista vazia é escolha', () {
      expect(Filtros.fromJson(const {}).status, statusTodos);
      expect(Filtros.fromJson(const {'status': []}).status, isEmpty);
      expect(
          Filtros.fromJson(const {'status': ['grave', 'xpto']}).status,
          {'grave'});
    });

    test('temFiltroAtivo e limpar preservando busca/combustível', () {
      expect(const Filtros().temFiltroAtivo, isFalse);
      expect(const Filtros(busca: 'x', combustivel: 'etanol')
          .temFiltroAtivo, isFalse);
      expect(const Filtros(status: {'grave'}).temFiltroAtivo, isTrue);
      expect(const Filtros(soPreco: true).temFiltroAtivo, isTrue);
      expect(const Filtros(apps: {'kmv'}).temFiltroAtivo, isTrue);
      expect(const Filtros(bandeira: 'Ale').temFiltroAtivo, isTrue);

      const sujo = Filtros(
          busca: 'centro', status: {'grave'}, soPreco: true,
          apps: {'kmv'}, bandeira: 'Ale', combustivel: 'gasolina');
      final limpo = sujo.limpar();
      expect(limpo.busca, 'centro');
      expect(limpo.combustivel, 'gasolina');
      expect(limpo.status, statusTodos);
      expect(limpo.soPreco, isFalse);
      expect(limpo.apps, isEmpty);
      expect(limpo.bandeira, isNull);
      expect(limpo.temFiltroAtivo, isFalse);
    });
  });

  group('regra dos 70%', () {
    test('veredito no limite', () {
      expect(regra70Veredito(0.65), 'Etanol compensa');
      expect(regra70Veredito(0.70), 'Etanol compensa');
      expect(regra70Veredito(0.71), 'Gasolina compensa');
    });

    testWidgets('gauge mostra veredito, fonte e tooltip', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: Regra70Gauge(ratio: 0.65, fonteLabel: 'ANP')),
      ));
      expect(find.text('Etanol compensa'), findsOneWidget);
      expect(find.textContaining('65%'), findsWidgets);
      expect(find.textContaining('fonte ANP'), findsOneWidget);
      expect(find.byType(Tooltip), findsOneWidget);
      expect(find.text('70%'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: Regra70Gauge(ratio: 1.4, fonteLabel: 'Baratão')),
      ));
      expect(find.text('Gasolina compensa'), findsOneWidget);
    });
  });

  group('fiscalização condicional', () {
    final limpo = mk('Posto Limpo', 'limpo', fiscalizacoes: const [
      Fiscalizacao(
          periodo: '2 a 6/2/2026', status: 'limpo',
          motivo: 'fiscalizado, sem auto/interdição/apreensão'),
      Fiscalizacao(
          periodo: '13/07 a 17/07/2026', status: 'limpo',
          motivo: 'fiscalizado, sem auto/interdição/apreensão'),
    ]);
    final grave = mk('Posto Grave', 'grave', fiscalizacoes: const [
      Fiscalizacao(
          periodo: '2 a 6/2/2026', status: 'grave', interdicao: true,
          motivo: 'Gasolina fora de especificação [interdição cautelar]'),
    ]);

    test('título limpo x grave e última fiscalização', () {
      expect(tituloFiscalizacao(limpo),
          'Fiscalização ANP 2026 — nenhuma autuação registrada');
      expect(tituloFiscalizacao(grave),
          'Fiscalização ANP 2026 — motivo da autuação/interdição');
      expect(ultimaFiscalizacao(limpo), '13/07 a 17/07/2026');
      expect(ultimaFiscalizacao(mk('X', 'nao')), isNull);
      // Motivos todos limpos também contam, mesmo sem status limpo.
      expect(
          tituloFiscalizacao(mk('Y', 'nao', fiscalizacoes: const [
            Fiscalizacao(status: 'limpo', motivo: 'sem autuação'),
          ])),
          contains('nenhuma autuação'));
    });

    test('motivo sem o sufixo de interdição', () {
      expect(motivoSemInterdicao('Fora de especificação [interdição cautelar]'),
          'Fora de especificação');
      expect(motivoSemInterdicao('Termodensímetro parado'),
          'Termodensímetro parado');
    });

    testWidgets('card limpo: título + última, sem "motivo da autuação"',
        (tester) async {
      await tester.pumpWidget(card(limpo));
      expect(
          find.text('Fiscalização ANP 2026 — nenhuma autuação registrada'),
          findsOneWidget);
      expect(find.text('Última fiscalização: 13/07 a 17/07/2026'),
          findsOneWidget);
      expect(find.textContaining('motivo da autuação'), findsNothing);
    });

    testWidgets('card grave: interdição em caixa normal, sem redundância',
        (tester) async {
      await tester.pumpWidget(card(grave));
      expect(
          find.text('Fiscalização ANP 2026 — motivo da autuação/interdição'),
          findsOneWidget);
      expect(find.text('2 a 6/2/2026 · Interdição cautelar'), findsOneWidget);
      expect(find.textContaining('INTERDIÇÃO CAUTELAR'), findsNothing);
      expect(find.text('Gasolina fora de especificação'), findsOneWidget);
      expect(find.textContaining('[interdição cautelar]'), findsNothing);
      expect(find.byIcon(Icons.info_outline), findsOneWidget);
    });
  });

  group('DetailCard preços e ações', () {
    final posto = mk('Posto Preço', 'limpo',
        apps: const ['baratao'],
        precos: {
          'gasolina': anp(6.65),
          'etanol': anp(4.45),
          'diesel_s10': baratao(6.79),
        },
        fiscalizacoes: const [
          Fiscalizacao(
              periodo: '13/07 a 17/07/2026', status: 'limpo',
              motivo: 'fiscalizado, sem auto/interdição/apreensão'),
        ]);

    testWidgets('mini-tabela, badges vs média e chips de fonte/data',
        (tester) async {
      await tester.pumpWidget(
          card(posto, medias: const {'gasolina': 6.57, 'etanol': 4.50}));
      // Tabela ANP com badge acima/abaixo da média.
      expect(find.text('Gasolina'), findsWidgets);
      expect(find.text('R\$ 6,65'), findsOneWidget);
      expect(find.text('+R\$ 0,08'), findsOneWidget);
      expect(find.text('−R\$ 0,05'), findsOneWidget);
      expect(find.text('vs média'), findsOneWidget);
      // Chips de fonte com a data mais recente de cada seção.
      expect(find.text('Fonte: ANP · coleta 21/12/2026'), findsOneWidget);
      expect(find.text('Fonte: Baratão · 27/12/2026'), findsOneWidget);
      expect(find.textContaining('pode ter mudado'), findsWidgets);
      // Gauge da regra dos 70% (4,45/6,65 = 67%).
      expect(find.byType(Regra70Gauge), findsOneWidget);
      expect(find.text('Etanol compensa'), findsOneWidget);
      // Cadastro + CNPJ formatado.
      expect(find.textContaining('Cadastro ANP: PR/MG0000001'),
          findsOneWidget);
      expect(find.text('CNPJ: 12.345.678/0001-99'), findsOneWidget);
      // Hierarquia de ações.
      expect(find.widgetWithText(FilledButton, 'Google Maps'),
          findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Waze'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Copiar CNPJ'),
          findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Compartilhar'),
          findsOneWidget);
      // Chips diferenciados: bandeira com loja, app com celular.
      expect(find.byIcon(Icons.storefront), findsOneWidget);
      expect(find.byIcon(Icons.smartphone), findsOneWidget);
      // Scrollbar do corpo + fechar 48dp no header fixo.
      expect(find.byType(Scrollbar), findsOneWidget);
      final fechar = tester.getSize(find.byTooltip('Fechar'));
      expect(fechar.width, greaterThanOrEqualTo(48));
      expect(fechar.height, greaterThanOrEqualTo(48));
    });

    testWidgets('copiar CNPJ mostra snackbar', (tester) async {
      await tester.pumpWidget(card(posto));
      await tester.ensureVisible(find.text('Copiar CNPJ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copiar CNPJ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('CNPJ copiado'), findsOneWidget);
    });

    test('resumo compartilhável: nome/status/preço/cidade', () {
      final resumo = resumoCompartilhavel(posto);
      expect(resumo, contains('Posto Preço'));
      expect(resumo, contains('Status: Fiscalizado limpo'));
      expect(resumo, contains('Gasolina: R\$ 6,65 (ANP, coleta 21/12/2026)'));
      expect(resumo, contains('Uberlândia/MG'));
    });
  });
  group('polimento v1.2.1', () {
  test('motivoItens deduplica fragmento repetido da ANP', () {
    final itens = motivoItens(
        'Bomba Medidora - Aferição Irregular (bomba baixa). '
        'Planta simplificada: ausência ou em desacordo '
        'Aferição Irregular (bomba baixa).');
    expect(itens.length, 2);
    expect(itens[0], contains('Bomba Medidora'));
    expect(itens[1], contains('Planta simplificada'));
    expect(itens[1], contains('desacordo'));
    expect(itens[1].toLowerCase(), isNot(contains('aferição')));
  });
  test('motivoItens mantém itens distintos e remove duplicado exato', () {
    expect(motivoItens('Termodensímetro parado. Termodensímetro parado.'),
        ['Termodensímetro parado']);
    expect(motivoItens(''), isEmpty);
  });
  testWidgets('formal é losango sem ?; nao é círculo cinza com ?',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: Column(children: [
      FormaStatus('formal'),
      FormaStatus('nao', anelAnp: true),
    ]))));
    expect(find.text('?'), findsOneWidget); // só o nao
    expect(find.descendant(of: find.byType(FormaStatus).first,
        matching: find.byType(Transform)), findsOneWidget); // losango
  });
  test('contraste do ? branco sobre cinza nao >= 4.5:1', () {
    double lum(Color c) {
      double f(double v) =>
          v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) as double;
      return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
    }
    final ratio = 1.05 / (lum(statusColors['nao']!) + 0.05);
    expect(ratio, greaterThanOrEqualTo(4.5));
  });
});
}
