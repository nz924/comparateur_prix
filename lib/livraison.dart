part of 'authmeta.dart';

// =============================================================================
// LIVRAISON
//   - Client  : panier + adresse -> devis (prix livraison) -> commande -> suivi
//   - Livreur : activation, disponibilité, position GPS, commandes proposées
//               (les livreurs les plus proches), acceptation, livraison
// Les algorithmes (prix, livreurs les plus proches) tournent sur le serveur :
// voir api/livraison_algo.js.
// =============================================================================

// -----------------------------------------------------------------------------
// API
// -----------------------------------------------------------------------------

class LivraisonApi {
  static Future<Map<String, dynamic>> _post(String path, [Map<String, dynamic>? body]) async =>
      ApiService._asMap(
        await ApiService._request('POST', path, body: body, auth: true),
        path,
      );

  static Future<Map<String, dynamic>> _get(String path) async =>
      ApiService._asMap(await ApiService._request('GET', path, auth: true), path);

  static Map<String, dynamic> _commandeBody({
    required int restaurantId,
    required Map<int, int> panier,
    required String adresse,
    double? latitude,
    double? longitude,
  }) =>
      {
        'restaurant_id': restaurantId,
        'adresse': adresse,
        'latitude': ?latitude,
        'longitude': ?longitude,
        'lignes': [
          for (final e in panier.entries)
            if (e.value > 0) {'produit_id': e.key, 'quantite': e.value},
        ],
      };

  // --- Client ---
  static Future<Map<String, dynamic>> devis({
    required int restaurantId,
    required Map<int, int> panier,
    required String adresse,
    double? latitude,
    double? longitude,
  }) =>
      _post('/livraison/devis', _commandeBody(
        restaurantId: restaurantId, panier: panier, adresse: adresse,
        latitude: latitude, longitude: longitude,
      ));

  static Future<Map<String, dynamic>> commander({
    required int restaurantId,
    required Map<int, int> panier,
    required String adresse,
    double? latitude,
    double? longitude,
  }) =>
      _post('/commandes', _commandeBody(
        restaurantId: restaurantId, panier: panier, adresse: adresse,
        latitude: latitude, longitude: longitude,
      ));

  static Future<List<dynamic>> mesCommandes() async => ApiService._asList(
        await ApiService._request('GET', '/commandes/mes', auth: true),
        'commandes',
      );

  static Future<Map<String, dynamic>> commande(int id) => _get('/commandes/$id');
  static Future<Map<String, dynamic>> annuler(int id) => _post('/commandes/$id/annuler');

  // --- Livreur ---
  /// null si l'espace livreur n'est pas encore activé.
  static Future<Map<String, dynamic>?> moi() async {
    try {
      return await _get('/livreur/moi');
    } on ApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  static Future<Map<String, dynamic>> activer(String telephone, String vehicule) =>
      _post('/livreur/activer', {'telephone': telephone, 'vehicule': vehicule});

  static Future<Map<String, dynamic>> position({double? latitude, double? longitude, String? adresse}) =>
      _post('/livreur/position', {
        'latitude': ?latitude,
        'longitude': ?longitude,
        'adresse': ?adresse,
      });

  static Future<Map<String, dynamic>> statut(String statut) =>
      _post('/livreur/statut', {'statut': statut});

  static Future<Map<String, dynamic>> commandesLivreur() => _get('/livreur/commandes');

  static Future<Map<String, dynamic>> action(int id, String action) =>
      _post('/livreur/commandes/$id/$action');
}

// -----------------------------------------------------------------------------
// UTILITAIRES
// -----------------------------------------------------------------------------

/// Position GPS actuelle, ou exception avec un message clair.
Future<Position> positionActuelle() async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    throw const ApiException('Activez la localisation (GPS) de votre téléphone.');
  }
  var perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied) {
    perm = await Geolocator.requestPermission();
  }
  if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
    throw const ApiException('Autorisez l’accès à la position pour utiliser cette fonction.');
  }
  return Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: Duration(seconds: 20),
    ),
  );
}

Future<void> ouvrirItineraire(BuildContext context, num? lat, num? lng) async {
  if (lat == null || lng == null) return;
  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng');
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Impossible d’ouvrir la carte.')),
    );
  }
}

void _snack(BuildContext context, Object message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_errorText(message))));
}

const _libelleStatut = {
  'en_attente': 'Recherche d’un livreur',
  'acceptee': 'Livreur en route vers le restaurant',
  'recuperee': 'Commande en route vers vous',
  'livree': 'Livrée',
  'annulee': 'Annulée',
};

const _libelleRestaurant = {
  'nouvelle': 'En attente de confirmation du restaurant',
  'en_preparation': 'Le restaurant prépare la commande',
  'prete': 'Commande prête au restaurant',
  'refusee': 'Refusée par le restaurant',
};

const _iconeVehicule = {
  'velo': Icons.pedal_bike,
  'moto': Icons.two_wheeler,
  'voiture': Icons.directions_car,
};

Color _couleurStatut(String? s) => switch (s) {
      'livree' => metaGreen,
      'annulee' => const Color(0xFFD93025),
      'en_attente' => Colors.orange,
      _ => metaBlue,
    };

Widget _carte({required Widget child, EdgeInsets? margin}) => Container(
      margin: margin ?? const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );

Widget _ligneMontant(String libelle, dynamic montant, {bool gras = false, Color? couleur}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(libelle,
                style: TextStyle(fontWeight: gras ? FontWeight.bold : null, color: gras ? null : metaMuted)),
          ),
          Text(
            formatPrice(montant),
            style: TextStyle(fontWeight: gras ? FontWeight.w800 : FontWeight.w600, color: couleur),
          ),
        ],
      ),
    );

