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

  static const petSeed = 'pet';

  /// Pet PDA: ["pet", owner]
  static Future<Ed25519HDPublicKey> petPda(Ed25519HDPublicKey owner) =>
      Ed25519HDPublicKey.findProgramAddress(
        seeds: [petSeed.codeUnits, owner.bytes],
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

  /// feed() — runs on the ER, owner-signed (session keys in Milestone 1).
  static Future<Instruction> feed({
    required Ed25519HDPublicKey owner,
  }) async {
    final pet = await petPda(owner);
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.readonly(pubKey: owner, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
      ],
      data: ByteArray(anchorDiscriminator('feed')),
    );
  }

  /// undelegate_pet() — sent to the ER; commits and returns the PDA to base.
  static Future<Instruction> undelegatePet({
    required Ed25519HDPublicKey payer,
    required Ed25519HDPublicKey owner,
  }) async {
    final pet = await petPda(owner);
    return Instruction(
      programId: programId,
      accounts: [
        AccountMeta.writeable(pubKey: payer, isSigner: true),
        AccountMeta.writeable(pubKey: pet, isSigner: false),
        AccountMeta.readonly(pubKey: magicProgram, isSigner: false),
        AccountMeta.writeable(pubKey: magicContext, isSigner: false),
      ],
      data: ByteArray(anchorDiscriminator('undelegate_pet')),
    );
  }
}

/// Decoded Pet account (Borsh, layout per IDL).
class Pet {
  Pet({
    required this.owner,
    required this.createdTs,
    required this.birthTs,
    required this.lastActionTs,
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
    final createdTs = readI64(data, o);
    o += 8;
    final birthTs = readI64(data, o);
    o += 8;
    final lastActionTs = readI64(data, o);
    o += 8;
    return Pet(
      owner: owner,
      createdTs: createdTs,
      birthTs: birthTs,
      lastActionTs: lastActionTs,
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
  final int createdTs;
  final int birthTs;
  final int lastActionTs;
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

  @override
  String toString() =>
      'Pet(owner: ${owner.toBase58().substring(0, 8)}…, stage: $stage, '
      'hunger: $hunger, happiness: $happiness, energy: $energy, '
      'lastAction: $lastActionTs)';
}
