// Milestone 0 proof: pure-Dart, hand-built Anchor instructions.
//
//   1. initialize_pet + delegate_pet in one base-layer tx (payer = local CLI
//      keypair standing in for the wallet).
//   2. Verify delegation via router getDelegationStatus.
//   3. feed() sent to the Ephemeral Rollup, signed by a fresh zero-balance
//      owner keypair (gasless) — hunger 70 → 90 read back from the ER.
//
// Usage: dart run bin/m0_proof.dart [path-to-payer-keypair.json]

import 'dart:convert';
import 'dart:io';

import 'package:solana/solana.dart';

import 'package:hatchi_chain/hatchi_chain.dart';

Future<void> main(List<String> args) async {
  final env = _loadEnv('../../.env');
  final endpoints = HatchiEndpoints(
    baseRpc: env['RPC_URL']!,
    routerRpc: env['ROUTER_ENDPOINT'] ?? 'https://devnet-router.magicblock.app',
    erRpc: env['ER_ENDPOINT'] ?? 'https://devnet-as.magicblock.app',
    erValidator:
        env['ER_VALIDATOR'] ?? 'MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57',
  );
  final client = HatchiChainClient(endpoints);

  // Payer: funded devnet keypair (stands in for the MWA wallet).
  final payerPath = args.isNotEmpty
      ? args[0]
      : '${Platform.environment['HOME']}/.config/solana/id.json';
  final payerBytes =
      (jsonDecode(File(payerPath).readAsStringSync()) as List).cast<int>();
  final payer = await Ed25519HDKeyPair.fromPrivateKeyBytes(
    privateKey: payerBytes.sublist(0, 32),
  );

  // Owner: fresh keypair with ZERO SOL — its feed tx on the ER is gasless.
  final owner = await Ed25519HDKeyPair.random();
  final pet = await HatchiProgram.petPda(owner.publicKey);
  print('payer : ${payer.publicKey.toBase58()}');
  print('owner : ${owner.publicKey.toBase58()} (0 SOL — gasless on ER)');
  print('pet   : ${pet.toBase58()}');

  // ── 1. initialize + delegate on base layer ────────────────────────────
  print('\n[1/3] initialize_pet + delegate_pet → base layer…');
  final initIx = await HatchiProgram.initializePet(
    payer: payer.publicKey,
    owner: owner.publicKey,
  );
  final delegateIx = await HatchiProgram.delegatePet(
    payer: payer.publicKey,
    owner: owner.publicKey,
    validator: Ed25519HDPublicKey.fromBase58(endpoints.erValidator),
  );
  final baseSig =
      await client.signAndSend(client.baseRpc, [initIx, delegateIx], [payer]);
  await client.confirm(client.baseRpc, baseSig);
  print('  ✔ base tx: $baseSig');

  // ── 2. verify delegation ──────────────────────────────────────────────
  print('\n[2/3] verifying delegation…');
  await Future<void>.delayed(const Duration(seconds: 3));
  final baseOwner = await client.baseOwnerOf(pet);
  print('  base-layer owner of pet: $baseOwner');
  final status = await client.delegationStatus(pet);
  print('  router getDelegationStatus: $status');

  // ── 3. feed on the ER ─────────────────────────────────────────────────
  print('\n[3/3] feed() → Ephemeral Rollup (${endpoints.erRpc})…');
  final before = await client.fetchPet(client.erRpc, pet);
  print('  ER pet before: $before');
  final feedIx = await HatchiProgram.feed(owner: owner.publicKey);
  final erSig = await client
      .signAndSend(client.erRpc, [feedIx], [owner], skipPreflight: true);
  await client.confirm(client.erRpc, erSig);
  print('  ✔ ER tx: $erSig');
  final after = await client.fetchPet(client.erRpc, pet);
  print('  ER pet after : $after');

  final ok = before != null &&
      after != null &&
      after.hunger == (before.hunger + 20).clamp(0, 100);
  print(ok
      ? '\n✅ M0 PROOF COMPLETE — hand-built Dart feed landed on the ER '
          '(hunger ${before.hunger} → ${after.hunger}, fee payer had 0 SOL).'
      : '\n❌ state did not change as expected — investigate.');
  exit(ok ? 0 : 1);
}

Map<String, String> _loadEnv(String path) {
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
