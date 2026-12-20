import 'dart:typed_data';

class BattleshipWire {
  static const List<int> magic = <int>[0x4D, 0x42, 0x53, 0x31]; // MBS1
  static const int version = 1;
  static const int headerLength = 6;

  static bool isBattleshipPayload(Uint8List payload) {
    if (payload.length < headerLength) return false;
    return payload[0] == magic[0] &&
        payload[1] == magic[1] &&
        payload[2] == magic[2] &&
        payload[3] == magic[3] &&
        payload[4] == version;
  }

  static Uint8List encode(int kind, Uint8List body) {
    final out = Uint8List(headerLength + body.length);
    out[0] = magic[0];
    out[1] = magic[1];
    out[2] = magic[2];
    out[3] = magic[3];
    out[4] = version;
    out[5] = kind & 0xFF;
    out.setRange(headerLength, out.length, body);
    return out;
  }

  static ({int kind, Uint8List body})? decode(Uint8List payload) {
    if (!isBattleshipPayload(payload)) return null;
    return (
      kind: payload[5],
      body: Uint8List.sublistView(payload, headerLength),
    );
  }
}

