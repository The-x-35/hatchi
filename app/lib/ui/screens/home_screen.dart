import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chain/pet_service.dart';
import '../../game/projection.dart';
import '../creature/creature_widget.dart';
import '../theme.dart';
import '../widgets.dart';
import 'details_screen.dart';
import 'trade_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _reaction = ValueNotifier<CreatureReaction?>(null);
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // 1s UI tick so decay projection + evolve countdown move live.
    _ticker = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _reaction.dispose();
    super.dispose();
  }

  void _act(PetService service, String action) {
    HapticFeedback.mediumImpact();
    _reaction.value = switch (action) {
      'feed' => CreatureReaction.chomp,
      'play' => CreatureReaction.wiggle,
      _ => CreatureReaction.snooze,
    };
    // Fire-and-forget: the ER confirms in ~50ms; polling refreshes state.
    unawaited(service.act(action).catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final pet = service.pet!;
    final proj = PetProjection(pet);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(pet.speciesName,
            style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 4),
            child: Center(child: GaslessBadge()),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              try {
                switch (v) {
                  case 'commit':
                    await service.commitPet();
                    _snack('State committed to Solana base layer ✔');
                  case 'undelegate':
                    await service.undelegatePet();
                    _snack('Undelegated — settled on base layer ✔');
                  case 'session':
                    await service.renewSession();
                    _snack('Session renewed — taps stay gasless ✔');
                  case 'disconnect':
                    await service.disconnect();
                }
              } catch (_) {}
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'commit', child: Text('Commit to base layer')),
              PopupMenuItem(value: 'undelegate', child: Text('Undelegate')),
              PopupMenuItem(value: 'session', child: Text('Renew session key')),
              PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  RarityChip(rarity: pet.rarity, name: pet.rarityName),
                  const SizedBox(width: 8),
                  Chip(
                    label: Text('${pet.stageName} · ${_age(proj.ageSeconds)}'),
                    backgroundColor: HatchiTheme.surfaceHi,
                    labelStyle: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              Expanded(
                child: Center(
                  child: CreatureView(
                    pet: pet,
                    mood: proj.mood,
                    reaction: _reaction,
                    size: 280,
                  ),
                ),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      StatBar(label: 'Hunger', emoji: '🍖',
                          value: proj.hunger, color: const Color(0xFFFF8A65)),
                      const SizedBox(height: 10),
                      StatBar(label: 'Happy', emoji: '💜',
                          value: proj.happiness, color: HatchiTheme.primary),
                      const SizedBox(height: 10),
                      StatBar(label: 'Energy', emoji: '⚡',
                          value: proj.energy, color: HatchiTheme.gold),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _ActionButton(emoji: '🍖', label: 'Feed',
                      onTap: () => _act(service, 'feed')),
                  const SizedBox(width: 10),
                  _ActionButton(emoji: '🎾', label: 'Play',
                      onTap: () => _act(service, 'play')),
                  const SizedBox(width: 10),
                  _ActionButton(emoji: '😴', label: 'Rest',
                      onTap: () => _act(service, 'rest')),
                ],
              ),
              const SizedBox(height: 12),
              _EvolveCard(proj: proj, service: service),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => const DetailsScreen())),
                    icon: const Icon(Icons.badge_outlined, size: 18),
                    label: const Text('Details & proofs'),
                  ),
                  TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => const TradeScreen())),
                    icon: const Icon(Icons.card_giftcard, size: 18),
                    label: const Text('Gift / trade'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  static String _age(int seconds) {
    if (seconds < 120) return '${seconds}s old';
    if (seconds < 7200) return '${seconds ~/ 60}m old';
    return '${seconds ~/ 3600}h old';
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton(
      {required this.emoji, required this.label, required this.onTap});
  final String emoji;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: FilledButton.tonal(
        style: FilledButton.styleFrom(
          backgroundColor: HatchiTheme.surfaceHi,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
        onPressed: onTap,
        child: Column(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 22)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
  }
}

class _EvolveCard extends StatelessWidget {
  const _EvolveCard({required this.proj, required this.service});
  final PetProjection proj;
  final PetService service;

  @override
  Widget build(BuildContext context) {
    if (proj.isFullyGrown) {
      return const SizedBox.shrink();
    }
    final ready = proj.canEvolve;
    final label = ready
        ? '✨ Ready to evolve!'
        : proj.secondsUntilEvolveGate > 0
            ? 'Evolution in ${proj.secondsUntilEvolveGate}s'
            : 'Needs care to evolve (avg ≥ 40)';
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: ready ? HatchiTheme.gold : HatchiTheme.textDim,
                  )),
            ),
            FilledButton(
              onPressed: ready && !service.busy
                  ? () => service.requestEvolve().catchError((_) {})
                  : null,
              child: Text(service.busy ? 'Rolling…' : 'Evolve'),
            ),
          ],
        ),
      ),
    );
  }
}
