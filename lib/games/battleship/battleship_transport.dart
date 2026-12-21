import 'dart:async';
import 'dart:typed_data';
import '../../connector/meshcore_connector.dart';
import '../../models/channel.dart';
import '../chess/chess_link.dart';
import 'battleship_packets.dart';
import 'mesh_game_transport.dart';
import '../game_packet.dart';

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

  BattleshipTransport({
    required this.connector,
    required this.channelId,
    this.link,
  });

  factory BattleshipTransport.fromChannel({
    required MeshCoreConnector connector,
    required Channel channel,
    ChessLink? link,
  }) {
    return BattleshipTransport(
      connector: connector,
      channelId: channel.storageId?.toString() ?? '',
      link: link,
    );
  }

  Stream<IncomingBattleshipFrame> get incoming => _incoming.stream;

  Future<bool> sendFramed(int kind, Uint8List body, {String? targetChannelId}) {
    return sendRaw(BattleshipWire.encode(kind, body), targetChannelId: targetChannelId);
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
    _incoming.add(IncomingBattleshipFrame(channelId: channelId, payload: payload));
  }

  @override
  String get localPeerId => '';

  @override
  Future<void> sendDirectMessage({
    required String peerId,
    required String text,
  }) async {}

  @override
  Stream<IncomingMeshDm> get incomingDirectMessages => _directMessages.stream;

  void dispose() {
    _incoming.close();
 _directMessages.close();   
  }
}

