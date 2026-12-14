<#
.SYNOPSIS
  Instala la configuración de mods de Evelyn (Baldur's Gate 3, Patch 8) a partir de los
  archivos que TÚ has descargado de Nexus Mods. No incluye ni descarga ningún mod.

.DESCRIPTION
  1. Detecta el juego (Steam/GOG) y las carpetas de Larian.
  2. Localiza tus descargas por tamaño + SHA-256 (da igual el nombre del archivo).
  3. Comprueba todo ANTES de tocar nada. Si algo falta o es otra versión, no cambia nada.
  4. Mueve a una copia de seguridad (nunca borra) lo que estorba: mods ajenos, duplicados,
     restos de Unique Tav/Mari "replacer", subcarpetas en Mods.
  5. Instala los .pak, las texturas de Unique Tav y escribe modsettings.lsx con el orden exacto.
  6. Verifica el resultado y muestra una "huella" para comparar entre jugadores.
  Si algo falla a mitad, deshace los cambios de esa ejecución automáticamente.

.PARAMETER GamePath      Carpeta del juego (la que contiene "Data" y "bin"). Normalmente se detecta sola.
.PARAMETER LarianRoot    Carpeta %LOCALAPPDATA%\Larian Studios\Baldur's Gate 3 (normalmente se detecta sola).
.PARAMETER SourceDir     Carpeta(s) extra donde buscar los archivos descargados.
.PARAMETER DryRun        Simula: muestra qué haría sin cambiar nada.
.PARAMETER Verify        Solo comprueba la instalación actual y muestra la huella (no cambia nada).
.PARAMETER Undo          Deshace la última instalación usando la copia de seguridad.
.PARAMETER KeepOtherMods Deja los .pak ajenos en Mods (quedarán inactivos). Por defecto se mueven a la copia.
.PARAMETER Yes           No pregunta nada.
.PARAMETER NoPause       No espera una tecla al final.
.PARAMETER InstallModManager  Instala también .NET 8 Desktop Runtime (winget) y BG3 Mod Manager (opcional).
.PARAMETER ModManagerDir Carpeta para BG3 Mod Manager (por defecto %USERPROFILE%\BG3ModManager).
.PARAMETER OnlySourceDir  Busca solo en -SourceDir (no en Descargas/Escritorio).
.PARAMETER ForceExtractor (diagnóstico) dotnet | tar | 7z | winrar
#>
[CmdletBinding()]
param(
    [string]$GamePath,
    [string]$LarianRoot,
    [string[]]$SourceDir,
    [switch]$DryRun,
    [switch]$Verify,
    [switch]$Undo,
    [switch]$KeepOtherMods,
    [switch]$Yes,
    [switch]$NoPause,
    [switch]$InstallModManager,
    [switch]$OnlySourceDir,
    [string]$ModManagerDir,
    [ValidateSet('', 'dotnet', 'tar', '7z', 'winrar')][string]$ForceExtractor = ''
)

Set-StrictMode -Version 1.0
$SourceDir = @($SourceDir | Where-Object { $_ } | ForEach-Object { $_ -split ';' } | Where-Object { $_ })
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:Version = '1.0.0'
$script:ExpectedBuild = '27290467'          # Steam build de Patch 8 Hotfix 11 con el que se probó
$script:ExpectedGameVersion = '4.1.1.7854485'
$script:Warnings = New-Object System.Collections.ArrayList
$script:Actions = New-Object System.Collections.ArrayList
$script:ActionsFile = $null
$script:DryRun = [bool]$DryRun
$script:Staging = $null
$script:Ts = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:LogFile = Join-Path $env:TEMP ("EvelynMods-$($script:Ts).log")
$script:Interactive = $false
try { $script:Interactive = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected } catch { $script:Interactive = $false }

# ------------------------------------------------------------------ utilidades de salida
function Write-Step([string]$m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Write-Ok([string]$m) { Write-Host "  [OK] $m" -ForegroundColor Green }
function Write-Info([string]$m) { Write-Host "  $m" }
function Write-Warn2([string]$m) { Write-Host "  [!] $m" -ForegroundColor Yellow; [void]$script:Warnings.Add($m) }
function Write-Err2([string]$m) { Write-Host "  [X] $m" -ForegroundColor Red }
function Write-Sim([string]$m) { Write-Host "  [simulación] $m" -ForegroundColor DarkGray }

function New-Fail([string]$msg, [int]$code = 1) {
    $ex = New-Object System.Exception $msg
    $ex.Data['code'] = $code
    return $ex
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Format-Size([double]$b) {
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N1} MB' -f ($b / 1MB)) }
    return ('{0:N0} KB' -f ($b / 1KB))
}

function Get-Sha256([string]$path) { return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower() }

function Confirm-Continue([string]$question) {
    if ($Yes -or -not $script:Interactive) { return $true }
    $a = Read-Host "$question [S/n]"
    return ($a -eq '' -or $a -match '^(s|si|sí|y|yes)$')
}

function New-Dir([string]$path) { [void][IO.Directory]::CreateDirectory($path) }
function Remove-Safe-Tmp([string]$path) { try { [IO.File]::Delete($path) } catch { } }

function Get-DriveRoot([string]$path) {
    try { return [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($path)).ToUpper() } catch { return '' }
}

# ------------------------------------------------------------------ acciones con registro (para deshacer)
function Save-Actions {
    if ($script:DryRun -or -not $script:ActionsFile) { return }
    ConvertTo-Json -InputObject @($script:Actions.ToArray()) -Depth 4 | Set-Content -LiteralPath $script:ActionsFile -Encoding UTF8
}
function Add-Action($h) { [void]$script:Actions.Add([pscustomobject]$h); Save-Actions }

function Invoke-Native([string]$Exe, [string[]]$Arguments, [string]$WorkDir) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    if ($WorkDir) { $psi.WorkingDirectory = $WorkDir }
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync()
    $e = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $o.Result; Err = $e.Result }
}

