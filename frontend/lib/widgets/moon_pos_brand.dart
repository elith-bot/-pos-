import 'package:flutter/material.dart';

import '../core/app_theme.dart';

class MoonPosBrand extends StatelessWidget {
  const MoonPosBrand({super.key, this.size = 38, this.foregroundColor});

  final double size;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final foreground = foregroundColor ?? AppColors.textPrimary;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [AppColors.primarySolid, AppColors.secondary],
              ),
              borderRadius: BorderRadius.circular(size * .34),
              border: Border.all(color: AppColors.accent, width: 1.5),
              boxShadow: [
                BoxShadow(
                  color: AppColors.secondary.withValues(alpha: .22),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(Icons.nightlight_round, color: Colors.white, size: size * .58),
                Positioned(
                  top: size * .15,
                  right: size * .17,
                  child: Icon(Icons.auto_awesome, color: AppColors.accent, size: size * .18),
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          Text.rich(
            TextSpan(
              style: TextStyle(color: foreground, fontWeight: FontWeight.w800),
              children: const [
                TextSpan(text: 'moon ', style: TextStyle(letterSpacing: .1)),
                TextSpan(text: 'POS', style: TextStyle(letterSpacing: .4)),
              ],
            ),
            maxLines: 1,
          ),
        ],
      ),
    );
  }
}
