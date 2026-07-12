import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Anchor global instruction discriminator: sha256("global:<name>")[0..8].
Uint8List anchorDiscriminator(String ixName) {
  final digest = sha256.convert(utf8.encode('global:$ixName'));
  return Uint8List.fromList(digest.bytes.sublist(0, 8));
}

/// Little-endian i64 reader for Borsh-encoded account data.
int readI64(Uint8List data, int offset) =>
    ByteData.sublistView(data, offset, offset + 8).getInt64(0, Endian.little);
