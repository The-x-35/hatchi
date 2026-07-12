import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../chain/pet_service.dart';
import '../creature/creature_svg.dart';
import '../theme.dart';

class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            children: [
              const Spacer(),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 900),
                curve: Curves.elasticOut,
                builder: (context, v, child) =>
                    Transform.scale(scale: v, child: child),
                child: SvgPicture.string(eggSvg(species: 0), width: 220),
              ),
              const SizedBox(height: 28),
              const Text(
                'Hatchi',
                style: TextStyle(fontSize: 44, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 8),
              const Text(
                'your onchain companion, hatched fair.',
                style: TextStyle(fontSize: 16, color: HatchiTheme.textDim),
              ),
              const SizedBox(height: 12),
              const Text(
                'Lives on Solana · instant & gasless on a MagicBlock '
                'Ephemeral Rollup · hatched by verifiable randomness',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: HatchiTheme.textDim),
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: service.busy
                      ? null
                      : () => service.connect().catchError((_) {}),
                  child: Text(service.busy
                      ? 'Connecting…'
                      : 'Connect Wallet'),
                ),
              ),
              if (service.lastError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    service.lastError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.redAccent, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
