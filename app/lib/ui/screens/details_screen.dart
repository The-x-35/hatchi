import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../chain/pet_service.dart';
import '../theme.dart';
import '../widgets.dart';

/// Traits, rarity, birth data, and the on-chain proof links (VRF rolls, ER
/// transactions, committed base-layer state) — the judge-verification screen.
class DetailsScreen extends StatelessWidget {
  const DetailsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final pet = service.pet!;
    final erRpc = service.chain.endpoints.erRpc;
    final traitNames = ['Color', 'Pattern', 'Eyes', 'Mouth', 'Ears', 'Accessory'];

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Details & proofs'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(pet.speciesName,
                            style: const TextStyle(
                                fontSize: 20, fontWeight: FontWeight.w800)),
                        RarityChip(rarity: pet.rarity, name: pet.rarityName),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${pet.stageName}'
                      '${pet.mutation > 0 ? ' · Mutation #${pet.mutation}' : ''}'
                      '${pet.birthTs > 0 ? ' · born ${_fmt(pet.birthTs)}' : ''}',
                      style: const TextStyle(color: HatchiTheme.textDim),
                    ),
                    const Divider(height: 24),
                    for (var i = 0; i < 6; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            SizedBox(
                                width: 100,
                                child: Text(traitNames[i],
                                    style: const TextStyle(
                                        color: HatchiTheme.textDim))),
                            Text('#${pet.traits[i]}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text('ON-CHAIN PROOF',
                style: TextStyle(
                    color: HatchiTheme.textDim,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.5)),
            const SizedBox(height: 4),
            if (service.petAddress != null)
              LinkTile(
                title: 'Pet account (base layer)',
                subtitle: service.petAddress!.toBase58(),
                uri: ExplorerLinks.baseAddress(
                    service.petAddress!.toBase58()),
              ),
            if (service.hatchSig != null)
              LinkTile(
                title: 'VRF hatch roll (Ephemeral Rollup)',
                subtitle: service.hatchSig!,
                uri: ExplorerLinks.erTx(service.hatchSig!, erRpc),
              ),
            if (service.evolveSig != null)
              LinkTile(
                title: 'VRF evolution roll (Ephemeral Rollup)',
                subtitle: service.evolveSig!,
                uri: ExplorerLinks.erTx(service.evolveSig!, erRpc),
              ),
            if (service.lastBaseSig != null)
              LinkTile(
                title: 'Create + delegate tx (base layer)',
                subtitle: service.lastBaseSig!,
                uri: ExplorerLinks.baseTx(service.lastBaseSig!),
              ),
            if (service.lastErSig != null)
              LinkTile(
                title: 'Latest ER transaction',
                subtitle: service.lastErSig!,
                uri: ExplorerLinks.erTx(service.lastErSig!, erRpc),
              ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: const [
                      GaslessBadge(),
                      SizedBox(width: 8),
                      Text('How this works',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                    ]),
                    const SizedBox(height: 8),
                    const Text(
                      'Your pet is a Solana account delegated to a MagicBlock '
                      'Ephemeral Rollup — every feed/play/rest lands in ~50ms '
                      'with zero fees, signed by a session key so your wallet '
                      'isn\'t nagged. Hatching and evolution call the '
                      'ephemeral-vrf oracle, so every roll is verifiable '
                      'randomness, not a server dice throw. Commit/undelegate '
                      'settles everything back to the base layer.',
                      style: TextStyle(
                          color: HatchiTheme.textDim, height: 1.5, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _fmt(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.day}/${d.month} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }
}
