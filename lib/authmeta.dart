import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:android_id/android_id.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:local_auth/local_auth.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

part 'livraison.dart';
part 'produit.dart';
part 'temps_reel.dart';
part 'adresse.dart';
part 'restaurant_espace.dart';

const String apiBaseUrl = 'https://2-29-223-119.sslip.io';

const metaBlue = Color(0xFF1877F2);
const metaBlueDark = Color(0xFF0B4FB3);
const metaPurple = Color(0xFF6C3BF5);
const metaGreen = Color(0xFF42B72A);
const metaBg = Color(0xFFF0F2F5);
const metaMuted = Color(0xFF606770);

// -----------------------------------------------------------------------------
// IDENTIFIANT D'APPAREIL
// -----------------------------------------------------------------------------

/// Identifiant propre à l'installation : aléatoire, généré une seule fois
/// puis conservé dans le stockage sécurisé (voir Session.saveDevice).
/// (androidInfo.id est le numéro de build Android : il est identique sur
/// beaucoup de téléphones et ne peut donc pas servir d'identifiant unique.)
String newDeviceId() {
  final prefix = kIsWeb
      ? 'web'
      : Platform.isAndroid
          ? 'and'
          : Platform.isIOS
              ? 'ios'
              : 'dsk';
  return '${prefix}_${_randomHex(16)}';
}

/// ANDROID_ID du téléphone (Settings.Secure.ANDROID_ID), préfixé « and_ ».
/// Il reste identique après désinstallation / réinstallation de l'app
/// (il ne change qu'après une réinitialisation d'usine ou un changement de
/// clé de signature). Renvoie null hors Android ou si indisponible.
Future<String?> androidHardwareId() async {
  if (kIsWeb || !Platform.isAndroid) return null;
  try {
    final raw = (await const AndroidId().getId())?.trim().toLowerCase();
    if (raw != null && RegExp(r'^[0-9a-f]{8,64}$').hasMatch(raw)) {
      return 'and_$raw';
    }
  } catch (_) {}
  return null;
}

/// Identifiant envoyé à l'INSCRIPTION.
/// Sur Android, c'est obligatoirement l'ANDROID_ID : le serveur refuse de
/// créer un compte si cet appareil est déjà dans la base, même après une
/// réinstallation de l'app. S'il est illisible, l'inscription est bloquée.
Future<String> registrationDeviceId() async {
  if (!kIsWeb && Platform.isAndroid) {
    final hwId = await androidHardwareId();
    if (hwId == null) {
      throw const ApiException(
        'Impossible d’identifier ce téléphone. Inscription impossible.',
      );
    }
    return hwId;
  }
  return await Session.deviceId() ?? newDeviceId();
}

// -----------------------------------------------------------------------------
// SESSION : stockage sécurisé
// -----------------------------------------------------------------------------

class Session {
  static const _secure = FlutterSecureStorage();

  static const _kName = 'session_nom';
  static const _kRole = 'session_role';
  static const _kToken = 'session_token';
  static const _kDeviceId = 'device_id';
  static const _kDeviceSecret = 'device_secret';

  static Future<void> saveUser(String name, String token, {String? role}) async {
    await _secure.write(key: _kName, value: name);
    await _secure.write(key: _kToken, value: token);
    await _secure.write(key: _kRole, value: role ?? 'client');
  }

  static Future<String?> role() => _secure.read(key: _kRole);

  static Future<String?> savedName() => _secure.read(key: _kName);
  static Future<String?> token() => _secure.read(key: _kToken);
  static Future<String?> deviceId() => _secure.read(key: _kDeviceId);
  static Future<String?> deviceSecret() => _secure.read(key: _kDeviceSecret);

  static Future<void> saveDevice(String id, String secret) async {
    await _secure.write(key: _kDeviceId, value: id);
    await _secure.write(key: _kDeviceSecret, value: secret);
  }

  static Future<void> logout() async {
    await _secure.delete(key: _kToken);
  }
}

// -----------------------------------------------------------------------------
// BIOMÉTRIE
// -----------------------------------------------------------------------------

final LocalAuthentication _localAuth = LocalAuthentication();

Future<bool> biometricAvailable() async {
  if (kIsWeb) return false;

  try {
    final supported = await _localAuth.isDeviceSupported();
    final biometrics = await _localAuth.getAvailableBiometrics();
    return supported && biometrics.isNotEmpty;
  } catch (_) {
    return false;
  }
}

Future<bool> biometricGate() async {
  if (!await biometricAvailable()) return false;

  try {
    return await _localAuth.authenticate(
      localizedReason: 'Confirmez votre identité pour accéder à l’application',
      options: const AuthenticationOptions(
        biometricOnly: true,
        stickyAuth: true,
      ),
    );
  } catch (_) {
    return false;
  }
}

// -----------------------------------------------------------------------------
// API
// -----------------------------------------------------------------------------

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, [this.statusCode]);

  bool get isAuthError => statusCode == 401;

  @override
  String toString() => message;
}

