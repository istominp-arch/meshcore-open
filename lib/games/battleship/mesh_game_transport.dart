/// Абстракция транспорта — подвязывается к вашему MeshCore Provider/Service
abstract class MeshGameTransport {
  String get localPeerId;
  Future<void> sendDirectMessage({
    required String peerId,
    required String text,
  });
  Stream<IncomingMeshDm> get incomingDirectMessages;
}

class IncomingMeshDm {
  final String senderId;
  final String text;
  IncomingMeshDm({required this.senderId, required this.text});
}
