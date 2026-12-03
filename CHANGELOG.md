# Changelog

Todos los cambios relevantes de ASAP. Formato basado en
[Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/); versiones según
[SemVer](https://semver.org/lang/es/).

## [0.1.0] — AMD Experimental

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

### Cambiado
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