class ApiService {
  static Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
    String? token,
    bool auth = false,
  }) async {
    var uri = Uri.parse('$apiBaseUrl$path');
    if (query != null) uri = uri.replace(queryParameters: query);

    // Les routes protégées exigent le jeton JWT enregistré à la connexion.
    var bearer = token;
    if (auth && (bearer == null || bearer.isEmpty)) {
      bearer = await Session.token();
      if (bearer == null || bearer.isEmpty) {
        throw const ApiException('Session expirée, reconnectez-vous.', 401);
      }
    }

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (bearer != null && bearer.isNotEmpty) 'Authorization': 'Bearer $bearer',
    };

    late final http.Response response;
    try {
      response = method == 'POST'
          ? await http
              .post(uri,
                  headers: headers,
                  body: jsonEncode(body ?? <String, dynamic>{}))
              .timeout(const Duration(seconds: 15))
          : await http
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw const ApiException(
        'Connexion au serveur impossible. Vérifiez votre connexion Internet.',
      );
    }

    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
    } catch (_) {
      data = null;
    }

    if (response.statusCode >= 400) {
      if (auth && response.statusCode == 401) {
        await Session.logout();
        throw const ApiException('Session expirée, reconnectez-vous.', 401);
      }
      final message = data is Map && data['error'] != null
          ? data['error'].toString()
          : 'Erreur serveur (${response.statusCode})';
      throw ApiException(message, response.statusCode);
    }

    return data;
  }

  static Map<String, dynamic> _asMap(dynamic data, String what) {
    if (data is Map<String, dynamic>) return data;
    throw ApiException('Réponse invalide du serveur ($what).');
  }

  static List<dynamic> _asList(dynamic data, String what) {
    if (data is List) return data;
    throw ApiException('Réponse invalide du serveur ($what).');
  }

  static Future<Map<String, dynamic>> register({
    required String name,
    required String email,
    required String password,
    required String deviceId,
    String role = 'client',
    int? restaurantId,
  }) async {
    final data = await _request('POST', '/register', body: {
      'nom': name,
      'email': email,
      'mot_de_passe': password,
      'device_id': deviceId,
      'role': role,
      'restaurant_id': ?restaurantId,
    });
    return _asMap(data, 'inscription');
  }

  /// Restaurants qui n'ont pas encore de gérant (inscription d'un restaurant).
  static Future<List<dynamic>> restaurantsInscription() async {
    final data = await _request('GET', '/restaurants-inscription');
    return _asList(data, 'restaurants');
  }

  /// Valide l'e-mail avec le code à 6 chiffres reçu ; renvoie token + user.
  static Future<Map<String, dynamic>> verifierEmail({
    required String email,
    required String code,
  }) async {
    final data = await _request('POST', '/verification/email',
        body: {'email': email, 'code': code});
    return _asMap(data, 'validation');
  }

  static Future<void> renvoyerCode(String email) async {
    await _request('POST', '/verification/renvoyer', body: {'email': email});
  }

  static Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    final data = await _request('POST', '/login', body: {
      'email': email,
      'mot_de_passe': password,
    });
    return _asMap(data, 'connexion');
  }

  static Future<void> registerDevice({
    required String deviceId,
    required String deviceSecret,
    required String token,
  }) async {
    await _request(
      'POST',
      '/device/register',
      token: token,
      body: {'device_id': deviceId, 'device_secret': deviceSecret},
    );
  }

  static Future<Map<String, dynamic>> loginWithDevice({
    required String deviceId,
    required String deviceSecret,
  }) async {
    final data = await _request(
      'POST',
      '/login/device',
      body: {'device_id': deviceId, 'device_secret': deviceSecret},
    );
    return _asMap(data, 'connexion');
  }

  static Future<List<dynamic>> restaurants({String query = ''}) async {
    final data = await _request(
      'GET',
      '/restaurants',
      auth: true,
      query: {if (query.isNotEmpty) 'q': query, 'limit': '100'},
    );
    return _asList(data, 'restaurants');
  }

  static Future<Map<String, dynamic>> restaurantDetail(int id) async {
    final data = await _request('GET', '/restaurants/$id', auth: true);
    return _asMap(data, 'restaurant');
  }

  static Future<List<dynamic>> productsOf(int id) async {
    final data =
        await _request('GET', '/restaurants/$id/produits', auth: true);
    return _asList(data, 'produits');
  }

  static Future<List<dynamic>> compare(String product) async {
    final data = await _request(
      'GET',
      '/comparer',
      auth: true,
      query: {'produit': product},
    );
    return _asList(data, 'comparaison');
  }
}

// -----------------------------------------------------------------------------
// UTILITAIRES
// -----------------------------------------------------------------------------

String _randomHex(int byteCount) {
  final random = Random.secure();
  return List.generate(
    byteCount,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _errorText(Object error) {
  return error.toString().replaceFirst('Exception: ', '');
}

/// 12 -> "12 DT", 12.5 -> "12,500 DT" (le dinar a 3 décimales).
String formatPrice(dynamic value) {
  final n = value is num ? value : num.tryParse(value?.toString() ?? '');
  if (n == null) return '— DT';
  if (n == n.roundToDouble()) return '${n.toInt()} DT';
  return '${n.toStringAsFixed(3).replaceAll('.', ',')} DT';
}

/// Écran d'arrivée après connexion, selon le type de compte.
Widget pageAccueil(String? role, String name) => switch (role) {
      'livreur' => const EspaceLivreurPage(),
      'restaurant' => const EspaceRestaurantPage(),
      _ => HomePage(name: name),
    };

/// Bouton « Se déconnecter » pour les écrans d'accueil livreur / restaurant.
Widget boutonDeconnexion(BuildContext context) => IconButton(
      tooltip: 'Se déconnecter',
      icon: const Icon(Icons.logout),
      onPressed: () async {
        await Session.logout();
        if (context.mounted) _goToLogin(context);
      },
    );

void _goToLogin(BuildContext context) {
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginPage()),
    (_) => false,
  );
}

// -----------------------------------------------------------------------------
// WIDGETS COMMUNS
// -----------------------------------------------------------------------------

class _GlassField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final bool obscure;
  final TextInputType? type;
  final Widget? suffix;
  final TextInputAction? action;
  final ValueChanged<String>? onSubmitted;

  const _GlassField({
    required this.controller,
    required this.hint,
    required this.icon,
    this.obscure = false,
    this.type,
    this.suffix,
    this.action,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: type,
      textInputAction: action,
      onSubmitted: onSubmitted,
      autocorrect: false,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: Icon(icon, color: metaBlue),
        suffixIcon: suffix,
        filled: true,
        fillColor: const Color(0xFFF5F7FB),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFFE3E6EC)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: metaBlue, width: 1.6),
        ),
      ),
    );
  }
}

