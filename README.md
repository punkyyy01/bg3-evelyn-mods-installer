# Instalador de mods de Evelyn para Baldur's Gate 3

Script para instalar, **de forma segura y reversible**, la configuración de mods usada para el personaje *Evelyn* (Unique Tav + cabello, rostro, maquillaje, tatuajes, accesorios y vestidos) en **Baldur's Gate 3 Patch 8 (Hotfix 11, v4.1.1.7854485)**.

> **Este repositorio NO contiene ningún mod.** Cada mod pertenece a su autor y se descarga a mano desde Nexus Mods. El script solo los localiza en tu PC, los verifica por hash (SHA-256), los instala en el sitio correcto y escribe el orden de carga exacto.

## Uso rápido

1. Descarga manualmente los **12 archivos** de la tabla de abajo (Nexus: *Files → Manual download → Slow download*; hace falta cuenta gratuita y confirmar contenido adulto para algunos). Déjalos en tu carpeta de **Descargas** (o en el Escritorio). El nombre da igual: se reconocen por contenido.
2. Cierra Baldur's Gate 3 (y el lanzador).
3. Descarga este repositorio (**Code → Download ZIP**), extráelo y haz doble clic en **Instalar.bat**.

O desde PowerShell, en un solo comando:

```powershell
$z="$env:TEMP\evelyn.zip"; iwr https://github.com/punkyyy01/bg3-evelyn-mods-installer/archive/refs/heads/main.zip -OutFile $z; Expand-Archive $z "$env:TEMP\evelyn" -Force; powershell -NoProfile -ExecutionPolicy Bypass -File (Get-ChildItem "$env:TEMP\evelyn" -Recurse -Filter Install-EvelynMods.ps1).FullName
```

(-ExecutionPolicy Bypass solo afecta a esa ejecución; no cambia la configuración de tu sistema. Revisa el script antes de ejecutarlo: es texto plano.)

## Archivos que debes descargar

