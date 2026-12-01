part of 'authmeta.dart';

// =============================================================================
// ESPACE RESTAURANT (comptes « restaurant », rattachés par code d'invitation)
//   - commandes reçues en temps réel (alerte), à accepter ou refuser
//   - « En préparation » -> « Prête » (le livreur et le client sont prévenus)
//   - position exacte du restaurant (pour des prix de livraison justes)
//   - chiffres du jour
// =============================================================================

class RestaurantApi {
  static Future<Map<String, dynamic>> _get(String path) async =>
      ApiService._asMap(await ApiService._request('GET', path, auth: true), path);

  static Future<Map<String, dynamic>> _post(String path, [Map<String, dynamic>? body]) async =>
      ApiService._asMap(await ApiService._request('POST', path, body: body, auth: true), path);

  static Future<Map<String, dynamic>> moi() => _get('/restaurant/moi');
  static Future<Map<String, dynamic>> commandes() => _get('/restaurant/commandes');
  static Future<Map<String, dynamic>> action(int id, String action, [Map<String, dynamic>? body]) =>
      _post('/restaurant/commandes/$id/$action', body);
  static Future<Map<String, dynamic>> position(double lat, double lng) =>
      _post('/restaurant/position', {'latitude': lat, 'longitude': lng});
}

class EspaceRestaurantPage extends StatefulWidget {
  const EspaceRestaurantPage({super.key});

  @override
  State<EspaceRestaurantPage> createState() => _EspaceRestaurantPageState();
}

class _EspaceRestaurantPageState extends State<EspaceRestaurantPage> {
  Map<String, dynamic>? _resto;
  Map<String, dynamic>? _data;
  Object? _erreur;
  bool _chargement = true;
  final Set<int> _actionsEnCours = {};

  StreamSubscription? _direct;
  Timer? _secours;

  @override
  void initState() {
    super.initState();
    TempsReel.instance.demarrer();
    _direct = TempsReel.instance.messages.listen(_evenement);
    _secours = Timer.periodic(const Duration(seconds: 30), (_) => _charger());
    _charger();
  }

  @override
  void dispose() {
    _direct?.cancel();
    _secours?.cancel();
    TempsReel.instance.arreter();
    super.dispose();
  }