function Copy-Tree([string]$src, [string]$dst) {
    New-Dir $dst
    $r = Invoke-Native "$env:SystemRoot\System32\robocopy.exe" @($src, $dst, '/E', '/IS', '/IT', '/R:2', '/W:2', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    if ($r.ExitCode -ge 8) { throw (New-Fail "robocopy falló (código $($r.ExitCode)) copiando '$src' -> '$dst'. $($r.Err)") }
}

function Move-Safe([string]$from, [string]$to) {
    if ($script:DryRun) { Write-Sim "mover '$from' -> '$to'"; return }
    New-Dir (Split-Path -Parent $to)
    if (Test-Path -LiteralPath $to) { throw (New-Fail "El destino de la copia de seguridad ya existe: $to") }
    $isDir = (Get-Item -LiteralPath $from -Force).PSIsContainer
    if ($isDir -and (Get-DriveRoot $from) -ne (Get-DriveRoot $to)) {
        Copy-Tree $from $to
        Remove-Item -LiteralPath $from -Recurse -Force
    } else {
        Move-Item -LiteralPath $from -Destination $to -Force
    }
    Add-Action @{ t = 'move'; from = $from; to = $to }
}

function Install-FileAtomic([string]$src, [string]$dst) {
    if ($script:DryRun) { Write-Sim "copiar '$src' -> '$dst'"; return }
    New-Dir (Split-Path -Parent $dst)
    $tmp = "$dst.evelyn_tmp"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    Copy-Item -LiteralPath $src -Destination $tmp -Force
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
    Move-Item -LiteralPath $tmp -Destination $dst -Force
    Add-Action @{ t = 'create'; path = $dst; kind = 'file' }
}

function Undo-Actions($actions) {
    $list = @($actions)
    [array]::Reverse($list)
    foreach ($a in $list) {
        try {
            switch ($a.t) {
                'create' {
                    if (Test-Path -LiteralPath $a.path) {
                        if ($a.kind -eq 'dir') { Remove-Item -LiteralPath $a.path -Recurse -Force } else { Remove-Item -LiteralPath $a.path -Force }
                    }
                }
                'replace' {
                    if ($a.backup -and (Test-Path -LiteralPath $a.backup)) {
                        if (Test-Path -LiteralPath $a.path) { (Get-Item -LiteralPath $a.path -Force).Attributes = 'Normal' }
                        Copy-Item -LiteralPath $a.backup -Destination $a.path -Force
                    } elseif (Test-Path -LiteralPath $a.path) {
                        Remove-Item -LiteralPath $a.path -Force
                    }
                }
                'move' {
                    if (Test-Path -LiteralPath $a.to) {
                        if (Test-Path -LiteralPath $a.from) {
                            Write-Warn2 "No se restauró '$($a.from)' porque ya existe algo en esa ruta. Está en: $($a.to)"
                        } else {
                            New-Dir (Split-Path -Parent $a.from)
                            $isDir = (Get-Item -LiteralPath $a.to -Force).PSIsContainer
                            if ($isDir -and (Get-DriveRoot $a.from) -ne (Get-DriveRoot $a.to)) {
                                Copy-Tree $a.to $a.from; Remove-Item -LiteralPath $a.to -Recurse -Force
                            } else {
                                Move-Item -LiteralPath $a.to -Destination $a.from -Force
                            }
                        }
                    }
                }
            }
        } catch {
            Write-Warn2 "No se pudo deshacer una acción ($($a.t)): $($_.Exception.Message)"
        }
    }
}

# ------------------------------------------------------------------ detección del juego
function Get-ShellDownloads {
    try {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}'
        if ($v) { return [Environment]::ExpandEnvironmentVariables($v) }
    } catch { }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

function Get-SteamRoots {
    $roots = New-Object System.Collections.ArrayList
    foreach ($k in @(@('HKCU:\Software\Valve\Steam', 'SteamPath'), @('HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath'), @('HKLM:\SOFTWARE\Valve\Steam', 'InstallPath'))) {
        try { $v = (Get-ItemProperty $k[0] -ErrorAction Stop).($k[1]); if ($v) { [void]$roots.Add(($v -replace '/', '\')) } } catch { }
    }
    [void]$roots.Add("${env:ProgramFiles(x86)}\Steam")
    [void]$roots.Add("$env:ProgramFiles\Steam")
    return $roots
}

function Find-GameCandidates {
    $cands = New-Object System.Collections.ArrayList
    $libs = New-Object System.Collections.ArrayList
    foreach ($r in (Get-SteamRoots)) {
        if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
        [void]$libs.Add($r)
        $vdf = Join-Path $r 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            try {
                foreach ($line in (Get-Content -LiteralPath $vdf -ErrorAction Stop)) {
                    if ($line -match '"path"\s+"(.+)"') { [void]$libs.Add(($Matches[1] -replace '\\\\', '\')) }
                }
            } catch { }
        }
    }
    # Bibliotecas típicas en otras unidades
    foreach ($d in [IO.DriveInfo]::GetDrives()) {
        try {
            if ($d.DriveType -ne 'Fixed' -and $d.DriveType -ne 'Removable') { continue }
            if (-not $d.IsReady) { continue }
            foreach ($sub in @('SteamLibrary', 'Steam', 'Games\Steam', 'Games\SteamLibrary', 'Program Files (x86)\Steam', 'Program Files\Steam')) {
                $p = Join-Path $d.Name $sub
                if (Test-Path -LiteralPath (Join-Path $p 'steamapps')) { [void]$libs.Add($p) }
            }
        } catch { }
    }
    foreach ($lib in ($libs | Select-Object -Unique)) {
        $dir = $null
        $acf = Join-Path $lib 'steamapps\appmanifest_1086940.acf'
        $build = $null
        if (Test-Path -LiteralPath $acf) {
            try {
                $txt = Get-Content -LiteralPath $acf -Raw
                if ($txt -match '"installdir"\s+"([^"]+)"') { $dir = Join-Path $lib "steamapps\common\$($Matches[1])" }
                if ($txt -match '"buildid"\s+"(\d+)"') { $build = $Matches[1] }
            } catch { }
        }
        if (-not $dir) { $dir = Join-Path $lib 'steamapps\common\Baldurs Gate 3' }
        if (Test-Path -LiteralPath (Join-Path $dir 'Data')) {
            [void]$cands.Add([pscustomobject]@{ Path = $dir; Source = 'Steam'; Build = $build })
        }
    }
    try {
        $g = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games\1456460669' -ErrorAction Stop).path
        if ($g -and (Test-Path -LiteralPath (Join-Path $g 'Data'))) { [void]$cands.Add([pscustomobject]@{ Path = $g; Source = 'GOG'; Build = $null }) }
    } catch { }
    return @($cands | Sort-Object Path -Unique)
}

function Resolve-GameDir([string]$given) {
    $p = $given.Trim('"').TrimEnd('\')
    $leaf = Split-Path -Leaf $p
    if ($leaf -ieq 'Data') { $p = Split-Path -Parent $p }
    elseif ($leaf -ieq 'bin') { $p = Split-Path -Parent $p }
    elseif (-not (Test-Path -LiteralPath (Join-Path $p 'Data'))) {
        foreach ($n in @('Baldurs Gate 3', "Baldur's Gate 3")) {
            if (Test-Path -LiteralPath (Join-Path $p "$n\Data")) { $p = Join-Path $p $n; break }
        }
    }
    return $p
}

function Get-GameProcess([string]$gameDir) {
    $res = @()
    foreach ($p in @(Get-Process -Name 'bg3', 'bg3_dx11' -ErrorAction SilentlyContinue)) {
        $pp = $null
        try { $pp = $p.Path } catch { }
        # Si no se puede leer la ruta del proceso, se asume que es el juego (más seguro)
        if (-not $pp -or $pp.StartsWith($gameDir, [StringComparison]::OrdinalIgnoreCase)) { $res += $p }
    }
    return $res
}

function Assert-GameDir([string]$p) {
    if (-not (Test-Path -LiteralPath (Join-Path $p 'Data'))) { throw (New-Fail "No encuentro la carpeta 'Data' en: $p") }
    if (-not ((Test-Path -LiteralPath (Join-Path $p 'bin\bg3.exe')) -or (Test-Path -LiteralPath (Join-Path $p 'bin\bg3_dx11.exe')))) {
        throw (New-Fail "No encuentro bin\bg3.exe en: $p (¿es la carpeta correcta de Baldur's Gate 3?)")
    }
}

# ------------------------------------------------------------------ extracción
function Find-7Zip {
    $c = @()
    try { $c += (Get-ItemProperty 'HKLM:\SOFTWARE\7-Zip' -ErrorAction Stop).Path + '7z.exe' } catch { }
    try { $c += (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\7-Zip' -ErrorAction Stop).Path + '7z.exe' } catch { }
    $c += "$env:ProgramFiles\7-Zip\7z.exe"; $c += "${env:ProgramFiles(x86)}\7-Zip\7z.exe"
    foreach ($n in '7z.exe', '7za.exe') { $g = Get-Command $n -ErrorAction SilentlyContinue; if ($g) { $c += $g.Source } }
    foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
    return $null
}
function Find-WinRar {
    $c = @("$env:ProgramFiles\WinRAR\WinRAR.exe", "${env:ProgramFiles(x86)}\WinRAR\WinRAR.exe")
    try { $c += (Get-ItemProperty 'HKLM:\SOFTWARE\WinRAR' -ErrorAction Stop).exe64 } catch { }
    foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
    return $null
}

function Clear-Dir([string]$d) {
    if (Test-Path -LiteralPath $d) { Get-ChildItem -LiteralPath $d -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
}

function Expand-Source([string]$archive, [string]$dest, [scriptblock]$check) {
    New-Dir $dest
    $ext = [IO.Path]::GetExtension($archive).ToLower()
    if ($ForceExtractor) { $order = @($ForceExtractor) }
    elseif ($ext -eq '.zip') { $order = @('dotnet', 'tar', '7z', 'winrar') }
    else { $order = @('tar', '7z', 'winrar') }
    $errors = New-Object System.Collections.ArrayList
    foreach ($m in $order) {
        try {
            Clear-Dir $dest
            switch ($m) {
                'dotnet' {
                    if ($ext -ne '.zip') { throw 'solo zip' }
                    Add-Type -AssemblyName System.IO.Compression.FileSystem
                    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $dest)
                }
                'tar' {
                    $tar = "$env:SystemRoot\System32\tar.exe"
                    if (-not (Test-Path -LiteralPath $tar)) { throw 'tar.exe no existe' }
                    $r = Invoke-Native $tar @('-xf', $archive, '-C', $dest)
                    if ($r.ExitCode -ne 0) { throw "tar código $($r.ExitCode): $($r.Err.Trim())" }
                }
                '7z' {
                    $z = Find-7Zip
                    if (-not $z) { throw '7-Zip no está instalado' }
                    $r = Invoke-Native $z @('x', '-y', "-o$dest", $archive)
                    if ($r.ExitCode -gt 1) { throw "7z código $($r.ExitCode): $($r.Err.Trim())" }
                }
                'winrar' {
                    $w = Find-WinRar
                    if (-not $w) { throw 'WinRAR no está instalado' }
                    $r = Invoke-Native $w @('x', '-ibck', '-y', '-o+', $archive) $dest
                    if ($r.ExitCode -gt 1) { throw "WinRAR código $($r.ExitCode)" }
                }
            }
            if (& $check) { return }
            throw 'el contenido extraído no es el esperado'
        } catch {
            [void]$errors.Add("$m -> $($_.Exception.Message)")
        }
    }
    # Último recurso: instalar 7-Zip con winget si está permitido
    if (-not $ForceExtractor -and -not $script:TriedWinget7z -and (Get-Command winget -ErrorAction SilentlyContinue)) {
        $script:TriedWinget7z = $true
        if ((Confirm-Continue "No pude extraer '$([IO.Path]::GetFileName($archive))'. ¿Instalo 7-Zip con winget (oficial) para poder hacerlo?")) {
            Write-Info 'Instalando 7-Zip con winget...'
            $r = Invoke-Native (Get-Command winget).Source @('install', '--id', '7zip.7zip', '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements')
            if ($r.ExitCode -eq 0 -and (Find-7Zip)) {
                $ForceExtractor2 = Find-7Zip
                Clear-Dir $dest
                $r2 = Invoke-Native $ForceExtractor2 @('x', '-y', "-o$dest", $archive)
                if ($r2.ExitCode -le 1 -and (& $check)) { return }
            }
        }
    }
    throw (New-Fail ("No pude extraer '$archive'. Intentos: " + ($errors -join ' | ') + ". Instala 7-Zip (https://www.7-zip.org) y vuelve a ejecutar."))
}

# ------------------------------------------------------------------ modsettings / huella
function Get-ModOrderFromLsx([string]$path) {
    try {
        $x = [xml](Get-Content -LiteralPath $path -Raw -Encoding UTF8)
        $res = @()
        foreach ($n in $x.SelectNodes("//node[@id='Mods']/children/node[@id='ModuleShortDesc']")) {
            $u = $n.SelectSingleNode("attribute[@id='UUID']"); $nm = $n.SelectSingleNode("attribute[@id='Name']")
            $res += [pscustomobject]@{ Uuid = $u.GetAttribute('value'); Name = $nm.GetAttribute('value') }
        }
        return $res
    } catch { return $null }
}

function Get-DataState($manifest, [string]$dataDir) {
    $base = Join-Path $dataDir 'Generated'
    $missing = @(); $bad = @(); $hashes = @{}
    foreach ($e in $manifest) {
        $fp = Join-Path $base ($e.path -replace '/', '\')
        if (-not (Test-Path -LiteralPath $fp)) { $missing += $e.path; continue }
        if ((Get-Item -LiteralPath $fp).Length -ne $e.size) { $bad += $e.path; continue }
        $h = Get-Sha256 $fp; $hashes[$e.path] = $h
        if ($h -ne $e.sha256) { $bad += $e.path }
    }
    return [pscustomobject]@{ Missing = $missing; Bad = $bad; Ok = ($missing.Count -eq 0 -and $bad.Count -eq 0); Hashes = $hashes }
}

function Get-Fingerprint($mods, [string]$modsDir, $dataState, $order) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($m in ($mods | Where-Object { $_.kind -eq 'pak' } | Sort-Object pak)) {
        $fp = Join-Path $modsDir $m.pak
        $h = 'MISSING'; if (Test-Path -LiteralPath $fp) { $h = Get-Sha256 $fp }
        [void]$sb.Append("$($m.pak)=$h;")
    }
    foreach ($k in ($dataState.Hashes.Keys | Sort-Object)) { [void]$sb.Append("$k=$($dataState.Hashes[$k]);") }
    if ($dataState.Missing.Count) { [void]$sb.Append("datamissing=$($dataState.Missing.Count);") }
    foreach ($o in @($order)) { [void]$sb.Append("$($o.Uuid);") }
    $bytes = [Text.Encoding]::UTF8.GetBytes($sb.ToString())
    $sha = [Security.Cryptography.SHA256]::Create()
    return (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('X2') }) -join '').Substring(0, 16)
}

# ------------------------------------------------------------------ BG3 Mod Manager (opcional)
function Test-DotNet8Desktop {
    try {
        $dn = Get-Command dotnet -ErrorAction SilentlyContinue
        if ($dn) {
            $r = Invoke-Native $dn.Source @('--list-runtimes')
            if ($r.Out -match 'Microsoft\.WindowsDesktop\.App 8\.') { return $true }
        }
    } catch { }
    foreach ($b in @("$env:ProgramFiles\dotnet\shared\Microsoft.WindowsDesktop.App", "${env:ProgramFiles(x86)}\dotnet\shared\Microsoft.WindowsDesktop.App")) {
        if ((Test-Path -LiteralPath $b) -and (Get-ChildItem -LiteralPath $b -Directory -Filter '8.*' -ErrorAction SilentlyContinue)) { return $true }
    }
    return $false
}

function Install-ModManager([string]$targetDir, [string]$staging) {
    Write-Step 'BG3 Mod Manager (opcional)'
    if (Test-DotNet8Desktop) { Write-Ok '.NET 8 Desktop Runtime ya instalado' }
    elseif ($script:DryRun) { Write-Sim 'instalar .NET 8 Desktop Runtime con winget' }
    else {
        $wg = Get-Command winget -ErrorAction SilentlyContinue
        if (-not $wg) {
            Write-Warn2 'Falta .NET 8 Desktop Runtime x64 y no hay winget. Instálalo desde https://dotnet.microsoft.com/download/dotnet/8.0 (Desktop Runtime, x64).'
        } elseif (Confirm-Continue 'Falta .NET 8 Desktop Runtime. ¿Lo instalo con winget (Microsoft)?') {
            $r = Invoke-Native $wg.Source @('install', '--id', 'Microsoft.DotNet.DesktopRuntime.8', '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements')
            if ($r.ExitCode -eq 0 -or (Test-DotNet8Desktop)) { Write-Ok '.NET 8 Desktop Runtime instalado' }
            else { Write-Warn2 "winget no pudo instalar .NET 8 (código $($r.ExitCode)). Instálalo a mano desde https://dotnet.microsoft.com/download/dotnet/8.0" }
        }
    }
    if ($script:DryRun) { Write-Sim "descargar BG3 Mod Manager (GitHub oficial) en '$targetDir'"; return }
    if (Test-Path -LiteralPath (Join-Path $targetDir 'BG3ModManager.exe')) { Write-Ok "BG3 Mod Manager ya está en $targetDir"; return }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/LaughingLeader/BG3ModManager/releases/latest' -Headers @{ 'User-Agent' = 'EvelynModsInstaller' } -TimeoutSec 30
        $asset = $rel.assets | Where-Object { $_.name -match '^BG3ModManager.*\.zip$' } | Select-Object -First 1
        if (-not $asset) { throw 'no encontré el ZIP en la última release' }
        $zip = Join-Path $staging $asset.name
        Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip -UseBasicParsing -TimeoutSec 300
        $tmp = Join-Path $staging 'bg3mm'
        Expand-Source $zip $tmp ({ Test-Path -LiteralPath (Join-Path $tmp 'BG3ModManager.exe') }.GetNewClosure())
        New-Dir $targetDir
        Copy-Tree $tmp $targetDir
        Add-Action @{ t = 'create'; path = $targetDir; kind = 'dir' }
        Write-Ok "BG3 Mod Manager $($rel.tag_name) instalado en $targetDir"
    } catch {
        Write-Warn2 "No pude instalar BG3 Mod Manager automáticamente ($($_.Exception.Message)). Bájalo de https://github.com/LaughingLeader/BG3ModManager/releases/latest (no es imprescindible)."
    }
}

# ================================================================== PRINCIPAL
$script:ExitCode = 0
$script:TriedWinget7z = $false
$transcribing = $false
try { Start-Transcript -Path $script:LogFile -Force | Out-Null; $transcribing = $true } catch { }

function Invoke-Main {
    Write-Host ''
    Write-Host "Instalador de mods de Evelyn para Baldur's Gate 3  v$($script:Version)" -ForegroundColor Magenta
    if ($script:DryRun) { Write-Host 'MODO SIMULACIÓN: no se cambiará nada.' -ForegroundColor Yellow }
    Write-Info "Registro de esta ejecución: $($script:LogFile)"

    if ($env:OS -ne 'Windows_NT') { throw (New-Fail 'Este instalador solo funciona en Windows.') }
    if ($PSVersionTable.PSVersion.Major -lt 5) { throw (New-Fail 'Necesitas PowerShell 5.1 o superior (Windows 10/11 ya lo traen).') }

    # ---- datos del repositorio
    $root = $PSScriptRoot
    if (-not $root) { throw (New-Fail 'No puedo saber dónde está el script. Ejecútalo con -File desde la carpeta extraída del repositorio.') }
    $modsJson = Join-Path $root 'data\mods.json'
    $manifestJson = Join-Path $root 'data\unique_tav_manifest.json'
    $template = Join-Path $root 'data\modsettings.template.lsx'
    foreach ($f in @($modsJson, $manifestJson, $template)) {
        if (-not (Test-Path -LiteralPath $f)) { throw (New-Fail "Falta el archivo '$f'. Extrae el ZIP COMPLETO del repositorio (no solo el .ps1) y ejecuta desde ahí.") }
    }
    # (el paréntesis + ForEach-Object desenrolla el array que PowerShell 5.1 devuelve de golpe)
    $mods = @((Get-Content -LiteralPath $modsJson -Raw -Encoding UTF8 | ConvertFrom-Json) | ForEach-Object { $_ })
    $manifest = @((Get-Content -LiteralPath $manifestJson -Raw -Encoding UTF8 | ConvertFrom-Json) | ForEach-Object { $_ })
    $tplOrder = Get-ModOrderFromLsx $template
    if (-not $tplOrder) { throw (New-Fail 'La plantilla modsettings.template.lsx está dañada. Descarga de nuevo el repositorio.') }
    $paks = @($mods | Where-Object { $_.kind -eq 'pak' })
    $dataMods = @($mods | Where-Object { $_.kind -eq 'data' } | Sort-Object order)

    # ---- rutas
    Write-Step 'Detectando el juego y las carpetas'
    $gameDir = $null; $build = $null
    if ($GamePath) {
        $gameDir = Resolve-GameDir $GamePath
    } else {
        $cands = @(Find-GameCandidates)
        if ($cands.Count -ge 1) {
            $gameDir = $cands[0].Path; $build = $cands[0].Build
            if ($cands.Count -gt 1) { Write-Warn2 "Hay varias instalaciones; uso la primera ($gameDir). Usa -GamePath para elegir otra." }
        } elseif ($script:Interactive -and -not $Yes) {
            $typed = Read-Host "No encuentro Baldur's Gate 3 automáticamente. Pega la ruta de su carpeta (la que contiene 'Data' y 'bin')"
            if ($typed) { $gameDir = Resolve-GameDir $typed }
        }
    }
    if (-not $gameDir) { throw (New-Fail "No encuentro Baldur's Gate 3. Ejecuta de nuevo con:  -GamePath `"D:\Ruta\Baldurs Gate 3`"") }
    Assert-GameDir $gameDir
    $dataDir = Join-Path $gameDir 'Data'
    Write-Ok "Juego: $gameDir"
    if ($build -and $build -ne $script:ExpectedBuild) {
        Write-Warn2 "Tu build de Steam es $build y esta configuración se probó con $($script:ExpectedBuild) (v$($script:ExpectedGameVersion)). Para jugar juntos todos deben tener el mismo parche."
    } elseif ($build) { Write-Ok "Versión del juego: build $build (coincide)" }

    if (-not $LarianRoot) { $LarianRoot = Join-Path $env:LOCALAPPDATA "Larian Studios\Baldur's Gate 3" }
    $LarianRoot = $LarianRoot.TrimEnd('\')
    $modsDir = Join-Path $LarianRoot 'Mods'
    $profileDir = Join-Path $LarianRoot 'PlayerProfiles\Public'
    $msFile = Join-Path $profileDir 'modsettings.lsx'
    $backupRoot = Join-Path $LarianRoot 'EvelynMods_backup'
    if (-not (Test-Path -LiteralPath $LarianRoot)) { Write-Warn2 "No existe $LarianRoot (¿nunca abriste el juego?). Se creará." }
    Write-Ok "Datos de Larian: $LarianRoot"

    # ---- deshacer
    if ($Undo) {
        Write-Step 'Deshaciendo la última instalación'
        $last = $null
        if (Test-Path -LiteralPath $backupRoot) {
            $last = Get-ChildItem -LiteralPath $backupRoot -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'actions.json') } | Sort-Object Name -Descending | Select-Object -First 1
        }
        if (-not $last) { throw (New-Fail "No hay ninguna instalación que deshacer en $backupRoot") }
        Write-Info "Usando la copia de seguridad: $($last.FullName)"
        $acts = @((Get-Content -LiteralPath (Join-Path $last.FullName 'actions.json') -Raw -Encoding UTF8 | ConvertFrom-Json) | ForEach-Object { $_ })
        if (Get-GameProcess $gameDir) { throw (New-Fail "Cierra Baldur's Gate 3 antes de deshacer.") }
        if (-not (Confirm-Continue "Se deshacerán $($acts.Count) acciones. ¿Continuar?")) { throw (New-Fail 'Cancelado.') }
        if ($script:DryRun) { Write-Sim "deshacer $($acts.Count) acciones"; }
        else {
            Undo-Actions $acts
            Move-Item -LiteralPath (Join-Path $last.FullName 'actions.json') -Destination (Join-Path $last.FullName 'actions.undone.json') -Force
        }
        Write-Ok 'Instalación deshecha. Tus mods y tu modsettings anteriores han vuelto a su sitio.'
        return
    }

    # ---- juego en ejecución
    $running = Get-GameProcess $gameDir
    if ($running -and -not $Verify -and -not $script:DryRun) { throw (New-Fail "Baldur's Gate 3 está abierto. Ciérralo del todo y vuelve a ejecutar." 3) }
    if ($running) { Write-Warn2 'El juego está abierto (solo lectura/simulación, sigo).' }

    # ---- estado actual
    Write-Step 'Estado actual'
    $modsExists = Test-Path -LiteralPath $modsDir
    $status = @{}
    foreach ($m in $paks) {
        $fp = Join-Path $modsDir $m.pak
        $st = 'ausente'
        if ($modsExists -and (Test-Path -LiteralPath $fp)) {
            if ((Get-Item -LiteralPath $fp).Length -eq $m.pakSize -and (Get-Sha256 $fp) -eq $m.pakSha256) { $st = 'ok' } else { $st = 'distinto' }
        }
        $status[$m.id] = $st
    }
    $dataExists = Test-Path -LiteralPath (Join-Path $dataDir 'Generated\Public\Shared\Assets\unique_tav')
    $dataState = Get-DataState $manifest $dataDir
    $dataOk = $dataState.Ok
    foreach ($m in $paks) { $c = 'Green'; if ($status[$m.id] -ne 'ok') { $c = 'Yellow' }; Write-Host ("  {0,-42} {1}" -f $m.title, $status[$m.id]) -ForegroundColor $c }
    $dc = 'Yellow'; if ($dataOk) { $dc = 'Green' }
    Write-Host ("  {0,-42} {1}" -f 'Texturas Unique Tav + Mari (172 archivos)', $(if ($dataOk) { 'ok' } else { "faltan $($dataState.Missing.Count), distintos $($dataState.Bad.Count)" })) -ForegroundColor $dc

    # contenido de Mods
    $ourNames = @{}; foreach ($m in $paks) { $ourNames[$m.pak.ToLower()] = $m }
    $sizeSet = @{}; foreach ($m in $paks) { $sizeSet[[int64]$m.pakSize] = $m }
    $quarantine = New-Object System.Collections.ArrayList
    if ($modsExists) {
        foreach ($it in (Get-ChildItem -LiteralPath $modsDir -Force)) {
            $n = $it.Name.ToLower()
            if ($n -eq 'desktop.ini' -or $n -eq 'thumbs.db' -or $n.EndsWith('.evelyn_tmp')) { continue }
            if ($ourNames.ContainsKey($n)) { continue }
            if ($it.PSIsContainer) { [void]$quarantine.Add([pscustomobject]@{ Item = $it; Why = 'subcarpeta (el juego reinicia el orden de mods si hay subcarpetas en Mods)'; Forced = $true }); continue }
            $dup = $false
            if ($sizeSet.ContainsKey([int64]$it.Length)) {
                $mm = $sizeSet[[int64]$it.Length]
                if ((Get-Sha256 $it.FullName) -eq $mm.pakSha256) { $dup = $true }
            }
            if ($dup) { [void]$quarantine.Add([pscustomobject]@{ Item = $it; Why = 'duplicado de un mod de la lista (p. ej. copia de mod.io)'; Forced = $true }) }
            elseif ($KeepOtherMods) { Write-Warn2 "Mod ajeno que se queda en Mods (inactivo, no estará en el orden de carga): $($it.Name)" }
            else { [void]$quarantine.Add([pscustomobject]@{ Item = $it; Why = 'mod ajeno a esta configuración'; Forced = $false }) }
        }
    }

    # Restos de variantes replacer de Mari y carpeta unique_tav antigua
    $replDir = Join-Path $dataDir 'Generated\Public\Shared\Assets\Characters\_Models\_SharedAssets\SHARED_Atlas\Resources'
    $replFiles = @()
    foreach ($rn in @('Skin_Atlas_Head_SHR_Makeup_A_MSK2.dds', 'Skin_Atlas_Head_SHR_Tattoo_A_MSK1.dds')) {
        $rp = Join-Path $replDir $rn
        if (Test-Path -LiteralPath $rp) { $replFiles += $rp }
    }
    $utDir = Join-Path $dataDir 'Generated\Public\Shared\Assets\unique_tav'
    $sanity = Join-Path $LarianRoot 'ModCrashSanityCheck'

    # ---- modsettings actual
    $curOrder = $null; $msSame = $false
    if (Test-Path -LiteralPath $msFile) {
        $curOrder = Get-ModOrderFromLsx $msFile
        if ($curOrder) { $msSame = (($curOrder.Uuid -join ',') -eq ($tplOrder.Uuid -join ',')) }
    }

    # ---- solo verificar
    if ($Verify) {
        Write-Step 'Verificación'
        $allOk = $true
        foreach ($m in $paks) { if ($status[$m.id] -ne 'ok') { $allOk = $false; Write-Err2 "$($m.title): $($status[$m.id])  ($($m.pak))" } }
        if (-not $dataOk) { $allOk = $false; Write-Err2 "Texturas: faltan $($dataState.Missing.Count) y $($dataState.Bad.Count) son distintas." }
        if ($dataState.Bad.Count) { $dataState.Bad | Select-Object -First 5 | ForEach-Object { Write-Info "   distinto: $_" } }
        if (-not $msSame) { $allOk = $false; Write-Err2 'modsettings.lsx no tiene el orden esperado (o no existe).' }
        if ($quarantine.Count) { $allOk = $false; Write-Err2 "Hay $($quarantine.Count) elementos extra en Mods: $((($quarantine | ForEach-Object { $_.Item.Name }) -join ', '))" }
        if ($replFiles.Count) { $allOk = $false; Write-Err2 'Quedan texturas "replacer" de Mari en Data.' }
        $fp = Get-Fingerprint $mods $modsDir $dataState $curOrder
        if ($allOk) { Write-Ok 'Todo coincide con la configuración de referencia.' }
        Write-Host ''
        Write-Host "  HUELLA DE CONFIGURACIÓN: $fp" -ForegroundColor Magenta
        Write-Info '(Si todos tienen la misma huella, tienen exactamente los mismos mods, texturas y orden.)'
        if (-not $allOk) { $script:ExitCode = 1 }
        return
    }

    # ---- buscar descargas
    Write-Step 'Buscando tus descargas de Nexus'
    $needArchive = @()
    foreach ($m in $mods) {
        if ($m.kind -eq 'pak' -and $status[$m.id] -ne 'ok') { $needArchive += $m }
        elseif ($m.kind -eq 'data' -and -not $dataOk) { $needArchive += $m }
    }
    $found = @{}
    if ($needArchive.Count -gt 0) {
        $dirs = New-Object System.Collections.ArrayList
        foreach ($d in @($SourceDir)) { if ($d) { [void]$dirs.Add($d.Trim('"')) } }
        if (-not $OnlySourceDir) {
            [void]$dirs.Add($root); [void]$dirs.Add((Join-Path $root 'descargas')); [void]$dirs.Add((Get-Location).Path)
            [void]$dirs.Add((Get-ShellDownloads)); [void]$dirs.Add((Join-Path $env:USERPROFILE 'Downloads'))
            try { [void]$dirs.Add([Environment]::GetFolderPath('Desktop')) } catch { }
        }
        $dirs = @($dirs | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | ForEach-Object { (Resolve-Path -LiteralPath $_).ProviderPath.TrimEnd('\') } | Select-Object -Unique)
        Write-Info ('Carpetas revisadas: ' + ($dirs -join '; '))
        $bySize = @{}
        foreach ($m in $needArchive) {
            if (-not $bySize.ContainsKey([int64]$m.size)) { $bySize[[int64]$m.size] = New-Object System.Collections.ArrayList }
            [void]$bySize[[int64]$m.size].Add($m)
        }
        $modIds = @{}; foreach ($m in $mods) { $modIds["$($m.modId)"] = $true }
        $suspects = New-Object System.Collections.ArrayList
        $partials = New-Object System.Collections.ArrayList
        foreach ($d in $dirs) {
            foreach ($f in (Get-ChildItem -LiteralPath $d -File -Force -ErrorAction SilentlyContinue)) {
                $ex = $f.Extension.ToLower()
                if ($ex -in '.crdownload', '.part', '.tmp', '.download', '.opdownload') { [void]$partials.Add($f.Name); continue }
                if ($ex -notin '.zip', '.7z', '.rar') { continue }
                $hit = $false
                if ($bySize.ContainsKey([int64]$f.Length)) {
                    $h = $null
                    foreach ($m in $bySize[[int64]$f.Length]) {
                        if ($found.ContainsKey($m.id)) { continue }
                        if (-not $h) { $h = Get-Sha256 $f.FullName }
                        if ($h -eq $m.sha256) { $found[$m.id] = $f.FullName; $hit = $true; break }
                    }
                    if (-not $hit -and $h) { [void]$suspects.Add("'$($f.Name)' tiene el tamaño correcto pero el contenido no coincide (archivo dañado). Vuelve a descargarlo.") }
                }
                if (-not $hit -and $f.Name -match '-(\d+)-') {
                    if ($modIds.ContainsKey($Matches[1])) { [void]$suspects.Add("'$($f.Name)' (mod $($Matches[1])) no coincide con la versión/variante exigida.") }
                }
            }
        }
        $missing = @($needArchive | Where-Object { -not $found.ContainsKey($_.id) })
        foreach ($m in $needArchive) {
            if ($found.ContainsKey($m.id)) { Write-Ok "$($m.title) $($m.version)  <-  $([IO.Path]::GetFileName($found[$m.id]))" }
        }
        if ($missing.Count -gt 0) {
            Write-Host ''
            Write-Err2 "Faltan $($missing.Count) archivo(s). NO se ha cambiado nada. Descárgalos de Nexus (Files > Manual > Slow download) a tu carpeta de Descargas:"
            foreach ($m in $missing) { Write-Host ("    - {0}  ->  archivo '{1}' versión {2}`n      {3}" -f $m.title, $m.title, $m.version, $m.url) -ForegroundColor Yellow }
            if ($suspects.Count) { Write-Host ''; Write-Warn2 'Archivos parecidos que NO sirven:'; $suspects | Select-Object -Unique | ForEach-Object { Write-Info "   $_" } }
            if ($partials.Count) { Write-Warn2 ('Descargas sin terminar: ' + (($partials | Select-Object -Unique) -join ', ')) }
            Write-Info 'Cuando los tengas, vuelve a ejecutar el instalador. (Si están en otra carpeta: -SourceDir "D:\Ruta")'
            $script:ExitCode = 2
            return
        }
    } else {
        Write-Ok 'No hace falta ningún archivo descargado: todo está ya instalado.'
    }

    # ---- espacio en disco
    $need = @{}
    function Add-Need([string]$path, [double]$bytes) { $r = Get-DriveRoot $path; if ($r) { if (-not $need.ContainsKey($r)) { $need[$r] = 0 }; $need[$r] += $bytes } }
    Add-Need $env:TEMP (1.6GB)
    foreach ($m in $needArchive) { if ($m.kind -eq 'pak') { Add-Need $LarianRoot ([double]$m.pakSize * 1.05) } }
    if (-not $dataOk) { Add-Need $dataDir 0.8GB; if ($dataExists) { Add-Need $LarianRoot 0.8GB } }
    foreach ($k in $need.Keys) {
        try {
            $free = (New-Object IO.DriveInfo $k).AvailableFreeSpace
            if ($free -lt $need[$k]) { throw (New-Fail "Poco espacio en $k : libres $(Format-Size $free), necesarios aprox. $(Format-Size $need[$k]). Libera espacio y repite.") }
        } catch [System.ArgumentException] { }
    }

    # ---- plan
    Write-Step 'Plan'
    if ($needArchive.Count -eq 0 -and $quarantine.Count -eq 0 -and $replFiles.Count -eq 0 -and $msSame) {
        Write-Ok 'Ya está todo instalado y en orden. Nada que hacer.'
        $dsOk = $dataState
        $fpOk = Get-Fingerprint $mods $modsDir $dsOk $curOrder
        Write-Host "  HUELLA DE CONFIGURACIÓN: $fpOk" -ForegroundColor Magenta
        return
    }
    foreach ($q in $quarantine) { Write-Info "A copia de seguridad: $($q.Item.Name)  [$($q.Why)]" }
    foreach ($r in $replFiles) { Write-Info "A copia de seguridad: $(Split-Path -Leaf $r)  [variante 'replacer' de Mari]" }
    if ((-not $dataOk) -and $dataExists) { Write-Info 'A copia de seguridad: carpeta unique_tav antigua/incompleta' }
    if (Test-Path -LiteralPath $sanity) { Write-Info 'A copia de seguridad: ModCrashSanityCheck (hace que el juego desactive mods)' }
    foreach ($m in $needArchive) { Write-Info "Instalar: $($m.title) $($m.version)" }
    if (-not $msSame) {
        $cnt = 0; if ($curOrder) { $cnt = @($curOrder).Count }
        Write-Info "Escribir modsettings.lsx con el orden de carga exacto (actual: $cnt mods; se guarda copia)."
    }
    if ($quarantine | Where-Object { -not $_.Forced }) { Write-Warn2 'Los mods ajenos NO estarán activos. Para jugar juntos todos deben tener exactamente la misma lista.' }
    if ($script:DryRun) { Write-Sim 'fin del plan. No se ha cambiado nada.' }

    # ---- elevación si hace falta escribir en la carpeta del juego
    if (-not $script:DryRun -and -not $dataOk) {
        $writable = $true
        $probe = Join-Path $dataDir (".evelyn_write_test_" + [guid]::NewGuid().ToString('N'))
        try { Set-Content -LiteralPath $probe -Value 'x' -ErrorAction Stop; Remove-Item -LiteralPath $probe -Force } catch { $writable = $false }
        if (-not $writable) {
            if (Test-IsAdmin) { throw (New-Fail "No puedo escribir en $dataDir ni siendo administrador (¿antivirus o 'Acceso controlado a carpetas'?).") }
            Write-Warn2 'La carpeta del juego necesita permisos de administrador. Voy a reabrir el instalador pidiendo permiso (UAC).'
            $argl = New-Object System.Collections.ArrayList
            [void]$argl.Add('-NoProfile'); [void]$argl.Add('-ExecutionPolicy'); [void]$argl.Add('Bypass'); [void]$argl.Add('-File'); [void]$argl.Add("`"$PSCommandPath`"")
            [void]$argl.Add('-GamePath'); [void]$argl.Add("`"$gameDir`""); [void]$argl.Add('-LarianRoot'); [void]$argl.Add("`"$LarianRoot`"")
            $allSrc = @(@($SourceDir) + @((Get-ShellDownloads), (Join-Path $env:USERPROFILE 'Downloads'), [Environment]::GetFolderPath('Desktop')) | Where-Object { $_ } | Select-Object -Unique)
            [void]$argl.Add('-SourceDir'); [void]$argl.Add(('"' + ($allSrc -join ';') + '"'))
            if ($KeepOtherMods) { [void]$argl.Add('-KeepOtherMods') }
            if ($InstallModManager) { [void]$argl.Add('-InstallModManager'); if ($ModManagerDir) { [void]$argl.Add('-ModManagerDir'); [void]$argl.Add("`"$ModManagerDir`"") } else { [void]$argl.Add('-ModManagerDir'); [void]$argl.Add("`"$(Join-Path $env:USERPROFILE 'BG3ModManager')`"") } }
            if ($Yes) { [void]$argl.Add('-Yes') }
            if ($OnlySourceDir) { [void]$argl.Add('-OnlySourceDir') }
            if ($ForceExtractor) { [void]$argl.Add('-ForceExtractor'); [void]$argl.Add($ForceExtractor) }
            try {
                $pr = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList ($argl -join ' ') -Verb RunAs -Wait -PassThru
                $script:ExitCode = $pr.ExitCode
            } catch { throw (New-Fail 'No se concedió el permiso de administrador. Vuelve a ejecutar y pulsa "Sí" en la ventana de Windows, o ejecuta PowerShell como administrador.') }
            return
        }
    }

    if (-not $script:DryRun) {
        if (-not (Confirm-Continue 'Todo listo. ¿Aplico los cambios (con copia de seguridad)?')) { throw (New-Fail 'Cancelado por ti. No se cambió nada.') }
    }

    # ================== EJECUCIÓN
    $backup = Join-Path $backupRoot $script:Ts
    if (-not $script:DryRun) {
        New-Dir $backup
        $script:ActionsFile = Join-Path $backup 'actions.json'
        Save-Actions
    }
    $script:Staging = Join-Path $env:TEMP ('EvelynMods_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    if (-not $script:DryRun) { New-Dir $script:Staging }
    Write-Info "Copia de seguridad en: $backup"

    Write-Step 'Moviendo a la copia de seguridad lo que estorba'
    if (-not $script:DryRun) {
        New-Dir $modsDir
        Get-ChildItem -LiteralPath $modsDir -Filter '*.evelyn_tmp' -Force -ErrorAction SilentlyContinue | ForEach-Object { Remove-Safe-Tmp $_.FullName }
    }
    foreach ($q in $quarantine) { Move-Safe $q.Item.FullName (Join-Path $backup ('mods\' + $q.Item.Name)) }
    foreach ($r in $replFiles) { Move-Safe $r (Join-Path $backup ('data\replacer_' + (Split-Path -Leaf $r))) }
    if (Test-Path -LiteralPath $sanity) { Move-Safe $sanity (Join-Path $backup 'ModCrashSanityCheck') }
    if ($quarantine.Count -eq 0 -and $replFiles.Count -eq 0) { Write-Ok 'Nada que mover' } else { Write-Ok 'Hecho' }

    Write-Step 'Instalando los .pak'
    foreach ($m in $paks) {
        if ($status[$m.id] -eq 'ok') { Write-Ok "$($m.pak) ya estaba bien"; continue }
        $dst = Join-Path $modsDir $m.pak
        if ($script:DryRun) { Write-Sim "extraer $($found[$m.id]) e instalar $($m.pak)"; continue }
        $tmp = Join-Path $script:Staging $m.id
        $paknm = $m.pak
        Write-Info "$($m.title) $($m.version)..."
        Expand-Source $found[$m.id] $tmp ({ Test-Path -LiteralPath (Join-Path $tmp $paknm) }.GetNewClosure())
        $src = Join-Path $tmp $m.pak
        if ((Get-Sha256 $src) -ne $m.pakSha256) { throw (New-Fail "El .pak extraído de '$($m.title)' no coincide con el esperado (archivo corrupto). Vuelve a descargarlo.") }
        if (Test-Path -LiteralPath $dst) { Move-Safe $dst (Join-Path $backup ('mods\' + $m.pak)) }
        Install-FileAtomic $src $dst
        if ((Get-Sha256 $dst) -ne $m.pakSha256) { throw (New-Fail "Error al copiar $($m.pak) (la copia no coincide).") }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        Write-Ok $m.pak
    }

    if (-not $dataOk) {
        Write-Step 'Instalando texturas (Unique Tav Data + Mari makeup + Mari tattoo)'
        if ($script:DryRun) { Write-Sim "mover '$utDir' a la copia y copiar 3 archivos a '$dataDir\Generated'" }
        else {
            if (Test-Path -LiteralPath $utDir) { Move-Safe $utDir (Join-Path $backup 'data\unique_tav') }
            Add-Action @{ t = 'create'; path = $utDir; kind = 'dir' }
            foreach ($m in $dataMods) {
                $tmp = Join-Path $script:Staging $m.id
                Write-Info "$($m.title) $($m.version)..."
                Expand-Source $found[$m.id] $tmp ({ Test-Path -LiteralPath (Join-Path $tmp 'Generated') }.GetNewClosure())
                # Seguridad: solo se permite escribir dentro de Generated\Public\Shared\Assets\unique_tav
                $genRoot = (Resolve-Path -LiteralPath (Join-Path $tmp 'Generated')).ProviderPath
                foreach ($f in (Get-ChildItem -LiteralPath $genRoot -Recurse -File -Force)) {
                    $ix = $f.FullName.IndexOf('\Generated\', [StringComparison]::OrdinalIgnoreCase)
                    $rel = ''
                    if ($ix -ge 0) { $rel = $f.FullName.Substring($ix + 11) }
                    if ($rel -notlike 'Public\Shared\Assets\unique_tav\*' -or $rel -like '*..*') { throw (New-Fail "El archivo '$($m.title)' contiene rutas inesperadas ($rel). Abortado por seguridad.") }
                }
                Copy-Tree $genRoot (Join-Path $dataDir 'Generated')
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                Write-Ok $m.title
            }
            Write-Info 'Verificando las 172 texturas (hash)...'
            $dataState = Get-DataState $manifest $dataDir
            if (-not $dataState.Ok) { throw (New-Fail "Las texturas no coinciden tras copiarlas (faltan $($dataState.Missing.Count), distintas $($dataState.Bad.Count)).") }
            Write-Ok 'Texturas verificadas'
        }
    } else { Write-Step 'Texturas'; Write-Ok 'Ya estaban correctas' }

    Write-Step 'Escribiendo el orden de carga (modsettings.lsx)'
    if ($msSame) { Write-Ok 'Ya tenía el orden correcto' }
    elseif ($script:DryRun) { Write-Sim "escribir $msFile" }
    else {
        New-Dir $profileDir
        $bak = $null
        if (Test-Path -LiteralPath $msFile) {
            $bak = Join-Path $backup 'profile\modsettings.lsx'
            New-Dir (Split-Path -Parent $bak)
            Copy-Item -LiteralPath $msFile -Destination $bak -Force
            (Get-Item -LiteralPath $msFile -Force).Attributes = 'Normal'
        }
        $tmpMs = "$msFile.evelyn_tmp"
        $content = [IO.File]::ReadAllText($template, [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($tmpMs, $content, (New-Object Text.UTF8Encoding($false)))
        if (-not (Get-ModOrderFromLsx $tmpMs)) { throw (New-Fail 'El modsettings generado no es válido.') }
        Move-Item -LiteralPath $tmpMs -Destination $msFile -Force
        # Fecha = ahora: así Steam Cloud/Larian no lo sustituyen por una copia más antigua de la nube
        (Get-Item -LiteralPath $msFile).LastWriteTime = Get-Date
        Add-Action @{ t = 'replace'; path = $msFile; backup = $bak }
        Write-Ok "Orden de carga escrito ($(@($tplOrder).Count - 1) mods + GustavX)"
    }

    if ($InstallModManager) {
        if (-not $ModManagerDir) { $ModManagerDir = Join-Path $env:USERPROFILE 'BG3ModManager' }
        Install-ModManager $ModManagerDir $script:Staging
    }

    # ---- verificación final
    Write-Step 'Verificación final'
    if ($script:DryRun) { Write-Sim 'omitida'; return }
    $bad = 0
    foreach ($m in $paks) {
        $fp = Join-Path $modsDir $m.pak
        if ((Test-Path -LiteralPath $fp) -and (Get-Sha256 $fp) -eq $m.pakSha256) { Write-Ok $m.pak } else { Write-Err2 "$($m.pak) NO coincide"; $bad++ }
    }
    $fin = Get-ModOrderFromLsx $msFile
    if ($fin -and (($fin.Uuid -join ',') -eq ($tplOrder.Uuid -join ','))) { Write-Ok 'Orden de carga correcto (unique_tav el último)' } else { Write-Err2 'El orden de carga no quedó bien'; $bad++ }
    if ($bad) { throw (New-Fail "La verificación final encontró $bad problema(s).") }
    $dataState = Get-DataState $manifest $dataDir
    $fp = Get-Fingerprint $mods $modsDir $dataState $fin
    Write-Host ''
    Write-Host '  ¡INSTALACIÓN COMPLETA!' -ForegroundColor Green
    Write-Host "  HUELLA DE CONFIGURACIÓN: $fp" -ForegroundColor Magenta
    Write-Info '(Compárala con la de tus amigos: si coincide, tienen exactamente lo mismo.)'
    Write-Host ''
    Write-Info "Siguientes pasos:"
    Write-Info " 1) Abre el juego. 'Los datos no coinciden' es normal (marca 'No volver a mostrar')."
    Write-Info " 2) Menú > Administrador de mods > Instalados: deben salir los 9 mods marcados (incluido Trips_Shader)."
    Write-Info "    Si tienes sesión de mod.io con suscripciones, el juego puede volver a bajar mods: cancela esas suscripciones o desconecta la cuenta."
    Write-Info " 3) Si algo sale mal:  .\Install-EvelynMods.ps1 -Undo   (restaura todo desde la copia de seguridad)"
}

try { Invoke-Main }
catch {
    $ex = $_.Exception
    $code = 1
    try { if ($ex.Data.Contains('code')) { $code = [int]$ex.Data['code'] } } catch { }
    $script:ExitCode = $code
    Write-Host ''
    Write-Err2 $ex.Message
    if ($script:Actions.Count -gt 0 -and -not $script:DryRun) {
        Write-Warn2 'Algo falló a mitad. Deshaciendo los cambios de esta ejecución...'
        try { Undo-Actions $script:Actions.ToArray(); Write-Ok 'Cambios deshechos. Tu instalación quedó como estaba.'
            if ($script:ActionsFile -and (Test-Path -LiteralPath $script:ActionsFile)) { Move-Item -LiteralPath $script:ActionsFile -Destination ($script:ActionsFile -replace 'actions\.json$', 'actions.failed.json') -Force }
        } catch { Write-Err2 "No se pudo deshacer del todo: $($_.Exception.Message). Usa -Undo." }
    }
    if ($ex.StackTrace) { Write-Host $ex.StackTrace -ForegroundColor DarkGray }
}
finally {
    if ($script:Staging -and (Test-Path -LiteralPath $script:Staging)) { Remove-Item -LiteralPath $script:Staging -Recurse -Force -ErrorAction SilentlyContinue }
    if ($script:Warnings.Count -gt 0) {
        Write-Host ''
        Write-Host "Avisos ($($script:Warnings.Count)):" -ForegroundColor Yellow
        $script:Warnings | Select-Object -Unique | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    }
    if ($transcribing) { try { Stop-Transcript | Out-Null } catch { } }
    if (-not $NoPause -and $script:Interactive) { Write-Host ''; [void](Read-Host 'Pulsa Enter para salir') }
}
exit $script:ExitCode
