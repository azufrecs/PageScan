# AGENTS.md - PageScan

Guia para trabajar en este proyecto (agregar programas, cambiar fuentes, tocar el motor).
Esta escrito para que un agente o una persona pueda retomar el proyecto sin contexto previo.

## Que es PageScan

Dos modos en un mismo script de PowerShell 5.1:

- **Recolector** (solo en la PC recolectora): recorre la raiz de las carpetas de `paginas.txt`,
  obtiene la **version local real** de cada programa (nombre de fichero o metadatos PE/MSI),
  consulta la **ultima version publicada** en la web, escribe `estado.json` y lo sube a GitHub.
- **Descarga** (cualquier otra PC): baja `estado.json` de GitHub y muestra solo los programas
  con `web > local`, con su pagina de descarga. No consulta versiones en vivo ni escribe nada
  (salvo `informe.html` local). Si no puede bajar de GitHub, usa la copia local de `estado.json`.

Objetivo del usuario: descargar los instaladores manualmente y archivarlos; PageScan solo avisa
que hay version nueva y da el enlace.

## Archivos

| Archivo | Rol | Se commitea |
|---|---|---|
| `revisar_paginas.ps1` | Motor completo (recolector, descarga, informe HTML, ventana WinForms, git push) | Si |
| `revisar_paginas.bat` | Lanzador de doble clic; pasa argumentos al .ps1 | Si |
| `paginas.txt` | Lista de programas/carpetas/fuentes/URLs (editable) | Si |
| `config.json` | GUID/serial de la PC recolectora, URL de `estado.json`, `git_push` | Si |
| `estado.json` | Resultado publicado; lo lee la PC de descarga | Si |
| `informe.html` | Informe local generado en cada corrida | No (gitignore) |
| `manual.txt` | Overrides manuales `id=version` | No (gitignore) |
| `psiphon3.exe`, `psiphon3.exe.orig` | VPN para abrir enlaces bloqueados | No (gitignore) |

Repositorio: `https://github.com/azufrecs/PageScan` (publico, rama `main`).
URL raw de estado: `https://raw.githubusercontent.com/azufrecs/PageScan/main/estado.json`.

## Uso

```
revisar_paginas.bat                  -> modo automatico (por MachineGuid / serial de D:)
revisar_paginas.bat recolector       -> fuerza recoleccion
revisar_paginas.bat descarga         -> fuerza descarga
revisar_paginas.bat -NoWindow        -> sin ventana resumen
revisar_paginas.bat -NoPush          -> recolecta pero no sube a GitHub
```

Parametros del .ps1: `-Modo auto|recolector|descarga` (posicional 0), `-NoWindow`, `-NoPush`,
y `-GuiFile` (interno, no usar a mano).

Deteccion de la PC recolectora: `MachineGuid` = `278ad08c-2794-499e-9939-e6ab251f5b53`
(HKLM:\SOFTWARE\Microsoft\Cryptography) o serial del volumen D: = `CCC765C0`.
No se usa nombre de PC ni IP (ambas PC se llaman igual). Si no coincide, modo descarga.

Al terminar (sin `-NoWindow`) la ventana se abre en un **proceso PowerShell oculto aparte**
(`Start-SummaryWindow` escribe un JSON temporal y lanza `powershell -WindowStyle Hidden -GuiFile`),
por lo que la consola del .bat se cierra y queda solo la ventana.

## Cómo agregar un programa nuevo (lo mas habitual)

1. Abre `paginas.txt` y agrega **una linea** al final del grupo que corresponda
   (`Instalados`, `No instalados` o `Curiosear`), con **7 columnas obligatorias** separadas por `|`
   y una **8a columna opcional** `descarga` (URL directa de descarga):

   ```
   id|nombre|grupo|carpeta|filtro|fuente|url[|descarga]
   ```

   Ejemplo real:
   ```
   ventoy|Ventoy|Instalados|D:\software\.ventoy|(?i)^ventoy-|winget:Ventoy.Ventoy|https://www.ventoy.net/en/download.html
   ```

