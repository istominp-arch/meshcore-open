import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import '../../models/channel.dart';
import '../../services/image_chunk_transport.dart' show respCodeChannelDataRecv;
import '../chess/chess_link.dart';
import 'battleship_packets.dart';
import 'mesh_game_transport.dart';

const int _battleshipTextPacket = 1;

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
  StreamSubscription<ChessIncoming>? _linkSub;

  BattleshipTransport({
    required this.connector,
    required this.channelId,
    this.link,
  });

  void _bindFrames() {
    _framesSub ??= connector.receivedFrames.listen(_onFrame);
    _linkSub ??= link?.incoming.listen(_onLinkFrame);
  }

  void _onFrame(Uint8List frame) {
    if (frame.isEmpty) return;
    if (frame[0] == respCodeChannelDataRecv) return;
    final decoded = utf8.decode(frame, allowMalformed: true);
    final idxColon = decoded.indexOf('MB:');
    final idxPipe = decoded.indexOf('MB|');
    final idx = (idxColon >= 0 && (idxPipe < 0 || idxColon < idxPipe))
        ? idxColon
        : idxPipe;
    if (idx < 0) return;

    _deliver(decoded.substring(idx).trim());
  }

  void _onLinkFrame(ChessIncoming incoming) {
    if (incoming.channelId != channelId) return;
    final envelope = BattleshipWire.decode(incoming.payload);
    if (envelope == null || envelope.kind != _battleshipTextPacket) return;
    _deliver(utf8.decode(envelope.body, allowMalformed: true).trim());
  }

  void _deliver(String text) {
    if (!text.startsWith('MB:') && !text.startsWith('MB|')) return;
    final payload = Uint8List.fromList(utf8.encode(text));
    final senderId = 'chan:$channelId';

    if (!_directMessages.isClosed) {
      _directMessages.add(IncomingMeshDm(senderId: senderId, text: text));
    }
    pushIncoming(channelId: channelId, payload: payload);
  }

  factory BattleshipTransport.fromChannel({
    required MeshCoreConnector connector,
    required Channel channel,
    ChessLink? link,
  }) {
    final transport = BattleshipTransport(
      connector: connector,
      channelId: channel.storageId ?? 'slot:${channel.index}',
      link: link,
    );
    transport._bindFrames();
    return transport;
  }

  Stream<IncomingBattleshipFrame> get incoming => _incoming.stream;

  Future<bool> sendRaw(Uint8List payload, {String? targetChannelId}) async {
    final target = targetChannelId ?? channelId;
    if (target.isEmpty) return false;

    final activeLink = link;
    if (activeLink != null) {
      return activeLink.send(target, payload);
    }

    final slot = connector.channels
        .where((c) => (c.storageId ?? 'slot:${c.index}') == target)
        .map((c) => c.index)
        .firstOrNull;
    if (slot == null) return false;

    final text = utf8.decode(payload, allowMalformed: true);
    final channel = connector.channels
        .where((c) => c.index == slot)
        .firstOrNull;
    if (channel == null) return false;

    await connector.sendChannelMessage(channel, text);
    return true;
  }

  void pushIncoming({required String channelId, required Uint8List payload}) {
    if (_incoming.isClosed) return;
    _incoming.add(
      IncomingBattleshipFrame(channelId: channelId, payload: payload),
    );
  }

  @override
  String get localPeerId {
    final publicKey = connector.selfPublicKeyHex;
    if (publicKey.isNotEmpty) return publicKey;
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
    final activeLink = link;
    if (activeLink != null && activeLink.canSend) {
      final payload = BattleshipWire.encode(
        _battleshipTextPacket,
        Uint8List.fromList(utf8.encode(text)),
      );
      if (await activeLink.send(channelId, payload)) return;
    }

    final channel = connector.channels
        .where((c) => (c.storageId ?? 'slot:${c.index}') == channelId)
        .firstOrNull;
    if (channel == null) {
      throw StateError('Battleship channel is unavailable: $channelId');
    }
    await connector.sendChannelMessage(channel, text);
  }

  @override
  Stream<IncomingMeshDm> get incomingDirectMessages {
    _bindFrames();
    return _directMessages.stream;
  }

  void dispose() {
    _framesSub?.cancel();
    _framesSub = null;
    _linkSub?.cancel();
    _linkSub = null;
    _incoming.close();
    _directMessages.close();
  }
}
