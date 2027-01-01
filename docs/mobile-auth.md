# Autenticación móvil (Android)

En **Supabase Auth → URL Configuration → Redirect URLs** se conservan los destinos web y los dos retornos de Android.

| Instalación | Retorno |
| --- | --- |
| Ganaderov Estable desde 1.1.0 | `com.ganaderov.mobile.estable://auth/callback` |
| Ganaderov 1.0.0 | `com.ganaderov.mobile://auth/callback` |

El manifiesto usa el identificador de la variante como esquema. El cliente pasa el mismo destino al proveedor de acceso, al registro y a los enlaces de correo y recuperación. Cada retorno abre su propia aplicación. Mantén la dirección **Site URL** de la web y los proveedores existentes.

OAuth abre el navegador externo. La sesión de cada instalación se conserva de manera independiente. Usa únicamente la clave publicable del cliente y protege los datos con políticas RLS. La demo local funciona sin sesión de Supabase.

Para validar el recorrido completo en un proyecto de prueba, comprueba el registro, la confirmación de correo, el acceso con contraseña y proveedores, la recuperación, el reinicio de la aplicación, la salida y la pérdida de conexión. Verifica que las plantillas respeten el destino y que el navegador vuelva a la instalación correcta. Abre los enlaces en el mismo dispositivo que inició el flujo PKCE.

La variante `production` genera `build/app/outputs/flutter-apk/app-production-debug.apk` en depuración. Usa un emulador aislado para ese APK, ya que comparte identificador con la versión estable y utiliza otra firma.

La variante separada `d4test` usa
`com.ganaderov.mobile.d4test://auth/callback` y produce
`build/app/outputs/flutter-apk/app-d4test-debug.apk`. Ese callback se configura
únicamente en su backend desechable o de staging. Consulta
[la guía del APK de pruebas](android-test-apk.md) para generar su configuración,
verificar la identidad del backend e instalarlo con `adb`.
