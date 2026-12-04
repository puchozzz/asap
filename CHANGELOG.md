# Changelog

Todos los cambios relevantes de ASAP. Formato basado en
[Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/); versiones según
[SemVer](https://semver.org/lang/es/).

## [0.1.0] — AMD First Experimental

Primera versión de ASAP — AMD First. Made in Argentina. Basada en la rama
AMD de JAXE (GPL-3.0-or-later).

> **Experimental.** El paquete lo compila GitHub Actions en Windows x64
> (clippy, pruebas, verificaciones del ejecutable y empaquetado). **No se
> verificó todavía en una GPU AMD física**: no hay mediciones de FPS en estas
> notas, y los arreglos gráficos están pendientes de confirmación en hardware
> real.
> Procedimiento: [docs/asap-testing.md](docs/asap-testing.md).

### Corregido
- **Parpadeo de árboles, vegetación y sus sombras (causa identificada).**
  - **Causa:** el sombreador que valida los dibujos indirectos tenía un
    presupuesto por lista de comandos (2^27). Al superarlo, todos los
    dibujos siguientes de esa lista quedaban vacíos, y la vegetación (que se
    dibuja al final) aparecía y desaparecía según el cuadro.
  - **Cambio:** el presupuesto es 2^29 en AMD (2^27 en otras GPUs) y se
    puede ajustar con `ASAP_INDIRECT_BUDGET_LOG2`. Hay un aviso en el log y
    un contador "cut" en el overlay.
  - Detalle en [docs/asap-changes.md](docs/asap-changes.md).
  - *Pendiente de verificación en RX 6800 XT.*
- **Errores de clippy (`-D warnings`)** que hacían fallar la CI.

### Agregado
- **ASAP Performance Monitor (F3)**: compacto → detallado → oculto.
  - FPS nativos, generados y de salida por separado, 1% y 0.1% low,
    frametime con gráfico.
  - CPU, GPU, RAM, VRAM (con desglose: texturas, render targets, buffers,
    BVH), resolución interna y de salida, modo FSR, estado de Frame
    Generation.
  - Muestra N/A cuando un dato no está disponible.
- **Medición de frametimes**: `ASAP_FRAMETIME_LOG` escribe un CSV por cuadro
  nativo desde un hilo aparte.
- **ASAP Launcher** (`ASAP Launcher.cmd`).
  - Tema oscuro con acentos celestes, en español.
  - Secciones: Jugar, Gráficos, FSR y Frame Gen (por separado), Overlay,
    Perfiles (incluidos y propios), Diagnóstico.
  - Diagnóstico: análisis de la última sesión, informe del sistema, logs,
    shaders, copias de partidas, actualizaciones.
- **Pantalla de carga**: logo ASAP, "Made in Argentina", progreso real de la
  preparación de shaders y de las etapas de inicio del runtime
  (`ASAP_STATUS_FILE`). No tiene esperas artificiales.
- **Icono y metadatos de Windows** de `asap.exe`. El icono se dibuja por
  código al compilar, así que el repositorio no guarda binarios.
- **GitHub Actions**: compilación release en Windows x64, pruebas, paquete
  ZIP con SHA-256 y publicación de la release como prerelease.

- **Telemetría** (`ASAP_TELEMETRY_LOG`): una línea JSON por segundo.
  - CPU total y núcleo más cargado (un hilo saturado se ve aunque el total
    sea bajo), GPU ocupada y ociosa.
  - Memoria: RAM, VRAM y desglose de la VRAM.
  - Draws descartadas, indirectas recortadas y pipelines compilándose.
- **`asap.exe hardware`**: las capacidades reales del dispositivo D3D12 en
  JSON.
  - Arquitectura por PCI ID, driver, feature level, shader model.
  - Ondas, tiers de ray tracing, mesh shaders, VRS y sampler feedback.
  - Enhanced barriers, tearing y runtime Agility.
- **Launcher v2.**
  - Conserva todos los ajustes del launcher original.
  - Presets ASAP Quality, Balanced, Performance, RDNA 2, Safe Mode y
    Custom. Cada uno muestra qué cambia antes de aplicarse.
  - Perfiles: importar, exportar, restaurar valores de fábrica y restaurar
    configuraciones anteriores.
  - Detección de hardware con una recomendación.
  - Benchmark que detecta caché fría o caliente y exporta CSV y JSON.
  - Informe técnico.
  - Recuperación: modo seguro, diálogo de error con el log y archivo de
    crash.
  - Validación de archivos y gestión de shaders.
  - `-SelfTest` probado en la CI.
- **Pantalla de carga con etapas reales**: Inicializando ASAP, Detectando
  hardware, Cargando caché de shaders, Preparando pipelines, Cargando
  recursos, Iniciando runtime, Inicializando D3D12 y Primer cuadro.
- **Overlay**: paleta cálida, tamaño ajustable (`ASAP_PANEL_SCALE`), perfil
  Series S o X, estado de shaders y núcleo más cargado.
- **Auditoría** del runtime ([docs/asap-audit.md](docs/asap-audit.md)),
  que separa lo confirmado en el código de las hipótesis.
- **Release**: `SHA256SUMS.txt`, tanto del ZIP como de cada archivo dentro
  de él.

- **Texturas originales** (`ASAP_TEXTURE_MAX=full`, *Gráficos → Texturas*).
  - JAXE limitaba toda textura a 1024 px, incluso en placas de 16 GB con
    memoria libre.
  - ASAP usa el tamaño del juego mientras la VRAM esté por debajo del 95 %,
    y por encima vuelve a los topes de 512 o 256 px.
  - Es el modo por defecto (Auto) en placas de 16 GB con calidad Alta.
  - Falta medir el uso de VRAM en una RX 6800 XT.
- **Build de diagnóstico `asap-diag.exe`** y página *Diagnóstico GPU*.
  - Mide el tiempo de GPU por lista y pipeline, separando el trabajo del
    juego del que agrega ASAP.
  - DRED, capturas PNG, perfil de CPU y memoria, y draws descartadas por
    motivo.
  - Conmutadores A/B para aislar la causa de los reflejos, la iluminación
    y el ray tracing.
  - El informe técnico recoge todo esto.
- **Auditoría RDNA 2** (sección 9 de `docs/asap-audit.md`), con lo que
  muestra el código sobre:
  - autos negros, reflejos e iluminación;
  - el 99 % de GPU a 540p;
  - el 91 % de RAM.

### Corregido (además)
- **El launcher no abría.**
  - `Cursor = 'Hand'` se interpretaba como un archivo de cursor.
  - El color `$Side` quedaba pisado por el panel `$side`, porque PowerShell
    no distingue mayúsculas. Lo mismo pasaba con el parámetro `$accent`.
  - Nuevo `asap.ps1 -UiTest`: construye y muestra la interfaz real en la
    CI, con Windows PowerShell 5.1.
- **Cuelgue del pool de texturas.** El pool volvía a tomar su propio lock
  cuando el driver rechazaba una textura, lo que pasa justo con la VRAM
  llena. Con el registro de recursos activo, la prueba de diagnóstico de
  la CI se colgaba siempre.

- **Gestor de dependencias FidelityFX** en el launcher.
  - Usa un almacén compartido (`%LOCALAPPDATA%\ASAP\fidelityfx`).
  - Importa desde una carpeta, desde el ZIP del SDK o desde instalaciones
    previas.
  - Sólo acepta DLL con firma Authenticode válida de AMD, y muestra su
    versión y su SHA-256.
- **Niveles de textura con histéresis** sobre el presupuesto real de DXGI
  (90 / 94 / 97 %, con 6 puntos de margen para volver).

### Problemas conocidos
- **Prueba intermitente heredada de JAXE.**
  `watch::many_askers_tests::no_mapping_is_lost_between_askers` falla de
  vez en cuando. El código es de JAXE y está sin cambios.

### Cambiado
- **Límite de FPS**: 30, 40, 45, 60 y Sin límite.
  - 60 es lo que JAXE llamaba "Uncapped (unstable)", un intervalo de
    16,7 ms.
  - 40 y 45 no están verificados. Sin límite (0 ms) es experimental.
- **Frame Generation 4 (ML)** sólo se ofrece en RX 9000. En otras GPUs se
  usa FG 3, y el launcher lo dice.
- **Identidad JAXE → ASAP**:
  - `asap.exe`, `asap.toml` / `asap.ini`, `%LOCALAPPDATA%\asap`.
  - Títulos de ventana, logs y documentación.
  - Variables `ASAP_*`, que tienen prioridad sobre las `JAXE_*`.
- **Valores por defecto que no bajan la calidad**: detalle del mundo Alto
  (LOD 1.0) y FSR en Calidad. FSR Auto elige FSR 4 sólo en RDNA 4 y FSR 3.1
  en RDNA 2/3.

### Compatibilidad
- **Se mantienen**: los nombres de crates `jaxe-*`, todas las variables
  `JAXE_*`, `jaxe.toml`, `jaxe.ini` (migrado una vez a `asap.ini`),
  `%LOCALAPPDATA%\jaxe` si ya existe, y los .bat heredados (ahora usan
  `asap.exe`).
- **Licencia y créditos**: GPL-3.0-or-later y los créditos a JAXE.
