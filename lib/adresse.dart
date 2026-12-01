part of 'authmeta.dart';

// =============================================================================
// PAGE « ADRESSE DE LIVRAISON »
//   - suggestions pendant la saisie (OpenStreetMap / Photon, via l'API)
//   - « Utiliser ma position actuelle » (GPS -> adresse lisible)
//   - adresses récentes mémorisées sur le téléphone
//   Renvoie un AdresseChoisie via Navigator.pop.
// =============================================================================

class AdresseChoisie {
  final String libelle;
  final String detail;
  final String adresse;
  final double latitude;
  final double longitude;

  const AdresseChoisie({
    required this.libelle,
    required this.detail,
    required this.adresse,
    required this.latitude,
    required this.longitude,
  });

  factory AdresseChoisie.depuisJson(Map<String, dynamic> j) => AdresseChoisie(
        libelle: j['libelle']?.toString() ?? '',
        detail: j['detail']?.toString() ?? '',
        adresse: j['adresse']?.toString() ?? '',
        latitude: (j['latitude'] as num).toDouble(),
        longitude: (j['longitude'] as num).toDouble(),
      );

  Map<String, dynamic> versJson() => {
        'libelle': libelle,
        'detail': detail,
        'adresse': adresse,
        'latitude': latitude,
        'longitude': longitude,
      };
}

class AdresseApi {
  static Future<List<AdresseChoisie>> suggestions(String q, {double? lat, double? lng}) async {
    final data = await ApiService._request('GET', '/adresses/suggestions', auth: true, query: {
      'q': q,
      if (lat != null) 'lat': '$lat',
      if (lng != null) 'lng': '$lng',
    });
    return ApiService._asList(data, 'adresses')
        .whereType<Map<String, dynamic>>()
        .map(AdresseChoisie.depuisJson)
        .toList();
  }

  static Future<AdresseChoisie> inverse(double lat, double lng) async {
    final data = await ApiService._request('GET', '/adresses/inverse',
        auth: true, query: {'lat': '$lat', 'lng': '$lng'});
    return AdresseChoisie.depuisJson(ApiService._asMap(data, 'adresse'));
  }

  // --- Adresses récentes (stockage sécurisé du téléphone) ---
  static const _cle = 'adresses_recentes';

