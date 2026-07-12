import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'chain/pet_service.dart';
import 'chain/session_service.dart';
import 'chain/wallet_service.dart';
import 'ui/screens/connect_screen.dart';
import 'ui/screens/hatch_screen.dart';
import 'ui/playroom/playroom_screen.dart';
import 'ui/screens/reveal_screen.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final wallet = WalletService();
  final session = SessionService();
  final pets = PetService(wallet, session)..bootstrap();
  runApp(HatchiApp(pets: pets));
}

class HatchiApp extends StatelessWidget {
  const HatchiApp({super.key, required this.pets});
  final PetService pets;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: pets,
      child: MaterialApp(
        title: 'Hatchi',
        debugShowCheckedModeBanner: false,
        theme: HatchiTheme.dark(),
        home: const RootGate(),
      ),
    );
  }
}

/// Routes to the right experience for the current on-chain phase.
class RootGate extends StatelessWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    if (service.showHatchReveal && service.pet != null) {
      return RevealScreen(
        isHatch: true,
        mutationJustHit: false,
        onContinue: service.ackHatchReveal,
      );
    }
    if (service.showEvolveReveal && service.pet != null) {
      return RevealScreen(
        isHatch: false,
        mutationJustHit: service.lastEvolveMutated,
        onContinue: service.ackEvolveReveal,
      );
    }
    return switch (service.phase) {
      PetPhase.disconnected => const ConnectScreen(),
      PetPhase.connectedNoPet ||
      PetPhase.creating ||
      PetPhase.egg ||
      PetPhase.hatching =>
        const HatchScreen(),
      PetPhase.alive => const PlayroomScreen(),
      PetPhase.transferredAway => const _GiftedScreen(),
    };
  }
}

class _GiftedScreen extends StatelessWidget {
  const _GiftedScreen();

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
              const Text('💝', style: TextStyle(fontSize: 72)),
              const SizedBox(height: 16),
              const Text('Your Hatchi found a new home',
                  textAlign: TextAlign.center,
                  style:
                      TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
              const SizedBox(height: 10),
              const Text(
                'Ownership was reassigned on-chain — it now belongs to the '
                'wallet you gifted it to.',
                textAlign: TextAlign.center,
                style: TextStyle(color: HatchiTheme.textDim),
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => service.disconnect(),
                  child: const Text('Disconnect'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
