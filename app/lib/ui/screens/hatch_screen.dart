import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../chain/pet_service.dart';
import '../creature/creature_svg.dart';
import '../theme.dart';
import '../widgets.dart';

/// Egg onboarding: mint (if needed) → tap-tap-tap → VRF request → oracle
/// reveal. The money shot.
class HatchScreen extends StatefulWidget {
  const HatchScreen({super.key});

  @override
  State<HatchScreen> createState() => _HatchScreenState();
}

class _HatchScreenState extends State<HatchScreen>
    with SingleTickerProviderStateMixin {
  int _taps = 0;
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  Future<void> _tapEgg(PetService service) async {
    HapticFeedback.mediumImpact();
    _shake.forward(from: 0);
    setState(() => _taps = min(_taps + 1, 3));
    if (_taps >= 3 && !service.busy) {
      HapticFeedback.heavyImpact();
      await service.requestHatch().catchError((_) {});
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final phase = service.phase;
    final hatching = phase == PetPhase.hatching || service.busy;
    final needsMint = phase == PetPhase.connectedNoPet ||
        phase == PetPhase.creating;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Hatchi',
                      style: TextStyle(
                          fontSize: 22, fontWeight: FontWeight.w800)),
                  GaslessBadge(active: service.isDelegated),
                ],
              ),
              const Spacer(),
              GestureDetector(
                onTap: needsMint || hatching
                    ? null
                    : () => _tapEgg(service),
                child: AnimatedBuilder(
                  animation: _shake,
                  builder: (context, child) {
                    final t = _shake.value;
                    final angle =
                        sin(t * pi * (hatching ? 10 : 6)) * 0.08 * (1 - t);
                    return Transform.rotate(angle: angle, child: child);
                  },
                  child: SvgPicture.string(
                    eggSvg(species: 0, crack: _taps.toDouble()),
                    width: 250,
                  ),
                ),
              ),
              const SizedBox(height: 30),
              if (needsMint) ...[
                const Text(
                  'Every Hatchi starts as an egg —\na real account on Solana, '
                  'delegated to an\nEphemeral Rollup so caring for it is\n'
                  'instant and gasless.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: HatchiTheme.textDim, height: 1.5),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: service.busy
                        ? null
                        : () => service.createPet().catchError((_) {}),
                    child: Text(service.busy
                        ? 'Creating your egg on-chain…'
                        : service.needsMigration
                            ? 'Upgrade my old egg 🥚 (close + re-mint)'
                            : 'Mint my egg 🥚'),
                  ),
                ),
              ] else if (hatching) ...[
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                const Text(
                  'Asking the VRF oracle for a provably-fair roll…\n'
                  'species · traits · rarity — decided on-chain, right now',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: HatchiTheme.textDim, height: 1.5),
                ),
              ] else ...[
                Text(
                  _taps == 0
                      ? 'Tap the egg to wake it up!'
                      : _taps < 3
                          ? 'It\'s moving! Keep tapping…'
                          : 'One more tap to hatch!',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Hatching asks the on-chain VRF oracle for randomness —\n'
                  'no rigged rolls, provable in the explorer.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: HatchiTheme.textDim, fontSize: 12),
                ),
              ],
              const Spacer(),
              if (service.lastError != null)
                Text(service.lastError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.redAccent, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}