// -----------------------------------------------------------------------------
// CLIENT : PASSER UNE COMMANDE (récapitulatif = uniquement les produits choisis)
// -----------------------------------------------------------------------------

class CommandePage extends StatefulWidget {
  final int restaurantId;
  final String restaurantName;
  final List<dynamic> produits;

  /// Panier déjà rempli (page produit). Modifié sur place pour rester synchronisé.
  final Map<int, int>? panier;

  const CommandePage({
    super.key,
    required this.restaurantId,
    required this.restaurantName,
    required this.produits,
    this.panier,
  });

  @override
  State<CommandePage> createState() => _CommandePageState();
}

class _CommandePageState extends State<CommandePage> {
  late final Map<int, int> _panier = widget.panier ?? {};
  AdresseChoisie? _adresseChoisie;
  final _complement = TextEditingController(); // bâtiment, étage, code...
  bool _chargement = false;
  Map<String, dynamic>? _devis;
  String? _erreur;

  int get _nbArticles => _panier.values.fold(0, (s, q) => s + q);

  /// Produits présents dans le panier, dans l'ordre du menu.
  List<Map<String, dynamic>> get _produitsChoisis => widget.produits
      .cast<Map<String, dynamic>>()
      .where((p) => (_panier[(p['id'] as num).toInt()] ?? 0) > 0)
      .toList();

  double get _sousTotalLocal {
    var s = 0.0;
    for (final p in _produitsChoisis) {
      final prix = num.tryParse(p['prix'].toString()) ?? 0;
      s += prix * (_panier[(p['id'] as num).toInt()] ?? 0);
    }
    return s;
  }

  @override
  void dispose() {
    _complement.dispose();
    super.dispose();
  }

  /// Adresse envoyée : adresse choisie + complément éventuel.
  String get _adresseComplete {
    final c = _complement.text.trim();
    final a = _adresseChoisie?.adresse ?? '';
    return c.isEmpty ? a : '$a — $c';
  }

  void _changerQuantite(int id, int delta) {
    setState(() {
      final q = ((_panier[id] ?? 0) + delta).clamp(0, 20);
      if (q == 0) {
        _panier.remove(id);
      } else {
        _panier[id] = q;
      }
      _devis = null; // le panier a changé : le devis n'est plus valable
    });
  }

  Future<void> _choisirAdresse() async {
    final a = await Navigator.push<AdresseChoisie>(
      context,
      MaterialPageRoute(builder: (_) => const AdressePage()),
    );
    if (a == null || !mounted) return;
    setState(() {
      _adresseChoisie = a;
      _devis = null;
      _erreur = null;
    });
    _calculerDevis(); // prix de livraison calculé aussitôt
  }

  bool _valider() {
    if (_nbArticles == 0) {
      setState(() => _erreur = 'Votre panier est vide.');
      return false;
    }
    if (_adresseChoisie == null) {
      setState(() => _erreur = 'Choisissez votre adresse de livraison.');
      return false;
    }
    return true;
  }

  Future<void> _calculerDevis() async {
    if (!_valider()) return;
    setState(() {
      _chargement = true;
      _erreur = null;
    });
    try {
      final d = await LivraisonApi.devis(
        restaurantId: widget.restaurantId,
        panier: _panier,
        adresse: _adresseComplete,
        latitude: _adresseChoisie!.latitude,
        longitude: _adresseChoisie!.longitude,
      );
      if (!mounted) return;
      setState(() => _devis = d);
    } catch (e) {
      if (mounted) setState(() => _erreur = _errorText(e));
    } finally {
      if (mounted) setState(() => _chargement = false);
    }
  }

