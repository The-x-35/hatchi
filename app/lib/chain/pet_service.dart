import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hatchi_chain/hatchi_chain.dart';
import 'package:solana/dto.dart' hide Instruction;
import 'package:solana/encoder.dart';
import 'package:solana/solana.dart';

import '../config.dart';
import 'session_service.dart';
import 'wallet_service.dart';

enum PetPhase {
  disconnected,
  connectedNoPet,
  creating,
  egg,
  hatching,
  alive,
  transferredAway,
}

/// Orchestrates the on-chain pet: wallet txs (init/delegate/session/hatch/
/// transfer) and session-key txs (feed/play/rest/evolve/commit), plus
/// polling the live ER state.
class PetService extends ChangeNotifier {
  PetService(this.wallet, this.session)
      : chain = HatchiChainClient(HatchiEndpoints(
          baseRpc: AppConfig.rpcUrl,
          routerRpc: AppConfig.routerRpc,
          erRpc: AppConfig.erRpc,
          erValidator: AppConfig.erValidator,
        ));

  final WalletService wallet;
  final SessionService session;
  final HatchiChainClient chain;

  PetPhase phase = PetPhase.disconnected;
  Pet? pet;
  Ed25519HDPublicKey? petAddress;
  bool isDelegated = false;
  bool busy = false;
  String? lastError;

  /// Proof links surfaced in the Details screen.
  String? lastBaseSig;
  String? lastErSig;
  String? hatchSig;
  String? evolveSig;

  /// Set when a reveal moment is pending; UI acks after the celebration.
  bool showHatchReveal = false;
  bool showEvolveReveal = false;
  bool lastEvolveMutated = false;

  Timer? _poll;

  Future<void> bootstrap() async {
    await wallet.restore();
    await session.restore();
    if (wallet.isConnected) {
      await locatePet();
    }
    notifyListeners();
  }

  Future<void> connect() => _guard(() async {
        await wallet.connect();
        await locatePet();
      });

  Future<void> disconnect() async {
    _poll?.cancel();
    await wallet.disconnect();
    await session.clear();
    pet = null;
    petAddress = null;
    phase = PetPhase.disconnected;
    notifyListeners();
  }

  /// Find the wallet's pet: derived PDA first, then owner scan (for pets
  /// received via transfer, whose address is keyed to the original owner).
  Future<void> locatePet() async {
    final owner = wallet.publicKey!;
    var address = await HatchiProgram.petPda(owner);
    var found = await _fetchFromBestSource(address);
    if (found == null) {
      final scanned = await _scanByOwner(owner);
      if (scanned != null) {
        address = scanned.$1;
        found = scanned.$2;
      }
    }
    petAddress = address;
    pet = found;
    if (found == null) {
      phase = PetPhase.connectedNoPet;
    } else if (found.stage == PetStage.egg) {
      phase = found.vrfPending ? PetPhase.hatching : PetPhase.egg;
    } else if (found.owner != owner) {
      phase = PetPhase.transferredAway;
    } else {
      phase = PetPhase.alive;
    }
    _startPolling();
    notifyListeners();
  }

  /// One wallet approval: initialize_pet + delegate_pet on base layer, then
  /// a second approval authorizes the session key on the ER.
  Future<void> createPet() => _guard(() async {
        phase = PetPhase.creating;
        notifyListeners();
        final owner = wallet.publicKey!;
        final sig = await _walletSignAndSend(
          chain.baseRpc,
          [
            await HatchiProgram.initializePet(payer: owner, owner: owner),
            await HatchiProgram.delegatePet(
              payer: owner,
              owner: owner,
              validator:
                  Ed25519HDPublicKey.fromBase58(AppConfig.erValidator),
            ),
          ],
        );
        await chain.confirm(chain.baseRpc, sig);
        lastBaseSig = sig;
        await Future<void>.delayed(const Duration(seconds: 3));
        await _authorizeSession();
        await locatePet();
      });

