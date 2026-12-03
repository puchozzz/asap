**ASAP — AMD First. Made in Argentina.** Primera versión pública,
basada en la rama AMD de JAXE (GPL-3.0-or-later).

> ⚠️ **Pre-release experimental.** Este paquete lo compiló y probó GitHub
> Actions en Windows x64:
> - clippy sin avisos;
> - pruebas unitarias y de integración, incluido el título homebrew de
>   prueba del loader;
> - verificación de `asap.exe` (versión, icono, runtime D3D12);
> - verificación del launcher.
>
> **No se verificó en una GPU AMD física.** No hay cifras de FPS en estas
> notas. El arreglo del parpadeo de vegetación tiene la causa identificada
> en el código, pero falta confirmarlo en hardware real.

## Descarga

- `ASAP-v0.1.0-Windows-x64-AMD.zip`: ejecutable, launcher, runtime D3D12
  Agility (redistribuible de Microsoft), configuración de ejemplo, README,
  LICENSE y CHANGELOG.
- `ASAP-v0.1.0-Windows-x64-AMD.zip.sha256`: checksum SHA-256.
  Para verificarlo: `Get-FileHash ASAP-v0.1.0-Windows-x64-AMD.zip -Algorithm SHA256`.

**No incluye** juegos, firmware ni archivos de consola. Tampoco las DLL del
AMD FidelityFX SDK: copialas en `fidelityfx\` para usar FSR y Frame
Generation de PC (ver `fidelityfx\README.txt`).

## Uso

1. Descomprimí el ZIP en una carpeta propia.
2. Si tenías JAXE, copiá tus carpetas `cache`, `data` y `fidelityfx` (tus
   ajustes de `jaxe.ini` se migran solos).
3. Abrí **ASAP Launcher.cmd**, elegí la carpeta del juego (tu copia legal) y
   un perfil, y tocá **JUGAR**.

Requisitos: Windows 10 1909+ / Windows 11 y una AMD Radeon RX 6000 o más
nueva. Equipo de referencia: Ryzen 9 7900X, RX 6800 XT y 32 GB de RAM.

## Novedades

- **Parpadeo de árboles y vegetación.**
  - **Causa:** el presupuesto por lista de comandos de los dibujos indirectos
    vaciaba los dibujos finales al superarlo.
  - **Cambio:** el presupuesto es 2^29 en AMD y se puede ajustar con
    `ASAP_INDIRECT_BUDGET_LOG2`. Hay un aviso en el log y un contador en el
    overlay.
- **ASAP Performance Monitor (F3)**: compacto, detallado u oculto.
  - FPS nativos, generados y de salida por separado, 1% y 0.1% low,
    frametime con gráfico.
  - CPU, GPU, RAM y VRAM (con desglose), resolución, FSR y Frame Generation.
  - Muestra N/A cuando un dato no está disponible.
- **ASAP Launcher.**
  - Tema oscuro con acentos celestes y perfiles.
  - FSR y Frame Generation se eligen por separado, con límite de FPS,
    overlay y diagnóstico (análisis de la última sesión e informe del
    sistema).
  - Copias de partidas.
- **Pantalla de carga** con progreso real: preparación de shaders y etapas de
  inicio, sin esperas artificiales.
- **Valores por defecto que no bajan la calidad**: detalle del mundo Alto y
  FSR en Calidad.
- **Identidad ASAP**: `asap.exe` con icono y metadatos, y variables `ASAP_*`.
  Se mantiene la compatibilidad con `JAXE_*`, `jaxe.toml` y `jaxe.ini`.

Detalle completo: `CHANGELOG.md`, `docs/asap-changes.md`.

## Cómo ayudar a validarla

Seguí `docs/asap-testing.md`. Incluye una comparación antes y después de la
vegetación con `ASAP_INDIRECT_BUDGET_LOG2=27` y el análisis de frametimes.
Para reportar, mandá el informe de **Diagnóstico → Copiar informe del
sistema** junto con el `logs\run-*.log`.

## Créditos

**JAXE** (eikkapine/jaxe) y su rama AMD: el núcleo, la traducción D3D12.X, el
traductor de shaders, el runtime HLE y el launcher original. Licencia
GPL-3.0-or-later.