  Future<void> _commander() async {
    if (!_valider()) return;
    setState(() {
      _chargement = true;
      _erreur = null;
    });
    try {
      final c = await LivraisonApi.commander(
        restaurantId: widget.restaurantId,
        panier: _panier,
        adresse: _adresseComplete,
        latitude: _adresseChoisie!.latitude,
        longitude: _adresseChoisie!.longitude,
      );
      _panier.clear(); // commande passée : panier vidé
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => SuiviCommandePage(id: (c['id'] as num).toInt())),
      );
    } catch (e) {
      if (mounted) setState(() => _erreur = _errorText(e));
    } finally {
      if (mounted) setState(() => _chargement = false);
    }
  }

  Widget _ligneProduit(Map<String, dynamic> p) {
    final id = (p['id'] as num).toInt();
    final q = _panier[id] ?? 0;
    final image = p['image_url']?.toString() ?? '';
    final prix = num.tryParse(p['prix'].toString()) ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 52,
              height: 52,
              child: image.startsWith('http')
                  ? Image.network(image, fit: BoxFit.cover, errorBuilder: (_, _, _) => const _ImagePlaceholder())
                  : const _ImagePlaceholder(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(p['nom']?.toString() ?? '—',
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('${formatPrice(prix)} × $q = ${formatPrice(prix * q)}',
                    style: const TextStyle(color: metaGreen, fontSize: 13)),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => _changerQuantite(id, -1),
            icon: Icon(Icons.remove_circle_outline,
                color: q == 1 ? const Color(0xFFD93025) : null),
          ),
          Text('$q', style: const TextStyle(fontWeight: FontWeight.bold)),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: q < 20 ? () => _changerQuantite(id, 1) : null,
            icon: const Icon(Icons.add_circle, color: metaBlue),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final devis = _devis;
    final livrable = devis?['livrable'] == true;
    final choisis = _produitsChoisis;

    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: Text('Ma commande · ${widget.restaurantName}'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ----- Récapitulatif : uniquement les produits commandés -----
          _carte(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Récapitulatif', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                if (choisis.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text('Votre panier est vide. Choisissez un produit dans le menu.',
                        style: TextStyle(color: metaMuted)),
                  )
                else
                  for (final p in choisis) _ligneProduit(p),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Ajouter d’autres produits'),
                  ),
                ),
                if (choisis.isNotEmpty) ...[
                  const Divider(),
                  _ligneMontant('Sous-total ($_nbArticles article${_nbArticles > 1 ? 's' : ''})',
                      _sousTotalLocal, gras: true),
                ],
              ],
            ),
          ),

          // ----- Adresse (choisie sur une page dédiée) -----
          _carte(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Adresse de livraison',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  onTap: _choisirAdresse,
                  leading: CircleAvatar(
                    backgroundColor: _adresseChoisie == null ? const Color(0xFFFFF4CC) : const Color(0xFFEAF7E6),
                    child: Icon(_adresseChoisie == null ? Icons.home_outlined : Icons.place,
                        color: _adresseChoisie == null ? Colors.orange : metaGreen),
                  ),
                  title: Text(
                    _adresseChoisie?.libelle ?? 'Choisir une adresse',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(_adresseChoisie?.detail.isNotEmpty == true
                      ? _adresseChoisie!.detail
                      : 'Recherche avec propositions ou position GPS'),
                  trailing: Text(_adresseChoisie == null ? 'Choisir' : 'Modifier',
                      style: const TextStyle(color: metaBlue, fontWeight: FontWeight.w600)),
                ),
                if (_adresseChoisie != null) ...[
                  const SizedBox(height: 6),
                  _GlassField(
                    controller: _complement,
                    hint: 'Bâtiment, étage, code porte (facultatif)',
                    icon: Icons.home_outlined,
                  ),
                ],
              ],
            ),
          ),

          if (_erreur != null) ...[_ErrorBanner(_erreur!), const SizedBox(height: 12)],

          // ----- Devis -----
          if (devis != null)
            _carte(
              child: livrable
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.delivery_dining, color: metaBlue),
                            const SizedBox(width: 8),
                            Text('Livraison · ${devis['distance_km']} km',
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        for (final l in (devis['lignes'] as List? ?? []))
                          _ligneMontant(l['libelle'].toString(), l['montant']),
                        const Divider(),
                        _ligneMontant('Frais de livraison', devis['frais'], gras: true),
                        _ligneMontant('Sous-total', devis['sous_total']),
                        const Divider(),
                        _ligneMontant('Total à payer', devis['total'], gras: true, couleur: metaGreen),
                        const SizedBox(height: 10),
                        _LivreursProches(liste: devis['livreurs_proches'] as List? ?? []),
                        if (devis['restaurant']?['position_approximative'] == true)
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text(
                              'Position du restaurant approximative : le prix peut légèrement varier.',
                              style: TextStyle(color: metaMuted, fontSize: 12),
                            ),
                          ),
                      ],
                    )
                  : _ErrorBanner(devis['raison']?.toString() ?? 'Livraison impossible à cette adresse.'),
            ),

          const SizedBox(height: 4),
          if (devis == null || !livrable)
            _GradientButton(
              label: 'Calculer le prix de livraison',
              icon: Icons.calculate_outlined,
              loading: _chargement,
              onPressed: choisis.isEmpty ? null : _calculerDevis,
            )
          else
            _GradientButton(
              label: 'Commander · ${formatPrice(devis['total'])}',
              icon: Icons.check_circle_outline,
              loading: _chargement,
              colors: const [metaGreen, Color(0xFF2E8B1E)],
              onPressed: _commander,
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// Liste des livreurs les plus proches / sollicités.
class _LivreursProches extends StatelessWidget {
  final List liste;
  const _LivreursProches({required this.liste});

  @override
  Widget build(BuildContext context) {
    if (liste.isEmpty) {
      return const Row(
        children: [
          Icon(Icons.hourglass_empty, color: Colors.orange, size: 18),
          SizedBox(width: 6),
          Expanded(
            child: Text('Aucun livreur disponible à proximité pour le moment. '
                'Votre commande sera proposée dès qu’un livreur se connecte.'),
          ),
        ],
      );
    }
    final n = liste.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(n > 1 ? '$n livreurs les plus proches' : '1 livreur le plus proche',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        for (final l in liste)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(_iconeVehicule[l['vehicule']] ?? Icons.two_wheeler, color: metaBlue),
            title: Text(l['prenom']?.toString() ?? 'Livreur'),
            subtitle: Text('à ${l['distance_km']} km du restaurant'),
            trailing: Text('~${l['eta_total_min']} min',
                style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// CLIENT : SUIVI D'UNE COMMANDE (en direct)
// -----------------------------------------------------------------------------

class SuiviCommandePage extends StatefulWidget {
  final int id;
  const SuiviCommandePage({super.key, required this.id});

  @override
  State<SuiviCommandePage> createState() => _SuiviCommandePageState();
}

class _SuiviCommandePageState extends State<SuiviCommandePage> {
  Map<String, dynamic>? _c;
  Object? _erreur;
  Timer? _secours;
  StreamSubscription? _direct;

  /// Dernier événement « recherche » (livreurs sollicités en direct).
  Map<String, dynamic>? _recherche;

  /// Dernière position reçue du livreur.
  Map<String, dynamic>? _posLivreur;

  bool get _terminee => _c?['statut'] == 'livree' || _c?['statut'] == 'annulee';

  @override
  void initState() {
    super.initState();
    _charger();
    TempsReel.instance.demarrer();
    _direct = TempsReel.instance.messages.listen(_evenement);
    // Secours si le temps réel est coupé.
    _secours = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_terminee) _charger();
    });
  }

  @override
  void dispose() {
    _secours?.cancel();
    _direct?.cancel();
    TempsReel.instance.arreter();
    super.dispose();
  }

  void _evenement(Map<String, dynamic> m) {
    if (m['type'] == 'connecte') {
      _charger();
      return;
    }
    if ((m['commande_id'] as num?)?.toInt() != widget.id || !mounted) return;
    switch (m['type']) {
      case 'recherche':
        setState(() => _recherche = m);
      case 'livreur_position':
        setState(() => _posLivreur = m);
      case 'commande_maj':
        final texte = _libelleStatut[m['statut']];
        if (texte != null) _snack(context, texte);
        _charger();
    }
  }

  Future<void> _charger() async {
    try {
      final c = await LivraisonApi.commande(widget.id);
      if (!mounted) return;
      setState(() {
        _c = c;
        _erreur = null;
      });
    } catch (e) {
      if (mounted) setState(() => _erreur = e);
    }
  }

  Future<void> _annuler() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Annuler la commande ?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Non')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Oui, annuler')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await LivraisonApi.annuler(widget.id);
      await _charger();
    } catch (e) {
      if (mounted) _snack(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: Text('Commande n° ${widget.id}'),
        actions: [if (!_terminee) const _BadgeDirect()],
      ),
      body: c == null
          ? (_erreur != null
              ? _ErrorView(error: _erreur!, onRetry: _charger)
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(
              onRefresh: _charger,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _EtapesCommande(statut: c['statut']?.toString() ?? ''),
                  if (c['statut_restaurant'] != null && c['statut'] != 'livree')
                    _carte(
                      child: Row(
                        children: [
                          Icon(
                            c['statut_restaurant'] == 'prete' ? Icons.check_circle : Icons.restaurant,
                            color: c['statut_restaurant'] == 'refusee'
                                ? const Color(0xFFD93025)
                                : c['statut_restaurant'] == 'prete'
                                    ? metaGreen
                                    : metaBlue,
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_libelleRestaurant[c['statut_restaurant']] ?? '')),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (c['statut'] == 'en_attente') _carteRecherche(c),
                  if (c['livreur'] != null) _carteLivreur(c),
                  _carte(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c['restaurant']?.toString() ?? '',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 4),
                        Row(children: [
                          const Icon(Icons.place, size: 16, color: metaMuted),
                          const SizedBox(width: 4),
                          Expanded(child: Text(c['adresse_livraison']?.toString() ?? '')),
                        ]),
                        const Divider(),
                        for (final l in (c['lignes'] as List? ?? []))
                          _ligneMontant('${l['quantite']} × ${l['nom']}',
                              (num.tryParse(l['prix_unitaire'].toString()) ?? 0) * (l['quantite'] as num)),
                        const Divider(),
                        _ligneMontant('Livraison (${c['distance_km']} km)', c['frais_livraison']),
                        _ligneMontant('Total', c['total'], gras: true, couleur: metaGreen),
                      ],
                    ),
                  ),
                  if (c['statut'] == 'en_attente')
                    OutlinedButton.icon(
                      onPressed: _annuler,
                      icon: const Icon(Icons.cancel_outlined, color: Color(0xFFD93025)),
                      label: const Text('Annuler la commande', style: TextStyle(color: Color(0xFFD93025))),
                    ),
                ],
              ),
            ),
    );
  }

  /// En attente : livreurs à qui la commande est proposée en ce moment.
  Widget _carteRecherche(Map<String, dynamic> c) {
    final liste = (_recherche?['livreurs'] ?? c['livreurs_proches']) as List? ?? [];
    final enLigne = _recherche?['en_ligne'] ?? c['livreurs_en_ligne'];
    final vague = _recherche?['vague'] ?? (liste.isNotEmpty ? liste.first['vague'] : null);
    return _carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('Recherche d’un livreur…',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
              if (enLigne != null)
                Text('$enLigne en ligne', style: const TextStyle(color: metaMuted)),
            ],
          ),
          const SizedBox(height: 8),
          if (liste.isNotEmpty)
            Text(
              'Proposée en ce moment aux livreurs les plus proches'
              '${vague != null && vague > 1 ? ' (tentative $vague)' : ''} :',
              style: const TextStyle(color: metaMuted),
            ),
          _LivreursProches(liste: liste),
        ],
      ),
    );
  }

  Widget _carteLivreur(Map<String, dynamic> c) {
    final l = c['livreur'] as Map<String, dynamic>;
    final pos = _posLivreur;
    final lat = pos?['latitude'] ?? l['latitude'];
    final lng = pos?['longitude'] ?? l['longitude'];
    final enCours = c['statut'] == 'acceptee' || c['statut'] == 'recuperee';
    return _carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: const Color(0xFFE8F0FE),
                child: Icon(_iconeVehicule[l['vehicule']] ?? Icons.two_wheeler, color: metaBlue),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text('Votre livreur : ${l['prenom'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              if (lat != null && enCours)
                IconButton(
                  tooltip: 'Voir le livreur sur la carte',
                  onPressed: () => launchUrl(
                    Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng'),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.map_outlined, color: metaBlue),
                ),
              if (l['telephone'] != null)
                IconButton(
                  tooltip: 'Appeler',
                  onPressed: () => launchUrl(Uri.parse('tel:${l['telephone']}')),
                  icon: const Icon(Icons.phone, color: metaGreen),
                ),
            ],
          ),
          if (enCours && pos != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFEAF7E6), borderRadius: BorderRadius.circular(12)),
                child: Text(
                  pos['statut'] == 'acceptee'
                      ? '🛵 À ${pos['distance_km']} km du restaurant · ~${pos['eta_min']} min'
                      : '🛵 À ${pos['distance_km']} km de chez vous · arrivée dans ~${pos['eta_min']} min',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _EtapesCommande extends StatelessWidget {
  final String statut;
  const _EtapesCommande({required this.statut});

  static const _ordre = ['en_attente', 'acceptee', 'recuperee', 'livree'];

  @override
  Widget build(BuildContext context) {
    if (statut == 'annulee') {
      return _carte(child: _ErrorBanner(_libelleStatut['annulee']!));
    }
    final courant = _ordre.indexOf(statut);
    return _carte(
      child: Column(
        children: [
          for (var i = 0; i < _ordre.length; i++)
            Row(
              children: [
                Icon(
                  i < courant
                      ? Icons.check_circle
                      : i == courant
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                  color: i <= courant ? _couleurStatut(_ordre[i]) : const Color(0xFFCCD0D5),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      _libelleStatut[_ordre[i]]!,
                      style: TextStyle(
                        fontWeight: i == courant ? FontWeight.bold : null,
                        color: i <= courant ? null : metaMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// CLIENT : MES COMMANDES
// -----------------------------------------------------------------------------

class MesCommandesPage extends StatefulWidget {
  const MesCommandesPage({super.key});

  @override
  State<MesCommandesPage> createState() => _MesCommandesPageState();
}

class _MesCommandesPageState extends State<MesCommandesPage> {
  late Future<List<dynamic>> _future = LivraisonApi.mesCommandes();

  Future<void> _reload() {
    final f = LivraisonApi.mesCommandes();
    setState(() => _future = f);
    return f.then((_) {}, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: const Text('Mes commandes'),
      ),
      body: FutureBuilder<List<dynamic>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) return _ErrorView(error: snap.error!, onRetry: _reload);
          final liste = snap.data ?? [];
          if (liste.isEmpty) {
            return const Center(child: Text('Aucune commande pour le moment.'));
          }
          return RefreshIndicator(
            onRefresh: _reload,
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: liste.length,
              itemBuilder: (context, i) {
                final c = liste[i] as Map<String, dynamic>;
                final statut = c['statut']?.toString();
                return Card(
                  elevation: 0,
                  color: Colors.white,
                  child: ListTile(
                    leading: Icon(Icons.receipt_long, color: _couleurStatut(statut)),
                    title: Text('${c['restaurant']} · ${formatPrice(c['total'])}'),
                    subtitle: Text(_libelleStatut[statut] ?? statut ?? ''),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SuiviCommandePage(id: (c['id'] as num).toInt()),
                        ),
                      );
                      _reload();
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// ESPACE LIVREUR (temps réel)
//   - en service : position GPS envoyée en continu (WebSocket)
//   - les nouvelles commandes arrivent instantanément (alerte + compte à rebours)
//   - accepter / refuser ; une commande prise par un autre disparaît aussitôt
// -----------------------------------------------------------------------------

class EspaceLivreurPage extends StatefulWidget {
  const EspaceLivreurPage({super.key});

  @override
  State<EspaceLivreurPage> createState() => _EspaceLivreurPageState();
}

class _EspaceLivreurPageState extends State<EspaceLivreurPage> {
  Map<String, dynamic>? _profil;
  Map<String, dynamic>? _data;
  Object? _erreur;
  bool _chargement = true;
  bool _occupe = false; // action en cours (bouton désactivé)

  StreamSubscription? _direct;
  StreamSubscription<Position>? _gps;
  Timer? _secours;   // rechargement de secours (30 s)
  Timer? _chrono;    // compte à rebours des propositions (1 s)
  Timer? _battement; // renvoie la position même à l'arrêt (60 s)
  Position? _dernierePosition;
  DateTime? _dernierEnvoi;

  /// Heure de réception de chaque proposition (pour le compte à rebours).
  final Map<int, DateTime> _recuLe = {};

  /// Proposition affichée en alerte plein écran (null si aucune).
  int? _alerteId;
  BuildContext? _alerteContext;

  @override
  void initState() {
    super.initState();
    TempsReel.instance.demarrer();
    _direct = TempsReel.instance.messages.listen(_evenement);
    _chrono = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && (_data?['proposees'] as List? ?? []).isNotEmpty) setState(() {});
    });
    _charger();
  }

  @override
  void dispose() {
    _direct?.cancel();
    _gps?.cancel();
    _secours?.cancel();
    _chrono?.cancel();
    _battement?.cancel();
    TempsReel.instance.arreter();
    super.dispose();
  }

  bool get _enService => _data != null && _data!['statut'] != 'hors_ligne';
  List get _proposees => _data?['proposees'] as List? ?? [];

  int _resteSecondes(Map p) {
    final id = (p['id'] as num).toInt();
    final recu = _recuLe[id] ?? DateTime.now();
    final total = (p['expire_dans_s'] as num?)?.toInt() ?? 45;
    return max(0, total - DateTime.now().difference(recu).inSeconds);
  }

  // ---------------------------------------------------------------- événements

  void _evenement(Map<String, dynamic> m) {
    if (!mounted) return;
    switch (m['type']) {
      case 'connecte':
        _charger();
        _envoyerPosition(forcer: true);
      case 'nouvelle_commande':
        final c = Map<String, dynamic>.from(m['commande'] as Map);
        final id = (c['id'] as num).toInt();
        _recuLe[id] = DateTime.now();
        setState(() {
          final liste = [..._proposees.where((p) => (p['id'] as num).toInt() != id), c];
          _data = {...?_data, 'proposees': liste};
        });
        _alerter(c);
      case 'commande_maj':
        // Le restaurant a préparé / refusé une commande en cours.
        if (m['statut'] == 'annulee') _snack(context, 'Commande n° ${m['commande_id']} annulée.');
        if (m['statut_restaurant'] == 'prete') _snack(context, 'Commande n° ${m['commande_id']} prête au restaurant !');
        _charger();
      case 'proposition_retiree':
        final id = (m['commande_id'] as num).toInt();
        setState(() {
          _data = {...?_data, 'proposees': _proposees.where((p) => (p['id'] as num).toInt() != id).toList()};
        });
        if (_alerteId == id && _alerteContext != null && _alerteContext!.mounted) {
          Navigator.of(_alerteContext!).pop();
        }
        if (m['raison'] == 'prise') _snack(context, 'Commande n° $id prise par un autre livreur.');
        if (m['raison'] == 'annulee') _snack(context, 'Commande n° $id annulée par le client.');
    }
  }

  /// Alerte plein écran : nouvelle commande avec compte à rebours.
  Future<void> _alerter(Map<String, dynamic> c) async {
    if (_alerteId != null) return; // une alerte déjà ouverte : la commande reste dans la liste
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.alert);
    final id = (c['id'] as num).toInt();
    _alerteId = id;
    final choix = await showModalBottomSheet<String>(
      context: context,
      isDismissible: true,
      showDragHandle: true,
      builder: (ctx) {
        _alerteContext = ctx;
        return _AlerteCommande(commande: c, resteSecondes: () => _resteSecondes(c));
      },
    );
    _alerteId = null;
    _alerteContext = null;
    if (choix == 'accepter') await _action(id, 'accepter', 'Commande acceptée !');
    if (choix == 'refuser') await _action(id, 'refuser', 'Commande refusée.');
  }

  // ---------------------------------------------------------------- données

  Future<void> _charger() async {
    try {
      final profil = await LivraisonApi.moi();
      Map<String, dynamic>? data;
      if (profil != null) data = await LivraisonApi.commandesLivreur();
      if (!mounted) return;
      for (final p in (data?['proposees'] as List? ?? [])) {
        _recuLe.putIfAbsent((p['id'] as num).toInt(), DateTime.now);
      }
      setState(() {
        _profil = profil;
        _data = data;
        _erreur = null;
        _chargement = false;
      });
      _gererService();
    } catch (e) {
      if (mounted) {
        setState(() {
          _erreur = e;
          _chargement = false;
        });
      }
    }
  }

  /// En service : suivi GPS continu + rechargement de secours. Hors service : tout s'arrête.
  void _gererService() {
    if (_enService) {
      _secours ??= Timer.periodic(const Duration(seconds: 30), (_) => _charger());
      _battement ??= Timer.periodic(const Duration(seconds: 60), (_) => _envoyerPosition(forcer: true));
      if (_gps == null && !kIsWeb) {
        try {
          _gps = Geolocator.getPositionStream(
            locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 25),
          ).listen((p) {
            _dernierePosition = p;
            _envoyerPosition();
          }, onError: (_) {});
        } catch (_) {}
      }
    } else {
      _secours?.cancel();
      _secours = null;
      _battement?.cancel();
      _battement = null;
      _gps?.cancel();
      _gps = null;
    }
  }

  /// Envoie la dernière position connue (WebSocket, sinon HTTP).
  Future<void> _envoyerPosition({bool forcer = false}) async {
    final p = _dernierePosition;
    if (p == null || !_enService) return;
    if (!forcer && _dernierEnvoi != null && DateTime.now().difference(_dernierEnvoi!).inSeconds < 3) return;
    _dernierEnvoi = DateTime.now();
    final ok = TempsReel.instance.envoyer({'type': 'position', 'latitude': p.latitude, 'longitude': p.longitude});
    if (!ok) {
      try {
        await LivraisonApi.position(latitude: p.latitude, longitude: p.longitude);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<bool> _envoyerGps({bool silencieux = false}) async {
    try {
      final pos = await positionActuelle();
      _dernierePosition = pos;
      await LivraisonApi.position(latitude: pos.latitude, longitude: pos.longitude);
      _dernierEnvoi = DateTime.now();
      return true;
    } catch (e) {
      if (!silencieux && mounted) _snack(context, e);
      return false;
    }
  }

  /// Sans GPS (ex. version web) : le livreur choisit l'adresse où il se trouve.
  Future<bool> _positionParAdresse() async {
    final a = await Navigator.push<AdresseChoisie>(
      context,
      MaterialPageRoute(builder: (_) => const AdressePage(titre: 'Où êtes-vous ?')),
    );
    if (a == null) return false;
    try {
      await LivraisonApi.position(latitude: a.latitude, longitude: a.longitude);
      _dernierEnvoi = DateTime.now();
      return true;
    } catch (e) {
      if (mounted) _snack(context, e);
      return false;
    }
  }

  Future<void> _basculerService(bool enService) async {
    setState(() => _occupe = true);
    try {
      if (enService) {
        final ok = await _envoyerGps() || (mounted && await _positionParAdresse());
        if (!ok) return;
      }
      await LivraisonApi.statut(enService ? 'disponible' : 'hors_ligne');
      await _charger();
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      if (mounted) setState(() => _occupe = false);
    }
  }

  Future<void> _action(int id, String action, String message) async {
    setState(() => _occupe = true);
    try {
      await LivraisonApi.action(id, action);
      if (mounted) _snack(context, message);
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      await _charger();
      if (mounted) setState(() => _occupe = false);
    }
  }

  // ---------------------------------------------------------------- affichage

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: const Text('Espace livreur'),
        actions: [
          if (_profil != null) const _BadgeDirect(),
          if (!Navigator.canPop(context)) boutonDeconnexion(context),
        ],
      ),
      body: _chargement
          ? const Center(child: CircularProgressIndicator())
          : _erreur != null
              ? _ErrorView(error: _erreur!, onRetry: _charger)
              : _profil == null
                  ? _ActivationLivreur(onActive: _charger)
                  : RefreshIndicator(onRefresh: _charger, child: _tableauDeBord()),
    );
  }

  Widget _tableauDeBord() {
    final d = _data!;
    final statut = d['statut']?.toString() ?? 'hors_ligne';
    final enCours = d['en_cours'] as List? ?? [];
    final terminees = d['terminees'] as List? ?? [];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // ----- Statut -----
        _carte(
          child: Row(
            children: [
              Icon(
                statut == 'hors_ligne' ? Icons.power_settings_new : Icons.wifi_tethering,
                color: statut == 'hors_ligne' ? metaMuted : metaGreen,
                size: 32,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      switch (statut) {
                        'disponible' => 'En ligne · disponible',
                        'occupe' => 'En livraison',
                        _ => 'Hors ligne',
                      },
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      statut == 'hors_ligne'
                          ? 'Passez en ligne pour recevoir les commandes'
                          : _dernierEnvoi == null
                              ? 'Position partagée en direct'
                              : 'Position envoyée à ${TimeOfDay.fromDateTime(_dernierEnvoi!).format(context)}',
                      style: const TextStyle(color: metaMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Switch(
                value: statut != 'hors_ligne',
                activeThumbColor: metaGreen,
                onChanged: _occupe || statut == 'occupe' ? null : _basculerService,
              ),
            ],
          ),
        ),
        if (statut != 'hors_ligne')
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _occupe
                  ? null
                  : () async {
                      if (await _envoyerGps() || (mounted && await _positionParAdresse())) {
                        await _charger();
                      }
                    },
              icon: const Icon(Icons.my_location),
              label: const Text('Mettre à jour ma position'),
            ),
          ),

        // ----- Livraisons en cours -----
        if (enCours.isNotEmpty) ...[
          const _Titre('Livraison en cours'),
          for (final c in enCours) _carteEnCours(c as Map<String, dynamic>),
        ],

        // ----- Commandes proposées -----
        if (statut == 'disponible') ...[
          _Titre('Commandes proposées (${_proposees.length})'),
          if (_proposees.isEmpty)
            _carte(
              child: const Row(
                children: [
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'En attente de commandes… Elles s’affichent ici instantanément '
                      'quand vous faites partie des livreurs les plus proches.',
                      style: TextStyle(color: metaMuted),
                    ),
                  ),
                ],
              ),
            ),
          for (final c in _proposees) _carteProposee(c as Map<String, dynamic>),
        ],
        if (statut == 'hors_ligne')
          _carte(
            child: const Text(
              'Activez le service pour recevoir les commandes autour de vous.',
              style: TextStyle(color: metaMuted),
            ),
          ),

        // ----- Historique -----
        _Titre('Gains : ${formatPrice(d['gains_total'])} · ${terminees.length} livraison(s)'),
        for (final c in terminees)
          ListTile(
            dense: true,
            leading: const Icon(Icons.check_circle, color: metaGreen),
            title: Text('n° ${c['id']} · ${c['restaurant']}'),
            trailing: Text(formatPrice(c['frais_livraison'])),
          ),
      ],
    );
  }

  Widget _carteProposee(Map<String, dynamic> c) {
    final id = (c['id'] as num).toInt();
    final reste = _resteSecondes(c);
    return _carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _EnteteProposition(commande: c, resteSecondes: reste),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _occupe ? null : () => _action(id, 'refuser', 'Commande refusée.'),
                  child: const Text('Refuser'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: _GradientButton(
                  label: 'Accepter',
                  icon: Icons.check,
                  colors: const [metaGreen, Color(0xFF2E8B1E)],
                  loading: _occupe,
                  onPressed: reste > 0 ? () => _action(id, 'accepter', 'Commande acceptée !') : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _carteEnCours(Map<String, dynamic> c) {
    final id = (c['id'] as num).toInt();
    final recuperee = c['statut'] == 'recuperee';
    return _carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('n° $id · ${c['restaurant']}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          Text(_libelleStatut[c['statut']] ?? '', style: TextStyle(color: _couleurStatut(c['statut']))),
          if (c['statut'] == 'acceptee' && c['statut_restaurant'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                c['statut_restaurant'] == 'prete'
                    ? '✅ Plat prêt : vous pouvez le récupérer'
                    : '👨‍🍳 ${_libelleRestaurant[c['statut_restaurant']] ?? ''}',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: c['statut_restaurant'] == 'prete' ? metaGreen : metaMuted,
                ),
              ),
            ),
          const Divider(),
          Text('Client : ${c['client']}'),
          Text('Adresse : ${c['adresse_livraison']}'),
          const SizedBox(height: 6),
          for (final l in (c['lignes'] as List? ?? []))
            Text('• ${l['quantite']} × ${l['nom']}', style: const TextStyle(color: metaMuted)),
          _ligneMontant('À encaisser', c['total'], gras: true, couleur: metaGreen),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => ouvrirItineraire(
              context,
              recuperee ? c['latitude'] : c['resto_latitude'],
              recuperee ? c['longitude'] : c['resto_longitude'],
            ),
            icon: const Icon(Icons.directions),
            label: Text(recuperee ? 'Itinéraire vers le client' : 'Itinéraire vers le restaurant'),
          ),
          const SizedBox(height: 8),
          _GradientButton(
            label: recuperee ? 'Marquer comme livrée' : 'Commande récupérée',
            icon: recuperee ? Icons.done_all : Icons.shopping_bag_outlined,
            loading: _occupe,
            onPressed: () => recuperee
                ? _action(id, 'livree', 'Livraison terminée, bravo !')
                : _action(id, 'recuperee', 'En route vers le client.'),
          ),
        ],
      ),
    );
  }
}

/// En-tête commun d'une proposition (carte et alerte).
class _EnteteProposition extends StatelessWidget {
  final Map<String, dynamic> commande;
  final int resteSecondes;
  const _EnteteProposition({required this.commande, required this.resteSecondes});

  @override
  Widget build(BuildContext context) {
    final c = commande;
    final urgent = resteSecondes <= 10;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('${c['restaurant']}',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ),
            Text(formatPrice(c['frais_livraison']),
                style: const TextStyle(color: metaGreen, fontWeight: FontWeight.w800, fontSize: 17)),
          ],
        ),
        const SizedBox(height: 6),
        Text('📍 Vous → restaurant : ${c['distance_vers_restaurant_km']} km (~${c['eta_retrait_min']} min)',
            style: const TextStyle(color: metaMuted)),
        Text('🏠 Restaurant → client : ${c['distance_km']} km',
            style: const TextStyle(color: metaMuted)),
        Text('⏱️ Course totale ~${c['eta_total_min']} min · vous êtes n° ${c['rang']} le plus proche',
            style: const TextStyle(color: metaMuted)),
        Text('Livraison : ${c['adresse_livraison']}', maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: resteSecondes / 45,
            minHeight: 6,
            color: urgent ? const Color(0xFFD93025) : metaGreen,
            backgroundColor: const Color(0xFFE6E8EC),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          resteSecondes > 0 ? 'Expire dans $resteSecondes s' : 'Expirée',
          style: TextStyle(fontSize: 12, color: urgent ? const Color(0xFFD93025) : metaMuted),
        ),
      ],
    );
  }
}

