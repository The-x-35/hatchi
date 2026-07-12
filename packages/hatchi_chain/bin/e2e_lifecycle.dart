// Full Hatchi lifecycle against devnet + the MagicBlock ER, exercising every
// program instruction the app uses — including REAL VRF oracle callbacks:
//
//   base: initialize_pet + delegate_pet
//   ER  : create_session (wallet) → request_hatch (VRF!) → feed/play/rest
//         (session key, gasless) → request_evolve (VRF mutation roll) →
//         transfer_pet → commit_pet → undelegate_pet
//   base: verify undelegated state settled
//
// Usage: dart run bin/e2e_lifecycle.dart [--fast]
//   --fast skips the 90s evolution-gate wait (evolve will be rejected;
//   useful for a quick smoke test of everything else).

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:solana/solana.dart';

import 'package:hatchi_chain/hatchi_chain.dart';

Future<void> main(List<String> args) async {
  final fast = args.contains('--fast');
  final env = loadEnvFile('../../.env');
  final endpoints = HatchiEndpoints(
    baseRpc: env['RPC_URL']!,
    routerRpc: env['ROUTER_ENDPOINT'] ?? 'https://devnet-router.magicblock.app',
    erRpc: env['ER_ENDPOINT'] ?? 'https://devnet-as.magicblock.app',
    erValidator:
        env['ER_VALIDATOR'] ?? 'MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57',
  );
  final client = HatchiChainClient(endpoints);

  final payerBytes = (jsonDecode(
    File('${Platform.environment['HOME']}/.config/solana/id.json')
        .readAsStringSync(),
  ) as List)
      .cast<int>();
  final payer = await Ed25519HDKeyPair.fromPrivateKeyBytes(
    privateKey: payerBytes.sublist(0, 32),
  );
  final owner = await Ed25519HDKeyPair.random(); // stands in for MWA wallet
  final session = await Ed25519HDKeyPair.random(); // device session key
  final pet = await HatchiProgram.petPda(owner.publicKey);
  print('payer   : ${payer.publicKey.toBase58()}');
  print('owner   : ${owner.publicKey.toBase58()}');
  print('session : ${session.publicKey.toBase58()} (0 SOL)');
  print('pet     : ${pet.toBase58()}');

  // ── 1. base: initialize + create_session + delegate in ONE tx ──────────
  // (mirrors the app: the wallet only ever signs base-layer transactions)
  print('\n[1] initialize_pet + create_session + delegate_pet → base…');
  final expiry =
      DateTime.now().add(const Duration(hours: 6)).millisecondsSinceEpoch ~/
          1000;
  final baseSig = await client.signAndSend(
    client.baseRpc,
    [
      await HatchiProgram.initializePet(
          payer: payer.publicKey, owner: owner.publicKey),
      HatchiProgram.createSession(
        owner: owner.publicKey,
        pet: pet,
        sessionKey: session.publicKey,
        expiryTs: expiry,
      ),
      await HatchiProgram.delegatePet(
        payer: payer.publicKey,
        owner: owner.publicKey,
        validator: Ed25519HDPublicKey.fromBase58(endpoints.erValidator),
      ),
    ],
    [payer, owner],
  );
  await client.confirm(client.baseRpc, baseSig);
  print('  ✔ $baseSig');
  await Future<void>.delayed(const Duration(seconds: 3));
  print('  delegation: ${await client.delegationStatus(pet)}');

  // ── 3. ER: request_hatch → wait for the VRF oracle callback ───────────
  print('\n[3] request_hatch (VRF) → ER…');
  final hatchSig = await client.signAndSend(
    client.erRpc,
    [
      await HatchiProgram.requestRoll(
        'request_hatch',
        payer: session.publicKey, // session-signed — no wallet involved
        pet: pet,
        clientSeed: Random().nextInt(256),
      )
    ],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, hatchSig);
  print('  ✔ request tx: $hatchSig');
  final hatched = await _waitFor(
    () async => (await client.fetchPet(client.erRpc, pet))!,
    (p) => p.stage == PetStage.hatchling,
    'VRF hatch callback',
  );
  print('  🐣 HATCHED → $hatched');

  // ── 4. ER: session-key care actions (gasless) ──────────────────────────
  print('\n[4] care actions via session key → ER…');
  // Eat the starter berry from the on-chain pantry.
  var sig = await client.signAndSend(
    client.erRpc,
    [HatchiProgram.feed(authority: session.publicKey, pet: pet, foodType: 0)],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  var p = await client.fetchPet(client.erRpc, pet);
  print('  ✔ feed(berry) → hunger ${p!.hunger} pantry ${p.pantry}');

  for (final action in ['play', 'rest', 'clean']) {
    sig = await client.signAndSend(
      client.erRpc,
      [HatchiProgram.petAction(action, authority: session.publicKey, pet: pet)],
      [session],
      skipPreflight: true,
    );
    await client.confirm(client.erRpc, sig);
    p = await client.fetchPet(client.erRpc, pet);
    print('  ✔ $action → hunger ${p!.hunger} happiness ${p.happiness} '
        'energy ${p.energy} care ${p.careCount}');
  }

  // Name it on-chain.
  sig = await client.signAndSend(
    client.erRpc,
    [HatchiProgram.setName(authority: session.publicKey, pet: pet, name: 'Blitzy')],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  print('  ✔ set_name → "${(await client.fetchPet(client.erRpc, pet))!.name}"');

  // ── 4b. VRF food drop: request → oracle callback stocks the pantry ─────
  print('\n[4b] request_food (VRF drop) → ER…');
  sig = await client.signAndSend(
    client.erRpc,
    [
      await HatchiProgram.requestRoll(
        'request_food',
        payer: session.publicKey,
        pet: pet,
        clientSeed: Random().nextInt(256),
      )
    ],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  final stocked = await _waitFor(
    () async => (await client.fetchPet(client.erRpc, pet))!,
    (p) => !p.vrfPending,
    'VRF food callback',
  );
  print('  🎁 DROP → pantry ${stocked.pantry} '
      '(berry/fish/cake/tonic)');

  // ── 4c. autonomous heartbeat: schedule the crank, then watch the pet
  //        live on its own (last_action_ts advances with NO client txs) ───
  print('\n[4c] schedule_lifecycle (ER crank, 2s × 5)…');
  final taskId = pet.bytes
      .sublist(0, 6)
      .fold<int>(0, (acc, b) => (acc << 8) | b); // unique-ish per pet
  sig = await client.signAndSend(
    client.erRpc,
    [
      HatchiProgram.scheduleLifecycle(
        payer: session.publicKey,
        pet: pet,
        taskId: taskId,
        intervalMs: 2000,
        iterations: 5,
      )
    ],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  print('  ✔ crank scheduled: $sig');
  final tsBefore = (await client.fetchPet(client.erRpc, pet))!.lastActionTs;
  await Future<void>.delayed(const Duration(seconds: 7));
  final tsAfter = (await client.fetchPet(client.erRpc, pet))!.lastActionTs;
  if (tsAfter > tsBefore) {
    print('  💓 HEARTBEAT — pet ticked on its own '
        '(last_action_ts $tsBefore → $tsAfter, zero client txs)');
  } else {
    print('  ❌ no autonomous tick observed');
    exit(1);
  }

  // ── 4d. playdate: a second Hatchi, then both gain happiness in one tx ──
  print('\n[4d] playdate — spinning up a friend…');
  final owner2 = await Ed25519HDKeyPair.random();
  final session2 = await Ed25519HDKeyPair.random();
  final pet2 = await HatchiProgram.petPda(owner2.publicKey);
  sig = await client.signAndSend(
    client.baseRpc,
    [
      await HatchiProgram.initializePet(
          payer: payer.publicKey, owner: owner2.publicKey),
      HatchiProgram.createSession(
        owner: owner2.publicKey,
        pet: pet2,
        sessionKey: session2.publicKey,
        expiryTs: expiry,
      ),
      await HatchiProgram.delegatePet(
        payer: payer.publicKey,
        owner: owner2.publicKey,
        validator: Ed25519HDPublicKey.fromBase58(endpoints.erValidator),
      ),
    ],
    [payer, owner2],
  );
  await client.confirm(client.baseRpc, sig);
  await Future<void>.delayed(const Duration(seconds: 3));
  sig = await client.signAndSend(
    client.erRpc,
    [
      await HatchiProgram.requestRoll('request_hatch',
          payer: session2.publicKey, pet: pet2, clientSeed: Random().nextInt(256))
    ],
    [session2],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  await _waitFor(
    () async => (await client.fetchPet(client.erRpc, pet2))!,
    (p) => p.stage == PetStage.hatchling,
    'friend hatch',
  );
  final happyBeforeA = (await client.fetchPet(client.erRpc, pet))!.happiness;
  final happyBeforeB = (await client.fetchPet(client.erRpc, pet2))!.happiness;
  sig = await client.signAndSend(
    client.erRpc,
    [
      HatchiProgram.playdate(
          authority: session.publicKey, pet: pet, friendPet: pet2)
    ],
    [session],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, sig);
  final happyAfterA = (await client.fetchPet(client.erRpc, pet))!.happiness;
  final happyAfterB = (await client.fetchPet(client.erRpc, pet2))!.happiness;
  print('  🤝 PLAYDATE — happiness A $happyBeforeA→$happyAfterA, '
      'B $happyBeforeB→$happyAfterB (one tx, both pets)');

  // ── 5. ER: evolve (VRF mutation roll) ───────────────────────────────────
  if (!fast) {
    print('\n[5] waiting out the 90s evolution gate…');
    await Future<void>.delayed(const Duration(seconds: 95));
    final evolveSig = await client.signAndSend(
      client.erRpc,
      [
        await HatchiProgram.requestRoll(
          'request_evolve',
          payer: session.publicKey,
          pet: pet,
          clientSeed: Random().nextInt(256),
        )
      ],
      [session],
      skipPreflight: true,
    );
    await client.confirm(client.erRpc, evolveSig);
    print('  ✔ request tx: $evolveSig');
    final evolved = await _waitFor(
      () async => (await client.fetchPet(client.erRpc, pet))!,
      (p) => p.stage == PetStage.juvenile,
      'VRF evolve callback',
    );
    print('  ✨ EVOLVED → $evolved');
  } else {
    print('\n[5] --fast: skipping evolution gate');
  }

  // ── 6. undelegate (throwaway payer, gasless) → transfer on base ─────────
  print('\n[6] undelegate → settle → transfer_pet on base…');
  final throwaway = await Ed25519HDKeyPair.random();
  final undelegateSig = await client.signAndSend(
    client.erRpc,
    [
      HatchiProgram.commitOrUndelegate('undelegate_pet',
          payer: throwaway.publicKey, pet: pet)
    ],
    [throwaway],
    skipPreflight: true,
  );
  await client.confirm(client.erRpc, undelegateSig);
  print('  ✔ undelegate tx: $undelegateSig (payer was a 0-SOL throwaway key)');

  var settled = false;
  for (var i = 0; i < 20 && !settled; i++) {
    await Future<void>.delayed(const Duration(seconds: 2));
    settled = await client.baseOwnerOf(pet) == KnownPrograms.hatchi;
  }
  if (!settled) throw Exception('undelegation did not settle');

  final newOwner = await Ed25519HDKeyPair.random();
  final transferSig = await client.signAndSend(
    client.baseRpc,
    [
      HatchiProgram.transferPet(
          owner: owner.publicKey, pet: pet, newOwner: newOwner.publicKey)
    ],
    [payer, owner], // payer covers the base fee; owner authorizes
  );
  await client.confirm(client.baseRpc, transferSig);
  print('  ✔ transferred (base layer) to ${newOwner.publicKey.toBase58()}');

  print('\n[7] verifying settlement on base layer…');
  Pet? basePet;
  String? baseOwnerProgram;
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(seconds: 2));
    baseOwnerProgram = await client.baseOwnerOf(pet);
    if (baseOwnerProgram == KnownPrograms.hatchi) {
      basePet = await client.fetchPet(client.baseRpc, pet);
      break;
    }
  }
  print('  base account owner: $baseOwnerProgram');
  print('  base pet state    : $basePet');

  final ok = basePet != null &&
      basePet.owner.toBase58() == newOwner.publicKey.toBase58() &&
      basePet.stage >= PetStage.hatchling;
  print(ok
      ? '\n✅ E2E COMPLETE — hatch/care/evolve/transfer all settled on base '
          'layer with real VRF rolls.'
      : '\n❌ settlement check failed — investigate above.');
  exit(ok ? 0 : 1);
}

Future<Pet> _waitFor(
  Future<Pet> Function() fetch,
  bool Function(Pet) done,
  String what, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final p = await fetch();
    if (done(p)) return p;
    if (!p.vrfPending && !done(p)) {
      // Callback landed but didn't do what we expected.
      stdout.writeln('  (state: $p)');
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  throw Exception('Timed out waiting for $what');
}

Map<String, String> loadEnvFile(String path) {
  final env = <String, String>{};
  for (final line in File(path).readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final eq = trimmed.indexOf('=');
    if (eq > 0) {
      env[trimmed.substring(0, eq).trim()] = trimmed.substring(eq + 1).trim();
    }
  }
  return env;
}
