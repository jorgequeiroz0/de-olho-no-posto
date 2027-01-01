import 'dart:ui';
import 'package:flutter/material.dart';

/// Painel translúcido (glassmorphism) que se adapta ao tema claro/escuro.
class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  const Glass({super.key, required this.child,
    this.padding = const EdgeInsets.all(14), this.radius = 20});

  @override Widget build(BuildContext context) {
    final escuro = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(
          color: Colors.black.withValues(alpha: escuro ? .35 : .14),
          blurRadius: 18, offset: const Offset(0, 6))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: escuro
                  ? const Color(0xD90B1220)
                  : Colors.white.withValues(alpha: .86),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: escuro
                  ? Colors.white24
                  : Colors.black.withValues(alpha: .08)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 'nao' #475569: contraste do '?' branco = 7,58:1 (WCAG AA/AAA),
/// legível sob sol; o cinza anterior (#8A97A8) dava só 2,97:1.
const statusColors = {'grave': Color(0xFFE5483F), 'formal': Color(0xFFF08A1D),
  'limpo': Color(0xFF1FA463), 'nao': Color(0xFF475569)};
/// Rótulos padronizados de status (auditoria UI/UX): mesmo texto no
/// card, nos filtros e na lista — nada de "Auto formal" num lugar e
/// "Formal" no outro.
const statusLabels = {'grave': 'Grave / interdição', 'formal': 'Formal',
  'limpo': 'Fiscalizado limpo', 'nao': 'Sem fiscalização'};
/// Versão curta p/ espaços apertados (bolha de cluster, chips da lista).
const statusLabelsCurtos = {'grave': 'Grave', 'formal': 'Formal',
  'limpo': 'Limpo', 'nao': 'Sem fisc.'};
const fuelLabels = {'gasolina': 'Gasolina', 'etanol': 'Etanol',
  'diesel_s10': 'Diesel S10', 'aditivada': 'Aditivada', 'diesel_s500': 'Diesel S500'};
String brl(double v) => 'R\$ ${v.toStringAsFixed(2).replaceAll('.', ',')}';