/// Feuille d'alerte « Nouvelle commande ! » avec compte à rebours.
class _AlerteCommande extends StatefulWidget {
  final Map<String, dynamic> commande;
  final int Function() resteSecondes;
  const _AlerteCommande({required this.commande, required this.resteSecondes});

  @override
  State<_AlerteCommande> createState() => _AlerteCommandeState();
}

class _AlerteCommandeState extends State<_AlerteCommande> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (widget.resteSecondes() <= 0) {
        Navigator.pop(context); // expirée : la commande part au livreur suivant
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.delivery_dining, color: Colors.orange, size: 28),
                SizedBox(width: 8),
                Text('Nouvelle commande !', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 12),
            _EnteteProposition(commande: widget.commande, resteSecondes: widget.resteSecondes()),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.pop(context, 'refuser'),
                    child: const Text('Refuser'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: _GradientButton(
                    label: 'Accepter',
                    icon: Icons.check,
                    colors: const [metaGreen, Color(0xFF2E8B1E)],
                    onPressed: () => Navigator.pop(context, 'accepter'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Titre extends StatelessWidget {
  final String texte;
  const _Titre(this.texte);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
        child: Text(texte, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      );
}

/// Formulaire d'activation de l'espace livreur.
class _ActivationLivreur extends StatefulWidget {
  final VoidCallback onActive;
  const _ActivationLivreur({required this.onActive});

  @override
  State<_ActivationLivreur> createState() => _ActivationLivreurState();
}

class _ActivationLivreurState extends State<_ActivationLivreur> {
  final _tel = TextEditingController();
  String _vehicule = 'moto';
  bool _chargement = false;
  String? _erreur;

  @override
  void dispose() {
    _tel.dispose();
    super.dispose();
  }

  Future<void> _activer() async {
    setState(() {
      _chargement = true;
      _erreur = null;
    });
    try {
      await LivraisonApi.activer(_tel.text.trim(), _vehicule);
      widget.onActive();
    } catch (e) {
      if (mounted) setState(() => _erreur = _errorText(e));
    } finally {
      if (mounted) setState(() => _chargement = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Icon(Icons.delivery_dining, size: 72, color: metaBlue),
        const SizedBox(height: 12),
        const Text(
          'Devenir livreur',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        const Text(
          'Recevez les commandes proches de vous et gagnez les frais de livraison.',
          textAlign: TextAlign.center,
          style: TextStyle(color: metaMuted),
        ),
        const SizedBox(height: 24),
        _GlassField(
          controller: _tel,
          hint: 'Téléphone (ex : 22 123 456)',
          icon: Icons.phone,
          type: TextInputType.phone,
        ),
        const SizedBox(height: 16),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'velo', label: Text('Vélo'), icon: Icon(Icons.pedal_bike)),
            ButtonSegment(value: 'moto', label: Text('Moto'), icon: Icon(Icons.two_wheeler)),
            ButtonSegment(value: 'voiture', label: Text('Voiture'), icon: Icon(Icons.directions_car)),
          ],
          selected: {_vehicule},
          onSelectionChanged: (s) => setState(() => _vehicule = s.first),
        ),
        const SizedBox(height: 16),
        if (_erreur != null) ...[_ErrorBanner(_erreur!), const SizedBox(height: 12)],
        _GradientButton(
          label: 'Activer mon espace livreur',
          icon: Icons.check,
          loading: _chargement,
          onPressed: _activer,
        ),
      ],
    );
  }
}
