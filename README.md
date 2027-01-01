<p align="center"><img src="assets/icons/app-icon.svg" width="100" alt="Ganaderov"></p>

<h1 align="center">Ganaderov Mobile</h1>

<p align="center"><strong>El rancho en tu bolsillo.</strong><br>Gestión ganadera para Android, diseñada para trabajar también en el campo con conectividad limitada.</p>

<p align="center">
<a href="https://github.com/SkContreras/Ganaderov-Mobile/actions/workflows/flutter-checks.yml"><img src="https://github.com/SkContreras/Ganaderov-Mobile/actions/workflows/flutter-checks.yml/badge.svg" alt="Flutter checks"></a>
<a href="https://github.com/SkContreras/Ganaderov-Mobile/releases"><img src="https://img.shields.io/github/v/release/SkContreras/Ganaderov-Mobile" alt="Versión publicada"></a>
<a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-Android-02569B" alt="Flutter Android"></a>
<a href="https://supabase.com"><img src="https://img.shields.io/badge/Supabase-Backend-3ECF8E" alt="Supabase"></a>
</p>

<p align="center"><a href="https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0/app-production-release.apk"><strong>Descargar APK estable 1.1.0</strong></a> · <a href="https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0-demo">Probar la demo 1.1.0</a> · <a href="https://github.com/SkContreras/Ganaderov">Ganaderov Web</a> · <a href="https://github.com/SkContreras/Ganaderov-Mobile/issues">Reportar un problema</a></p>

## Acerca del proyecto

Ganaderov reúne la información del ganado, sus actividades y el trabajo cotidiano del rancho en una aplicación móvil. Su objetivo es facilitar la captura en campo, mantener trazabilidad y reconciliar los cambios con el backend compartido con Ganaderov Web.

## Instalar Ganaderov Estable 1.1.0

**Android 7.0 o posterior** · [Descargar APK](https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0/app-production-release.apk) · [SHA-256](https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0/app-production-release.apk.sha256) · [Notas de la versión](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0)

1. Si usas Ganaderov 1.0.0, conéctate y termina de sincronizar los cambios pendientes antes de cambiar de app. Conserva la instalación y sus datos hasta verificar el inventario en la web.
2. Descarga los dos archivos del repositorio oficial. En la carpeta de descarga puedes verificar el APK con `sha256sum -c app-production-release.apk.sha256` o comparar el resultado de `Get-FileHash .\app-production-release.apk -Algorithm SHA256` en PowerShell.
3. Instala el APK. Android puede pedir permiso para instalar desde esa fuente. Abre **Ganaderov Estable**, inicia sesión con tu cuenta de la web y confirma el rancho y el inventario antes de capturar nuevos datos.

Esta versión tiene una nueva firma y un identificador propio, `com.ganaderov.mobile.estable`. Puede convivir con la 1.0.0 y con Ganaderov Demo. Solo los cambios ya sincronizados con el servidor se recuperan al entrar. Las sesiones, borradores y operaciones pendientes de otras instalaciones permanecen en ellas.

Consulta la [guía de verificación](docs/paridad-web.md) para conocer la cobertura de la versión y las pruebas pendientes en campo.

## Probar sin cuenta

