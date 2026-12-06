// Olympus Mont Systems LLC - ControlMiles
// lib/services/auth_service.dart - PRODUCTION READY

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AuthService {
  final SupabaseClient _supabase = Supabase.instance.client;

  // Iniciar sesión con Email y Contraseña
  Future<void> signIn(String email, String password) async {
    try {
      await _supabase.auth.signInWithPassword(
        email: email,
        password: password,
      );
    } on AuthException catch (e) {
      // Error específico de Supabase Auth (ej: credenciales inválidas)
      throw Exception(e.message);
    } catch (e) {
      throw Exception("Login failed: ${e.toString()}");
    }
  }

  // Fleet driver ID login (explicit user request, 2026-09-17): a
  // fleet_driver account logs in with their CM-D#### id instead of email
  // -- Supabase Auth itself only ever authenticates by email, so
  // resolve-driver-login is the server-side translation layer (never
  // exposes which email a display_id maps to, does the real password
  // check itself, see its own header comment for the enumeration/rate-
  // limit reasoning). This just hands the resulting token pair to the
  // local SDK -- setSession() with BOTH tokens hydrates a real session
  // immediately, without a second network round-trip to refresh one.
  Future<void> signInWithDriverId(String displayId, String password) async {
    try {
      final response = await _supabase.functions.invoke(
        'resolve-driver-login',
        body: {'display_id': displayId, 'password': password},
      );

      final data = response.data;
      if (data is! Map || data['access_token'] == null || data['refresh_token'] == null) {
        throw Exception('Invalid driver ID or password');
      }

      await _supabase.auth.setSession(
        data['refresh_token'] as String,
        accessToken: data['access_token'] as String,
      );
    } on AuthException catch (e) {
      throw Exception(e.message);
    } on FunctionsHttpException catch (e) {
      // The edge function's real 401 error body -- functions.invoke throws
      // for any non-2xx status rather than returning it, so this (not the
      // inline check above) is what actually catches an invalid driver
      // ID/password in practice. Same generic message regardless of the
      // underlying reason, matching resolve-driver-login's own
      // enumeration-resistance contract (see its header comment).
      final details = e.details;
      final message = (details is Map ? details['error'] as String? : null) ?? 'Invalid driver ID or password';
      throw Exception(message);
    } catch (e) {
      if (e is Exception) rethrow;
      throw Exception('Login failed: ${e.toString()}');
    }
  }

  // Crear cuenta con Email y Contraseña + Metadatos
  // BUG FIX (pedido explícito): antes, si no llegaba firstName, se
  // fabricaba uno con el prefijo del email (split_part) -- el signup real
  // ni pedía nombre, así que SIEMPRE caía en ese fallback. El badge de
  // saludo del Dashboard terminaba mostrando "alsoler26" en vez de un
  // nombre real. Ahora login_screen.dart pide el nombre en el formulario
  // de registro y lo manda acá -- se quita el fallback fabricado, ya no
  // hace falta.
  // BUG FIX (pedido explícito): el registro solo pedía first_name --
  // last_name/full_name existen en public.profiles desde antes (los usa
  // profile_screen.dart al editar, y reports_screen.dart los lee para el
  // nombre legal en el PDF), pero nunca se poblaban al registrarse, solo
  // si el usuario después visitaba Profile y los llenaba a mano. Ahora se
  // piden los dos en el mismo formulario de registro.
  Future<void> signUp(String email, String password, {String? firstName, String? lastName}) async {
    AuthResponse res;
    try {
      res = await _supabase.auth.signUp(
        email: email,
        password: password,
        // ENVIAR METADATOS: Esto ayuda a que el Trigger de la DB
        // cree el perfil con el nombre correcto desde el segundo 1.
        data: {
          'first_name': firstName ?? '',
          'last_name': lastName ?? '',
        },
      );
    } on AuthException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      throw Exception("Registration failed: ${e.toString()}");
    }
    // Silent failure found live (2026-09-30): signing up with an email that
    // already has an account returns no error -- Supabase answers with a
    // user that has no identities, to avoid revealing which emails exist --
    // and the app carried on as if the account had been created. Surface it
    // as "already registered" (AppError 401) so the person signs in instead.
    if (res.user != null && (res.user!.identities?.isEmpty ?? false)) {
      throw Exception('Email already registered');
    }
  }

  // ════════════════════════════════════════════════════════════
  // PASSWORD RESET (pedido explícito) — decisión: código OTP de 6 dígitos
  // por email, NO magic link. El proyecto no tiene deep-linking nativo
  // configurado hoy (sin app_links, sin intent-filter en Android, sin
  // URL scheme en iOS, sin Redirect URLs en el Dashboard de Supabase), y
  // agregar todo eso para el primer beta cerrado es más riesgo del que
  // vale la pena. verifyOTP con type: recovery no necesita nada de eso.
  //
  // Requiere UN paso manual en el Dashboard de Supabase (no lo puedo
  // hacer yo vía SQL/migración): Authentication → Email Templates →
  // Reset Password → agregar {{ .Token }} al cuerpo del email para que
  // llegue el código de 6 dígitos, no solo el link.
  // ════════════════════════════════════════════════════════════

  /// Chequeo previo al paso 1 (explicit user requirement, 2026-09-04): si
  /// el email no tiene cuenta en ControlMiles, NO se manda ningún correo --
  /// la pantalla muestra un aviso in-app en su lugar. Va contra la práctica
  /// estándar de Supabase (resetPasswordForEmail responde igual exista o no
  /// el email, justo para evitar que alguien pueda enumerar cuentas reales
  /// probando emails al azar) -- decisión explícita del usuario, no un
  /// descuido; el tradeoff de seguridad real está documentado en el propio
  /// edge function (supabase/functions/check-email-exists/index.ts).
  /// Falla ABIERTO hacia "sí existe" si el chequeo mismo falla (red caída,
  /// rate limit, etc.) -- así un problema de este chequeo nunca le bloquea
  /// a un usuario real la posibilidad de resetear su contraseña.
  Future<bool> emailHasAccount(String email) async {
    try {
      final response = await _supabase.functions.invoke(
        'check-email-exists',
        body: {'email': email.trim()},
      );
      final data = response.data;
      if (data is Map && data['exists'] is bool) {
        return data['exists'] as bool;
      }
      return true;
    } catch (e) {
      return true;
    }
  }

  /// Paso 1: pide a Supabase que envíe el código de reseteo al email.
  Future<void> requestPasswordReset(String email) async {
    try {
      await _supabase.auth.resetPasswordForEmail(email);
    } on AuthException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      throw Exception('Password reset request failed: ${e.toString()}');
    }
  }

  /// Paso 2: verifica el código de 6 dígitos que llegó por email. Si es
  /// válido, Supabase abre una sesión de recuperación (recovery session)
  /// que habilita el paso 3 sin haber iniciado sesión normalmente.
  Future<void> verifyPasswordResetCode(String email, String code) async {
    try {
      await _supabase.auth.verifyOTP(
        email: email,
        token: code,
        type: OtpType.recovery,
      );
    } on AuthException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      throw Exception('Invalid or expired code: ${e.toString()}');
    }
  }

  /// Paso 3: con la sesión de recuperación ya activa (post paso 2), fija
  /// la nueva contraseña.
  Future<void> updatePassword(String newPassword) async {
    try {
      await _supabase.auth.updateUser(
        UserAttributes(password: newPassword),
      );
    } on AuthException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      throw Exception('Password update failed: ${e.toString()}');
    }
  }

  // ════════════════════════════════════════════════════════════
  // ACCOUNT DELETION (pedido explícito). Borrar de auth.users requiere
  // la service role key -- el cliente jamás la tiene, así que esto pasa
  // por la Edge Function delete-account (supabase/functions/delete-
  // account/index.ts), que verifica el JWT del que llama y solo puede
  // borrar SU PROPIA cuenta. Verificado en DB antes de escribir la
  // función: profiles.id -> auth.users(id) ON DELETE CASCADE, y de ahí
  // en cascada vehicles, sessions, session_sections, audit_events,
  // vehicle_maintenance_records, reports, etc. -- un solo delete limpia
  // todo.
  // ════════════════════════════════════════════════════════════
  Future<void> deleteAccount() async {
    try {
      final res = await _supabase.functions.invoke('delete-account');

      final body = res.data;
      final ok = body is Map && body['success'] == true;
      if (!ok) {
        final msg = (body is Map ? body['error'] as String? : null) ??
            'Account deletion failed';
        throw Exception(msg);
      }
    } on FunctionException catch (e) {
      final details = e.details;
      final msg = (details is Map ? details['error'] as String? : null) ??
          e.reasonPhrase ??
          e.toString();
      throw Exception(msg);
    } catch (e) {
      throw Exception('Account deletion failed: ${e.toString()}');
    }
  }

  // ════════════════════════════════════════════════════════════
  // GOOGLE (2026-09-29, explicit user request). Native account picker
  // (Android Credential Manager via google_sign_in), then the Google ID
  // token is exchanged for a Supabase session -- Supabase's recommended
  // Flutter path (auth-signinwithidtoken). serverClientId is the SAME web
  // OAuth client the website already uses (Google Cloud project
  // controlmiles-web-509308), so the token's audience is one Supabase's
  // Google provider already accepts. Android also needs an Android OAuth
  // client in that project for com.olimsys.controlmiles + the signing
  // SHA-1s, or authenticate() fails with a developer/configuration error.
  // Returns false when the driver closed the picker (not an error).
  // ════════════════════════════════════════════════════════════
  static const _googleWebClientId =
      '961384108906-3a1jsdi3rp7ch003j1tjdq13bcfsuq6f.apps.googleusercontent.com';
  // iPhone (2026-12-05): Google sign-in on iOS needs its own "iOS" OAuth client
  // in that Google Cloud project, for bundle com.olimsys.controlmiles, plus its
  // reversed id as a URL scheme in ios/Runner/Info.plist and the client id added
  // to Supabase's Google provider (with "Skip nonce check" on). Until that exists
  // this stays empty and the iPhone shows Apple and email sign-in only.
  static const _googleIosClientId = '';
  static bool _googleInitialized = false;

  static bool get _isIOS => defaultTargetPlatform == TargetPlatform.iOS;

  /// Whether the login screen offers Google on this phone.
  static bool get googleAvailable => !_isIOS || _googleIosClientId.isNotEmpty;

  /// Sign in with Apple is offered on iPhone (App Store rule 4.8 requires it
  /// next to Google). Android would need Apple's web flow; not offered there.
  static bool get appleAvailable => _isIOS;

  Future<bool> signInWithGoogle() async {
    final google = GoogleSignIn.instance;
    if (!_googleInitialized) {
      await google.initialize(
        clientId: _isIOS ? _googleIosClientId : null,
        serverClientId: _googleWebClientId,
      );
      _googleInitialized = true;
    }
    final GoogleSignInAccount account;
    try {
      account = await google.authenticate();
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        return false;
      }
      rethrow;
    }
    final idToken = account.authentication.idToken;
    if (idToken == null) {
      throw Exception('Google did not return an ID token');
    }
    await _supabase.auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: idToken,
    );
    return true;
  }

  // ════════════════════════════════════════════════════════════
  // APPLE (2026-12-05, iPhone). Apple's native sheet, then its identity token is
  // exchanged for a Supabase session, as with Google. The nonce goes to Apple
  // hashed and to Supabase raw, so a token cannot be replayed. Supabase's Apple
  // provider must list com.olimsys.controlmiles as a client id.
  // Apple gives the name only the first time an Apple ID signs in to this app:
  // it is saved then, and only into an empty profile name.
  // Returns false when the driver closed the sheet (not an error).
  // ════════════════════════════════════════════════════════════
  Future<bool> signInWithApple() async {
    final rawNonce = _supabase.auth.generateRawNonce();
    final hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();
    final AuthorizationCredentialAppleID credential;
    try {
      credential = await SignInWithApple.getAppleIDCredential(
        scopes: [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName],
        nonce: hashedNonce,
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return false;
      rethrow;
    }
    final idToken = credential.identityToken;
    if (idToken == null) throw Exception('Apple did not return an identity token');
    final res = await _supabase.auth.signInWithIdToken(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: rawNonce,
    );

    final first = credential.givenName?.trim() ?? '';
    final last = credential.familyName?.trim() ?? '';
    final userId = res.user?.id;
    if (userId != null && (first.isNotEmpty || last.isNotEmpty)) {
      try {
        final row = await _supabase.from('profiles').select('first_name, last_name').eq('id', userId).maybeSingle();
        final update = <String, String>{
          if (first.isNotEmpty && ((row?['first_name'] as String?) ?? '').trim().isEmpty) 'first_name': first,
          if (last.isNotEmpty && ((row?['last_name'] as String?) ?? '').trim().isEmpty) 'last_name': last,
        };
        if (update.isNotEmpty) await _supabase.from('profiles').update(update).eq('id', userId);
      } catch (e) {
        // The account works without it; the driver can type the name in Profile.
        debugPrint('[AuthService] saving the Apple name failed: $e');
      }
    }
    return true;
  }

  // Cerrar sesión
  Future<void> signOut() async {
    try {
      // Also forget the Google account choice, so the next Google sign-in
      // shows the picker instead of silently reusing the last account.
      if (_googleInitialized) {
        try {
          await GoogleSignIn.instance.signOut();
        } catch (e) {
          debugPrint('[AuthService] Google sign-out: $e');
        }
      }
      await _supabase.auth.signOut();
    } catch (e) {
      throw Exception("Logout failed");
    }
  }

  // Obtener el usuario actual (Auth UID)
  User? get currentUser => _supabase.auth.currentUser;

  // FUNCIÓN AUXILIAR: ¿Por qué es importante?
  // Nos permite saber el email rápidamente en la UI
  String? get userEmail => _supabase.auth.currentUser?.email;
}