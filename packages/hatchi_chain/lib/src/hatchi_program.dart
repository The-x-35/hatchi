import 'dart:typed_data';

import 'package:solana/encoder.dart';
import 'package:solana/solana.dart';

import 'anchor.dart';
import 'endpoints.dart';

/// Hand-built instructions for the `hatchi` Anchor program, mirroring the
/// exported IDL (program/target/idl/hatchi.json). Account order must match
/// the IDL exactly.
class HatchiProgram {
  static final programId = Ed25519HDPublicKey.fromBase58(KnownPrograms.hatchi);
  static final delegationProgram =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.delegation);
  static final magicProgram =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.magicProgram);
  static final magicContext =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.magicContext);
  static final systemProgram =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.systemProgram);
  static final vrfProgram =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.vrfProgram);
  static final slotHashesSysvar =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.slotHashesSysvar);

  /// Delegated VRF oracle queue — used for rolls requested on the ER.
  static final ephemeralOracleQueue =
      Ed25519HDPublicKey.fromBase58(KnownPrograms.ephemeralOracleQueue);

  static const petSeed = 'pet';

  /// Pet PDA: ["pet", owner]. Valid for the ORIGINAL owner the pet was
  /// initialized for — after transfer_pet the address stays the same while
  /// `pet.owner` changes, so persist the address rather than re-deriving.
  static Future<Ed25519HDPublicKey> petPda(Ed25519HDPublicKey owner) =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: [petSeed.codeUnits, owner.bytes],
        programId: programId,
      );

  /// VRF scoped identity PDA: ["identity"] under the hatchi program.
  static Future<Ed25519HDPublicKey> programIdentityPda() =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: ['identity'.codeUnits],
        programId: programId,
      );

  /// Delegation buffer PDA: ["buffer", pet] under the hatchi program.
  static Future<Ed25519HDPublicKey> delegationBufferPda(
          Ed25519HDPublicKey pet) =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: ['buffer'.codeUnits, pet.bytes],
        programId: programId,
      );

  /// Delegation record PDA: ["delegation", pet] under the delegation program.
  static Future<Ed25519HDPublicKey> delegationRecordPda(
          Ed25519HDPublicKey pet) =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: ['delegation'.codeUnits, pet.bytes],
        programId: delegationProgram,
      );

  /// Delegation metadata PDA: ["delegation-metadata", pet] under the
  /// delegation program.
  static Future<Ed25519HDPublicKey> delegationMetadataPda(
          Ed25519HDPublicKey pet) =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: ['delegation-metadata'.codeUnits, pet.bytes],
        programId: delegationProgram,
      );

  /// initialize_pet(owner) — base layer, payer covers rent.
  static Future<Instruction> initializePet({
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey owner,
  }) async {
    final pet = await petPda(owner);
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.writeable(pubKey: payer, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
        AccountMeta.readonly(pubKey: systemProgram, isSigner: false),
      ],
      data: ByteArray([
        ...anchorDiscriminator('initialize_pet'),
        ...owner.bytes,
      ]),
    );
  }

  /// delegate_pet(owner) — base layer. Delegates the pet PDA to the ER.
  /// [validator] pins the ER region (passed as a remaining account).
  static Future<Instruction> delegatePet({
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey owner,
    Ed25519HDPublicKey? validator,
  }) async {
    final pet = await petPda(owner);
    final buffer = await delegationBufferPda(pet);
    final record = await delegationRecordPda(pet);
    final metadata = await delegationMetadataPda(pet);
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.writeable(pubKey: payer, isSigner: true),
        AccountMeta.writeable(pubKey: buffer, isSigner: false),
        AccountMeta.writeable(pubKey: record, isSigner: false),
        AccountMeta.writeable(pubKey: metadata, isSigner: false),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
        AccountMeta.readonly(pubKey: programId, isSigner: false),
        AccountMeta.readonly(pubKey: delegationProgram, isSigner: false),
        AccountMeta.readonly(pubKey: systemProgram, isSigner: false),
        if (validator != null)
          AccountMeta.readonly(pubKey: validator, isSigner: false),
      ],
      data: ByteArray([
        ...anchorDiscriminator('delegate_pet'),
        ...owner.bytes,
      ]),
    );
  }

  /// create_session(session_key, expiry_ts) — wallet-signed.
  static Instruction createSession({
    required Ed25519HDPublicKey owner,
    required Ed25519HDPublicKey pet,
    required Ed25519HDPublicKey sessionKey,
    required int expiryTs,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.readonly(pubKey: owner, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
        ],
        data: ByteArray([
          ...anchorDiscriminator('create_session'),
          ...sessionKey.bytes,
          ..._i64le(expiryTs),
        ]),
      );

  /// revoke_session() — wallet-signed.
  static Instruction revokeSession({
    required Ed25519HDPublicKey owner,
    required Ed25519HDPublicKey pet,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.readonly(pubKey: owner, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
        ],
        data: ByteArray(anchorDiscriminator('revoke_session')),
      );

  /// play/rest/clean — ER, signed by owner or session key.
  static Instruction petAction(
    String action, {
    required Ed25519HDPublicKey authority,
    required Ed25519HDPublicKey pet,
  }) {
    assert(const {'play', 'rest', 'clean'}.contains(action));
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.readonly(pubKey: authority, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
      ],
      data: ByteArray(anchorDiscriminator(action)),
    );
  }

  /// feed(food_type) — consumes one item from the on-chain pantry.
  static Instruction feed({
    required Ed25519HDPublicKey authority,
    required Ed25519HDPublicKey pet,
    required int foodType,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.readonly(pubKey: authority, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
        ],
        data: ByteArray([...anchorDiscriminator('feed'), foodType & 0xff]),
      );

  /// set_name(name) — UTF-8, zero-padded to 16 bytes.
  static Instruction setName({
    required Ed25519HDPublicKey authority,
    required Ed25519HDPublicKey pet,
    required String name,
  }) {
    final bytes = List<int>.filled(16, 0);
    final encoded = name.codeUnits.take(16).toList();
    bytes.setRange(0, encoded.length, encoded);
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.readonly(pubKey: authority, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
      ],
      data: ByteArray([...anchorDiscriminator('set_name'), ...bytes]),
    );
  }

  /// request_hatch / request_evolve — ER, VRF roll request.
  static Future<Instruction> requestRoll(
    String which, {
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey pet,
    required int clientSeed,
    Ed25519HDPublicKey? oracleQueue,
  }) async {
    assert(const {'request_hatch', 'request_evolve', 'request_food'}
        .contains(which));
    final identity = await programIdentityPda();
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.writeable(pubKey: payer, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
        AccountMeta.writeable(
            pubKey: oracleQueue ?? ephemeralOracleQueue, isSigner: false),
        AccountMeta.readonly(pubKey: identity, isSigner: false),
        AccountMeta.readonly(pubKey: vrfProgram, isSigner: false),
        AccountMeta.readonly(pubKey: slotHashesSysvar, isSigner: false),
        AccountMeta.readonly(pubKey: systemProgram, isSigner: false),
      ],
      data: ByteArray([...anchorDiscriminator(which), clientSeed & 0xff]),
    );
  }

  /// schedule_lifecycle(task_id, interval_ms, iterations) — registers the
  /// autonomous heartbeat crank on the ER. Session-signed.
  static Instruction scheduleLifecycle({
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey pet,
    required int taskId,
    required int intervalMs,
    required int iterations,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.writeable(pubKey: payer, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
          AccountMeta.readonly(pubKey: magicProgram, isSigner: false),
        ],
        data: ByteArray([
          ...anchorDiscriminator('schedule_lifecycle'),
          ..._u64le(taskId),
          ..._u64le(intervalMs),
          ..._u64le(iterations),
        ]),
      );

  /// playdate(friend_pet) — both pets gain happiness in one transaction.
  static Instruction playdate({
    required Ed25519HDPublicKey authority,
    required Ed25519HDPublicKey pet,
    required Ed25519HDPublicKey friendPet,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.readonly(pubKey: authority, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
          AccountMeta.writeable(pubKey: friendPet, isSigner: false),
        ],
        data: ByteArray(anchorDiscriminator('playdate')),
      );

  /// close_pet() — owner-signed; refunds rent, frees the PDA (used for
  /// layout migrations and fresh starts).
  static Instruction closePet({
    required Ed25519HDPublicKey owner,
    required Ed25519HDPublicKey pet,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.writeable(pubKey: owner, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
        ],
        data: ByteArray(anchorDiscriminator('close_pet')),
      );

  /// transfer_pet(new_owner) — wallet-signed; clears the session key.
  static Instruction transferPet({
    required Ed25519HDPublicKey owner,
    required Ed25519HDPublicKey pet,
    required Ed25519HDPublicKey newOwner,
  }) =>
      Instruction(
        programId: programId,
        accounts: [
          AccountMeta.readonly(pubKey: owner, isSigner: true),
          AccountMeta.writeable(pubKey: pet, isSigner: false),
        ],
        data: ByteArray([
          ...anchorDiscriminator('transfer_pet'),
          ...newOwner.bytes,
        ]),
      );

  /// commit_pet / undelegate_pet — sent to the ER.
  static Instruction commitOrUndelegate(
    String which, {
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey pet,
  }) {
    assert(which == 'commit_pet' || which == 'undelegate_pet');
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.writeable(pubKey: payer, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
        AccountMeta.readonly(pubKey: magicProgram, isSigner: false),
        AccountMeta.writeable(pubKey: magicContext, isSigner: false),
      ],
      data: ByteArray(anchorDiscriminator(which)),
    );
  }

  static List<int> _u64le(int v) {
    final b = ByteData(8)..setUint64(0, v, Endian.little);
    return b.buffer.asUint8List();
  }

  static List<int> _i64le(int v) {
    final b = ByteData(8)..setInt64(0, v, Endian.little);
    return b.buffer.asUint8List();
  }
}

/// Evolution stages.
abstract class PetStage {
  static const egg = 0;
  static const hatchling = 1;
  static const juvenile = 2;
  static const adult = 3;
}

/// Decoded Pet account (Borsh, layout per IDL).
class Pet {
  Pet({
    required this.owner,
    required this.sessionKey,
    required this.sessionExpiry,
    required this.createdTs,
    required this.birthTs,
    required this.stageStartedTs,
    required this.lastActionTs,
    required this.lastCleanedTs,
    required this.lastFoodClaimTs,
    required this.pantry,
    required this.careCount,
    required this.nameBytes,
    required this.asleep,
    required this.stage,
    required this.species,
    required this.rarity,
    required this.traits,
    required this.mutation,
    required this.hunger,
    required this.happiness,
    required this.energy,
    required this.vrfPending,
    required this.bump,
  });

  factory Pet.fromAccountData(Uint8List data) {
    // 8-byte account discriminator, then fields in IDL order.
    var o = 8;
    final owner = Ed25519HDPublicKey(data.sublist(o, o + 32));
    o += 32;
    final sessionKey = Ed25519HDPublicKey(data.sublist(o, o + 32));
    o += 32;
    final sessionExpiry = readI64(data, o);
    o += 8;
    final createdTs = readI64(data, o);
    o += 8;
    final birthTs = readI64(data, o);
    o += 8;
    final stageStartedTs = readI64(data, o);
    o += 8;
    final lastActionTs = readI64(data, o);
    o += 8;
    final lastCleanedTs = readI64(data, o);
    o += 8;
    final lastFoodClaimTs = readI64(data, o);
    o += 8;
    final pantry = data.sublist(o, o + 4);
    o += 4;
    final careCount = data[o] | (data[o + 1] << 8);
    o += 2;
    final nameBytes = data.sublist(o, o + 16);
    o += 16;
    final asleep = data[o] != 0;
    o += 1;
    return Pet(
      owner: owner,
      sessionKey: sessionKey,
      sessionExpiry: sessionExpiry,
      createdTs: createdTs,
      birthTs: birthTs,
      stageStartedTs: stageStartedTs,
      lastActionTs: lastActionTs,
      lastCleanedTs: lastCleanedTs,
      lastFoodClaimTs: lastFoodClaimTs,
      pantry: pantry,
      careCount: careCount,
      nameBytes: nameBytes,
      asleep: asleep,
      stage: data[o],
      species: data[o + 1],
      rarity: data[o + 2],
      traits: data.sublist(o + 3, o + 9),
      mutation: data[o + 9],
      hunger: data[o + 10],
      happiness: data[o + 11],
      energy: data[o + 12],
      vrfPending: data[o + 13] != 0,
      bump: data[o + 14],
    );
  }

  final Ed25519HDPublicKey owner;
  final Ed25519HDPublicKey sessionKey;
  final int sessionExpiry;
  final int createdTs;
  final int birthTs;
  final int stageStartedTs;
  final int lastActionTs;
  final int lastCleanedTs;
  final int lastFoodClaimTs;
  /// Uneaten VRF food drops: [berry, fish, cake, goldenTonic].
  final Uint8List pantry;
  final int careCount;
  final Uint8List nameBytes;
  /// Autonomous sleep state, driven by the on-chain crank heartbeat.
  final bool asleep;
  final int stage;
  final int species;
  final int rarity;
  final Uint8List traits;
  final int mutation;
  final int hunger;
  final int happiness;
  final int energy;
  final bool vrfPending;
  final int bump;

  static const stageNames = ['Egg', 'Hatchling', 'Juvenile', 'Adult'];
  static const foodNames = ['Berry', 'Fish', 'Cake', 'Golden Tonic'];
  static const foodEmoji = ['🫐', '🐟', '🍰', '✨'];
  static const rarityNames = ['Common', 'Uncommon', 'Rare', 'Epic', 'Legendary'];
  static const speciesNames = ['Embera', 'Aquari', 'Verdil'];

  String get stageName => stageNames[stage.clamp(0, 3)];
  String get rarityName => rarityNames[rarity.clamp(0, 4)];
  String get speciesName => speciesNames[species.clamp(0, 2)];

  /// On-chain name, or empty when unset.
  String get name {
    final end = nameBytes.indexOf(0);
    final slice = end < 0 ? nameBytes : nameBytes.sublist(0, end);
    return String.fromCharCodes(slice);
  }

  @override
  String toString() =>
      'Pet(stage: $stageName, species: $speciesName, rarity: $rarityName, '
      'traits: $traits, mutation: $mutation, hunger: $hunger, '
      'happiness: $happiness, energy: $energy, vrfPending: $vrfPending)';
}
