/// MagicBlock devnet endpoints and well-known program addresses.
class HatchiEndpoints {
  HatchiEndpoints({
    required this.baseRpc,
    this.routerRpc = 'https://devnet-router.magicblock.app',
    this.erRpc = 'https://devnet-as.magicblock.app',
    this.erWs = 'wss://devnet-as.magicblock.app',
    this.erValidator = 'MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57',
  });

  /// Base-layer Solana devnet RPC (Helius, from .env).
  final String baseRpc;
  final String routerRpc;
  final String erRpc;
  final String erWs;

  /// ER validator pubkey passed to delegate_pet to pin a region.
  final String erValidator;
}

class KnownPrograms {
  static const hatchi = '5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s';
  static const delegation = 'DELeGGvXpWV2fqJUhqcF5ZSYMS4JTLjteaAMARRSaeSh';
  static const magicProgram = 'Magic11111111111111111111111111111111111111';
  static const magicContext = 'MagicContext1111111111111111111111111111111';
  static const systemProgram = '11111111111111111111111111111111';
  static const vrfProgram = 'Vrf1RNUjXmQGjmQrQLvJHs9SNkvDJEsRVFPkfSQUwGz';
  static const slotHashesSysvar = 'SysvarS1otHashes111111111111111111111111111';

  /// VRF oracle queues (devnet/mainnet share addresses).
  static const baseOracleQueue = 'Cuj97ggrhhidhbu39TijNVqE74xvKJ69gDervRUXAxGh';
  static const ephemeralOracleQueue =
      '5hBR571xnXppuCPveTrctfTU7tJLSN94nq7kv7FRK5Tc';
}
