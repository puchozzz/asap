**ASAP — AMD First. Made in Argentina.** Primera versión pública, basada en
la rama AMD de JAXE (GPL-3.0-or-later).

> ⚠️ **Prerelease experimental.** GitHub Actions compiló y probó este
> paquete en Windows x64:
> - clippy sin avisos;
> - pruebas unitarias y de integración, incluido el título homebrew de
>   prueba del loader;
> - `-SelfTest` del launcher;
> - verificación de `asap.exe`: versión, icono y runtime D3D12.
>
> **No se verificó en una GPU AMD física.** Estas notas no traen cifras de
> FPS. Los cambios gráficos tienen la causa identificada en el código, pero
> falta confirmarlos en hardware real. Esta build está instrumentada para
> que lo midas vos: Benchmark e informe técnico en el launcher.

## Descarga

- `ASAP-v0.1.0-AMD-Windows-x64.zip`. Contiene:
  - `asap.exe`, `asap-diag.exe` (build instrumentada) y el runtime D3D12 Agility (redistribuible de Microsoft);
  - el launcher (con presets integrados), la configuración de ejemplo;
  - README, CHANGELOG, LICENSE, documentación y `SHA256SUMS.txt` de cada
    archivo.
- `SHA256SUMS.txt`: el SHA-256 del ZIP. Para verificarlo:
  `Get-FileHash ASAP-v0.1.0-AMD-Windows-x64.zip -Algorithm SHA256`.

**No incluye** juegos, firmware ni archivos de consola. Tampoco las DLL del
AMD FidelityFX SDK. Importalas una sola vez desde el launcher (*FSR y Frame
Gen → Dependencias FidelityFX*): desde una carpeta, desde el ZIP oficial del
SDK de AMD o desde tu carpeta de JAXE. Sólo se aceptan DLL con firma digital
de AMD, y quedan en `%LOCALAPPDATA%\ASAP\fidelityfx` para las próximas
versiones.

## Uso

1. Descomprimí el ZIP en una carpeta propia.
2. Si venís de JAXE, copiá `cache` y `data`; FidelityFX se importa desde el
   launcher (*Buscar instalaciones previas*). `jaxe.ini` se
   migra solo.
3. Abrí **ASAP Launcher.cmd** y elegí la carpeta de tu copia legal.
4. Aplicá el preset recomendado (en una RX 6800 XT: **ASAP RDNA 2**) y
   tocá **JUGAR**.

Requisitos: Windows 10 1909+ u 11, AMD Radeon RX 6000 o más nueva. Equipo
de referencia: Ryzen 9 7900X, RX 6800 XT y 32 GB de RAM.

## Novedades

- **El launcher abre en Windows PowerShell 5.1.**
  - Dos errores impedían abrir la ventana: un `Cursor` mal asignado y
    variables que se pisaban porque PowerShell no distingue mayúsculas.
  - La CI construye y muestra la interfaz real en cada cambio: todas las
    páginas, todos los presets, la pantalla de carga y el diálogo de error.
- **Gestor de FidelityFX** integrado en el launcher.
  - Importa desde una carpeta, desde el ZIP del SDK oficial o desde
    instalaciones anteriores.
  - Verifica la firma de AMD, la versión y el SHA-256.
  - Usa un almacén compartido entre versiones.
- **Texturas con histéresis.**
  - Niveles sobre el presupuesto real de VRAM: sin tope, y 1024, 512 o
    256 px a partir del 90, 94 o 97 %.
  - Vuelven de a un nivel y sólo 6 puntos por debajo, para no alternar.
  - Ninguna textura se vuelve a cargar al cambiar de nivel.
- **Texturas originales.** JAXE limitaba toda textura a 1024 px; ASAP
  mantiene el tamaño del juego mientras la VRAM tenga lugar (Auto en placas
  de 16 GB con calidad Alta).
- **Corregido un cuelgue del pool de texturas**, que ocurría con la VRAM
  llena.
- **`asap-diag.exe` y la página *Diagnóstico GPU*.** Miden en tu placa
  dónde va el tiempo de GPU (juego frente a ASAP) y permiten aislar con
  pruebas A/B la causa de los autos negros, los reflejos y la iluminación.
  Ver la sección 9 de `docs/asap-audit.md`.
- **Parpadeo de vegetación.**
  - **Causa:** el presupuesto indirecto por lista de comandos vaciaba los
    últimos dibujos de la lista.
  - **Cambio:** 2^29 en AMD, ajustable desde Rendimiento → Presupuesto
    indirecto.
- **ASAP Performance Monitor (F3)**, en modo compacto, detallado u oculto.
  - FPS renderizados, generados y presentados por separado; 1% y 0.1% low;
    gráfico de frametime.
  - CPU (total y núcleo más cargado), GPU, RAM, VRAM con desglose.
  - Resolución interna y de salida, FSR, Frame Generation, perfil Series S
    o X, estado de shaders.
  - Tamaño y posición ajustables.
- **ASAP Launcher.**
  - Todos los ajustes del launcher original de JAXE.
  - Presets ASAP Quality, Balanced, Performance, RDNA 2, Safe Mode y
    Custom. Cada uno muestra qué cambia.
  - Perfiles para importar y exportar, y restauración de la configuración.
  - Detección de hardware y de capacidades D3D12.
  - FSR y Frame Generation separados, con etiquetas honestas sobre lo que
    realmente corre.
  - Warm Shaders y Fix Shaders, Benchmark, Diagnóstico, informe técnico,
    modo seguro.
- **Pantalla de carga con etapas reales**, sin porcentajes inventados.
- **Telemetría y benchmark.**
  - Exportan CSV y JSON.
  - Separan caché fría y caliente.
  - Para comparar con FG apagado y encendido, corré un benchmark de cada
    uno.

Detalle: `CHANGELOG.md`, `docs/asap-changes.md`, `docs/asap-audit.md`.

## Problemas conocidos

- **Prueba de concurrencia intermitente heredada de JAXE.** La prueba
  `watch::many_askers_tests::no_mapping_is_lost_between_askers` (registro
  de páginas con remapeos simultáneos) falla de vez en cuando en la CI de
  diagnóstico. El código es el de JAXE, sin cambios. Su efecto en el juego
  no está medido.
- **Pendiente de verificar en una GPU AMD:** autos negros, reflejos,
  iluminación y el costo de GPU a 540p. Usá *Diagnóstico GPU*.

## Ayudá a validarla (RX 6800 XT)

Seguí `docs/asap-testing.md`:

1. Benchmark con caché fría y luego caliente, en el mismo recorrido.
2. Benchmark con FG apagado y encendido.
3. Diagnóstico → **Generar informe técnico**, y compartí el archivo de
   `reports\`.

## Créditos

**JAXE** (eikkapine/jaxe) y su rama AMD: el núcleo, la traducción D3D12.X, el
traductor de shaders, el runtime HLE y el launcher original. Licencia
GPL-3.0-or-later.