  /// Wallet-signed session authorization on the ER (gasless).
  Future<void> _authorizeSession() async {
    final owner = wallet.publicKey!;
    final address = petAddress ?? await HatchiProgram.petPda(owner);
    final expiry = DateTime.now().add(AppConfig.sessionDuration);
    final keypair = await session.rotate(
      expiry.millisecondsSinceEpoch ~/ 1000,
    );
    final sig = await _walletSignAndSend(
      chain.erRpc,
      [
        HatchiProgram.createSession(
          owner: owner,
          pet: address,
          sessionKey: keypair.publicKey,
          expiryTs: expiry.millisecondsSinceEpoch ~/ 1000,
        ),
      ],
      skipPreflight: true,
    );
    await chain.confirm(chain.erRpc, sig);
    lastErSig = sig;
  }

  /// Session keypair valid AND matching the on-chain authorization; if not,
  /// re-authorize (one wallet sheet) so gasless taps always work.
  Future<Ed25519HDKeyPair> _ensureSession() async {
    final keypair = session.keypair;
    final onChain = pet?.sessionKey.toBase58();
    if (keypair == null ||
        !session.isLikelyValid ||
        onChain != keypair.publicKey.toBase58()) {
      await _authorizeSession();
    }
    return session.keypair!;
  }

  /// Re-authorize a session (e.g. after expiry or on a new device).
  Future<void> renewSession() => _guard(_authorizeSession);

