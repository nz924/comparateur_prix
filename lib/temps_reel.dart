part of 'authmeta.dart';

// =============================================================================
// TEMPS RÉEL : connexion WebSocket permanente avec le serveur (/ws)
//   - authentification par le 1er message (jeton JWT)
//   - reconnexion automatique (1 s, 2 s, 4 s ... 30 s max)
//   - les écrans s'abonnent à TempsReel.instance.messages
// =============================================================================

class TempsReel {
  TempsReel._();
  static final TempsReel instance = TempsReel._();

  final _controleur = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get messages => _controleur.stream;

  /// true quand la connexion est ouverte ET authentifiée.
  final ValueNotifier<bool> connecte = ValueNotifier(false);

  WebSocketChannel? _canal;
  StreamSubscription? _abonnement;
  Timer? _reconnexion;
  int _essais = 0;
  int _utilisateurs = 0; // nombre d'écrans qui ont besoin du temps réel

  /// À appeler dans initState() des écrans temps réel.
  void demarrer() {
    _utilisateurs++;
    if (_utilisateurs == 1) _connecter();
  }

  /// À appeler dans dispose() : la connexion se ferme quand plus personne n'en a besoin.
  void arreter() {
    _utilisateurs = max(0, _utilisateurs - 1);
    if (_utilisateurs == 0) _fermer();
  }

  /// Envoie un message ; renvoie false si la connexion n'est pas prête.
  bool envoyer(Map<String, dynamic> message) {
    if (!connecte.value || _canal == null) return false;
    _canal!.sink.add(jsonEncode(message));
    return true;
  }

  Future<void> _connecter() async {
    _reconnexion?.cancel();
    final token = await Session.token();
    if (_utilisateurs == 0) return;
    if (token == null || token.isEmpty) return; // pas connecté : rien à faire

    final uri = Uri.parse('${apiBaseUrl.replaceFirst(RegExp(r'^http'), 'ws')}/ws');
    try {
      final canal = WebSocketChannel.connect(uri);
      await canal.ready.timeout(const Duration(seconds: 10));
      if (_utilisateurs == 0) {
        canal.sink.close();
        return;
      }
      _canal = canal;
      _abonnement = canal.stream.listen(
        _recevoir,
        onDone: _perdue,
        onError: (_) => _perdue(),
        cancelOnError: true,
      );
      canal.sink.add(jsonEncode({'type': 'auth', 'token': token}));
    } catch (_) {
      _perdue();
    }
  }

  void _recevoir(dynamic data) {
    if (data is! String) return;
    try {
      final msg = jsonDecode(data);
      if (msg is! Map<String, dynamic>) return;
      if (msg['type'] == 'connecte') {
        _essais = 0;
        connecte.value = true;
      }
      _controleur.add(msg);
    } catch (_) {}
  }

  void _perdue() {
    connecte.value = false;
    _abonnement?.cancel();
    _abonnement = null;
    _canal = null;
    if (_utilisateurs == 0) return;
    final delai = Duration(seconds: min(30, 1 << min(_essais++, 5)));
    _reconnexion?.cancel();
    _reconnexion = Timer(delai, _connecter);
  }

  void _fermer() {
    _reconnexion?.cancel();
    _abonnement?.cancel();
    _abonnement = null;
    _canal?.sink.close();
    _canal = null;
    _essais = 0;
    connecte.value = false;
  }
}

/// Petit badge « En direct » / « Reconnexion… ».
class _BadgeDirect extends StatelessWidget {
  const _BadgeDirect();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: TempsReel.instance.connecte,
      builder: (context, ok, _) => Container(
        margin: const EdgeInsets.only(right: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.radio_button_checked, size: 9, color: ok ? const Color(0xFF7CFC6A) : Colors.orangeAccent),
            const SizedBox(width: 6),
            Text(ok ? 'En direct' : 'Reconnexion…',
                style: const TextStyle(color: Colors.white, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}
