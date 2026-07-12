/// Build-time configuration. Pass the real RPC at run/build time so the key
/// never lands in source control:
///   flutter run --dart-define=RPC_URL=$RPC_URL
class AppConfig {
  static const rpcUrl = String.fromEnvironment(
    'RPC_URL',
    defaultValue: 'https://api.devnet.solana.com',
  );
  static const erRpc = String.fromEnvironment(
    'ER_RPC',
    defaultValue: 'https://devnet-as.magicblock.app',
  );
  static const erValidator = String.fromEnvironment(
    'ER_VALIDATOR',
    defaultValue: 'MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57',
  );
  static const routerRpc = 'https://devnet-router.magicblock.app';

  /// Session keys are valid for this long before the wallet re-authorizes.
  static const sessionDuration = Duration(hours: 24);
}
