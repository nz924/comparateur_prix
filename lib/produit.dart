part of 'authmeta.dart';

// =============================================================================
// PAGE PRODUIT
//   Grande photo, nom, prix, description, quantité
//   + suppléments du même restaurant : sauces, boissons, desserts, accompagnements
//   -> « Ajouter au panier » renvoie les quantités choisies (Map produit_id -> qté)
// =============================================================================

/// Types de suppléments proposés sous un produit.
enum TypeSupplement {
  sauce('Sauces', Icons.water_drop_outlined),
  boisson('Boissons', Icons.local_drink_outlined),
  dessert('Desserts', Icons.icecream_outlined),
  accompagnement('Accompagnements', Icons.fastfood_outlined);

  final String titre;
  final IconData icone;
  const TypeSupplement(this.titre, this.icone);
}

String _sansAccents(String s) {
  const avec = 'àâäáãéèêëíìîïóòôöõúùûüçñ';
  const sans = 'aaaaaeeeeiiiiooooouuuucn';
  final b = StringBuffer();
  for (final c in s.toLowerCase().split('')) {
    final i = avec.indexOf(c);
    b.write(i >= 0 ? sans[i] : c);
  }
  return b.toString();
}

// Menus combinés (« Tacos XL + Boisson », « Duo Bucket - Coca cola »...) : jamais des suppléments.
final _reCombo = RegExp(r'\+|\bavec\b|\bmenu\b|\bbox\b|bucket|\bmeal\b|pizza|tacos|plateau|burger|sandwich|\bduo\b');
final _reSauce = RegExp(r'sauce|mayo|ketchup|harissa|moutarde|aioli');
final _reBoisson = RegExp(
    r'coca|fanta|sprite|pepsi|apla|boga|\beau\b|\bjus\b|soda|orangina|red ?bull|schweppes|boisson|\bthe\b|\bcafe\b|limonade|citronnade|\bcl\b');
final _reDessert = RegExp(r'dessert|tiramisu|glace|gateau|fondant|cheesecake|brownie|cookie|tarte|mousse|panna|flan|donut|muffin');
final _reAccompagnement = RegExp(r'frites?|potatoes');

/// Classe un produit comme supplément (ou null si c'est un plat principal).
TypeSupplement? typeSupplement(Map<String, dynamic> p) {
  final cat = _sansAccents(p['categorie']?.toString() ?? '');
  final nom = _sansAccents(p['nom']?.toString() ?? '');
  final prix = num.tryParse(p['prix']?.toString() ?? '') ?? 999;

  // Catégories explicites (ex. Benkay Sushi : « Boissons », « Les sauces », « Desserts »).
  if (cat.contains('sauce')) return TypeSupplement.sauce;
  if (cat.contains('boisson')) return TypeSupplement.boisson;
  if (cat.contains('dessert')) return TypeSupplement.dessert;

  if (prix > 10 || _reCombo.hasMatch(nom)) return null;
  if (_reSauce.hasMatch(nom)) return TypeSupplement.sauce;
  if (_reBoisson.hasMatch(nom)) return TypeSupplement.boisson;
  if (_reDessert.hasMatch(nom)) return TypeSupplement.dessert;
  if (_reAccompagnement.hasMatch(nom)) return TypeSupplement.accompagnement;
  return null;
}

/// Ajoute [ajouts] au panier (20 max par produit).
void fusionnerPanier(Map<int, int> panier, Map<int, int> ajouts) {
  ajouts.forEach((id, q) {
    if (q > 0) panier[id] = min(20, (panier[id] ?? 0) + q);
  });
}

class ProduitPage extends StatefulWidget {
  final Map<String, dynamic> produit;

  /// Tous les produits du restaurant (pour proposer les suppléments).
  final List<dynamic> produitsRestaurant;

  const ProduitPage({super.key, required this.produit, required this.produitsRestaurant});

  @override
  State<ProduitPage> createState() => _ProduitPageState();
}

class _ProduitPageState extends State<ProduitPage> {
  int _quantite = 1;
  final Map<int, int> _supplements = {};

  late final int _id = (widget.produit['id'] as num).toInt();

  late final Map<TypeSupplement, List<Map<String, dynamic>>> _parType = () {
    final m = <TypeSupplement, List<Map<String, dynamic>>>{};
    for (final p in widget.produitsRestaurant.cast<Map<String, dynamic>>()) {
      if ((p['id'] as num).toInt() == _id) continue;
      final t = typeSupplement(p);
      if (t != null) (m[t] ??= []).add(p);
    }
    for (final l in m.values) {
      // Les produits avec photo d'abord, puis du moins cher au plus cher.
      l.sort((a, b) {
        final ia = (a['image_url']?.toString() ?? '').startsWith('http') ? 0 : 1;
        final ib = (b['image_url']?.toString() ?? '').startsWith('http') ? 0 : 1;
        if (ia != ib) return ia - ib;
        return (num.tryParse(a['prix'].toString()) ?? 0).compareTo(num.tryParse(b['prix'].toString()) ?? 0);
      });
    }
    return m;
  }();

  num _prix(Map<String, dynamic> p) => num.tryParse(p['prix']?.toString() ?? '') ?? 0;

  num get _total {
    num t = _prix(widget.produit) * _quantite;
    for (final p in _parType.values.expand((l) => l)) {
      t += _prix(p) * (_supplements[(p['id'] as num).toInt()] ?? 0);
    }
    return t;
  }

  int get _nbSupplements => _supplements.values.fold(0, (s, q) => s + q);

