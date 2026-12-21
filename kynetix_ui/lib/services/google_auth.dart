import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../config/supabase_secrets.dart';

/// Google sign-in through Android's Credential Manager (google_sign_in 7).
///
/// The old Google Sign-In for Android API is gone from Google Play services
/// (play-services-auth 22, play-services-base 18.11), so version 7 is the
/// supported path. [GoogleSignIn.instance] must be initialized exactly once
/// before any other call; [ready] does that, and retries if it failed.
class GoogleAuth {
  GoogleAuth._();

  /// What Supabase needs to create the session: the person's email and
  /// basic profile.
  static const scopes = <String>['email', 'profile'];

  static Future<void>? _init;

  @visibleForTesting
  static void resetForTesting() => _init = null;

  static Future<void> ready() {
    return _init ??= GoogleSignIn.instance
        .initialize(
          serverClientId: SupabaseSecrets.googleWebClientId.isNotEmpty
              ? SupabaseSecrets.googleWebClientId
              : null,
        )
        .catchError((Object e) {
      _init = null; // a later attempt initializes again
      throw e;
    });
  }

  /// Opens Google's account picker. Returns null when the person backs out;
  /// throws for real failures. The ID token proves who they are; the access
  /// token comes from authorizing [scopes] (asked for only if not yet
  /// granted), as Supabase's Google provider expects both.
  static Future<({String idToken, String accessToken})?> signIn() async {
    await ready();
    final GoogleSignInAccount account;
    try {
      account = await GoogleSignIn.instance.authenticate(scopeHint: scopes);
    } on GoogleSignInException catch (e) {
      // The code enum is not exported by google_sign_in 7.0; its name is stable.
      if (e.code.name == 'canceled') return null;
      rethrow;
    }
    final idToken = account.authentication.idToken;
    if (idToken == null || idToken.isEmpty) return null;
    final authorization =
        await account.authorizationClient.authorizationForScopes(scopes) ??
            await account.authorizationClient.authorizeScopes(scopes);
    return (idToken: idToken, accessToken: authorization.accessToken);
  }

  /// Forgets the chosen account so the picker shows next time. Best effort.
  static Future<void> signOut() async {
    await ready();
    await GoogleSignIn.instance.signOut();
  }

  /// Also revokes Kynetix's access to the Google account (account
  /// deletion). Best effort.
  static Future<void> disconnect() async {
    await ready();
    await GoogleSignIn.instance.disconnect();
  }
}