2. Coloca el instalador en la carpeta (solo se mira la raiz, sin subcarpetas).
3. Prueba sin publicar:
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File .\revisar_paginas.ps1 -NoWindow -NoPush
   ```
   Mira la consola y `estado.json`. Debe salir `al dia`, `X -> Y` o, como mucho, `REVISAR` con motivo.
4. Si quedo bien, corre normal (sube `estado.json` a GitHub):
   ```
   .\revisar_paginas.bat
   ```
5. Commitea los cambios de codigo/datos (el `estado.json` ya lo commitea el script):
   ```
   git add paginas.txt revisar_paginas.ps1 .gitignore
   git commit -m "Agrega <programa>"
   git push
   ```

Reglas de las columnas:

- `id`: clave en `estado.json`. **No cambiarla** una vez publicado (rompe la comparacion historica).
  Minusculas, sin espacios (ej. `filezilla-server`, `notepad++`).
- `nombre`: texto visible en informe/ventana.
- `grupo`: `Instalados`, `No instalados` o `Curiosear`.
- `carpeta`: ruta con los instaladores (solo raiz).
- `filtro`: regex .NET sobre el nombre de fichero (vacio = todos). Usa `(?i)` para ignorar mayusculas.
  Sirve para excluir variantes (ej. `(?i)^TortoiseGit-\d` deja fuera el LanguagePack).
- `fuente`: ver tabla siguiente.
- `url`: pagina del programa (se abre en "Abrir", "Al dia" y "A revisar").
- `descarga` (opcional): URL directa de descarga; admite `{web}` para interpolar la version web
  o `re:REGEX` para extraerla (grupo 1, o el match completo si no hay grupo) del contenido de la
  URL consultada para la version (util cuando el enlace trae la version en el nombre del fichero,
  ej. N-Studio).
  Si se omite, el recolector la resuelve segun la fuente: `winget` usa la URL del instalador de
  winget, `github` usa el asset `.exe`/`.msi` de la release, `url`/`uptodown` usa la misma URL
  consultada para leer la version y `choco` cae a la columna `url`. Se guarda en `estado.json`
  como `descarga` y es la que abren "Descargar", "Abrir seleccionadas" y el doble clic en modo
  descarga cuando hay actualizacion.

## Fuentes de version web (`fuente`)

| Sintaxis | Que hace |
|---|---|
| `winget:ID` | `winget show --id ID --exact --source winget`; lee `Version:` (es/en) |
| `choco:ID` | API de chocolatey (OData), ultima version |
| `github:owner/repo` | `releases?per_page=1`; usa `tag_name` quitando prefijo `v` (incluye prereleases) |
| `uptodown:URL` | scrape de la pagina de uptodown (espejo para bloqueos desde Cuba) |
| `url:URL;REGEX` | regex .NET sobre el HTML; si hay grupos se unen con `.`; si el valor trae `, ; &` se separa y se toma la mayor |
| `url:URL` | solo enlace, no se puede obtener version (usalo con `browse` o acepta `revisar`) |
| `wezterm-nightly` | release `nightly` de `wezterm/wezterm`; lee el `ProductVersion` del `WezTerm-nightly-setup.exe` publicado (cacheado por SHA-256 en temp) |
| `browse` | solo enlace en "Para curiosear", no se verifica |

Notas:
- Prefiere la pagina oficial con `url:...;REGEX` cuando winget va atrasado o publica betas como
  estables (ej. TortoiseGit, TightVNC, FxSound: su release `latest` es la estable que ofrece la web).
- Para `url:` sobre una API JSON, el regex se aplica al texto crudo (ej. FxSound:
  `"name"\s*:\s*"Version\s+(\d+(?:\.\d+)+)"` sobre `/releases/latest`).
- N-Studio usa la API `https://api.nicke.tech/v1/downloads/latest?product=n-studio&includeBinaries=true`:
  version en `"version"` y descarga `re:` del `"fileName"` MSIX x64 -> `"downloadUrl"`.
- OpenCode (terminal y windows) usa `https://api.github.com/repos/anomalyco/opencode/releases/latest`
  con regex `"tag_name"\s*:\s*"v?([^"]+)"` y descarga `v{web}/<asset>`. No usar `github:anomalyco/opencode`:
  el repo publica prereleases `cli-rs-v...` como releases mas recientes y `github:` las incluiria.
- En regex de HTML usa `(?is)` si el texto esta en varias lineas.
- Para listas de versiones en una sola etiqueta (ej. XAMPP `8.2.37, 8.3.38 & 8.6.1`) el motor separa
  por `, ; &` y se queda con la mayor.
- `|` es separador de columnas: **no lo uses** dentro de filtros/regex/URLs.

## Como se obtiene la version local

1. Lista los ficheros de `carpeta` (raiz) y descarta extensiones `ini txt xml reg fac log jpg png
   lnk md json cfg url pdf` y nombres `key.*`, `BonusPresets*`, `Updater.exe`.
2. Aplica el `filtro`.
3. Intenta sacar la version del **nombre** con regex generica
   `(\d+(?:\.\d+)+(?:[\s._-]?(?:alpha|beta|rc)(?:[\s._-]?\d+)?)?)` y se queda con la mayor.
