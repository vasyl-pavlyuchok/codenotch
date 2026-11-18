# NOTAS · Codenotch
Última actualización: 2026-11-12 · Sesión: sin comprobar
## Qué es
App de macOS que fija una pequeña muesca negra en el borde de la pantalla y muestra cuánto del límite de uso de cada asistente de código se ha gastado, y si trabaja, terminó o espera. Este repo es el fork de Vasyl del proyecto vinzdg/codenotch (README).

## Estado ahora
Rama `tb` (la de por defecto) con «Codenotch VP», reescritura en Objective-C en `VP-ObjC/` (anillos de sesión, semanal y Fable). Último commit 2026-11-12 (icono). Git: `Scripts/tb-statusline-wrapper.sh` modificado y `.hojas-de-ruta/` sin seguimiento.

## Hecho
- 2026-11-18 (PR136, rama `pr136/celda-wifi`, sin commit todavía): celda WiFi debajo de Claude y Codex, separada por una línea corta. El anillo muestra la señal (de −90 a −50 dBm, en verde, amarillo o rojo). Tiene tres vistas a elegir en Ajustes ▸ Vista del WiFi: solo el anillo, anillo con dBm, o anillo con bajada y subida en Mb/s. Al pasar el ratón sale una tarjeta con la señal, el tráfico, el enlace con el router, el margen sobre el ruido, el canal y el último test. «Medir velocidad ahora…» solo está en el menú y pide confirmación, porque satura la línea. Apagar «WiFi» en el menú para el temporizador y suelta CoreWLAN, así que no hace ninguna lectura. Se compila con `VP-ObjC/Scripts/build-vp-objc.sh`. Medido: la celda no añade CPU apreciable. Más tarde, el mismo día: la tarjeta da a Señal, Enlace y Margen un veredicto en color (Bueno, Regular o Malo) y una regla roja, amarilla y verde con un punto que marca dónde estás. Los umbrales están en `VPWiFiGauges` (NotchWindow.h). Hay una cuarta vista, «Anillo y enlace con el router», donde el anillo y el número muestran el enlace (escala de 0 a 900 Mb/s, cortes en 150 y 400). El engranaje es un 20 % más grande y el menú de ajustes está al 80 % (fuente del menú, deslizadores mini, icono de salir). Medido en directo: mesa −78 dBm, enlace de 59 Mb/s y 12 dB; salón −56 dBm, de 468 a 585 Mb/s y 37 dB.
- 2026-11-12: icono de la app rehecho como la barra vertical del borde derecho.
- 2026-10-21: renovación de token arreglada (respondía «Not logged in», PR82).
- 2026-10-20: abrir la app a mano es seguro (una sola copia, logs siempre escritos); versión 0.2.0 visible en ajustes.
- TASKS.md: M0 a M4 marcados casi todos como hechos (muesca, tooltip, capa de datos, proveedores Claude OAuth, Codex, Cursor, DeepSeek).

## Falta
- PR136: probar a mano el menú (apagar y encender el WiFi, cambiar de vista, el test con confirmación) y hacer commit de la rama `pr136/celda-wifi`.
- Consumo (resuelto el 18-nov, PR136): la app gastaba 4,5 s de CPU por minuto mientras Claude trabajaba. El perfil con `sample` mostró que la causa era volver a leer el SVG del logo en cada fotograma. Ahora el logo se lee una vez y se guarda, la animación va a 15 fps y no se redibuja nada con la muesca escondida. Además, por decisión del CEO, el logo ya no respira mientras Claude trabaja: se queda encendido en naranja fijo, y solo pulsa el círculo exterior cuando Claude te espera. Resultado: 0,44 s/min (−90 %) y unos 30 MB de RAM.
- `ManualProvider` (límites declarados por el usuario) sin marcar en TASKS.md.
- Resto de TASKS.md más allá de M4: sin comprobar (solo leí hasta la línea 160).

## Decisiones tomadas (y por qué)
- Port a Objective-C con clang · Swift falla en este Mac por SwiftBridging duplicado en las Command Line Tools (17-sep-2026).
- `VP/` (Swift) se conserva como referencia y vía de build si se arregla Swift.
- Claude usa el endpoint OAuth `/api/oauth/usage` en vez de parsear ficheros locales · da el porcentaje oficial (puede cambiar sin aviso).
- Codex se lee del disco, sin credencial ni red.

## Cómo se ejecuta / dónde está lo importante
- Cómo compilar: `VP-ObjC/README-VP.md`; Swift: `Makefile-vp`; original: `Makefile`. Código en `VP-ObjC/`, `VP/`, `Sources/`.
- Lee `~/.claude/state/usage-5h.json` (README-VP).

## Chats relacionados
- Grupo del panel: CLAUDE VP / Apps y diseños
