import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:kynetix/services/google_auth.dart';

// Google sign-in on google_sign_in 7 (Credential Manager): initialize once,
// a backed-out picker is not an error, and Supabase gets both tokens.

class _FakeGoogle extends GoogleSignInPlatform {
  int inits = 0;
  String? serverClientId;
  bool failInit = false;
  bool cancel = false;
  bool alreadyGranted = false;
  final prompts = <bool>[];
  int signOuts = 0, disconnects = 0;

  @override
  Future<void> init(InitParameters params) async {
    inits++;
    serverClientId = params.serverClientId;
    if (failInit) throw StateError('no Play services');
  }

  @override
  Future<AuthenticationResults?> attemptLightweightAuthentication(AttemptLightweightAuthenticationParameters params) async => null;

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<AuthenticationResults> authenticate(AuthenticateParameters params) async {
    if (cancel) throw const GoogleSignInException(code: GoogleSignInExceptionCode.canceled);
    return const AuthenticationResults(
      user: GoogleSignInUserData(email: 'a@example.com', id: '42'),
      authenticationTokens: AuthenticationTokenData(idToken: 'id-token'),
    );
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(ClientAuthorizationTokensForScopesParameters params) async {
    prompts.add(params.request.promptIfUnauthorized);
    // Without a prior grant, a silent request returns null and the app asks.
    if (!alreadyGranted && !params.request.promptIfUnauthorized) return null;
    return const ClientAuthorizationTokenData(accessToken: 'access-token');
  }

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(ServerAuthorizationTokensForScopesParameters params) async => null;

  @override
  Future<void> signOut(SignOutParams params) async => signOuts++;

  @override
  Future<void> disconnect(DisconnectParams params) async => disconnects++;
}

void main() {
  late _FakeGoogle fake;
  setUp(() {
    fake = _FakeGoogle();
    GoogleSignInPlatform.instance = fake;
    GoogleAuth.resetForTesting();
  });

  test('signs in with both tokens, asking for scopes only when not yet granted', () async {
    final first = await GoogleAuth.signIn();
    expect(first, (idToken: 'id-token', accessToken: 'access-token'));
    expect(fake.prompts, [false, true], reason: 'silent first, then one prompt');

    fake.alreadyGranted = true;
    fake.prompts.clear();
    await GoogleAuth.signIn();
    expect(fake.prompts, [false], reason: 'already granted: no prompt');
    expect(fake.inits, 1, reason: 'initialized exactly once');
  });

  test('backing out of the picker is not an error', () async {
    fake.cancel = true;
    expect(await GoogleAuth.signIn(), isNull);
  });

  test('a failed initialize is tried again next time', () async {
    fake.failInit = true;
    await expectLater(GoogleAuth.signIn(), throwsStateError);
    fake.failInit = false;
    expect(await GoogleAuth.signIn(), isNotNull);
    expect(fake.inits, 2);
  });

  test('sign-out and disconnect go through the initialized instance', () async {
    await GoogleAuth.signOut();
    await GoogleAuth.disconnect();
    expect(fake.signOuts, 1);
    expect(fake.disconnects, 1);
    expect(fake.inits, 1);
  });
}
