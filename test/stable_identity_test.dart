import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/features/auth/data/supabase_auth_gateway.dart';

void main() {
  const stable = 'com.ganaderov.mobile.estable';
  const staging = 'com.ganaderov.mobile.d4test';
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync();

  test('El retorno de Supabase apunta al paquete de la variante conectada', () {
    final id = appFlavor == 'd4test' ? staging : stable;
    expect(SupabaseAuthGateway.callback, '$id://auth/callback');
    expect(manifest, contains(r'android:scheme="${applicationId}"'));
    expect(manifest, contains('android:host="auth"'));
    expect(manifest, contains('android:path="/callback"'));
    expect(
      manifest,
      contains(r'android:authorities="${applicationId}.photo_share"'),
    );
  });

  test('La versión estable mantiene su identidad separada de la 1.0.0 y las pruebas', () {
    final production = gradle
        .split('create("production") {')
        .last
        .split('}')
        .first;
    expect(production, contains('applicationId = "$stable"'));
    expect(gradle, contains('applicationId = "com.ganaderov.mobile"'));
    expect(gradle, contains('applicationIdSuffix = ".demo"'));
    expect(gradle, contains('applicationIdSuffix = ".d4test"'));
    final labels = File('android/app/src/production/res/values/strings.xml')
        .readAsStringSync();
    expect(labels, contains('name="app_name">Ganaderov Estable<'));
    expect(manifest, contains('android.permission.INTERNET'));
    final demo = File('android/app/src/demo/AndroidManifest.xml')
        .readAsStringSync();
    expect(demo, contains('android.permission.INTERNET" tools:node="remove"'));
  });
}