  static Future<List<AdresseChoisie>> recentes() async {
    try {
      final brut = await Session._secure.read(key: _cle);
      if (brut == null) return [];
      return (jsonDecode(brut) as List)
          .whereType<Map<String, dynamic>>()
          .map(AdresseChoisie.depuisJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> memoriser(AdresseChoisie a) async {
    final liste = [a, ...(await recentes()).where((x) => x.adresse != a.adresse)].take(5);
    await Session._secure.write(key: _cle, value: jsonEncode(liste.map((x) => x.versJson()).toList()));
  }
}

class AdressePage extends StatefulWidget {
  final String titre;
  const AdressePage({super.key, this.titre = 'Adresse de livraison'});

  @override
  State<AdressePage> createState() => _AdressePageState();
}

class _AdressePageState extends State<AdressePage> {
  final _recherche = TextEditingController();
  Timer? _attente;
  int _numeroRequete = 0; // ignore les réponses arrivées dans le désordre

  List<AdresseChoisie> _suggestions = [];
  List<AdresseChoisie> _recentes = [];
  bool _chargement = false;
  bool _gpsEnCours = false;
  String? _erreur;
  Position? _position; // pour classer les suggestions par proximité

  @override
  void initState() {
    super.initState();
    AdresseApi.recentes().then((r) {
      if (mounted) setState(() => _recentes = r);
    });
    // Position connue (sans demander) : rapproche les suggestions de l'utilisateur.
    if (!kIsWeb) {
      Geolocator.getLastKnownPosition().then((p) => _position = p).catchError((_) => null);
    }
  }

  @override
  void dispose() {
    _attente?.cancel();
    _recherche.dispose();
    super.dispose();
  }

  void _surSaisie(String texte) {
    _attente?.cancel();
    final q = texte.trim();
    if (q.length < 3) {
      setState(() {
        _suggestions = [];
        _chargement = false;
        _erreur = null;
      });
      return;
    }
    setState(() => _chargement = true);
    // On attend une courte pause dans la frappe avant d'interroger le serveur.
    _attente = Timer(const Duration(milliseconds: 350), () => _chercher(q));
  }

  Future<void> _chercher(String q) async {
    final numero = ++_numeroRequete;
    try {
      final r = await AdresseApi.suggestions(q, lat: _position?.latitude, lng: _position?.longitude);
      if (!mounted || numero != _numeroRequete) return;
      setState(() {
        _suggestions = r;
        _erreur = null;
        _chargement = false;
      });
    } catch (e) {
      if (!mounted || numero != _numeroRequete) return;
      setState(() {
        _erreur = _errorText(e);
        _chargement = false;
      });
    }
  }

  Future<void> _maPosition() async {
    setState(() => _gpsEnCours = true);
    try {
      final p = await positionActuelle();
      final a = await AdresseApi.inverse(p.latitude, p.longitude);
      // On garde la position GPS exacte, l'adresse n'est qu'un libellé.
      _choisir(AdresseChoisie(
        libelle: a.libelle,
        detail: a.detail,
        adresse: a.adresse,
        latitude: p.latitude,
        longitude: p.longitude,
      ));
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      if (mounted) setState(() => _gpsEnCours = false);
    }
  }

  void _choisir(AdresseChoisie a) {
    AdresseApi.memoriser(a);
    Navigator.pop(context, a);
  }

  /// Met en gras la partie du libellé qui correspond à la saisie.
  Widget _libelle(String texte) {
    final q = _recherche.text.trim().toLowerCase();
    final i = q.isEmpty ? -1 : texte.toLowerCase().indexOf(q);
    const normal = TextStyle(fontSize: 15, color: Colors.black87);
    if (i < 0) return Text(texte, style: normal.copyWith(fontWeight: FontWeight.w600));
    return Text.rich(
      TextSpan(style: normal, children: [
        TextSpan(text: texte.substring(0, i)),
        TextSpan(text: texte.substring(i, i + q.length), style: const TextStyle(fontWeight: FontWeight.w800)),
        TextSpan(text: texte.substring(i + q.length)),
      ]),
    );
  }

  Widget _tuile(AdresseChoisie a, IconData icone) => ListTile(
        leading: CircleAvatar(
          backgroundColor: const Color(0xFFE8F0FE),
          child: Icon(icone, color: metaBlue, size: 20),
        ),
        title: _libelle(a.libelle),
        subtitle: a.detail.isEmpty ? null : Text(a.detail, style: const TextStyle(color: metaMuted)),
        onTap: () => _choisir(a),
      );

  @override
  Widget build(BuildContext context) {
    final saisie = _recherche.text.trim();
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: Text(widget.titre),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: TextField(
              controller: _recherche,
              autofocus: true,
              onChanged: _surSaisie,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Rue, quartier, lieu… (ex : rue du Lac Biwa)',
                filled: true,
                fillColor: Colors.white,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: saisie.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _recherche.clear();
                          _surSaisie('');
                        },
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
            ),
          ),
        ),
      ),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(
              backgroundColor: Color(0xFFEAF7E6),
              child: Icon(Icons.my_location, color: metaGreen, size: 20),
            ),
            title: const Text('Utiliser ma position actuelle',
                style: TextStyle(fontWeight: FontWeight.w600, color: metaGreen)),
            trailing: _gpsEnCours
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : null,
            onTap: _gpsEnCours ? null : _maPosition,
          ),
          const Divider(height: 1),
          if (_chargement) const LinearProgressIndicator(minHeight: 2),
          if (_erreur != null) Padding(padding: const EdgeInsets.all(16), child: _ErrorBanner(_erreur!)),

          // Pas encore de saisie : adresses récentes
          if (saisie.length < 3) ...[
            if (_recentes.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text('RÉCENTES', style: TextStyle(color: metaMuted, fontSize: 12, letterSpacing: 0.8)),
              ),
              for (final a in _recentes) _tuile(a, Icons.refresh),
            ] else
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Tapez au moins 3 lettres pour voir les propositions.',
                    textAlign: TextAlign.center, style: TextStyle(color: metaMuted)),
              ),
          ]
          // Résultats
          else if (!_chargement && _suggestions.isEmpty && _erreur == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Aucune adresse trouvée. Essayez un nom de rue ou de quartier.',
                  textAlign: TextAlign.center, style: TextStyle(color: metaMuted)),
            )
          else
            for (final a in _suggestions) _tuile(a, Icons.place),

          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Adresses © OpenStreetMap', style: TextStyle(color: metaMuted, fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
