import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:solana/solana.dart';

import '../../chain/pet_service.dart';
import '../../game/projection.dart';
import '../creature/creature_widget.dart';
import '../theme.dart';

/// Gift the Hatchi to another wallet — real on-chain ownership transfer,
/// then a commit so it settles on base layer.
class TradeScreen extends StatefulWidget {
  const TradeScreen({super.key});

  @override
  State<TradeScreen> createState() => _TradeScreenState();
}

class _TradeScreenState extends State<TradeScreen> {
  final _controller = TextEditingController();
  String? _error;
  bool _sent = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send(PetService service) async {
    setState(() => _error = null);
    final Ed25519HDPublicKey to;
    try {
      to = Ed25519HDPublicKey.fromBase58(_controller.text.trim());
    } catch (_) {
      setState(() => _error = 'That isn\'t a valid Solana address');
      return;
    }
    try {
      await service.transferPet(to);
      setState(() => _sent = true);
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final pet = service.pet;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Gift / trade'),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _sent
              ? Column(
                  children: [
                    const Spacer(),
                    if (pet != null)
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: const Duration(milliseconds: 1400),
                        curve: Curves.easeInCubic,
                        builder: (context, v, child) => Opacity(
                          opacity: 1 - v,
                          child: Transform.translate(
                            offset: Offset(v * 260, -v * 140),
                            child: Transform.scale(
                                scale: 1 - v * 0.5, child: child),
                          ),
                        ),
                        child: CreatureView(
                            pet: pet, mood: PetMood.happy, size: 220),
                      ),
                    const SizedBox(height: 20),
                    const Text('Gift sent 💝',
                        style: TextStyle(
                            fontSize: 28, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 10),
                    Text(
                      'Ownership reassigned on-chain and committed to the '
                      'base layer.\nYour Hatchi lives with its new owner now.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: HatchiTheme.textDim),
                    ),
                    const Spacer(),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Done'),
                      ),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Your Hatchi is a real on-chain asset in a program '
                      'account — transferring it reassigns ownership forever. '
                      'The recipient opens Hatchi and finds it waiting.',
                      style: TextStyle(color: HatchiTheme.textDim, height: 1.5),
                    ),
                    const SizedBox(height: 24),
                    TextField(
                      controller: _controller,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        labelText: 'Recipient wallet address',
                        errorText: _error,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed:
                          service.busy ? null : () => _send(service),
                      child: Text(service.busy
                          ? 'Transferring…'
                          : 'Send my Hatchi 💝'),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