class _GradientButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool loading;
  final VoidCallback? onPressed;
  final List<Color> colors;

  const _GradientButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.colors = const [metaBlue, metaPurple],
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: enabled ? 1 : 0.55,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: colors),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: colors.first.withValues(alpha: 0.35),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: enabled ? onPressed : null,
            child: SizedBox(
              height: 52,
              child: Center(
                child: loading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: Colors.white,
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) ...[
                            Icon(icon, color: Colors.white),
                            const SizedBox(width: 10),
                          ],
                          Text(
                            label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fond animé : dégradé qui tourne lentement + bulles qui flottent.
class _AnimatedBackground extends StatefulWidget {
  final Widget child;
  const _AnimatedBackground({required this.child});

  @override
  State<_AnimatedBackground> createState() => _AnimatedBackgroundState();
}

class _AnimatedBackgroundState extends State<_AnimatedBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value * 2 * pi;
        final size = MediaQuery.sizeOf(context);
        return Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment(cos(t), sin(t)),
                  end: Alignment(-cos(t), -sin(t)),
                  colors: const [metaBlueDark, metaBlue, metaPurple],
                ),
              ),
            ),
            _bubble(size.width * (0.15 + 0.05 * sin(t)),
                size.height * (0.12 + 0.03 * cos(t)), 140, 0.10),
            _bubble(size.width * (0.75 + 0.06 * cos(t)),
                size.height * (0.25 + 0.04 * sin(t)), 90, 0.12),
            _bubble(size.width * (0.55 + 0.05 * sin(t + 1)),
                size.height * (0.85 + 0.03 * cos(t + 1)), 180, 0.08),
            child!,
          ],
        );
      },
      child: widget.child,
    );
  }

  Widget _bubble(double x, double y, double d, double alpha) {
    return Positioned(
      left: x - d / 2,
      top: y - d / 2,
      child: Container(
        width: d,
        height: d,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: alpha),
        ),
      ),
    );
  }
}

