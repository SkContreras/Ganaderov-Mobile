import 'package:flutter/foundation.dart';

enum AuthMode { login, register, recovery, reset }

abstract class AuthGateway extends ChangeNotifier {
  bool get demo => false;
  bool get signedIn;
  bool get recovering;
  String? get email;
  String? get notice;
  Future<void> login(String email, String password);
  Future<bool> register(String email, String password);
  Future<void> recover(String email);
  Future<void> reset(String password);
  Future<void> social(bool google);
  Future<void> logout();
}

abstract interface class AccountAccess {
  Future<void> sendLink(String email, {required bool confirmation});
  Future<void> requestCode();
  Future<void> updateAccount({
    String? email,
    String? password,
    required String code,
  });
  Future<List<({String provider, String id})>> identities();
  Future<void> link(String provider);
  Future<void> unlink(String id);
}

/// Only exposed by the isolated field demo. It never controls the device network.
abstract interface class DemoSession {
  bool get simulatedOffline;
  bool get switching;
  Future<void> switchNetwork();
}

const linkableProviders = <String, String>{
  'google': 'Google',
  'facebook': 'Facebook',
  'apple': 'Apple',
  'github': 'GitHub',
};

abstract interface class ProviderSettings {
  Future<Set<String>> availableProviders();
}
