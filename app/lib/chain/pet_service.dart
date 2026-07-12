import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hatchi_chain/hatchi_chain.dart';
import 'package:solana/dto.dart' hide Instruction;
import 'package:solana/encoder.dart';
import 'package:solana/solana.dart';

import '../config.dart';
import '../game/projection.dart';
import '../widget_sync.dart';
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

/// Orchestrates the on-chain pet.
///
/// Signing rules (IMPORTANT): the wallet signs ONLY base-layer transactions
/// (mint, session repair, transfer) — wallets cannot simulate Ephemeral
/// Rollup blockhashes and stall/mislabel such sign requests. Everything on
/// the ER (hatch, feed/play/rest, evolve, commit, undelegate) is signed by
/// the session key — instant, gasless, promptless.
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
  /// The PDA holds an old-layout account that must be closed + re-minted.
  bool needsMigration = false;
  bool busy = false;
  String? lastError;

  /// Proof links surfaced in the Details screen.
  String? lastBaseSig;
  String? lastErSig;
  String? hatchSig;
  String? evolveSig;

  /// Whether we've scheduled the autonomous heartbeat this app session.
  bool _heartbeatScheduled = false;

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
    // A zombie (closed-then-resurrected, all-zero) account reads as owned by
    // the default pubkey — treat it as "no pet"; init_if_needed heals it.
    if (found != null &&
        found.owner.toBase58() == '11111111111111111111111111111111') {
      found = null;
    }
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
      needsMigration = await chain.petAccountExists(address);
      debugPrint('hatchi: locate wallet=${owner.toBase58()} pet=$address '
          'decodable=false accountExists=$needsMigration');
      phase = PetPhase.connectedNoPet;
    } else if (found.owner != owner) {
      phase = PetPhase.transferredAway;
    } else if (found.stage == PetStage.egg) {
      phase = found.vrfPending ? PetPhase.hatching : PetPhase.egg;
    } else {
      phase = PetPhase.alive;
      unawaited(ensureHeartbeat());
    }
    _startPolling();
    notifyListeners();
  }

  /// ONE wallet approval, one base-layer tx: create the pet, authorize the
  /// session key, and delegate to the ER.
  Future<void> createPet() => _guard(() async {
        phase = PetPhase.creating;
        notifyListeners();
        final owner = wallet.publicKey!;
        final address = await HatchiProgram.petPda(owner);
        // Live ground-truth check (never trust cached flags): if ANY account
        // occupies the PDA and we couldn't decode a pet from it, it's an
        // old-layout account — settle it to base, close it (rent refunds to
        // the wallet), then mint fresh.
        petAddress = address;
        final squatter = await chain.petAccountExists(address);
        if (squatter && pet == null) {
          debugPrint('hatchi: migrating old-layout account at $address');
          await _undelegateAndSettle();
          final closeSig = await _walletSignAndSend(chain.baseRpc, [
            HatchiProgram.closePet(owner: owner, pet: address),
          ]);
          await chain.confirm(chain.baseRpc, closeSig);
          await Future<void>.delayed(const Duration(seconds: 2));
          needsMigration = false;
          debugPrint('hatchi: old account closed, minting fresh');
        }
        final expiryTs = _sessionExpiryTs();
        final keypair = await session.rotate(expiryTs);
        final sig = await _walletSignAndSend(chain.baseRpc, [
          await HatchiProgram.initializePet(payer: owner, owner: owner),
          HatchiProgram.createSession(
            owner: owner,
            pet: address,
            sessionKey: keypair.publicKey,
            expiryTs: expiryTs,
          ),
          await HatchiProgram.delegatePet(
            payer: owner,
            owner: owner,
            validator: Ed25519HDPublicKey.fromBase58(AppConfig.erValidator),
          ),
        ]);
        await chain.confirm(chain.baseRpc, sig);
        lastBaseSig = sig;
        await Future<void>.delayed(const Duration(seconds: 3));
        await locatePet();
      });

  /// Tap-to-hatch: session-signed VRF request on the ER (no wallet prompt),
  /// then poll for the oracle callback that births the creature.
  Future<void> requestHatch() => _guard(() async {
        phase = PetPhase.hatching;
        notifyListeners();
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            await HatchiProgram.requestRoll(
              'request_hatch',
              payer: keypair.publicKey,
              pet: petAddress!,
              clientSeed: Random().nextInt(256),
            ),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        hatchSig = sig;
        lastErSig = sig;
        await _pollUntil((p) => p.stage >= PetStage.hatchling,
            timeout: const Duration(seconds: 45));
        phase = PetPhase.alive;
        showHatchReveal = true;
        unawaited(ensureHeartbeat());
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

  /// Transfer: settle the pet to base layer (session/throwaway-signed, no
  /// wallet), then a normal base-layer wallet signature reassigns ownership.
  Future<void> transferPet(Ed25519HDPublicKey newOwner) => _guard(() async {
        final owner = wallet.publicKey!;
        await _undelegateAndSettle();
        final sig = await _walletSignAndSend(chain.baseRpc, [
          HatchiProgram.transferPet(
              owner: owner, pet: petAddress!, newOwner: newOwner),
        ]);
        await chain.confirm(chain.baseRpc, sig);
        lastBaseSig = sig;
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

  /// Feed a specific pantry food — the drag-to-mouth action.
  Future<void> feedFood(int foodType) => _guard(() async {
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            HatchiProgram.feed(
                authority: keypair.publicKey,
                pet: petAddress!,
                foodType: foodType),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        await _refresh();
      });

  /// Claim a VRF food drop. Returns the food type that the oracle rolled
  /// (by diffing the pantry), or null on timeout.
  Future<int?> requestFood() async {
    int? dropped;
    await _guard(() async {
      final keypair = await _ensureSession();
      final before = List<int>.from(pet!.pantry);
      final sig = await chain.signAndSend(
        chain.erRpc,
        [
          await HatchiProgram.requestRoll(
            'request_food',
            payer: keypair.publicKey,
            pet: petAddress!,
            clientSeed: Random().nextInt(256),
          ),
        ],
        [keypair],
        skipPreflight: true,
      );
      await chain.confirm(chain.erRpc, sig);
      lastErSig = sig;
      await _pollUntil((p) => !p.vrfPending && p.lastFoodClaimTs > 0,
          timeout: const Duration(seconds: 30));
      for (var i = 0; i < 4; i++) {
        if (pet!.pantry[i] > before[i]) dropped = i;
      }
    });
    return dropped;
  }

  Future<void> cleanPoop() => act('clean');

  Future<void> setName(String name) => _guard(() async {
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            HatchiProgram.setName(
                authority: keypair.publicKey, pet: petAddress!, name: name),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        await _refresh();
      });

  /// Register the autonomous on-chain heartbeat: an ER crank ticks the pet
  /// every 5s for an hour (re-armed whenever the app opens). The pet decays,
  /// falls asleep, and wakes — with real transactions, no one online.
  Future<void> ensureHeartbeat() async {
    if (_heartbeatScheduled || pet == null || pet!.stage == PetStage.egg) {
      return;
    }
    _heartbeatScheduled = true;
    try {
      final keypair = await _ensureSession();
      final sig = await chain.signAndSend(
        chain.erRpc,
        [
          HatchiProgram.scheduleLifecycle(
            payer: keypair.publicKey,
            pet: petAddress!,
            taskId: DateTime.now().millisecondsSinceEpoch & 0x7FFFFFFFFFFF,
            intervalMs: 5000,
            iterations: 720,
          ),
        ],
        [keypair],
        skipPreflight: true,
      );
      await chain.confirm(chain.erRpc, sig);
      debugPrint('hatchi: heartbeat crank armed ($sig)');
    } catch (e) {
      _heartbeatScheduled = false;
      debugPrint('hatchi: heartbeat scheduling failed: $e');
    }
  }

  /// Visit a friend: one transaction, both pets gain happiness.
  Future<void> playdate(Ed25519HDPublicKey friendPet) => _guard(() async {
        final keypair = await _ensureSession();
        final sig = await chain.signAndSend(
          chain.erRpc,
          [
            HatchiProgram.playdate(
                authority: keypair.publicKey,
                pet: petAddress!,
                friendPet: friendPet),
          ],
          [keypair],
          skipPreflight: true,
        );
        await chain.confirm(chain.erRpc, sig);
        lastErSig = sig;
        await _refresh();
      });

  /// Everyone's Hatchis, straight off the chain (for the Nursery).
  Future<List<(Ed25519HDPublicKey, Pet)>> fetchNursery() =>
      chain.listAllPets(chain.erRpc);

  /// Close the pet entirely (rent refunds to the wallet) so a fresh egg
  /// can be minted — the "start over" for demos and re-recordings.
  Future<void> resetPet() => _guard(() async {
        final owner = wallet.publicKey!;
        await _undelegateAndSettle();
        // Let any in-flight ER commits land before closing, so a late
        // commit can't resurrect the account as a zombie.
        await Future<void>.delayed(const Duration(seconds: 5));
        final sig = await _walletSignAndSend(chain.baseRpc, [
          HatchiProgram.closePet(owner: owner, pet: petAddress!),
        ]);
        await chain.confirm(chain.baseRpc, sig);
        lastBaseSig = sig;
        pet = null;
        needsMigration = false;
        _heartbeatScheduled = false;
        await session.clear();
        await Future<void>.delayed(const Duration(seconds: 2));
        await locatePet();
      });

  Future<void> commitPet() => _sessionIntent('commit_pet');
  Future<void> undelegatePet() => _sessionIntent('undelegate_pet');

  /// Re-authorize the session key (one base-layer wallet approval).
  Future<void> renewSession() => _guard(_repairSession);

  // ── internals ──────────────────────────────────────────────────────────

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

  /// Session keypair valid AND matching the on-chain authorization; repair
  /// via base layer otherwise.
  Future<Ed25519HDKeyPair> _ensureSession() async {
    final keypair = session.keypair;
    final onChain = pet?.sessionKey.toBase58();
    if (keypair != null &&
        session.isLikelyValid &&
        onChain == keypair.publicKey.toBase58()) {
      return keypair;
    }
    await _repairSession();
    return session.keypair!;
  }

  /// Session repair without any ER wallet-signing:
  ///   1. undelegate on the ER (needs no authority; a throwaway key pays the
  ///      zero fee) so the pet settles back to base layer,
  ///   2. one base-layer wallet tx: create_session (+ re-delegate when this
  ///      wallet is the pet's original creator).
  Future<void> _repairSession() async {
    final owner = wallet.publicKey!;
    debugPrint('hatchi: repairing session (undelegate → base setup)…');
    await _undelegateAndSettle();
    final expiryTs = _sessionExpiryTs();
    final keypair = await session.rotate(expiryTs);
    final derived = await HatchiProgram.petPda(owner);
    final sig = await _walletSignAndSend(chain.baseRpc, [
      HatchiProgram.createSession(
        owner: owner,
        pet: petAddress!,
        sessionKey: keypair.publicKey,
        expiryTs: expiryTs,
      ),
      // Received pets (address keyed to the original owner) stay on base.
      if (derived == petAddress)
        await HatchiProgram.delegatePet(
          payer: owner,
          owner: owner,
          validator: Ed25519HDPublicKey.fromBase58(AppConfig.erValidator),
        ),
    ]);
    await chain.confirm(chain.baseRpc, sig);
    lastBaseSig = sig;
    await Future<void>.delayed(const Duration(seconds: 3));
    await _refresh();
  }

  Future<void> _undelegateAndSettle() async {
    // Ground truth = the base-layer owner (the router can hiccup).
    final baseOwner = await chain.baseOwnerOf(petAddress!);
    isDelegated = baseOwner == KnownPrograms.delegation;
    if (!isDelegated) return;
    final payer = session.keypair ?? await Ed25519HDKeyPair.random();
    final sig = await chain.signAndSend(
      chain.erRpc,
      [
        HatchiProgram.commitOrUndelegate('undelegate_pet',
            payer: payer.publicKey, pet: petAddress!),
      ],
      [payer],
      skipPreflight: true,
    );
    await chain.confirm(chain.erRpc, sig);
    lastErSig = sig;
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final baseOwner = await chain.baseOwnerOf(petAddress!);
      if (baseOwner == KnownPrograms.hatchi) {
        isDelegated = false;
        return;
      }
    }
    throw Exception('Undelegation did not settle on base layer in time');
  }

  int _sessionExpiryTs() =>
      DateTime.now().add(AppConfig.sessionDuration).millisecondsSinceEpoch ~/
      1000;

  Future<String> _walletSignAndSend(
    RpcClient rpc,
    List<Instruction> instructions, {
    bool skipPreflight = false,
  }) async {
    debugPrint('hatchi: fetching blockhash…');
    final blockhash = await rpc
        .getLatestBlockhash(commitment: Commitment.confirmed)
        .timeout(const Duration(seconds: 12));
    debugPrint('hatchi: blockhash ok — opening wallet for signature…');
    final compiled = Message(instructions: instructions).compile(
      recentBlockhash: blockhash.value.blockhash,
      feePayer: wallet.publicKey!,
    );
    final signed = await wallet.signTransaction(compiled);
    debugPrint('hatchi: signed — submitting…');
    final sig = await rpc.sendTransaction(
      signed.encode(),
      skipPreflight: skipPreflight,
      preflightCommitment: Commitment.confirmed,
    );
    debugPrint('hatchi: submitted $sig');
    return sig;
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
    } catch (_) {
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
      } catch (_) {
        // Undecodable/old-layout account or RPC hiccup — try the next source.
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
      if (updated.stage > 0) {
        unawaited(WidgetSync.update(updated, PetProjection(updated)));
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