  void _evenement(Map<String, dynamic> m) {
    if (!mounted) return;
    if (m['type'] == 'connecte') {
      _charger();
    } else if (m['type'] == 'commande_restaurant') {
      if (m['nouvelle'] == true) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.alert);
        _snack(context, '🔔 Nouvelle commande n° ${m['commande_id']} !');
      }
      _charger();
    }
  }

  Future<void> _charger() async {
    try {
      final resto = await RestaurantApi.moi();
      final data = await RestaurantApi.commandes();
      if (!mounted) return;
      setState(() {
        _resto = resto;
        _data = data;
        _erreur = null;
        _chargement = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _erreur = e;
          _chargement = false;
        });
      }
    }
  }

  Future<void> _action(int id, String action, String message, [Map<String, dynamic>? body]) async {
    setState(() => _actionsEnCours.add(id));
    try {
      await RestaurantApi.action(id, action, body);
      if (mounted) _snack(context, message);
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      _actionsEnCours.remove(id);
      await _charger();
    }
  }

  Future<void> _refuser(int id) async {
    final motif = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Refuser la commande n° $id ?'),
        content: TextField(
          controller: motif,
          decoration: const InputDecoration(hintText: 'Motif (ex : produit en rupture)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFD93025)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Refuser'),
          ),
        ],
      ),
    );
    final texte = motif.text.trim();
    motif.dispose();
    if (ok == true) {
      await _action(id, 'refuser', 'Commande refusée. Le client est prévenu.', {
        if (texte.isNotEmpty) 'motif': texte,
      });
    }
  }

  Future<void> _definirPosition() async {
    final a = await Navigator.push<AdresseChoisie>(
      context,
      MaterialPageRoute(builder: (_) => const AdressePage(titre: 'Adresse du restaurant')),
    );
    if (a == null) return;
    try {
      await RestaurantApi.position(a.latitude, a.longitude);
      if (mounted) _snack(context, 'Position du restaurant enregistrée.');
      await _charger();
    } catch (e) {
      if (mounted) _snack(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: Text(_resto?['nom']?.toString() ?? 'Espace restaurant'),
        actions: [
          const _BadgeDirect(),
          if (!Navigator.canPop(context)) boutonDeconnexion(context),
        ],
      ),
      body: _chargement
          ? const Center(child: CircularProgressIndicator())
          : _erreur != null
              ? _ErrorView(error: _erreur!, onRetry: _charger)
              : RefreshIndicator(onRefresh: _charger, child: _contenu()),
    );
  }

  Widget _contenu() {
    final r = _resto!;
    final enCours = (_data?['en_cours'] as List? ?? []).cast<Map<String, dynamic>>();
    final nouvelles = enCours.where((c) => c['statut_restaurant'] == 'nouvelle').toList();
    final preparation = enCours.where((c) => c['statut_restaurant'] == 'en_preparation').toList();
    final pretes = enCours.where((c) => c['statut_restaurant'] == 'prete').toList();
    final terminees = _data?['terminees'] as List? ?? [];
    final jour = r['aujourd_hui'] as Map? ?? {};

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // ----- Chiffres du jour -----
        Row(
          children: [
            Expanded(child: _chiffre('Commandes aujourd’hui', '${jour['commandes'] ?? 0}', Icons.receipt_long)),
            const SizedBox(width: 12),
            Expanded(child: _chiffre('Chiffre du jour', formatPrice(jour['chiffre_affaires'] ?? 0), Icons.emoji_events)),
          ],
        ),

        // ----- Position -----
        if (r['position_exacte'] != true)
          _carte(
            child: Row(
              children: [
                const Icon(Icons.place, color: Colors.orange),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Position approximative : les prix de livraison peuvent être faux. '
                    'Indiquez l’adresse exacte du restaurant.',
                  ),
                ),
                TextButton(onPressed: _definirPosition, child: const Text('Définir')),
              ],
            ),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _definirPosition,
              icon: const Icon(Icons.place),
              label: const Text('Modifier l’adresse du restaurant'),
            ),
          ),

        // ----- Commandes -----
        _Titre('Nouvelles commandes (${nouvelles.length})'),
        if (nouvelles.isEmpty)
          _carte(
            child: const Row(
              children: [
                Icon(Icons.hourglass_empty, color: metaMuted),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Aucune nouvelle commande. Elles arrivent ici en direct, avec une alerte.',
                      style: TextStyle(color: metaMuted)),
                ),
              ],
            ),
          ),
        for (final c in nouvelles) _carteCommande(c),
        if (preparation.isNotEmpty) ...[
          _Titre('En préparation (${preparation.length})'),
          for (final c in preparation) _carteCommande(c),
        ],
        if (pretes.isNotEmpty) ...[
          _Titre('Prêtes, en attente du livreur (${pretes.length})'),
          for (final c in pretes) _carteCommande(c),
        ],
        if (terminees.isNotEmpty) ...[
          const _Titre('Dernières commandes'),
          for (final c in terminees)
            ListTile(
              dense: true,
              leading: Icon(
                c['statut'] == 'livree' ? Icons.check_circle : Icons.cancel_outlined,
                color: c['statut'] == 'livree' ? metaGreen : const Color(0xFFD93025),
              ),
              title: Text('n° ${c['id']} · ${c['client']}'),
              subtitle: Text(_libelleStatut[c['statut']] ?? ''),
              trailing: Text(formatPrice(c['sous_total'])),
            ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _chiffre(String libelle, String valeur, IconData icone) => _carte(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icone, color: metaBlue),
            const SizedBox(height: 6),
            Text(valeur, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            Text(libelle, style: const TextStyle(color: metaMuted, fontSize: 12)),
          ],
        ),
      );

  /// État du livreur, vu du restaurant.
  String _etatLivreur(Map<String, dynamic> c) {
    final l = c['livreur'] as Map?;
    return switch (c['statut']) {
      'en_attente' => '🔎 Recherche d’un livreur…',
      'acceptee' => '🛵 ${l?['prenom'] ?? 'Le livreur'} arrive au restaurant',
      'recuperee' => '✅ Récupérée par ${l?['prenom'] ?? 'le livreur'}',
      _ => '',
    };
  }

  Widget _carteCommande(Map<String, dynamic> c) {
    final id = (c['id'] as num).toInt();
    final etat = c['statut_restaurant'];
    final occupe = _actionsEnCours.contains(id);
    final lignes = c['lignes'] as List? ?? [];

    return _carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('n° $id · ${c['client']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
              Text(formatPrice(c['sous_total']),
                  style: const TextStyle(color: metaGreen, fontWeight: FontWeight.w800, fontSize: 16)),
            ],
          ),
          const SizedBox(height: 6),
          for (final l in lignes)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('${l['quantite']} × ${l['nom']}',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
            ),
          const SizedBox(height: 6),
          Text(_etatLivreur(c), style: const TextStyle(color: metaMuted)),
          if (c['mode_paiement'] == 'carte')
            const Text('Payée par carte', style: TextStyle(color: metaMuted, fontSize: 12)),
          const SizedBox(height: 10),
          if (etat == 'nouvelle')
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: occupe ? null : () => _refuser(id),
                    child: const Text('Refuser', style: TextStyle(color: Color(0xFFD93025))),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: _GradientButton(
                    label: 'Accepter et préparer',
                    icon: Icons.restaurant,
                    loading: occupe,
                    colors: const [metaGreen, Color(0xFF2E8B1E)],
                    onPressed: () => _action(id, 'preparer', 'Commande en préparation.'),
                  ),
                ),
              ],
            )
          else if (etat == 'en_preparation')
            _GradientButton(
              label: 'Commande prête',
              icon: Icons.done_all,
              loading: occupe,
              colors: const [metaGreen, Color(0xFF2E8B1E)],
              onPressed: () => _action(id, 'prete', 'Le livreur est prévenu que c’est prêt.'),
            )
          else if (etat == 'prete')
            const Row(
              children: [
                Icon(Icons.check_circle, color: metaGreen, size: 18),
                SizedBox(width: 6),
                Text('Prête', style: TextStyle(color: metaGreen, fontWeight: FontWeight.w600)),
              ],
            ),
        ],
      ),
    );
  }
}