**Android 7.0 o posterior** · [Descargar el APK de prueba](https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0-demo/Ganaderov-1.1.0-Demo.apk) · [SHA-256](https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0-demo/Ganaderov-1.1.0-Demo.apk.sha256) · [Paquete con APK, guía, QR y copia web](https://github.com/SkContreras/Ganaderov-Mobile/releases/download/v1.1.0-demo/Ganaderov-1.1.0-Prueba.zip)

Para hacer el recorrido completo, extrae el ZIP y abre `Prueba-Android.html`. La [versión preliminar](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0-demo) usa una firma de desarrollo. Puede instalarse junto a la aplicación habitual. Utiliza únicamente datos ficticios.

La variante **Ganaderov Demo** abre El Encino con datos ficticios y un almacén independiente. El APK de prueba se identifica como `com.ganaderov.mobile.demo` y su manifiesto de distribución excluye el permiso de Internet. La nube en la barra superior alterna entre trabajo sin señal y reconciliación local. Al volver a iniciar el proceso, la demo vuelve al estado conectado del simulador.

### Compilar la demo en Windows

Con Flutter, Java 21 y Android SDK disponibles, ejecuta este comando desde la raíz del proyecto.

```powershell
.\tool\build_demo.ps1
```

El script verifica identificación, firma de desarrollo, alineación y permisos. Deja el APK y la suma SHA-256 en `build/demo`. También puedes ejecutar `flutter run --flavor demo --target lib/demo.dart`. Consulta la [guía de campo y verificación web](docs/paridad-web.md).

## Funcionalidades

| Módulo | Capacidades |
| --- | --- |
| Inicio | Resumen del rancho e indicadores del inventario |
| Ganado | Búsqueda y lectura de códigos con cámara o desde una foto, altas consecutivas con pesajes, tratamientos y fotos, fichas, historial, correcciones con motivo, archivo y restauración |
| Fotografías | Galería privada, encuadre, foto principal y acceso rápido para compartir originales mediante Android |
| Jornadas | Registro de actividades, asistencia, cierre y reanudación según permisos |
| Análisis | Gráfica interactiva, metas, pronósticos, cotizaciones, comparación de plazos y costos por animal y lote |
| Ajustes | Plantillas, catálogos, borradores, miembros, copias JSON y revisión de sincronización |
| Autenticación | Correo y contraseña, enlace de acceso, recuperación y confirmación, Google, Facebook y gestión de métodos vinculados según el proveedor |
| Trabajo sin conexión | Persistencia cifrada, cola durable, dependencias y resolución de conflictos según flags y backend |

## Identidad visual

Las siguientes imágenes son **ilustraciones originales de la interfaz**, no capturas de un teléfono.

| Inicio de sesión | Inventario | Jornadas |
| --- | --- | --- |
| ![Escena de inicio](assets/images/ranch-login-day.webp) | ![Inventario](assets/images/ranch-inventory-empty.webp) | ![Jornadas](assets/images/ranch-journeys.webp) |
| **Resumen** | **Análisis** | **Ajustes** |
| ![Resumen](assets/images/ranch-overview.webp) | ![Análisis](assets/images/ranch-analysis.webp) | ![Ajustes](assets/images/ranch-settings.webp) |

## Compartir una fotografía

En **Ganado**, busca el animal y pulsa el icono de compartir en su tarjeta o abre su galería. Elige la fotografía y selecciona una aplicación instalada en Android. Se comparte el original, no un enlace público; puede contener metadatos de cámara. Sin conexión, la fotografía debe estar disponible localmente. [Detalles y validación](docs/photo-sharing.md).

## Arquitectura y tecnología

Flutter · Dart · Riverpod · GoRouter · Supabase · Drift/SQLite · PointyCastle · WorkManager.

```mermaid
flowchart TD
  UI[Flutter: pantallas y navegación] --> R[Repositorios y reglas de negocio]
  R --> L[SQLite y caché cifrada]
  R --> S[Motor de sincronización]
  S --> B[Supabase: Auth, RPC, PostgreSQL y Storage]
  L --> S
  W[WorkManager] --> S
```

```text
lib/
  main.dart              # Inicialización y recuperación de arranque
  app.dart               # Aplicación
  core/
    config/              # Configuración y sesión
    database/            # Persistencia y cifrado
    router/              # Navegación
    sync/                # Colas, conflictos y entrega
    theme/               # Identidad visual
  features/
    auth/ dashboard/ livestock/ journeys/ analysis/ settings/
  shared/                # Componentes reutilizables
android/                 # Integración nativa y variantes
assets/                  # Iconos e ilustraciones
backend/                 # SQL complementario
contracts/sync/v1/       # Contrato de sincronización
docs/                    # Guías técnicas
test/                    # Pruebas automatizadas
tool/                    # Herramientas de desarrollo
```

Las funcionalidades se organizan en capas `data`, `domain` y `presentation` cuando corresponde.

## Desarrollo local

Usa Git, Flutter compatible con `pubspec.yaml`, Android SDK y JDK 21. La app conectada necesita un backend Supabase autorizado. La demo funciona sin credenciales. En Linux, instala SQLite del sistema para las pruebas.

```sh
git clone https://github.com/SkContreras/Ganaderov-Mobile.git
cd Ganaderov-Mobile
cp .env.example .env
flutter pub get
./tool/flutter_with_env.sh run --flavor production
```

Completa `.env` con la URL y clave **publicable** de tu proyecto de pruebas. No uses una clave `service_role` ni `secret`. Las políticas RLS y permisos de RPC deben proteger los datos en el servidor.

```sh
flutter analyze --no-fatal-infos
flutter test
```

### Compilación y firma

```sh
./tool/flutter_with_env.sh build apk --release --flavor production
```

El archivo se genera en `build/app/outputs/flutter-apk/app-production-release.apk`. Configura `android/key.properties` con un keystore autorizado antes de distribuirlo. Sin él, la compilación release queda sin firmar. Conserva la misma clave para las futuras actualizaciones de Ganaderov Estable. Consulta la [verificación del APK y del certificado](docs/development.md#firma-de-android-para-producción).

Las opciones `SYNC_UNIVERSAL_V1`, `SYNC_INCREMENTAL_V1`, `SYNC_BACKGROUND_V1`, `SYNC_JOURNEY_RPC_V1` y `SYNC_EVENT_RPC_V1` se fijan al compilar. Los valores predeterminados siguen la configuración RPC de la URL conocida de Ganaderov Web. En los demás proyectos están desactivados hasta habilitarlos expresamente. Verifica primero las migraciones, las políticas del servidor y los permisos. La variante `d4test` usa un backend desechable y se mantiene separada de la demo local.

## Documentación técnica

- [Cobertura de la web, recorrido de la demo y pruebas de interoperabilidad](docs/paridad-web.md)
- [Desarrollo y configuración de distribución](docs/development.md)
- [Captura universal sin conexión](docs/universal-completion.md)
- [Sincronización incremental](docs/incremental-sync-v1.md)
- [Entrega en segundo plano](docs/background-delivery-v1.md)
- [Cifrado local](docs/local-encryption-v2.md)
- [Fotografías y encuadre](docs/photo-d4.md)
- [Compartir fotografías](docs/photo-sharing.md)
- [APK de pruebas](docs/android-test-apk.md)
- [Preparación para producción](docs/release-readiness.md)

## Colaboración y seguridad

Consulta [CONTRIBUTING.md](CONTRIBUTING.md) para contribuir, [CHANGELOG.md](CHANGELOG.md) para los cambios y [SECURITY.md](SECURITY.md) para reportar vulnerabilidades sin publicar información sensible.

## Agradecimientos

A los ganaderos que inspiran el desarrollo de herramientas útiles para el trabajo de campo y a las comunidades de Flutter, Dart, Supabase, SQLite y las bibliotecas de código abierto utilizadas en el proyecto.

**Proyecto mantenido por [SkContreras](https://github.com/SkContreras).** No se ha especificado una licencia pública para este repositorio; la visibilidad del código no constituye por sí sola permiso de redistribución.