  void _changerSupplement(int id, int delta) {
    setState(() {
      final q = ((_supplements[id] ?? 0) + delta).clamp(0, 20);
      if (q == 0) {
        _supplements.remove(id);
      } else {
        _supplements[id] = q;
      }
    });
  }

  void _ajouterAuPanier() {
    Navigator.pop<Map<int, int>>(context, {_id: _quantite, ..._supplements});
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.produit;
    final nom = p['nom']?.toString() ?? '—';
    final image = p['image_url']?.toString() ?? '';
    final description = p['description']?.toString().trim() ?? '';
    final categorie = p['categorie']?.toString() ?? '';

    return Scaffold(
      backgroundColor: metaBg,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 280,
            pinned: true,
            backgroundColor: metaBlue,
            foregroundColor: Colors.white,
            title: Text(nom, maxLines: 1, overflow: TextOverflow.ellipsis),
            flexibleSpace: FlexibleSpaceBar(
              background: image.startsWith('http')
                  ? Image.network(
                      image,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const _ImagePlaceholder(),
                    )
                  : const _ImagePlaceholder(),
            ),
          ),

          // ----- Produit -----
          SliverToBoxAdapter(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (categorie.isNotEmpty && categorie != 'Menu')
                    Text(categorie.toUpperCase(),
                        style: const TextStyle(color: metaMuted, fontSize: 12, letterSpacing: 0.8)),
                  Text(nom, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(formatPrice(p['prix']),
                      style: const TextStyle(fontSize: 20, color: metaGreen, fontWeight: FontWeight.w800)),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(description, style: const TextStyle(color: metaMuted, height: 1.4)),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      _Stepper(
                        quantite: _quantite,
                        min: 1,
                        onChanged: (q) => setState(() => _quantite = q),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () => showCompareSheet(context, nom),
                        icon: const Icon(Icons.compare_arrows_rounded),
                        label: const Text('Comparer les prix'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // ----- Suppléments -----
          if (_parType.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('Pas de sauces, boissons ou desserts proposés par ce restaurant.',
                    style: TextStyle(color: metaMuted)),
              ),
            ),
          for (final type in TypeSupplement.values)
            if (_parType[type] != null) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
                  child: Row(
                    children: [
                      Icon(type.icone, color: metaBlue, size: 20),
                      const SizedBox(width: 8),
                      Text('+ ${type.titre}',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 208,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _parType[type]!.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, i) {
                      final s = _parType[type]![i];
                      final id = (s['id'] as num).toInt();
                      return _CarteSupplement(
                        produit: s,
                        type: type,
                        quantite: _supplements[id] ?? 0,
                        onChanged: (delta) => _changerSupplement(id, delta),
                      );
                    },
                  ),
                ),
              ),
            ],
          const SliverToBoxAdapter(child: SizedBox(height: 110)),
        ],
      ),

      // ----- Barre du bas : ajouter au panier -----
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: [
              BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 12, offset: const Offset(0, -2)),
            ],
          ),
          child: _GradientButton(
            label: 'Ajouter au panier · ${formatPrice(_total)}'
                '${_nbSupplements > 0 ? '  (+$_nbSupplements)' : ''}',
            icon: Icons.add_shopping_cart,
            colors: const [metaGreen, Color(0xFF2E8B1E)],
            onPressed: _ajouterAuPanier,
          ),
        ),
      ),
    );
  }
}

/// Sélecteur de quantité − 1 +
class _Stepper extends StatelessWidget {
  final int quantite;
  final int min;
  final ValueChanged<int> onChanged;
  const _Stepper({required this.quantite, required this.onChanged, this.min = 0});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: metaBg, borderRadius: BorderRadius.circular(30)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: quantite > min ? () => onChanged(quantite - 1) : null,
            icon: const Icon(Icons.remove),
          ),
          Text('$quantite', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: quantite < 20 ? () => onChanged(quantite + 1) : null,
            icon: const Icon(Icons.add, color: metaBlue),
          ),
        ],
      ),
    );
  }
}

/// Petite carte de supplément : photo, nom, prix, bouton +.
class _CarteSupplement extends StatelessWidget {
  final Map<String, dynamic> produit;
  final TypeSupplement type;
  final int quantite;
  final ValueChanged<int> onChanged;

  const _CarteSupplement({
    required this.produit,
    required this.type,
    required this.quantite,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final image = produit['image_url']?.toString() ?? '';
    final choisi = quantite > 0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      width: 130,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: choisi ? metaGreen : const Color(0xFFE6E8EC), width: choisi ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: quantite < 20 ? () => onChanged(1) : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  image.startsWith('http')
                      ? Image.network(
                          image,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _iconeType(),
                        )
                      : _iconeType(),
                  if (choisi)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: CircleAvatar(
                        radius: 12,
                        backgroundColor: metaGreen,
                        child: Text('$quantite',
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
              child: Text(
                produit['nom']?.toString() ?? '—',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 2, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text('+ ${formatPrice(produit['prix'])}',
                        style: const TextStyle(color: metaGreen, fontWeight: FontWeight.w800, fontSize: 13)),
                  ),
                  if (choisi)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      onPressed: () => onChanged(-1),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 22,
                    onPressed: quantite < 20 ? () => onChanged(1) : null,
                    icon: const Icon(Icons.add_circle, color: metaBlue),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _iconeType() => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [Color(0xFFE8EEFB), Color(0xFFF3EEFF)]),
        ),
        alignment: Alignment.center,
        child: Icon(type.icone, size: 34, color: const Color(0xFF9AA8C7)),
      );
}
