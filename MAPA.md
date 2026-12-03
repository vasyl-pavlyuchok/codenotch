# MAPA · Codenotch

Fork de vinzdg/codenotch. La versión que se usa es **Codenotch VP**, escrita en Objective-C, en la rama `tb`. Estado y decisiones: `NOTAS.md`.

```
VP-ObjC/          ← FUENTE DE VERDAD (la app instalada sale de aquí)
  *.m / *.h       coordinador (AppDelegate), lectores de uso (ClaudeOAuthUsage, ClaudeUsageFile, CodexUsageReader), ventana y menú (NotchWindow), WiFi
  Scripts/        build-vp-objc.sh (compila a build-objc/) e install-vp-objc.sh (copia a /Applications + LaunchAgent)
VP/               Swift: solo referencia (Swift no compila en este Mac)
Sources/ Tests/   código original del upstream (cerrado: no se toca)
Scripts/          utilidades: codenotch-login.sh (renovar login), sink de la statusline, firma
windows/ site/ docs/  upstream (cerrado)
build-objc/       salida de compilación (no se edita)
```

- Lo nuevo va en `VP-ObjC/`. Se compila con `bash VP-ObjC/Scripts/build-vp-objc.sh` y se instala con `bash VP-ObjC/Scripts/install-vp-objc.sh`.
- Log de la app: `/tmp/codenotch-vp.err.log` (con buffer: las líneas tardan en aparecer).
- El login de Claude caduca cada ~30 días: menú ▸ «Renovar login de Claude…».