  /// The money shot: wallet-signed VRF request, then poll for the oracle
  /// callback that births the creature.
  Future<void> requestHatch() => _guard(() async {
        phase = PetPhase.hatching;
        notifyListeners();
        final owner = wallet.publicKey!;
        final sig = await _walletSignAndSend(
          chain.erRpc,
          [
            await HatchiProgram.requestRoll(
              'request_hatch',
              payer: owner,
              pet: petAddress!,
              clientSeed: Random().nextInt(256),
            ),
          ],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        hatchSig = sig;
        lastErSig = sig;
        await _pollUntil((p) => p.stage >= PetStage.hatchling,
            timeout: const Duration(seconds: 45));
        phase = PetPhase.alive;
        showHatchReveal = true;
      });

  /// Instant, gasless, no wallet prompt: signed by the session key.
  Future<void> act(String action) => _guard(() async {
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            HatchiProgram.petAction(action,
                authority: keypair.publicKey, pet: petAddress!),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        await _refresh();
      });

  Future<void> requestEvolve() => _guard(() async {
        final keypair = await _ensureSession();
        final fromStage = pet!.stage;
        final fromMutation = pet!.mutation;
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            await HatchiProgram.requestRoll(
              'request_evolve',
              payer: keypair.publicKey,
              pet: petAddress!,
              clientSeed: Random().nextInt(256),
            ),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        evolveSig = sig;
        lastErSig = sig;
        await _pollUntil((p) => p.stage > fromStage,
            timeout: const Duration(seconds: 45));
        lastEvolveMutated = pet!.mutation != fromMutation;
        showEvolveReveal = true;
      });

  /// Wallet-signed ownership transfer on the ER, then a session-signed
  /// commit so the new owner is settled on base layer.
  Future<void> transferPet(Ed25519HDPublicKey newOwner) => _guard(() async {
        final owner = wallet.publicKey!;
        final sig = await _walletSignAndSend(
          chain.erRpc,
          [
            HatchiProgram.transferPet(
                owner: owner, pet: petAddress!, newOwner: newOwner),
          ],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        final keypair = session.keypair;
        if (keypair != null) {
          final commitSig = await chain.signAndSend(
            chain.erRpc,
            [
              HatchiProgram.commitOrUndelegate('commit_pet',
                  payer: keypair.publicKey, pet: petAddress!),
            ],
            [keypair],
            skipPreflight: true,
          );
          await chain.confirm(chain.erRpc, commitSig);
        }
        phase = PetPhase.transferredAway;
        await _refresh();
      });

  void ackHatchReveal() {
    showHatchReveal = false;
    notifyListeners();
  }

  void ackEvolveReveal() {
    showEvolveReveal = false;
    notifyListeners();
  }

  Future<void> commitPet() => _sessionIntent('commit_pet');
  Future<void> undelegatePet() => _sessionIntent('undelegate_pet');

  Future<void> _sessionIntent(String which) => _guard(() async {
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            HatchiProgram.commitOrUndelegate(which,
                payer: keypair.publicKey, pet: petAddress!),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        if (which == 'undelegate_pet') {
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        await _refresh();
      });

  // ── internals ──────────────────────────────────────────────────────────

  Future<String> _walletSignAndSend(
    RpcClient rpc,
    List<Instruction> instructions, {
    bool skipPreflight = false,
  }) async {
    final blockhash = await rpc.getLatestBlockhash(
      commitment: Commitment.confirmed,
    );
    final compiled = Message(instructions: instructions).compile(
      recentBlockhash: blockhash.value.blockhash,
      feePayer: wallet.publicKey!,
    );
    final signed = await wallet.signTransaction(compiled);
    return rpc.sendTransaction(
      signed.encode(),
      skipPreflight: skipPreflight,
      preflightCommitment: Commitment.confirmed,
    );
  }

  Future<Pet?> _fetchFromBestSource(Ed25519HDPublicKey address) async {
    try {
      final status = await chain.delegationStatus(address);
      isDelegated = status['isDelegated'] == true;
    } on Exception {
      isDelegated = false;
    }
    final rpc = isDelegated ? chain.erRpc : chain.baseRpc;
    try {
      return await chain.fetchPet(rpc, address);
    } on Exception {
      return null;
    }
  }

  /// getProgramAccounts scan for a pet whose `owner` field (offset 8)
  /// matches — finds pets received via transfer.
  Future<(Ed25519HDPublicKey, Pet)?> _scanByOwner(
      Ed25519HDPublicKey owner) async {
    for (final rpc in [chain.erRpc, chain.baseRpc]) {
      try {
        final accounts = await rpc.getProgramAccounts(
          KnownPrograms.hatchi,
          encoding: Encoding.base64,
          filters: [
            ProgramDataFilter.memcmpBase58(
                offset: 8, bytes: owner.toBase58()),
          ],
        );
        if (accounts.isNotEmpty) {
          final acc = accounts.first;
          final data = acc.account.data;
          if (data is BinaryAccountData) {
            return (
              Ed25519HDPublicKey.fromBase58(acc.pubkey),
              Pet.fromAccountData(Uint8List.fromList(data.data)),
            );
          }
        }
      } on Exception {
        // Try the next source.
      }
    }
    return null;
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (petAddress == null) return;
    final updated = await _fetchFromBestSource(petAddress!);
    if (updated != null) {
      final owner = wallet.publicKey;
      pet = updated;
      if (owner != null && updated.owner != owner) {
        phase = PetPhase.transferredAway;
      } else if (updated.stage == PetStage.egg) {
        phase = updated.vrfPending ? PetPhase.hatching : PetPhase.egg;
      } else if (phase != PetPhase.hatching || !updated.vrfPending) {
        phase = PetPhase.alive;
      }
      notifyListeners();
    }
  }

  Future<void> _pollUntil(
    bool Function(Pet) done, {
    required Duration timeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final p = await chain.fetchPet(chain.erRpc, petAddress!);
      if (p != null) {
        pet = p;
        notifyListeners();
        if (done(p)) return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    throw Exception('Timed out waiting for the oracle — check Details for '
        'the request tx and try refreshing');
  }

  Future<void> _guard(Future<void> Function() body) async {
    busy = true;
    lastError = null;
    notifyListeners();
    try {
      await body();
    } catch (e) {
      lastError = '$e';
      if (phase == PetPhase.creating) phase = PetPhase.connectedNoPet;
      if (phase == PetPhase.hatching) phase = PetPhase.egg;
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}
