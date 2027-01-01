# Registro de cambios

## [1.1.0](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0) · Ganaderov Estable para Android

- Cliente conectado a Ganaderov Web. Incluye altas, fotos, lectura de códigos, jornadas, análisis, copias JSON y trabajo sin conexión con sincronización al recuperar la señal.
- Firma de distribución nueva e identificador independiente `com.ganaderov.mobile.estable`. La 1.0.0, la demo y la versión estable pueden coexistir.
- Retorno de autenticación propio para los enlaces de correo y los proveedores externos. Se mantiene el retorno de la versión anterior.
- APK con archivo SHA-256 y [verificación de identidad y firma](docs/development.md#firma-de-android-para-producción).

**Si usas la 1.0.0**, sincroniza los pendientes y conserva la app anterior hasta comprobar el inventario con tu cuenta en la nueva instalación. Los datos guardados solo en el teléfono permanecen en su aplicación original.

## [1.1.0-demo](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.1.0-demo) · Versión preliminar de Android

El APK de prueba usa datos ficticios y se conserva como descarga independiente.

- Variante Android independiente con datos ficticios, almacenamiento local y conmutación de señal simulada.
- Altas con registros iniciales y fotos, catálogos editables desde la ficha, lector de códigos con cámara y desde fotos, borradores, búsquedas y plantillas de captura.
- Copias JSON compatibles con el lector web, revisión por registro en español y recuperación selectiva con control de versiones.
- Jornadas con filtros de asistencia y por lote. Se conserva la medición durante la espera de confirmación.
- Simulaciones de crecimiento, precios por categoría, plazos, presupuesto de alimentación, análisis por grupo y gráfica de pesajes con proyección.
- Enlace de acceso, confirmación, verificación de cambios de cuenta y métodos de acceso vinculados en la variante conectada.
- Menos descargas repetidas, preparación de revisiones en lotes y puntos de reanudación en el almacenamiento incremental.
- Pruebas locales contra las migraciones de Ganaderov Web y sus módulos de sincronización. Consulta [alcance y limitaciones](docs/paridad-web.md).

### Cambios de main incluidos desde la versión 1.0.0

- Acceso rápido para compartir fotografías de ganado desde el inventario y la galería ([#39](https://github.com/SkContreras/Ganaderov-Mobile/pull/39)).
- Selector nativo Android con archivo original y permisos de lectura temporales.
- Corrección de arranque de base local e icono de la aplicación (commit 8e6123c).

## 1.0.0

- Primera versión APK disponible en [GitHub Releases](https://github.com/SkContreras/Ganaderov-Mobile/releases/tag/v1.0.0), con archivo SHA-256.
