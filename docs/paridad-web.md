# Ganaderov Android 1.1.0 · Guía de prueba

La referencia es [Ganaderov Web, revisión be08177](https://github.com/SkContreras/Ganaderov/tree/be0817716cc63ed1c3750434f80b17f0ecad21fe). La base móvil es [e6ceae6](https://github.com/SkContreras/Ganaderov-Mobile/tree/e6ceae6297eebc471fd6f6dbed80c46ae7bed9ef). La comparación usa el modo de sincronización universal de la web. Las acciones de mantenimiento del modo antiguo, como eliminar definitivamente una ficha, quedan fuera de ese protocolo.

## Qué instalar

En [GitHub Releases](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0-demo) están el APK de prueba, su suma SHA-256 y el paquete con la guía, el QR de Canela y la copia de Niebla.

**Ganaderov Demo** aparece como aplicación independiente. Se identifica con `com.ganaderov.mobile.demo`, abre un propietario ficticio de El Encino y guarda el ejemplo en el dispositivo. La versión de prueba compilada en modo release usa una firma de desarrollo. Su manifiesto carece del permiso de Internet. No hace falta iniciar sesión, configurar Supabase ni desactivar la señal del teléfono.

**Ganaderov** con el identificador `com.ganaderov.mobile` es el cliente conectado. Requiere una URL y una clave publicable de Supabase, además del servidor compatible y las autorizaciones de cada usuario. La firma de distribución requiere el keystore del proyecto. El APK Demo sirve para practicar los flujos del rancho sin abrir una sesión real.

## Recorrido corto

1. Comprueba que el inventario nuevo contiene ocho animales activos y uno archivado. Usa **Ganado** para buscar Canela o su arete R-101.
2. Pulsa el icono de descarga junto a **Registrar animal**. Espera la confirmación de inventario y jornadas antes de salir al campo. Abre también las fotos originales que vayas a necesitar. La preparación verifica las revisiones y no descarga de forma masiva todas las imágenes.
3. Toca la nube de la barra superior de la demo. Registra un animal de ejemplo con arete T-2027, nombre Estero, peso 279 kg, una vacuna y, si quieres, una foto ficticia. Comprueba que puedes encontrarlo sin señal.
4. Abre la jornada de pesaje de Norte. Anota 267,5 kg para Canela y comprueba su estado pendiente. Al volver a tocar la nube, revisa la asistencia y el apartado **Sincronización** de **Ajustes**. El cierre de la jornada genera el registro del historial. La reanudación sigue la regla de permisos del servidor.
5. En **Análisis**, elige un animal con pesajes, toca puntos de la curva y guarda un pronóstico a 30 días. Cambia precios y costos para comparar plazos. Los resultados reflejan los datos introducidos. Las cotizaciones y los valores habituales son locales.
6. En **Ajustes → Copias de seguridad**, exporta el JSON y vuelve a abrirlo. Busca el arete. Una ficha idéntica debe mostrarse como coincidente. Abrir un archivo permite revisarlo antes de elegir y confirmar cambios. La pantalla de revisión indica cuántos registros llevas y conserva la búsqueda. Puedes consultar los datos en español, ver la foto antes de confirmar y desplegar los detalles técnicos. Al volver a Copias de seguridad se cierra la revisión. Recupera primero las fichas y después sus registros asociados.
7. Cierra y vuelve a abrir la app. La demo arranca con señal simulada y procesa la cola local. Para comenzar desde cero se pueden borrar los datos de **Ganaderov Demo** en Android. Esta acción elimina todas las pruebas guardadas en esa instalación.

## Funciones y comprobaciones

| Área | Uso en Android | Comprobación y límites |
| --- | --- | --- |
| Inicio y ganado | Estadísticas, búsqueda por varios datos, orden, lectura de códigos, activos y archivados, expediente, identificación, procedencia, parentesco y ubicación | Listas con carga de filas visibles. Se prueba búsqueda en 1 000 animales y transición con cambios de ficha en una sola captura |
| Captura | Altas seguidas, arete sugerido, borradores, baño, peso, vacuna, desparasitación, observaciones y fotos iniciales | Se respeta el catálogo del rancho. El borrador requiere volver a elegir fotos. El escáner permite leer una imagen guardada o volver para escribir el arete a mano |
| Historial y fotos | Pesaje y actividades con fecha, corrección con motivo, galería, principal, encuadre, eliminación y compartir original | Las actividades de jornada se gestionan en su origen. Las fotografías conservan el original. Hasta 10 MB por imagen y 24 MB en las fotos de un alta |
| Jornadas | Selección por lote y animal, actividades de grupo, búsqueda, asistencia, peso, ampliación, cierre, historial y reanudación | La prueba local cubre dos identidades, cierre parcial, reanudación y cierre final sin duplicar pesajes |
| Análisis | Crecimiento medido, gráfica, proyección, metas, pronósticos, precios actuales y futuros por categoría, plazos, costos y alimento por grupo | Los cálculos son estimaciones. Hay ejercicios automatizados para crecimiento, cotizaciones, lotes, validación y pronósticos |
| Ajustes | Plantillas, campos obligatorios, visibilidad, resumen, catálogos, valores de captura, preferencias de usuario y administración del rancho | Se separan configuración compartida y preferencias locales. La demo permite revisar una petición simulada |
| Cuenta conectada | Registro, contraseña, enlace de acceso, confirmación, recuperación, Google, Facebook y administración de métodos vinculados | Depende de la configuración de Auth y de los proveedores. Para probar enlaces hay que [configurar el retorno](mobile-auth.md) en un entorno aislado |
| Trabajo sin señal | Caché protegida, entrega de operaciones pendientes, dependencias, reintentos y resolución de conflictos | La vigencia para captura local es de hasta 24 h desde la descarga. Conexión y permisos vuelven a verificarse al sincronizar. La entrega en segundo plano depende de Android y una sesión autorizada |
| Copias y recuperación | JSON `ganadero-backup` de versión 1, con fichas, eventos, fotos, jornadas, pronósticos y configuración | Administradores y propietario pueden exportar tras confirmar pendientes. El propietario revisa la recuperación por registro. No importa usuarios, no reproduce bajas definitivas y no duplica eventos derivados de jornadas. Límite de 64 MB y 10 000 filas por colección |

Una copia JSON incluye fotos y datos legibles. Guárdala en una ubicación privada. El selector de Android puede ofrecer aplicaciones de terceros. La demo trabaja con datos ficticios y una copia identificada como de otro proyecto o rancho se rechaza. Un archivo antiguo sin identificación requiere revisión del propietario. Las bases IndexedDB del navegador permanecen en el navegador. Para trasladar registros se utiliza la copia JSON.

## Reproducir las pruebas

Se utilizaron Flutter 3.50.4, Dart 3.14.4, Java 21 y Android SDK con Build Tools 36. En Windows el script busca `ANDROID_HOME` o `ANDROID_SDK_ROOT`. Desde la raíz móvil se puede ejecutar lo siguiente.

```powershell
flutter pub get
dart analyze
flutter test --no-pub -r expanded
.\tool\build_demo.ps1 -NoPub
```

El script comprueba el nombre del paquete, la firma, la alineación ZIP y el aislamiento de red antes de copiar el APK y su archivo SHA-256 en `build/demo`. Para depuración se puede ejecutar `flutter run --flavor demo --target lib/demo.dart`.

### Comparar contra el código web real

Se requieren Node.js con soporte para Web Crypto, npm, el código móvil y una copia del repositorio web en la revisión de referencia. Por defecto las carpetas móviles y web son hermanas y la carpeta web se llama `web`. Si la ruta es otra se define `GANADEROV_WEB`. Estas pruebas no utilizan cuentas de producción ni claves de servicio.

```powershell
$env:GANADEROV_WEB = (Resolve-Path ..\web).Path
npm.cmd ci --prefix tool/web_contract --ignore-scripts --no-audit --no-fund
flutter test --no-pub -r expanded tool/web_contract/contract_test.dart
flutter test --no-pub -r expanded tool/web_contract/performance_test.dart
```

El puente local comprueba las huellas del esquema y las 12 migraciones del manifiesto web, normalizando CRLF a LF. Ejecuta el SQL en PostgreSQL local con PGlite. La identidad y el almacenamiento de objetos se simulan. Ajv comprueba el esquema JSON del contrato en lugar de la extensión pg_jsonschema que falta en PGlite. Se comprueban las 20 acciones de sincronización, los permisos de propietario y trabajador, las copias de ida y vuelta, la pérdida de una respuesta, el rechazo de una revisión obsoleta y la conciliación de un conflicto. La tercera prueba enlaza los módulos JavaScript de la web, con IndexedDB emulado, y el repositorio Flutter con SQLite. El ensayo de rendimiento usa 1 000 animales sintéticos y verifica que se evita una segunda consulta completa de revisiones.

### Antes de publicar el cliente conectado

Validar en un rancho aislado la sesión de dos cuentas, el retorno de los proveedores, permisos reales de Storage y RLS, pérdida y recuperación de cobertura, restricciones de batería, WorkManager y cambios simultáneos desde navegador y teléfono. Probar cámara, escáner, selector de documentos, actualización desde un APK firmado anterior y dispositivos físicos de destino. La publicación de la demo conserva el servidor y la versión estable del cliente conectado.

La compilación actual informa que `workmanager_android` todavía usa Kotlin Gradle Plugin. Revisar la compatibilidad antes de futuras actualizaciones de Flutter. La comprobación de alineación ZIP por sí sola no sustituye una prueba de ejecución en un teléfono con páginas de 16 KB.