/// Apparition en fondu + glissement vers le haut, avec un délai.
class _FadeSlideIn extends StatelessWidget {
  final Widget child;
  final int delayMs;
  const _FadeSlideIn({required this.child, this.delayMs = 0});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 600 + delayMs),
      curve: Interval(delayMs / (600 + delayMs), 1, curve: Curves.easeOutCubic),
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 30 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner(this.message);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFDECEC),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFD93025)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: Color(0xFFB3261E)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Écran d'erreur avec bouton « Réessayer » ou « Se reconnecter ».
class _ErrorView extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;
  const _ErrorView({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final err = error;
    final authError = err is ApiException && err.isAuthError;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              authError ? Icons.lock_clock : Icons.wifi_off_rounded,
              size: 56,
              color: metaMuted,
            ),
            const SizedBox(height: 14),
            Text(
              _errorText(error),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 15),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: authError ? () => _goToLogin(context) : onRetry,
              icon: Icon(authError ? Icons.login : Icons.refresh),
              label: Text(authError ? 'Se reconnecter' : 'Réessayer'),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// CONNEXION
// -----------------------------------------------------------------------------

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage>
    with SingleTickerProviderStateMixin {
  final _email = TextEditingController();
  final _password = TextEditingController();

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

  bool _loading = true;
  bool _ready = false;
  bool _hasDevice = false;
  bool _bioAvailable = false;
  bool _useEmail = false;
  bool _hidePassword = true;
  String? _savedName;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDevice();
  }

  @override
  void dispose() {
    _pulse.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _loadDevice() async {
    String? name, id, secret, storageError;
    var bio = false;

    try {
      name = await Session.savedName().timeout(const Duration(seconds: 5));
      id = await Session.deviceId().timeout(const Duration(seconds: 5));
      secret = await Session.deviceSecret().timeout(const Duration(seconds: 5));
    } catch (e) {
      storageError = 'Stockage sécurisé indisponible : $e';
    }

    try {
      bio = await biometricAvailable().timeout(const Duration(seconds: 5));
    } catch (_) {
      bio = false;
    }

    if (!mounted) return;
    setState(() {
      _savedName = name;
      _hasDevice = id != null && secret != null;
      _bioAvailable = bio;
      _useEmail = !(_hasDevice && _bioAvailable);
      _error = storageError;
      _loading = false;
      _ready = true;
    });
  }

  void _openHome(String name, String? role) {
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 450),
        pageBuilder: (_, _, _) => pageAccueil(role, name),
        transitionsBuilder: (_, anim, _, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Future<void> _saveSession(Map<String, dynamic> result) async {
    final name = result['user']?['nom']?.toString();
    final token = result['token']?.toString();
    if (name == null || token == null || token.isEmpty) {
      throw const ApiException('Réponse de connexion invalide.');
    }
    final role = result['user']?['role']?.toString() ?? 'client';
    await Session.saveUser(name, token, role: role);
    if (mounted) _openHome(name, role);
  }

  Future<void> _loginBiometric() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      if (!await biometricGate()) {
        throw const ApiException('Biométrie annulée ou non disponible.');
      }

      final id = await Session.deviceId();
      final secret = await Session.deviceSecret();
      if (id == null || secret == null) {
        throw const ApiException(
          'Aucun appareil enregistré. Connectez-vous avec votre e-mail.',
        );
      }

      Map<String, dynamic> result;
      try {
        result = await ApiService.loginWithDevice(
          deviceId: id,
          deviceSecret: secret,
        );
      } on ApiException catch (e) {
        final savedToken = await Session.token();
        if (e.statusCode != 401 || savedToken == null) rethrow;

        await ApiService.registerDevice(
          deviceId: id,
          deviceSecret: secret,
          token: savedToken,
        );
        result = await ApiService.loginWithDevice(
          deviceId: id,
          deviceSecret: secret,
        );
      }

      await _saveSession(result);
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loginEmail() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Saisissez votre e-mail et votre mot de passe.');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await ApiService.login(email: email, password: password);
      final token = result['token']?.toString();

      // Active l'empreinte sur ce téléphone pour les prochaines connexions.
      if (!kIsWeb && token != null && token.isNotEmpty && _bioAvailable) {
        try {
          final id = await Session.deviceId() ??
              await androidHardwareId() ??
              newDeviceId();
          final secret = await Session.deviceSecret() ?? _randomHex(32);
          await ApiService.registerDevice(
            deviceId: id,
            deviceSecret: secret,
            token: token,
          );
          await Session.saveDevice(id, secret);
        } catch (_) {
          // Pas bloquant : la connexion par e-mail reste valable.
        }
      }

      await _saveSession(result);
    } on ApiException catch (e) {
      if (e.statusCode == 403 && mounted) {
        // Compte restaurant pas encore validé : on demande le code reçu.
        setState(() => _loading = false);
        final id = kIsWeb
            ? null
            : await Session.deviceId() ?? await androidHardwareId();
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => VerificationEmailPage(
              email: email,
              deviceId: id,
              deviceSecret: id == null ? null : _randomHex(32),
              renvoyerAuDemarrage: true,
            ),
          ),
        );
        return;
      }
      if (mounted) setState(() => _error = _errorText(e));
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canUseBio = _hasDevice && _bioAvailable;

    return Scaffold(
      body: _AnimatedBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  children: [
                    _FadeSlideIn(
                      child: Column(
                        children: [
                          Container(
                            width: 84,
                            height: 84,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(26),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.restaurant_menu_rounded,
                              size: 44,
                              color: metaBlue,
                            ),
                          ),
                          const SizedBox(height: 18),
                          const Text(
                            'Comparateur',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 36,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -1,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _savedName != null
                                ? 'Bon retour, $_savedName 👋'
                                : 'Les meilleurs prix des restaurants de Tunis',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 32),
                    _FadeSlideIn(
                      delayMs: 200,
                      child: Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.15),
                              blurRadius: 30,
                              offset: const Offset(0, 14),
                            ),
                          ],
                        ),
                        child: !_ready
                            ? const Padding(
                                padding: EdgeInsets.all(30),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (canUseBio) ...[
                                    SegmentedButton<bool>(
                                      segments: const [
                                        ButtonSegment(
                                          value: false,
                                          icon: Icon(Icons.fingerprint),
                                          label: Text('Empreinte'),
                                        ),
                                        ButtonSegment(
                                          value: true,
                                          icon: Icon(Icons.alternate_email),
                                          label: Text('E-mail'),
                                        ),
                                      ],
                                      selected: {_useEmail},
                                      onSelectionChanged: _loading
                                          ? null
                                          : (s) => setState(() {
                                                _useEmail = s.first;
                                                _error = null;
                                              }),
                                    ),
                                    const SizedBox(height: 20),
                                  ],
                                  AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 350),
                                    transitionBuilder: (child, anim) =>
                                        FadeTransition(
                                      opacity: anim,
                                      child: SizeTransition(
                                        sizeFactor: anim,
                                        child: child,
                                      ),
                                    ),
                                    child: _useEmail || !canUseBio
                                        ? _emailForm()
                                        : _biometricPanel(),
                                  ),
                                  if (_error != null) ...[
                                    const SizedBox(height: 16),
                                    _ErrorBanner(_error!),
                                  ],
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    _FadeSlideIn(
                      delayMs: 400,
                      child: TextButton(
                        onPressed: _loading
                            ? null
                            : () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const RegisterPage(),
                                  ),
                                ),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                        ),
                        child: const Text.rich(
                          TextSpan(
                            text: 'Pas encore de compte ? ',
                            children: [
                              TextSpan(
                                text: 'Créer un compte',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  decoration: TextDecoration.underline,
                                  decorationColor: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _biometricPanel() {
    return Column(
      key: const ValueKey('bio'),
      children: [
        GestureDetector(
          onTap: _loading ? null : _loginBiometric,
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, child) {
              final v = Curves.easeInOut.transform(_pulse.value);
              return Container(
                width: 110,
                height: 110,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [metaBlue, metaPurple],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: metaBlue.withValues(alpha: 0.25 + 0.25 * v),
                      blurRadius: 12 + 18 * v,
                      spreadRadius: 2 + 8 * v,
                    ),
                  ],
                ),
                child: child,
              );
            },
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(38),
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.fingerprint, size: 62, color: Colors.white),
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          'Touchez pour vous connecter',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        const Text(
          'Empreinte digitale ou Face ID',
          style: TextStyle(color: metaMuted),
        ),
      ],
    );
  }

  Widget _emailForm() {
    return Column(
      key: const ValueKey('email'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GlassField(
          controller: _email,
          hint: 'Adresse e-mail',
          icon: Icons.alternate_email,
          type: TextInputType.emailAddress,
          action: TextInputAction.next,
        ),
        const SizedBox(height: 12),
        _GlassField(
          controller: _password,
          hint: 'Mot de passe',
          icon: Icons.lock_outline,
          obscure: _hidePassword,
          action: TextInputAction.done,
          onSubmitted: (_) => _loginEmail(),
          suffix: IconButton(
            icon: Icon(
              _hidePassword ? Icons.visibility_off : Icons.visibility,
              color: metaMuted,
            ),
            onPressed: () => setState(() => _hidePassword = !_hidePassword),
          ),
        ),
        const SizedBox(height: 18),
        _GradientButton(
          label: 'Se connecter',
          icon: Icons.login_rounded,
          loading: _loading,
          onPressed: _loginEmail,
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// INSCRIPTION
// -----------------------------------------------------------------------------

class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  int? _restaurantId; // restaurant choisi (compte restaurant)
  late final Future<List<dynamic>> _restaurantsLibres =
      ApiService.restaurantsInscription();

  String _role = 'client';
  bool _loading = false;
  bool _hidePassword = true;
  String? _error;

  static const _minPassword = 8; // identique au serveur

  static const _descriptions = {
    'client': 'Commandez dans les restaurants et faites-vous livrer.',
    'livreur': 'Recevez les commandes proches de vous et livrez-les.',
    'restaurant': 'Recevez les commandes de votre restaurant. Un code de validation sera envoyé à votre e-mail.',
  };

  Future<void> _register() async {
    final name = _name.text.trim();
    final email = _email.text.trim();
    final password = _password.text;

    if (name.isEmpty || email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Remplissez tous les champs.');
      return;
    }
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      setState(() => _error = 'Adresse e-mail invalide.');
      return;
    }
    if (password.length < _minPassword) {
      setState(() => _error =
          'Le mot de passe doit contenir $_minPassword caractères minimum.');
      return;
    }
    if (_role == 'restaurant' && _restaurantId == null) {
      setState(() => _error = 'Choisissez votre restaurant.');
      return;
    }
    if (kIsWeb || !await biometricAvailable()) {
      setState(() {
        _error =
            'Pour créer un compte, utilisez l’application sur un téléphone avec une empreinte ou Face ID configurée.';
      });
      return;
    }

    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      if (!await biometricGate()) {
        throw const ApiException('Authentification biométrique annulée.');
      }

      final deviceId = await registrationDeviceId();
      final deviceSecret = _randomHex(32);

      final response = await ApiService.register(
        name: name,
        email: email,
        password: password,
        deviceId: deviceId,
        role: _role,
        restaurantId: _role == 'restaurant' ? _restaurantId : null,
      );

      // Compte restaurant : il faut d'abord valider l'e-mail avec le code reçu.
      if (response['verification_requise'] == true) {
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => VerificationEmailPage(
              email: response['email']?.toString() ?? email,
              deviceId: deviceId,
              deviceSecret: deviceSecret,
            ),
          ),
        );
        return;
      }

      final actualName = response['user']?['nom']?.toString();
      final token = response['token']?.toString();
      if (actualName == null || token == null || token.isEmpty) {
        throw const ApiException('Réponse d’inscription invalide.');
      }

      final role = response['user']?['role']?.toString() ?? _role;
      await Session.saveUser(actualName, token, role: role);
      await ApiService.registerDevice(
        deviceId: deviceId,
        deviceSecret: deviceSecret,
        token: token,
      );
      await Session.saveDevice(deviceId, deviceSecret);

      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => pageAccueil(role, actualName)),
        (_) => false,
      );
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Liste des restaurants avec recherche, dans une feuille du bas.
  Future<void> _choisirRestaurant(List<Map> restos) async {
    final choisi = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        var filtre = '';
        return StatefulBuilder(
          builder: (context, setSheet) {
            final liste = restos
                .where((r) => (r['nom']?.toString() ?? '')
                    .toLowerCase()
                    .contains(filtre.toLowerCase()))
                .toList();
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(context).size.height * 0.7,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: TextField(
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: 'Rechercher votre restaurant',
                          prefixIcon: Icon(Icons.search),
                        ),
                        onChanged: (v) => setSheet(() => filtre = v),
                      ),
                    ),
                    Expanded(
                      child: liste.isEmpty
                          ? const Center(
                              child: Text('Aucun restaurant disponible.',
                                  style: TextStyle(color: metaMuted)))
                          : ListView.builder(
                              itemCount: liste.length,
                              itemBuilder: (_, i) {
                                final r = liste[i];
                                return ListTile(
                                  leading: const Icon(Icons.store,
                                      color: metaBlue),
                                  title: Text(r['nom']?.toString() ?? ''),
                                  subtitle: r['ville'] == null
                                      ? null
                                      : Text(r['ville'].toString()),
                                  onTap: () => Navigator.pop(
                                      sheetContext, (r['id'] as num).toInt()),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (choisi != null && mounted) {
      setState(() {
        _restaurantId = choisi;
        _error = null;
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: _AnimatedBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _FadeSlideIn(
                  child: Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Créer un compte',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'C’est rapide et gratuit.',
                          style: TextStyle(color: metaMuted),
                        ),
                        const SizedBox(height: 18),
                        // ----- Type de compte -----
                        const Text('Je suis…',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 8),
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: 'client', label: Text('Client'), icon: Icon(Icons.person_outline)),
                            ButtonSegment(value: 'livreur', label: Text('Livreur'), icon: Icon(Icons.delivery_dining)),
                            ButtonSegment(value: 'restaurant', label: Text('Restaurant'), icon: Icon(Icons.store)),
                          ],
                          selected: {_role},
                          onSelectionChanged: (v) => setState(() {
                            _role = v.first;
                            _error = null;
                          }),
                        ),
                        const SizedBox(height: 6),
                        Text(_descriptions[_role]!,
                            style: const TextStyle(color: metaMuted, fontSize: 12.5)),
                        const SizedBox(height: 16),
                        _GlassField(
                          controller: _name,
                          hint: 'Nom complet',
                          icon: Icons.person_outline,
                          action: TextInputAction.next,
                        ),
                        const SizedBox(height: 12),
                        _GlassField(
                          controller: _email,
                          hint: 'Adresse e-mail',
                          icon: Icons.alternate_email,
                          type: TextInputType.emailAddress,
                          action: TextInputAction.next,
                        ),
                        const SizedBox(height: 12),
                        _GlassField(
                          controller: _password,
                          hint: 'Mot de passe ($_minPassword caractères minimum)',
                          icon: Icons.lock_outline,
                          obscure: _hidePassword,
                          action: TextInputAction.done,
                          onSubmitted: (_) => _register(),
                          suffix: IconButton(
                            icon: Icon(
                              _hidePassword
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                              color: metaMuted,
                            ),
                            onPressed: () =>
                                setState(() => _hidePassword = !_hidePassword),
                          ),
                        ),
                        if (_role == 'restaurant') ...[
                          const SizedBox(height: 12),
                          FutureBuilder<List<dynamic>>(
                            future: _restaurantsLibres,
                            builder: (context, snap) {
                              if (snap.hasError) {
                                return const Text(
                                  'Impossible de charger la liste des restaurants.',
                                  style: TextStyle(color: Colors.red),
                                );
                              }
                              if (!snap.hasData) {
                                return const Center(
                                    child: CircularProgressIndicator());
                              }
                              final restos = snap.data!
                                  .whereType<Map>()
                                  .toList();
                              String? nomChoisi;
                              for (final r in restos) {
                                if ((r['id'] as num).toInt() == _restaurantId) {
                                  nomChoisi = r['nom']?.toString();
                                }
                              }
                              return InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => _choisirRestaurant(restos),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF5F7FB),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: const Color(0xFFE3E6EC)),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.store, color: metaBlue),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          nomChoisi ?? 'Votre restaurant',
                                          style: TextStyle(
                                            color: nomChoisi == null
                                                ? metaMuted
                                                : Colors.black87,
                                          ),
                                        ),
                                      ),
                                      const Icon(Icons.chevron_right,
                                          color: metaMuted),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          _ErrorBanner(_error!),
                        ],
                        const SizedBox(height: 20),
                        _GradientButton(
                          label: 'Créer le compte',
                          icon: Icons.fingerprint,
                          loading: _loading,
                          colors: const [metaGreen, Color(0xFF2E9E1F)],
                          onPressed: _register,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// VALIDATION DE L'E-MAIL (comptes restaurant)
// -----------------------------------------------------------------------------

class VerificationEmailPage extends StatefulWidget {
  final String email;
  final String? deviceId;
  final String? deviceSecret;
  final bool renvoyerAuDemarrage;

  const VerificationEmailPage({
    super.key,
    required this.email,
    this.deviceId,
    this.deviceSecret,
    this.renvoyerAuDemarrage = false,
  });

  @override
  State<VerificationEmailPage> createState() => _VerificationEmailPageState();
}

class _VerificationEmailPageState extends State<VerificationEmailPage> {
  final _code = TextEditingController();
  bool _loading = false;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    if (widget.renvoyerAuDemarrage) _renvoyer();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _valider() async {
    final code = _code.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'Saisissez le code à 6 chiffres.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _info = null;
    });
    try {
      final result =
          await ApiService.verifierEmail(email: widget.email, code: code);
      final token = result['token']?.toString();
      final name = result['user']?['nom']?.toString();
      if (token == null || token.isEmpty || name == null) {
        throw const ApiException('Réponse de validation invalide.');
      }
      final role = result['user']?['role']?.toString() ?? 'restaurant';
      await Session.saveUser(name, token, role: role);

      // Active l'empreinte sur ce téléphone.
      final id = widget.deviceId;
      final secret = widget.deviceSecret;
      if (id != null && secret != null) {
        try {
          await ApiService.registerDevice(
              deviceId: id, deviceSecret: secret, token: token);
          await Session.saveDevice(id, secret);
        } catch (_) {
          // Pas bloquant : la connexion par e-mail reste possible.
        }
      }

      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => pageAccueil(role, name)),
        (_) => false,
      );
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _renvoyer() async {
    setState(() {
      _error = null;
      _info = null;
    });
    try {
      await ApiService.renvoyerCode(widget.email);
      if (mounted) setState(() => _info = 'Un nouveau code a été envoyé.');
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: _AnimatedBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _FadeSlideIn(
                  child: Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Icon(Icons.alternate_email,
                            size: 48, color: metaBlue),
                        const SizedBox(height: 12),
                        const Text(
                          'Validez votre e-mail',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 22, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Saisissez le code à 6 chiffres envoyé à\n${widget.email}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: metaMuted),
                        ),
                        const SizedBox(height: 18),
                        _GlassField(
                          controller: _code,
                          hint: 'Code à 6 chiffres',
                          icon: Icons.lock_outline,
                          type: TextInputType.number,
                          action: TextInputAction.done,
                          onSubmitted: (_) => _valider(),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          _ErrorBanner(_error!),
                        ],
                        if (_info != null) ...[
                          const SizedBox(height: 14),
                          Text(_info!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: metaGreen)),
                        ],
                        const SizedBox(height: 20),
                        _GradientButton(
                          label: 'Valider',
                          icon: Icons.check_circle_outline,
                          loading: _loading,
                          colors: const [metaGreen, Color(0xFF2E9E1F)],
                          onPressed: _valider,
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _loading ? null : _renvoyer,
                          child: const Text('Renvoyer le code'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// ACCUEIL
// -----------------------------------------------------------------------------

class HomePage extends StatelessWidget {
  final String name;

  const HomePage({super.key, required this.name});

  Future<void> _logout(BuildContext context) async {
    await Session.logout();
    if (!context.mounted) return;
    _goToLogin(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: const Text('Comparateur Tunis'),
        actions: [
          IconButton(
            tooltip: 'Se déconnecter',
            icon: const Icon(Icons.logout),
            onPressed: () => _logout(context),
          ),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _FadeSlideIn(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Bienvenue, $name 👋',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Comparez les prix des plats autour de vous.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: metaMuted),
                ),
                const SizedBox(height: 28),
                _GradientButton(
                  label: 'Voir les restaurants',
                  icon: Icons.restaurant,
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RestaurantsPage()),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const MesCommandesPage()),
                  ),
                  icon: const Icon(Icons.receipt_long),
                  label: const Text('Mes commandes'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// CARTE PRODUIT : image en haut, nom, prix en bas
// -----------------------------------------------------------------------------

class ProductCard extends StatelessWidget {
  final Map<String, dynamic> product;
  final VoidCallback? onCompare;
  final VoidCallback? onTap; // ouvre la page produit
  final double? width;

  const ProductCard({
    super.key,
    required this.product,
    this.onCompare,
    this.onTap,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    final name = product['nom']?.toString() ?? '—';
    final category = product['categorie']?.toString() ?? '';
    final image = product['image_url']?.toString() ?? '';
    final available = product['disponible'] == null ||
        product['disponible'] == 1 ||
        product['disponible'] == true;

    return SizedBox(
      width: width,
      child: Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFE6E8EC)),
        ),
        child: InkWell(
          onTap: onTap ?? onCompare,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Image
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    image.startsWith('http')
                        ? Image.network(
                            image,
                            fit: BoxFit.cover,
                            loadingBuilder: (context, child, progress) =>
                                progress == null
                                    ? child
                                    : const _ImagePlaceholder(loading: true),
                            errorBuilder: (_, _, _) =>
                                const _ImagePlaceholder(),
                          )
                        : const _ImagePlaceholder(),
                    if (category.isNotEmpty)
                      Positioned(
                        left: 8,
                        top: 8,
                        right: 8,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              category,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (!available)
                      Container(
                        color: Colors.white.withValues(alpha: 0.6),
                        alignment: Alignment.center,
                        child: const Text(
                          'Indisponible',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                  ],
                ),
              ),
              // Nom + prix
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            formatPrice(product['prix']),
                            style: const TextStyle(
                              color: metaGreen,
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (onTap != null)
                          const Icon(
                            Icons.add_circle,
                            size: 22,
                            color: metaBlue,
                          )
                        else if (onCompare != null)
                          const Icon(
                            Icons.compare_arrows_rounded,
                            size: 20,
                            color: metaBlue,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImagePlaceholder extends StatelessWidget {
  final bool loading;
  const _ImagePlaceholder({this.loading = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE8EEFB), Color(0xFFF3EEFF)],
        ),
      ),
      alignment: Alignment.center,
      child: loading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.fastfood_rounded,
              size: 36, color: Color(0xFF9AA8C7)),
    );
  }
}

// -----------------------------------------------------------------------------
// COMPARAISON DE PRIX (feuille du bas)
// -----------------------------------------------------------------------------

void showCompareSheet(BuildContext context, String product) {
  if (product.isEmpty) return;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
      ),
      child: FutureBuilder<List<dynamic>>(
        future: ApiService.compare(product),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 180,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            return SizedBox(
              height: 260,
              child: _ErrorView(
                error: snapshot.error!,
                onRetry: () {
                  Navigator.pop(sheetContext);
                  showCompareSheet(context, product);
                },
              ),
            );
          }

          final results = snapshot.data ?? [];
          if (results.isEmpty) {
            return const SizedBox(
              height: 180,
              child: Center(child: Text('Aucun prix à comparer.')),
            );
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              children: [
                Text(
                  'Prix de « $product »',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Text(
                  'Du moins cher au plus cher',
                  style: TextStyle(color: metaMuted),
                ),
                const SizedBox(height: 12),
                ...results.asMap().entries.map((entry) {
                  final best = entry.key == 0;
                  final row = entry.value as Map<String, dynamic>;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: best ? const Color(0xFFEAF7E6) : metaBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      leading: Icon(
                        best ? Icons.emoji_events : Icons.store,
                        color: best ? metaGreen : metaMuted,
                      ),
                      title: Text(row['restaurant']?.toString() ?? '—'),
                      subtitle: Text(row['ville']?.toString() ?? ''),
                      trailing: Text(
                        formatPrice(row['prix']),
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: best ? metaGreen : null,
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          );
        },
      ),
    ),
  );
}

// -----------------------------------------------------------------------------
// RESTAURANTS
// -----------------------------------------------------------------------------

class RestaurantsPage extends StatefulWidget {
  const RestaurantsPage({super.key});

  @override
  State<RestaurantsPage> createState() => _RestaurantsPageState();
}

class _RestaurantsPageState extends State<RestaurantsPage> {
  final _search = TextEditingController();
  late Future<List<dynamic>> _future;

  @override
  void initState() {
    super.initState();
    _future = ApiService.restaurants();
  }

  Future<void> _reload() {
    final future = ApiService.restaurants(query: _search.text.trim());
    setState(() => _future = future);
    return future.then((_) {}, onError: (_) {});
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: const Text('Restaurants & Menus'),
      ),
      body: Column(
        children: [
          Container(
            color: metaBlue,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: TextField(
              controller: _search,
              onSubmitted: (_) => _reload(),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Rechercher un restaurant, une cuisine…',
                filled: true,
                fillColor: Colors.white,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  onPressed: _reload,
                  icon: const Icon(Icons.arrow_forward),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<dynamic>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return _ErrorView(error: snapshot.error!, onRetry: _reload);
                }

                final restaurants = snapshot.data ?? [];
                if (restaurants.isEmpty) {
                  return const Center(child: Text('Aucun restaurant trouvé.'));
                }

                return RefreshIndicator(
                  onRefresh: _reload,
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    itemCount: restaurants.length,
                    itemBuilder: (context, index) => _FadeSlideIn(
                      delayMs: min(index, 6) * 60,
                      child: _RestaurantSection(
                        restaurant: restaurants[index] as Map<String, dynamic>,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RestaurantSection extends StatelessWidget {
  final Map<String, dynamic> restaurant;
  const _RestaurantSection({required this.restaurant});

  void _openDetail(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RestaurantDetailPage(
          id: (restaurant['id'] as num).toInt(),
          name: restaurant['nom']?.toString() ?? '—',
        ),
      ),
    );
  }

  /// Page produit ; si l'utilisateur ajoute au panier, on passe à la commande.
  Future<void> _ouvrirProduit(
    BuildContext context,
    Map<String, dynamic> produit,
    List<dynamic> produits,
  ) async {
    final ajouts = await Navigator.push<Map<int, int>>(
      context,
      MaterialPageRoute(
        builder: (_) => ProduitPage(produit: produit, produitsRestaurant: produits),
      ),
    );
    if (ajouts == null || ajouts.isEmpty || !context.mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CommandePage(
          restaurantId: (restaurant['id'] as num).toInt(),
          restaurantName: restaurant['nom']?.toString() ?? '—',
          produits: produits,
          panier: ajouts,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cuisine = (restaurant['type_cuisine'] ?? '').toString();
    final city = (restaurant['ville'] ?? '').toString();
    final subtitle = [cuisine, city].where((v) => v.isNotEmpty).join(' · ');
    final note = num.tryParse(restaurant['note']?.toString() ?? '');
    final List<dynamic> produits = restaurant['produits'] ?? [];

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      padding: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // En-tête du restaurant
          ListTile(
            contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 0),
            onTap: () => _openDetail(context),
            leading: const CircleAvatar(
              backgroundColor: Color(0xFFE8F0FE),
              radius: 22,
              child: Icon(Icons.restaurant, color: metaBlue),
            ),
            title: Text(
              restaurant['nom']?.toString() ?? '—',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
            subtitle: Text(
              [
                if (subtitle.isNotEmpty) subtitle,
                '${produits.length} produit${produits.length > 1 ? 's' : ''}',
              ].join(' · '),
              style: const TextStyle(color: metaMuted, fontSize: 13),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (note != null && note > 0) ...[
                  const Icon(Icons.star_rounded, color: Colors.amber, size: 20),
                  Text(
                    note.toString(),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
                const Icon(Icons.chevron_right, color: metaMuted),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Produits en cartes : image en haut, prix en bas
          if (produits.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Aucun produit disponible actuellement.',
                style: TextStyle(color: metaMuted, fontStyle: FontStyle.italic),
              ),
            )
          else
            SizedBox(
              height: 215,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                itemCount: produits.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, i) {
                  final p = produits[i] as Map<String, dynamic>;
                  return ProductCard(
                    width: 150,
                    product: p,
                    onTap: () => _ouvrirProduit(context, p, produits),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// DÉTAIL RESTAURANT
// -----------------------------------------------------------------------------

class RestaurantDetailPage extends StatefulWidget {
  final int id;
  final String name;

  const RestaurantDetailPage({super.key, required this.id, required this.name});

  @override
  State<RestaurantDetailPage> createState() => _RestaurantDetailPageState();
}

class _RestaurantDetailPageState extends State<RestaurantDetailPage> {
  Map<String, dynamic>? _detail;
  List<dynamic> _products = [];
  Object? _error;
  bool _loading = true;

  /// Panier du restaurant : produit_id -> quantité (partagé avec CommandePage).
  final Map<int, int> _panier = {};

  int get _nbArticles => _panier.values.fold(0, (s, q) => s + q);

  num get _totalPanier {
    num t = 0;
    for (final p in _products) {
      final q = _panier[(p['id'] as num).toInt()] ?? 0;
      if (q > 0) t += (num.tryParse(p['prix'].toString()) ?? 0) * q;
    }
    return t;
  }

  Future<void> _ouvrirProduit(Map<String, dynamic> produit) async {
    final ajouts = await Navigator.push<Map<int, int>>(
      context,
      MaterialPageRoute(
        builder: (_) => ProduitPage(produit: produit, produitsRestaurant: _products),
      ),
    );
    if (ajouts == null || !mounted) return;
    setState(() => fusionnerPanier(_panier, ajouts));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Ajouté au panier'), duration: Duration(seconds: 1)),
    );
  }

  Future<void> _ouvrirCommande() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CommandePage(
          restaurantId: widget.id,
          restaurantName: widget.name,
          produits: _products,
          panier: _panier,
        ),
      ),
    );
    if (mounted) setState(() {}); // le panier a pu être modifié
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await ApiService.restaurantDetail(widget.id);
      final products = await ApiService.productsOf(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _products = products;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _openMap() async {
    final latitude = _detail?['latitude'];
    final longitude = _detail?['longitude'];
    if (latitude == null || longitude == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Position du restaurant inconnue.')),
      );
      return;
    }

    final uri = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude',
    );

    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible d’ouvrir la carte.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cuisine = (_detail?['type_cuisine'] ?? '').toString();
    final city = (_detail?['ville'] ?? '').toString();

    return Scaffold(
      backgroundColor: metaBg,
      appBar: AppBar(
        backgroundColor: metaBlue,
        foregroundColor: Colors.white,
        title: Text(widget.name),
      ),
      floatingActionButton: _loading || _error != null || _products.isEmpty || _nbArticles == 0
          ? null
          : FloatingActionButton.extended(
              backgroundColor: metaGreen,
              foregroundColor: Colors.white,
              onPressed: _ouvrirCommande,
              icon: Icon(_nbArticles > 0 ? Icons.shopping_cart : Icons.delivery_dining),
              label: Text(_nbArticles > 0
                  ? 'Panier ($_nbArticles) · ${formatPrice(_totalPanier)}'
                  : 'Commander en livraison'),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorView(error: _error!, onRetry: _load)
              : CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Container(
                        color: Colors.white,
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (cuisine.isNotEmpty)
                                    Text(
                                      cuisine,
                                      style: const TextStyle(color: metaMuted),
                                    ),
                                  if (city.isNotEmpty)
                                    Row(
                                      children: [
                                        const Icon(Icons.place,
                                            size: 16, color: metaMuted),
                                        const SizedBox(width: 4),
                                        Flexible(child: Text(city)),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _openMap,
                              icon: const Icon(Icons.directions),
                              label: const Text('Itinéraire'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SliverPadding(
                      padding: EdgeInsets.fromLTRB(16, 18, 16, 10),
                      sliver: SliverToBoxAdapter(
                        child: Text(
                          'Menu',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    if (_products.isEmpty)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('Aucun produit pour ce restaurant.'),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
                        sliver: SliverGrid(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 200,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.72,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (context, i) {
                              final p = _products[i] as Map<String, dynamic>;
                              return ProductCard(
                                product: p,
                                onTap: () => _ouvrirProduit(p),
                              );
                            },
                            childCount: _products.length,
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
