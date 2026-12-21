import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import '../../connector/meshcore_protocol.dart';
import '../../models/channel.dart';
import '../chess/chess_link.dart';
import '../game_packet.dart';
import 'battleship_packets.dart';
import 'mesh_game_transport.dart';

class IncomingBattleshipFrame {
  final String channelId;
  final Uint8List payload;

  const IncomingBattleshipFrame({
    required this.channelId,
    required this.payload,
  });
}

class BattleshipTransport implements MeshGameTransport {
  final MeshCoreConnector connector;
  final String channelId;
  final ChessLink? link;

  final StreamController<IncomingBattleshipFrame> _incoming =
      StreamController<IncomingBattleshipFrame>.broadcast();
  final StreamController<IncomingMeshDm> _directMessages =
      StreamController<IncomingMeshDm>.broadcast();
  StreamSubscription<Uint8List>? _framesSub;

  BattleshipTransport({
    required this.connector,
    required this.channelId,
    this.link,
  });

  void _bindFrames() {
    _framesSub ??= connector.receivedFrames.listen(_onFrame);
  }

  void _onFrame(Uint8List frame) {
    if (frame.isEmpty || frame[0] != respCodeChannelDataRecv) return;
    final parsed = parseChannelDataFrame(frame);
    if (parsed == null || parsed.dataType != meshcoreOpenDataType) return;
    if (!connector.channelMapConfirmed) return;

    final frameChannelId = connector.channelIdForSlot(parsed.channelIndex);
    if (frameChannelId == null || frameChannelId != channelId) return;

    final text = utf8.decode(parsed.payload, allowMalformed: true).trim();
    if (!text.startsWith('MB|')) return;

    final senderId = 'chan:${parsed.channelIndex}';
    if (!_directMessages.isClosed) {
      _directMessages.add(IncomingMeshDm(senderId: senderId, text: text));
    }
    pushIncoming(channelId: frameChannelId, payload: parsed.payload);
  }

  factory BattleshipTransport.fromChannel({
    required MeshCoreConnector connector,
    required Channel channel,
    ChessLink? link,
  }) {
    final transport = BattleshipTransport(
      connector: connector,
      channelId: channel.storageId ?? '',
      link: link,
    );
    transport._bindFrames();
    return transport;
  }

  Stream<IncomingBattleshipFrame> get incoming => _incoming.stream;

  Future<bool> sendFramed(
    int kind,
    Uint8List body, {
    String? targetChannelId,
  }) {
    return sendRaw(
      BattleshipWire.encode(kind, body),
      targetChannelId: targetChannelId,
    );
  }

  Future<bool> sendRaw(Uint8List payload, {String? targetChannelId}) async {
    final target = targetChannelId ?? channelId;
    if (target.isEmpty) return false;

    final activeLink = link;
    if (activeLink != null) {
      return activeLink.send(target, payload);
    }

    final slot = connector.channels
        .where((c) => c.storageId == target)
        .map((c) => c.index)
        .firstOrNull;
    if (slot == null) return false;

    return connector.sendChannelData(
      channelIndex: slot,
      dataType: meshcoreOpenDataType,
      payload: payload,
    );
  }

  void pushIncoming({required String channelId, required Uint8List payload}) {
    if (!BattleshipWire.isBattleshipPayload(payload)) return;
    if (_incoming.isClosed) return;
    _incoming.add(
      IncomingBattleshipFrame(channelId: channelId, payload: payload),
    );
  }

  @override
  String get localPeerId {
    final name = connector.selfName?.trim();
    if (name != null && name.isNotEmpty) return name;
    return connector.storageKeyHex;
  }

  @override
  Future<void> sendDirectMessage({
    required String peerId,
    required String text,
  }) async {
    _bindFrames();
    final payload = Uint8List.fromList(utf8.encode(text));
    await sendRaw(payload, targetChannelId: channelId);
  }

  @override
  Stream<IncomingMeshDm> get incomingDirectMessages {
    _bindFrames();
    return _directMessages.stream;
  }

  @override
  void dispose() {
    _framesSub?.cancel();
    _framesSub = null;
    _incoming.close();
    _directMessages.close();
  }
}

