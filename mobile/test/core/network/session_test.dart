import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:englishflow/core/network/auth_interceptor.dart';
import 'package:englishflow/core/network/refresh_interceptor.dart';
import 'package:englishflow/core/utils/token_storage.dart';
import 'package:englishflow/features/auth/models/auth_state.dart';
import 'package:englishflow/features/auth/providers/auth_provider.dart';
import 'package:englishflow/features/words/providers/words_provider.dart';
import 'package:englishflow/shared/models/user_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryTokenStorage extends TokenStorage {
  String? access = 'old-access';
  String? refresh = 'old-refresh';
  bool cleared = false;

  @override
  Future<String?> getToken() async => access;
  @override
  Future<void> saveToken(String token) async => access = token;
  @override
  Future<String?> getRefreshToken() async => refresh;
  @override
  Future<void> saveRefreshToken(String token) async => refresh = token;
  @override
  Future<void> clearAll() async {
    access = refresh = null;
    cleared = true;
  }
}

class _FakeAuthNotifier extends StateNotifier<AuthState>
    implements AuthNotifier {
  _FakeAuthNotifier() : super(const AuthState());

  void signInAs(String id) => state = AuthState(
        token: 't',
        user: UserModel.fromJson({
          'id': id,
          'email': '$id@example.com',
          'role': 'USER',
          'createdAt': '2026-01-01T00:00:00Z',
        }),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('RefreshInterceptor', () {
    late HttpServer server;
    late _MemoryTokenStorage storage;
    late Dio dio;
    late bool refreshWorks;
    var expired = false;

    setUp(() async {
      refreshWorks = true;
      expired = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final isRefresh = request.uri.path == '/auth/refresh';
        request.response
          ..statusCode = isRefresh && refreshWorks ? 200 : 401
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'data': {'accessToken': 'new-access', 'refreshToken': 'new-refresh'}
          }));
        await request.response.close();
      });
      storage = _MemoryTokenStorage();
      dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}'));
      dio.interceptors.addAll([
        AuthInterceptor(tokenStorage: storage),
        RefreshInterceptor(
          dio: dio,
          tokenStorage: storage,
          onSessionExpired: () => expired = true,
        ),
      ]);
    });

    tearDown(() => server.close(force: true));

    test('keeps the session when a retry with a fresh token gets 401', () async {
      await expectLater(
        dio.patch('/users/me', data: {'currentPassword': 'wrong'}),
        throwsA(isA<DioException>()),
      );
      expect(storage.access, 'new-access');
      expect(storage.cleared, isFalse);
      expect(expired, isFalse);
    });

    test('ends the session when the refresh token is rejected', () async {
      refreshWorks = false;
      await expectLater(dio.get('/users/me'), throwsA(isA<DioException>()));
      expect(storage.cleared, isTrue);
      expect(expired, isTrue);
    });
  });

  test('user data providers reset when another user signs in', () {
    final auth = _FakeAuthNotifier();
    final container = ProviderContainer(
      overrides: [authProvider.overrideWith((ref) => auth)],
    );
    addTearDown(container.dispose);

    auth.signInAs('a');
    final first = container.read(wordsProvider.notifier);
    auth.signInAs('a');
    expect(container.read(wordsProvider.notifier), same(first));
    auth.signInAs('b');
    expect(container.read(wordsProvider.notifier), isNot(same(first)));
  });
}
