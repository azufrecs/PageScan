@echo off
setlocal
rem ============================================================
rem  PageScan - lanzador
rem    doble clic           -> modo automatico (recolectora o descarga)
rem    revisar_paginas.bat recolector   -> fuerza recoleccion
rem    revisar_paginas.bat descarga     -> fuerza descarga de estado.json
rem    revisar_paginas.bat -NoWindow    -> sin ventana resumen
rem    revisar_paginas.bat -NoPush      -> recolecta pero no sube a GitHub
rem  Programas y carpetas: paginas.txt
rem  Ajustes (guid de la recolectora, URL de GitHub): config.json
rem ============================================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0revisar_paginas.ps1" %*
if errorlevel 1 pause
endlocal