| Mod | Versión | Archivo esperado |
|---|---|---|
| [Unique Tav PAK](https://www.nexusmods.com/baldursgate3/mods/2754?tab=files) | 1.6.3 | `Unique Tav PAK-2754-1-6-3-1718814257.zip` |
| [Unique Tav Data](https://www.nexusmods.com/baldursgate3/mods/2754?tab=files) | 1.6.1 | `Unique Tav Data-2754-1-6-1-1710978760.7z` |
| [Trips' Shader Compendium](https://www.nexusmods.com/baldursgate3/mods/4752?tab=files) | 2.1.0.0 | `Trips' Shader Compendium-4752-2-1-0-0-1725829532.zip` |
| [ImpUI Patch 8 CC fixes](https://www.nexusmods.com/baldursgate3/mods/366?tab=files) | 2.1.0.82 | `ImpUI Patch 8 CC fixes-366-2-1-0-82-1745351675.zip` |
| [Head Presets - UniqueTav](https://www.nexusmods.com/baldursgate3/mods/3024?tab=files) | 2.5 | `Head Presets - UniqueTav-3024-2-5-1697914630.zip` |
| [Mari's makeup - Unique Tav](https://www.nexusmods.com/baldursgate3/mods/4201?tab=files) | 1.0 | `Mari's makeup - Unique Tav-4201-1-0-1699914545.7z` |
| [Mari's tattoo - Unique Tav](https://www.nexusmods.com/baldursgate3/mods/3744?tab=files) | 1.1 | `Mari's tattoo - Unique Tav-3744-1-1-1700087102.7z` |
| [Tav's Hair Salon - Tav's Hairpack](https://www.nexusmods.com/baldursgate3/mods/213?tab=files) | 2.0.0.0 | `Tav's Hair Salon - Tav's Hairpack-213-V-2-0-0-0-1730255146.rar` |
| [HairMixer 2.0](https://www.nexusmods.com/baldursgate3/mods/3854?tab=files) | 1.2 | `HairMixer 2.0-3854-1-2-1701453373.zip` |
| [Astralities' Hair Color Supplement](https://www.nexusmods.com/baldursgate3/mods/2002?tab=files) | 3.0 | `Astralities' Hair Color Supplement-2002-3-0-1745004638.zip` |
| [Trips' Accessories - Patch 7](https://www.nexusmods.com/baldursgate3/mods/2067?tab=files) | 2.0.0.0 | `Trips' Accessories - Patch 7-2067-2-0-0-0-1725804728.zip` |
| [Flowy Dresses](https://www.nexusmods.com/baldursgate3/mods/329?tab=files) | 2.3 | `Flowy Dresses-329-2-3-1727025893.zip` |

Si descargas otra versión, el script lo detecta (`versión distinta`) y **no toca nada**.

## Qué hace el script

- Detecta el juego (Steam, bibliotecas en otros discos, GOG) y la carpeta de datos de Larian. Si tienes rutas raras: `-GamePath` y `-LarianRoot`.
- Comprueba **todo antes de cambiar nada**: archivos presentes, hashes, juego cerrado, espacio en disco. Si falta algo, te dice qué y dónde bajarlo.
- Mueve a una **copia de seguridad** (nunca borra) lo que estorba: mods ajenos, duplicados (p. ej. copias de mod.io), subcarpetas en `Mods`, restos de Unique Tav/Mari antiguos y `ModCrashSanityCheck`.
- Instala los 9 `.pak`, las 172 texturas de Unique Tav + Mari y escribe `modsettings.lsx` con el orden correcto (`unique_tav` el último), verificando hashes.
- Si algo falla a mitad, **deshace los cambios** de esa ejecución.
- Al terminar muestra una **huella de configuración**: si coincide con la de tus amigos, tienen exactamente lo mismo.

## Opciones

| Opción | Efecto |
|---|---|
| `-DryRun` | Simula; no cambia nada. |
| `-Verify` | Solo comprueba la instalación actual y muestra la huella. |
| `-Undo` | Deshace la última instalación desde la copia de seguridad. |
| `-KeepOtherMods` | No mueve los `.pak` ajenos (quedarán inactivos en el orden de carga). |
| `-SourceDir "D:\Mis descargas"` | Carpetas extra donde buscar (varias separadas por `;`). |
| `-OnlySourceDir` | Busca solo en `-SourceDir`. |
| `-GamePath` / `-LarianRoot` | Rutas manuales. |
| `-Yes` / `-NoPause` | Sin preguntas / sin pausa final. |
| `-InstallModManager` | Instala también .NET 8 Desktop Runtime (winget) y BG3 Mod Manager (GitHub oficial). Opcional. |

Registro de cada ejecución: `%TEMP%\EvelynMods-<fecha>.log`. Copias de seguridad: `<Larian>\EvelynMods_backup\<fecha>`.

## Notas importantes

- **Multijugador:** todos deben tener el mismo parche del juego y exactamente la misma lista de mods (compara la huella).
- **mod.io:** si tienes sesión iniciada con suscripciones, el juego puede volver a descargar mods (p. ej. ImpUI). Desconecta la cuenta de Larian/mod.io en el administrador de mods o cancela esas suscripciones.
- **Trips_Shader:** la primera vez, abre *Administrador de mods → Instalados* y comprueba que esté marcado.
- **Unique Tav 1.6.3 y Patch 8:** hay reportes mixtos de la comunidad (cuerpo invisible en algunos casos). Esta configuración se verificó cargando en el juego, pero el editor de personaje no se probó en todos los equipos.
- Si la carpeta del juego requiere permisos de administrador, el script pedirá confirmación de Windows (UAC) una vez.
- Windows de 64 bits, PowerShell 5.1 (incluido en Windows 10/11). Para archivos `.7z`/`.rar` usa `tar.exe` de Windows y, si hace falta, WinRAR o 7-Zip (el script ofrece instalar 7-Zip con winget).

## Licencia

Los scripts y archivos de datos de este repositorio están bajo licencia [MIT](LICENSE). Los mods **no** están incluidos ni cubiertos por ella; consulta la página de cada autor en Nexus Mods para sus condiciones. Proyecto no oficial, sin relación con Larian Studios ni Nexus Mods.