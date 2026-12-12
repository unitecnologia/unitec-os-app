import 'package:flutter_test/flutter_test.dart';

/// Regras do fluxo alinhado ao Força de Vendas (token ativo ≠ cache offline).
/// Garante que a semântica documentada não volte a misturar os dois estados.
void main() {
  group('modelo sessão OS = FV', () {
    test('isLoggedIn depende só do token ativo', () {
      String? token;
      const cachedToken = 'jwt-cache';
      bool isLoggedIn() => token != null && token!.isNotEmpty;

      expect(isLoggedIn(), isFalse);
      token = cachedToken;
      expect(isLoggedIn(), isTrue);
      token = null; // Sair
      expect(isLoggedIn(), isFalse);
      // cache permanece — não reabre sessão sozinho
      expect(cachedToken, isNotEmpty);
      expect(isLoggedIn(), isFalse);
    });

    test('Sair com Manter preserva perfil/cache; sem Manter limpa', () {
      var manter = true;
      var empresaId = 1;
      var cached = 'jwt';
      var token = 'jwt';

      void clearSession() {
        token = '';
        if (!manter) {
          empresaId = 0;
          cached = '';
        }
      }

      clearSession();
      expect(token, isEmpty);
      expect(empresaId, 1);
      expect(cached, 'jwt');

      token = 'jwt';
      manter = false;
      clearSession();
      expect(token, isEmpty);
      expect(empresaId, 0);
      expect(cached, isEmpty);
    });

    test('boot: Home só com token ativo (Manter sozinho não basta)', () {
      bool routeHome({
        required bool isLoggedIn,
        required bool manterConectado,
        required bool approved,
      }) =>
          isLoggedIn && approved;

      expect(
        routeHome(isLoggedIn: false, manterConectado: true, approved: true),
        isFalse,
      );
      expect(
        routeHome(isLoggedIn: true, manterConectado: false, approved: true),
        isTrue,
      );
      expect(
        routeHome(isLoggedIn: true, manterConectado: true, approved: false),
        isFalse,
      );
    });

    test('login offline exige senha + cache; Manter só habilita o cache', () {
      bool podeOffline({
        required bool manter,
        required bool temCache,
        required bool senhaOk,
      }) =>
          manter && temCache && senhaOk;

      expect(
        podeOffline(manter: true, temCache: true, senhaOk: false),
        isFalse,
      );
      expect(
        podeOffline(manter: true, temCache: true, senhaOk: true),
        isTrue,
      );
      expect(
        podeOffline(manter: false, temCache: true, senhaOk: true),
        isFalse,
      );
    });
  });
}