4. Casos especiales por `id` en `Get-VersionFromFileName`:
   - `7-zip`: `7z2606` -> `26.06`
   - `smadav`: `smadav2026rev160` -> `2026.16.0`
   - `timesynctool`: `NetTimeSetup-320a3` -> `3.20 Alpha 3`
   - `winmtr`: `WinMTR-v092` -> `0.92` (el PE del zip declara `0.9.0.2`, pero el tag oficial es `v0.92`)
   En `Get-LocalInfo`, casos especiales que no salen del nombre:
   - `psiphon`: compara fecha de publicacion de releases con el mtime del fichero.
   - `opencode-terminal`: identifica cada zip por SHA-256 contra el `digest` de los assets de
     `anomalyco/opencode` y toma la **menor** version entre `opencode-windows-x64.zip` y
     `opencode-windows-x64-baseline.zip` (ambos deben estar al dia). Sus metadatos PE no sirven:
     el `opencode.exe` de dentro declara la version de Bun (`1.4.4`), no la de OpenCode.
     El instalador `opencode-desktop-win-x64.exe` o su version comprimida
     `opencode-desktop-win-x64.zip` si traen `ProductVersion` (ej. `2.6.7`) y usan la deteccion
     generica por metadatos (en el zip se lee el `.exe` interno).
   - `wezterm`: el instalador nightly (`WezTerm-nightly-setup.zip`/`.exe`) no lleva version en el
     nombre; se lee el `ProductVersion` del PE (o del `.exe` dentro del `.zip`), con formato
     `YYYYMMDD-HHMMSS-<hash>` (ej. `20261223-231546-5bd1a6af`).
     `ConvertTo-VersionParts` compara `YYYYMMDD` y `HHMMSS`, asi que tambien detecta nuevas builds
     dentro del mismo dia. `Get-WezTermNightlyWebInfo` no baja el exe: reconstruye la version con
     la fecha/hora UTC y el hash corto del ultimo commit de `main` anterior a `asset.updated_at`
     (la API de commits de GitHub), que es exactamente lo que el build embebe en `ProductVersion`
     (ej. commit `5bd1a6af` del 2026-12-23T23:15:46Z -> `20261223-231546-5bd1a6af`).
5. Si ningun nombre trae version, cae a **metadatos** (`Get-VersionFromMetadata`):
   - `.exe`: mayor entre `FileVersion` y `ProductVersion`
   - `.zip`: extrae el `.exe`/`.msi` mas grande a temp y lee sus metadatos
   - `.msi`: `ProductVersion` via COM `WindowsInstaller.Installer`
6. `manual.txt` (opcional, ignorado por git) puede forzar la local: una linea `id=version` por programa.
   El resultado queda con nota `version manual (manual.txt)`.

## Comparacion de versiones

`ConvertTo-VersionParts` / `Compare-Versions`: se rellena a 4 numeros; pre-release
`alpha=1 < beta=2 < rc=3 < final=4`, y dentro del mismo tag se compara el numero (ej. Alpha 3 > Alpha 2).
Una version desconocida o vacia produce estado `revisar`.

Estados posibles (en `estado.json` se guarda `revisar` y `nota`; el estado se recalcula):

- `actualizacion`: `web > local` -> sale en la lista con enlace.
- `aldia`: iguales.
- `revisar`: falta local o web, o `web < local` (fuente desactualizada o version rara). Se muestra con motivo.

## estado.json

```json
{
  "generado": "yyyy-MM-ddTHH:mm:ss",
  "programas": [
    { "id": "...", "nombre": "...", "grupo": "...", "local": "...", "web": "...",
      "url": "...", "descarga": "...", "archivo": "...", "revisar": false, "nota": "" }
  ],
  "curiosear": [ { "id": "...", "nombre": "...", "url": "..." } ]
}
```

Se escribe en UTF-8 **sin BOM** (importante: los consumidores lo leen tal cual).
`descarga` es la URL directa resuelta por el recolector; si falta (estado.json viejo), el modo
descarga usa `url`.
El recolector, antes de leer `paginas.txt` y salvo `-NoPush`/`git_push=false`, intenta
`git pull --ff-only origin main` (actualiza motor/paginas; si hay cambios locales que chocan,
avisa y sigue con lo local). Ademas commitea y sube `estado.json` (`Invoke-GitPush`: `git add estado.json`,
commit `estado.json yyyy-MM-dd HH:mm`, `git push -u origin main`; si la rama no es `main`, la renombra).

## Git

