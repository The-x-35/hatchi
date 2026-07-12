import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chain/pet_service.dart';
import '../../game/projection.dart';
import '../creature/creature_widget.dart';
import '../theme.dart';
import '../widgets.dart';

/// Celebration overlay for hatches and evolutions (extra fanfare on a rare
/// mutation). Sparkles + elastic scale-in + rarity flourish.
class RevealScreen extends StatelessWidget {
  const RevealScreen({
    super.key,
    required this.isHatch,
    required this.mutationJustHit,
    required this.onContinue,
  });

  final bool isHatch;
  final bool mutationJustHit;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final pet = service.pet!;
    final rarityColor = HatchiTheme.rarityColors[pet.rarity.clamp(0, 4)];
    final title = isHatch
        ? 'It\'s a ${pet.speciesName}!'
        : mutationJustHit
            ? 'RARE MUTATION!'
            : 'Evolved into a ${pet.stageName}!';
    return Scaffold(
      body: Stack(
        children: [
          _Sparkles(color: mutationJustHit ? HatchiTheme.gold : rarityColor),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                children: [
                  const Spacer(),
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 1100),
                    curve: Curves.elasticOut,
                    builder: (context, v, child) =>
                        Transform.scale(scale: v, child: child),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: rarityColor.withValues(
                                alpha: mutationJustHit ? 0.5 : 0.3),
                            blurRadius: 80,
                            spreadRadius: 8,
                          ),
                        ],
                      ),
                      child: CreatureView(
                        pet: pet,
                        mood: PetMood.happy,
                        size: 270,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      color: mutationJustHit ? HatchiTheme.gold : Colors.white,
                    ),
                  ),
                  const SizedBox(height: 12),
                  RarityChip(rarity: pet.rarity, name: pet.rarityName),
                  if (mutationJustHit) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'The VRF roll hit the 15% mutation chance ✨',
                      style: TextStyle(color: HatchiTheme.textDim),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (isHatch && service.hatchSig != null)
                    TextButton.icon(
                      onPressed: () => ExplorerLinks.open(ExplorerLinks.erTx(
                          service.hatchSig!, service.chain.endpoints.erRpc)),
                      icon: const Icon(Icons.verified, size: 16),
                      label: const Text('Provably fair — view the VRF roll'),
                    ),
                  if (!isHatch && service.evolveSig != null)
                    TextButton.icon(
                      onPressed: () => ExplorerLinks.open(ExplorerLinks.erTx(
                          service.evolveSig!, service.chain.endpoints.erRpc)),
                      icon: const Icon(Icons.verified, size: 16),
                      label: const Text('View the mutation roll'),
                    ),
                  const Spacer(),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: onContinue,
                      child: Text(isHatch ? 'Meet my Hatchi' : 'Continue'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Sparkles extends StatefulWidget {
  const _Sparkles({required this.color});
  final Color color;

  @override
  State<_Sparkles> createState() => _SparklesState();
}

class _SparklesState extends State<_Sparkles>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();
  final _stars = List.generate(26, (i) {
    final rng = Random(i * 97);
    return (
      rng.nextDouble(),
      rng.nextDouble(),
      2.0 + rng.nextDouble() * 3.5,
      rng.nextDouble(),
    );
  });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => CustomPaint(
        size: Size.infinite,
        painter: _SparklePainter(_c.value, _stars, widget.color),
      ),
    );
  }
}

class _SparklePainter extends CustomPainter {
  _SparklePainter(this.t, this.stars, this.color);
  final double t;
  final List<(double, double, double, double)> stars;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (x, y, r, phase) in stars) {
      final tw = (sin((t + phase) * 2 * pi) + 1) / 2;
      final paint = Paint()
        ..color = color.withValues(alpha: 0.15 + tw * 0.55);
      canvas.drawCircle(
        Offset(x * size.width, y * size.height),
        r * (0.6 + tw * 0.6),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SparklePainter old) => old.t != t;
}
