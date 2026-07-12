import 'package:flutter/material.dart';
import 'package:hatchi_chain/hatchi_chain.dart';
import 'package:provider/provider.dart';
import 'package:solana/solana.dart';

import '../../chain/pet_service.dart';
import '../../game/projection.dart';
import '../creature/creature_widget.dart';
import '../theme.dart';

/// The Nursery: every Hatchi in the world, scanned straight off the chain.
/// Tap one to visit — a playdate makes both pets happier in one transaction.
class NurseryScreen extends StatefulWidget {
  const NurseryScreen({super.key});

  @override
  State<NurseryScreen> createState() => _NurseryScreenState();
}

class _NurseryScreenState extends State<NurseryScreen> {
  late Future<List<(Ed25519HDPublicKey, Pet)>> _pets;

  @override
  void initState() {
    super.initState();
    _pets = context.read<PetService>().fetchNursery();
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final myAddress = service.petAddress?.toBase58();
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('The Nursery',
            style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () =>
                setState(() => _pets = service.fetchNursery()),
          ),
        ],
      ),
      body: FutureBuilder<List<(Ed25519HDPublicKey, Pet)>>(
        future: _pets,
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final pets = snap.data!
              .where((p) => p.$2.stage > PetStage.egg)
              .toList()
            ..sort((a, b) => b.$2.careCount.compareTo(a.$2.careCount));
          if (pets.isEmpty) {
            return const Center(
                child: Text('No hatched Hatchis yet — be the first!',
                    style: TextStyle(color: HatchiTheme.textDim)));
          }
          return Column(children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Text(
                'Every pet below is a live on-chain account. Tap one for a '
                'playdate — one transaction, both Hatchis get happier.',
                style: TextStyle(color: HatchiTheme.textDim, fontSize: 12),
              ),
            ),
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.all(16),
                gridDelegate:
                    const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  childAspectRatio: 0.82,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                itemCount: pets.length,
                itemBuilder: (context, i) {
                  final (address, pet) = pets[i];
                  final mine = address.toBase58() == myAddress;
                  return _NurseryCard(
                    address: address,
                    pet: pet,
                    mine: mine,
                    onVisit: mine
                        ? null
                        : () => _visit(context, service, address, pet),
                  );
                },
              ),
            ),
          ]);
        },
      ),
    );
  }

  Future<void> _visit(BuildContext context, PetService service,
      Ed25519HDPublicKey address, Pet pet) async {
    final name = pet.name.isEmpty ? pet.speciesName : pet.name;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: HatchiTheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CreatureView(pet: pet, mood: PetMood.happy, size: 180),
          Text(name,
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text(
            '${pet.stageName} ${pet.speciesName} · cared for ×${pet.careCount}',
            style: const TextStyle(color: HatchiTheme.textDim, fontSize: 12),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Text('🤝'),
              label: const Text('Playdate — both get happier!'),
            ),
          ),
        ]),
      ),
    );
    if (ok == true && context.mounted) {
      await service.playdate(address).catchError((_) {});
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('💜 You and $name had a great time — '
                'both happiness boosted on-chain!')));
      }
    }
  }
}

class _NurseryCard extends StatelessWidget {
  const _NurseryCard({
    required this.address,
    required this.pet,
    required this.mine,
    required this.onVisit,
  });

  final Ed25519HDPublicKey address;
  final Pet pet;
  final bool mine;
  final VoidCallback? onVisit;

  @override
  Widget build(BuildContext context) {
    final name = pet.name.isEmpty ? pet.speciesName : pet.name;
    return GestureDetector(
      onTap: onVisit,
      child: Container(
        decoration: BoxDecoration(
          color: HatchiTheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: mine
                  ? HatchiTheme.primary
                  : HatchiTheme.rarityColors[pet.rarity.clamp(0, 4)]
                      .withValues(alpha: 0.5)),
        ),
        padding: const EdgeInsets.all(10),
        child: Column(children: [
          Expanded(
              child: CreatureView(
                  pet: pet,
                  mood: pet.asleep ? PetMood.sleepy : PetMood.content,
                  size: 120)),
          Text(mine ? '$name (you)' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800)),
          Text('${pet.rarityName} · ×${pet.careCount} care',
              style: const TextStyle(
                  fontSize: 10, color: HatchiTheme.textDim)),
        ]),
      ),
    );
  }
}