- Rama `main`. Remoto `origin` = GitHub. Credenciales via Git Credential Manager.
- El script solo commitea `estado.json` automaticamente; el resto de cambios los commiteas tu.
- Mensajes en espanol, cortos: `estado.json 2026-12-21 18:53`, `Agrega <programa>`, etc.
- No commitear binarios ni artefactos: `.gitignore` ya cubre `informe.html`, `manual.txt`,
  `psiphon3.exe`, `psiphon3.exe.orig`, `.token`, `*.tmp`.
- Tras un push, el CDN de `raw.githubusercontent.com` puede tardar unos minutos en servir la
  version nueva; el modo descarga reintenta y si falla usa la copia local.

## Ventana resumen e informe

- Ventana WinForms: lista de actualizaciones (marcadas), y "A revisar" debajo.
  Botones: Abrir seleccionadas (avisa si Psiphon no esta activo), Ver informe, Curiosear, Abrir Psiphon, Cerrar.
  Doble clic abre el elemento.
- "Abrir Psiphon" busca primero `psiphon3.exe` en la carpeta del proyecto, luego
  `D:\software\.psiphon3\psiphon3.exe` y rutas tipicas. Psiphon **no** se verifica como programa
  (decision del usuario); solo es el acceso a enlaces bloqueados.
- `informe.html`: se regenera en cada corrida (recolector o descarga); no se publica.

## Trampas conocidas (leer antes de tocar el motor)

- PowerShell 5.1: `$ErrorActionPreference='Stop'` + `2>&1` sobre comandos nativos (git/winget)
  lanza `NativeCommandError` aunque el comando funcione. Dentro de funciones que llaman nativos
  se pone `$ErrorActionPreference='Continue'` (ver `Invoke-GitPush`, `Get-WingetVersion`).
- No forzar `ServicePointManager.SecurityProtocol`: rompia la consulta de pfSense.
- `estado.json` sin BOM; `informe.html` puede llevar BOM (el navegador lo tolera).
- `Invoke-WebRequest` con `-UseBasicParsing` y User-Agent de navegador; algunas paginas fallan sin UA.
- `paginas.txt`: una linea por programa, 7 columnas obligatorias + 8a `descarga` opcional, `#` para comentarios. Menos de 7 columnas se ignora con warning.
- FxSound: winget publicaba 1.2.18.0 (Beta) mientras la web descarga la release `latest` (1.2.16.0);
  por eso su fuente es la API `/releases/latest` y su `descarga` apunta al asset de esa release.
- OpenCode: los zip de terminal (`D:\software\.opencode_install\terminal`) no llevan version en
  el nombre y su `opencode.exe` reporta `FileVersion 1.4.4` (Bun); la version real se saca por
  SHA-256 contra los assets de GitHub. El repo publica prereleases `cli-rs-v...` mas recientes
  que la estable: usar siempre `/releases/latest`, no `github:`.
- N-Studio: la descarga oficial x64 actual es MSIX (`N-Studio_Free_<ver>_Package_x64.msix`); la
  columna `descarga` la extrae del JSON con `re:` para no quedar atada a una version fija.
- Filtros: excluir variantes (LanguagePack de TortoiseGit, Extension_Pack de VirtualBox, etc.)
  o la version local saldra mal.
- Telegram portable: el instalador se guarda comprimido como `td-portable-win-x64-<ver>.zip`; el
  filtro apunta a ese zip (la version sale del nombre), no a `Telegram.exe`, que puede quedar en
  una version vieja en la misma carpeta.
- Los ficheros `psiphon3.exe`/`psiphon3.exe.orig` no deben agregarse al repo.
- Uptodown se usa como espejo por bloqueos desde Cuba; si una web oficial no responde, considerar `uptodown:`.
- Wireshark: el filtro `^WiresharkPortable64_` deja fuera `npcap-*.exe.zip` (dependencia) y la version sale del nombre.
- WinMTR: el zip no trae version en el nombre (el PE dice `0.9.0.2`); la columna `descarga` usa `re:` sobre la API de GitHub para sacar el asset `.zip`.
- iperf3: los releases de `esnet/iperf` solo publican `iperf-<ver>.tar.gz`; la `descarga` se arma con `{web}`.
- WifiInfoView y TCPView: el zip no trae version en el nombre; se lee el PE del `.exe` mas grande y la web se consulta en la pagina del programa (no en el zip directo).

## Verificacion rapida

```
# sintaxis
[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path .\revisar_paginas.ps1), [ref]$null, [ref]$errs); $errs

# recolector sin publicar
powershell -NoProfile -ExecutionPolicy Bypass -File .\revisar_paginas.ps1 -NoWindow -NoPush

# descarga contra GitHub (o local si no hay red)
powershell -NoProfile -ExecutionPolicy Bypass -File .\revisar_paginas.ps1 descarga -NoWindow
```
