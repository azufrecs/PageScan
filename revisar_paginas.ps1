<#
    PageScan - revisar_paginas.ps1

    Modo recolector (solo en la PC recolectora):
      escanea la raiz de las carpetas de paginas.txt, obtiene la version local
      real de cada programa, consulta la ultima version publicada en la web,
      escribe estado.json y lo sube a GitHub.

    Modo descarga (cualquier otra PC):
      baja estado.json de GitHub y muestra los programas con version web
      mayor que la local, con su pagina de descarga. No consulta versiones
      ni modifica nada.

    Uso:
      revisar_paginas.ps1                 -> modo automatico (por MachineGuid)
      revisar_paginas.ps1 recolector      -> fuerza recoleccion
      revisar_paginas.ps1 descarga        -> fuerza descarga
      revisar_paginas.ps1 -NoWindow       -> sin ventana resumen
      revisar_paginas.ps1 -NoPush         -> recolecta pero no sube a GitHub
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('auto', 'recolector', 'descarga')]
    [string]$Modo = 'auto',

    [switch]$NoWindow,
    [switch]$NoPush,

    [string]$GuiFile = ''
)

$ErrorActionPreference = 'Stop'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$OutputEncoding = [System.Text.Encoding]::UTF8

$Root       = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
$ConfigPath = Join-Path $Root 'config.json'
$PagesPath  = Join-Path $Root 'paginas.txt'
$StatePath  = Join-Path $Root 'estado.json'
$ManualPath = Join-Path $Root 'manual.txt'
$ReportPath = Join-Path $Root 'informe.html'
$UserAgent  = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36'

# ============================================================
#  Configuracion
# ============================================================
$Cfg = [pscustomobject]@{
    recolectora_guid    = ''
    recolectora_volumen = ''
    estado_url          = ''
    git_push            = $true
}
if (Test-Path -LiteralPath $ConfigPath) {
    try {
        $j = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $j.PSObject.Properties) {
            if ($Cfg.PSObject.Properties.Name -contains $p.Name) { $Cfg.$($p.Name) = $p.Value }
        }
    } catch { Write-Warning "config.json ilegible: $($_.Exception.Message)" }
}

# ============================================================
#  Utilidades
# ============================================================
function HtmlEnc([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($s)
}

function Invoke-Web([string]$url) {
    $headers = @{ 'User-Agent' = $UserAgent; 'Accept-Language' = 'es,en;q=0.8' }
    $last = $null
    for ($i = 1; $i -le 2; $i++) {
        try {
            return Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 20 -Headers $headers
        } catch {
            $last = $_
            if ($i -lt 2) { Start-Sleep -Milliseconds 800 }
        }
    }
    throw $last
}

function Open-Action([string]$target) {
    if ([string]::IsNullOrWhiteSpace($target)) { return }
    Start-Process $target
}

function Get-PsiphonPath {
    $candidates = @(
        (Join-Path $Root 'psiphon3.exe'),
        'D:\software\.psiphon3\psiphon3.exe',
        "$env:ProgramFiles\Psiphon3\psiphon3.exe",
        "${env:ProgramFiles(x86)}\Psiphon3\psiphon3.exe",
        "$env:LOCALAPPDATA\Psiphon3\psiphon3.exe",
        "$env:APPDATA\Psiphon3\psiphon3.exe",
        "$env:USERPROFILE\Desktop\psiphon3.exe",
        "$env:USERPROFILE\Downloads\psiphon3.exe"
    )
    foreach ($p in $candidates) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    $cmd = Get-Command psiphon3.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Test-PsiphonRunning {
    return [bool](Get-Process -Name 'psiphon3' -ErrorAction SilentlyContinue)
}

function Start-Psiphon {
    if (Test-PsiphonRunning) { return }
    $p = Get-PsiphonPath
    if ($p) { Start-Process -FilePath $p } else { Start-Process 'https://psiphon.ca/es/' }
}

# ============================================================
#  Versiones: interpretacion y comparacion
# ============================================================
function ConvertTo-VersionParts([string]$v) {
    if ([string]::IsNullOrWhiteSpace($v)) { return $null }
    $m = [regex]::Match($v.Trim(), '(?i)^v?\.?\s*(\d{8})-(\d{6})-[0-9a-f]+')
    if ($m.Success) {
        # Builds por fecha de WezTerm: YYYYMMDD-HHMMSS-<hash>
        return [pscustomobject]@{
            Nums   = @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, 0, 0)
            Pre    = 4
            PreNum = 0
        }
    }
    $m = [regex]::Match($v.Trim(), '(?i)^v?\.?\s*(\d+(?:\.\d+)*)(?:[\s._-]*(alpha|beta|rc)[\s._-]*(\d+)?)?')
    if (-not $m.Success) { return $null }
    $nums = @($m.Groups[1].Value.Split('.') | ForEach-Object { [int]$_ })
    while ($nums.Count -lt 4) { $nums += 0 }
    $nums = @($nums[0], $nums[1], $nums[2], $nums[3])
    $pre = 4
    $preNum = 0
    if ($m.Groups[2].Success) {
        $tag = $m.Groups[2].Value.ToLower()
        if ($tag -eq 'alpha') { $pre = 1 }
        elseif ($tag -eq 'beta') { $pre = 2 }
        elseif ($tag -eq 'rc') { $pre = 3 }
        if ($m.Groups[3].Success) { $preNum = [int]$m.Groups[3].Value }
    }
    return [pscustomobject]@{ Nums = $nums; Pre = $pre; PreNum = $preNum }
}

function Compare-VersionParts($a, $b) {
    for ($i = 0; $i -lt 4; $i++) {
        if ($a.Nums[$i] -lt $b.Nums[$i]) { return -1 }
        if ($a.Nums[$i] -gt $b.Nums[$i]) { return 1 }
    }
    if ($a.Pre -lt $b.Pre) { return -1 }
    if ($a.Pre -gt $b.Pre) { return 1 }
    if ($a.PreNum -lt $b.PreNum) { return -1 }
    if ($a.PreNum -gt $b.PreNum) { return 1 }
    return 0
}

function Compare-Versions([string]$a, [string]$b) {
    $ea = [string]::IsNullOrWhiteSpace($a)
    $eb = [string]::IsNullOrWhiteSpace($b)
    if ($ea -and $eb) { return 0 }
    if ($ea) { return -1 }
    if ($eb) { return 1 }
    $pa = ConvertTo-VersionParts $a
    $pb = ConvertTo-VersionParts $b
    if ($pa -and $pb) { return (Compare-VersionParts $pa $pb) }
    return [string]::Compare($a.Trim(), $b.Trim(), $true)
}

# ============================================================
#  Fuentes web
# ============================================================
function Get-WingetInfo([string]$id) {
    $ErrorActionPreference = 'Continue'
    $res = [pscustomobject]@{ Version = $null; Download = $null }
    $out = & winget show --id $id --exact --source winget --disable-interactivity --accept-source-agreements 2>$null | Out-String
    if (-not $out) { return $res }
    $m = [regex]::Match($out, '(?m)^\s*(?:Version|Versi[oó]n)\s*:\s*(\S+)\s*$')
    if ($m.Success) { $res.Version = $m.Groups[1].Value.Trim() }
    $urls = @([regex]::Matches($out, '(?im)^\s*(?:Installer Url|URL del instalador|Url del instalador)\s*:\s*(\S+)\s*$') |
        ForEach-Object { $_.Groups[1].Value.Trim() })
    $pref = @($urls | Where-Object { $_ -notmatch '(?i)arm64|aarch64' })
    if ($pref.Count -gt 0) { $res.Download = $pref[0] }
    elseif ($urls.Count -gt 0) { $res.Download = $urls[0] }
    return $res
}

function Get-ChocoVersion([string]$id) {
    $url = "https://community.chocolatey.org/api/v2/Packages()?`$filter=Id%20eq%20'$id'&`$orderby=Version%20desc&`$top=1"
    $r = Invoke-Web $url
    $m = [regex]::Match($r.Content, '<d:Version>([^<]+)</d:Version>')
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return $null
}

function Select-ReleaseAsset($assets) {
    $list = @($assets | Where-Object { $_.browser_download_url })
    if ($list.Count -eq 0) { return $null }
    $cands = @($list | Where-Object {
        $_.name -match '(?i)\.(exe|msi)$' -and
        $_.name -notmatch '(?i)(^|[._-])(arm64?|aarch64|pdb|debug|symbols?|cli|portable|checksums?|sha\d*|sig|asc)([._-]|$)'
    })
    if ($cands.Count -eq 0) { return $null }
    $best = $null
    $bestScore = -1
    foreach ($a in $cands) {
        $score = 0
        if ($a.name -match '(?i)(x64|amd64|x86_64|win64)') { $score += 2 }
        if ($a.name -match '(?i)(setup|install)') { $score += 1 }
        if ($score -gt $bestScore) { $bestScore = $score; $best = $a }
    }
    return [string]$best.browser_download_url
}

function Get-GithubInfo([string]$repo) {
    $res = [pscustomobject]@{ Version = $null; Download = $null }
    $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=1" -TimeoutSec 20 `
        -Headers @{ 'User-Agent' = 'PageScan'; 'Accept' = 'application/vnd.github+json' }
    $rel = @($r)[0]
    if ($rel -and $rel.tag_name) {
        $res.Version = ($rel.tag_name -replace '^[vV]\.?', '').Trim()
        $res.Download = Select-ReleaseAsset $rel.assets
    }
    return $res
}

function Get-UptodownVersion([string]$url) {
    $r = Invoke-Web $url
    $vals = @([regex]::Matches($r.Content, '(?i)\bversion"?\s*>\s*([0-9][0-9A-Za-z._-]*)') |
        ForEach-Object { $_.Groups[1].Value })
    if ($vals.Count -eq 0) { return $null }
    $best = $null
    foreach ($v in $vals) { if (-not $best -or (Compare-Versions $v $best) -gt 0) { $best = $v } }
    return $best
}

function Get-UrlVersionFromContent([string]$content, [string]$pattern) {
    if (-not $pattern -or $null -eq $content) { return $null }
    $vals = @()
    foreach ($m in [regex]::Matches($content, $pattern)) {
        if ($m.Groups.Count -gt 1) {
            $v = (($m.Groups | Select-Object -Skip 1 | Where-Object { $_.Success } | ForEach-Object { $_.Value.Trim() }) -join '.').Trim('.')
        } else {
            $v = $m.Value.Trim()
        }
        if (-not $v) { continue }
        if ($v -match '[,;&]') {
            foreach ($tok in ($v -split '[,;&]')) {
                $t = $tok.Trim()
                if ($t -match '^\d+(?:\.\d+)+') { $vals += $t }
            }
        } else {
            $vals += $v
        }
    }
    if ($vals.Count -eq 0) { return $null }
    $best = $null
    foreach ($v in $vals) { if (-not $best -or (Compare-Versions $v $best) -gt 0) { $best = $v } }
    return $best
}

function Get-UrlRedirect([string]$url) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri $url -MaximumRedirection 0 -TimeoutSec 20 -Headers @{ 'User-Agent' = $UserAgent } -ErrorAction SilentlyContinue
        if ($r.Headers.Location) { return [string]$r.Headers.Location }
    } catch {
        $resp = $_.Exception.Response
        if ($resp) {
            $loc = $resp.Headers['Location']
            if (-not $loc) { try { $loc = $resp.Headers.Location } catch { } }
            if ($loc) { return [string]$loc }
        }
    }
    return $null
}

function Get-UrlVersion([string]$url, [string]$pattern) {
    if (-not $pattern) { return $null }
    if ($pattern -match '^(?i)redirect:(.+)$') {
        $loc = Get-UrlRedirect $url
        if (-not $loc) { return $null }
        return Get-UrlVersionFromContent $loc $Matches[1]
    }
    $r = Invoke-Web $url
    return Get-UrlVersionFromContent $r.Content $pattern
}

function Parse-Source([string]$src) {
    $r = [pscustomobject]@{ Type = 'none'; Arg = ''; Url = '' }
    if ([string]::IsNullOrWhiteSpace($src)) { return $r }
    if ($src -match '^(?i)(winget|choco|github|uptodown):(.+)$') {
        $r.Type = $Matches[1].ToLower()
        $r.Arg = $Matches[2].Trim()
        if ($r.Type -eq 'uptodown') { $r.Url = $r.Arg }
        return $r
    }
    if ($src -match '^(?i)url:(.+?);(.+)$') {
        $r.Type = 'url'; $r.Url = $Matches[1].Trim(); $r.Arg = $Matches[2]
        return $r
    }
    if ($src -match '^(?i)url:(.+)$') {
        $r.Type = 'url'; $r.Url = $Matches[1].Trim()
        return $r
    }
    if ($src -match '^(?i)wezterm-nightly$') { $r.Type = 'wezterm-nightly' }
    if ($src -match '^(?i)browse$') { $r.Type = 'browse' }
    return $r
}

function Get-WezTermNightlyWebInfo([string]$downloadUrl) {
    # La release "nightly" siempre usa la misma URL; la version real va en el
    # ProductVersion del PE del instalador (ej. 20261223-231546-5bd1a6af) y no
    # en el tag ni en el nombre del asset. Ese valor es fecha/hora UTC + hash
    # corto del ultimo commit de main compilado, asi que lo reconstruimos con
    # la API de commits en vez de bajar el instalador (~45 MB) en cada build.
    $api = 'https://api.github.com/repos/wezterm/wezterm/releases/tags/nightly'
    $r = Invoke-RestMethod -Uri $api -TimeoutSec 20 `
        -Headers @{ 'User-Agent' = 'PageScan'; 'Accept' = 'application/vnd.github+json' }
    $asset = @($r.assets | Where-Object { $_.browser_download_url -eq $downloadUrl })[0]
    if (-not $asset -or -not $asset.browser_download_url) { return $null }
    $dl = [string]$asset.browser_download_url
    $res = [pscustomobject]@{ Version = $null; Download = $dl }

    if ($asset.updated_at) {
        $until = ([datetime]$asset.updated_at).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $cu = "https://api.github.com/repos/wezterm/wezterm/commits?sha=main&until=$until&per_page=1"
        $commits = @(Invoke-RestMethod -Uri $cu -TimeoutSec 20 `
            -Headers @{ 'User-Agent' = 'PageScan'; 'Accept' = 'application/vnd.github+json' })
        $c = $commits[0]
        if ($c -and $c.sha -and $c.commit -and $c.commit.committer -and $c.commit.committer.date) {
            $when = ([datetime]$c.commit.committer.date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
            $ver = $when + '-' + ([string]$c.sha).Substring(0, 8).ToLower()
            if ($ver -match '^\d{8}-\d{6}-[0-9a-f]{8}$') { $res.Version = $ver }
        }
    }
    return $res
}

function Get-WebInfo($entry) {
    $res = [pscustomobject]@{ Version = $null; Download = $null }
    $sourceContent = $null
    switch ($entry.Source.Type) {
        'winget' {
            $i = Get-WingetInfo $entry.Source.Arg
            $res.Version = $i.Version; $res.Download = $i.Download
        }
        'choco'    { $res.Version = Get-ChocoVersion    $entry.Source.Arg }
        'github' {
            $i = Get-GithubInfo $entry.Source.Arg
            $res.Version = $i.Version; $res.Download = $i.Download
        }
        'uptodown' { $res.Version = Get-UptodownVersion $entry.Source.Url }
        'wezterm-nightly' {
            $dl = if ($entry.DownloadUrl) { $entry.DownloadUrl } else { $entry.Url }
            $i = Get-WezTermNightlyWebInfo $dl
            if ($i) { $res.Version = $i.Version; $res.Download = $i.Download }
        }
        'url' {
            if ($entry.Source.Url -and $entry.Source.Arg -match '^(?i)redirect:(.+)$') {
                $loc = Get-UrlRedirect $entry.Source.Url
                if ($loc) { $res.Version = Get-UrlVersionFromContent $loc $Matches[1] }
            } elseif ($entry.Source.Url -and ($entry.Source.Arg -or $entry.DownloadUrl -match '^(?i)re:')) {
                $sourceContent = (Invoke-Web $entry.Source.Url).Content
                $res.Version = Get-UrlVersionFromContent $sourceContent $entry.Source.Arg
            }
        }
    }
    if ($entry.DownloadUrl) {
        $dl = $entry.DownloadUrl
        if ($dl -match '^(?i)re:(.+)$') {
            $rx = $Matches[1]
            $content = $sourceContent
            if ($null -eq $content) {
                $u = if ($entry.Source.Url) { $entry.Source.Url } else { $entry.Url }
                if ($u) { $content = (Invoke-Web $u).Content }
            }
            $dl = $null
            if ($content) {
                $m = [regex]::Match($content, $rx)
                if ($m.Success) {
                    if ($m.Groups.Count -gt 1 -and $m.Groups[1].Success) { $dl = $m.Groups[1].Value.Trim() }
                    else { $dl = $m.Value.Trim() }
                }
            }
        } elseif ($res.Version) {
            $dl = $dl.Replace('{web}', $res.Version).Replace('{version}', $res.Version)
        }
        $res.Download = $dl
    } elseif (-not $res.Download) {
        if (($entry.Source.Type -eq 'url' -or $entry.Source.Type -eq 'uptodown') -and $entry.Source.Url) {
            $res.Download = $entry.Source.Url
        } else {
            $res.Download = $entry.Url
        }
    }
    if (-not $res.Download) { $res.Download = $entry.Url }
    return $res
}

# ============================================================
#  Lectura de paginas.txt y manual.txt
# ============================================================
function Read-Pages {
    $entries = @()
    $lineNo = 0
    foreach ($line in [System.IO.File]::ReadAllLines($PagesPath)) {
        $lineNo++
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        $parts = $t.Split('|')
        if ($parts.Count -lt 7) {
            Write-Warning "paginas.txt linea ${lineNo}: se esperaban 7 columnas, se ignora"
            continue
        }
        $folder = $parts[3].Trim()
        $filter = $parts[4].Trim()
        $srcText = $parts[5].Trim()
        $url = $parts[6].Trim()
        $dl = if ($parts.Count -ge 8) { $parts[7].Trim() } else { '' }
        $src = Parse-Source $srcText
        $entries += [pscustomobject]@{
            Id          = $parts[0].Trim()
            Name        = $parts[1].Trim()
            Group       = $parts[2].Trim()
            Folder      = $folder
            Filter      = $filter
            Source      = $src
            Url         = $url
            DownloadUrl = $dl
            Browse      = ($src.Type -eq 'browse' -or $parts[2].Trim() -eq 'Curiosear')
        }
    }
    return $entries
}

function Read-Manual {
    $m = @{}
    if (-not (Test-Path -LiteralPath $ManualPath)) { return $m }
    foreach ($line in [System.IO.File]::ReadAllLines($ManualPath)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        $i = $t.IndexOf('=')
        if ($i -gt 0) {
            $k = $t.Substring(0, $i).Trim()
            $v = $t.Substring($i + 1).Trim()
            if ($k -and $v) { $m[$k] = $v }
        }
    }
    return $m
}

# ============================================================
#  Version local: nombre de fichero, metadatos PE / MSI
# ============================================================
function Get-VersionFromFileName([string]$id, [string]$name) {
    switch ($id) {
        '7-zip' {
            $m = [regex]::Match($name, '(?i)^7z(\d{2})(\d{2})')
            if ($m.Success) { return "$($m.Groups[1].Value).$($m.Groups[2].Value)" }
        }
        'smadav' {
            $m = [regex]::Match($name, '(?i)^smadav(\d{4})rev(\d+)')
            if ($m.Success) {
                $rev = $m.Groups[2].Value
                if ($rev.Length -ge 2) { $revFmt = $rev.Substring(0, $rev.Length - 1) + '.' + $rev.Substring($rev.Length - 1) }
                else { $revFmt = $rev }
                return "$($m.Groups[1].Value).$revFmt"
            }
        }
        'timesynctool' {
            $m = [regex]::Match($name, '(?i)^NetTimeSetup-(\d)(\d{2})a(\d+)')
            if ($m.Success) { return "$($m.Groups[1].Value).$($m.Groups[2].Value) Alpha $($m.Groups[3].Value)" }
        }
        'winmtr' {
            # El PE del zip declara 0.9.0.2, pero el release oficial es v0.92:
            # WinMTR-v092.zip -> 0.92 (y v093 -> 0.93).
            $m = [regex]::Match($name, '(?i)^WinMTR-v(\d)(\d{2})')
            if ($m.Success) { return "$($m.Groups[1].Value).$($m.Groups[2].Value)" }
        }
        'wezterm' {
            # Versiones por fecha: 20240203-110809-5046fc22 (sin puntos, no la saca la regex generica ni los metadatos PE).
            $m = [regex]::Match($name, '(?i)^WezTerm-(\d{8}-\d{6}-[0-9a-f]+)')
            if ($m.Success) { return $m.Groups[1].Value }
        }
    }
    $best = $null
    foreach ($m in [regex]::Matches($name, '(?i)(\d+(?:\.\d+)+(?:[\s._-]?(?:alpha|beta|rc)(?:[\s._-]?\d+)?)?)')) {
        $v = $m.Groups[1].Value.Trim()
        if (-not $best -or (Compare-Versions $v $best) -gt 0) { $best = $v }
    }
    return $best
}

function Get-PeVersion([string]$path) {
    try {
        $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path)
        $best = $null
        foreach ($c in @($vi.FileVersion, $vi.ProductVersion)) {
            if ([string]::IsNullOrWhiteSpace($c)) { continue }
            $m = [regex]::Match($c, '\d+(?:\.\d+){1,3}')
            if (-not $m.Success) { continue }
            if (-not $best -or (Compare-Versions $m.Value $best) -gt 0) { $best = $m.Value }
        }
        return $best
    } catch { return $null }
}

function Get-MsiVersion([string]$path) {
    try {
        $inst = New-Object -ComObject WindowsInstaller.Installer
        $db = $inst.OpenDatabase($path, 0)
        $view = $db.OpenView("SELECT Value FROM Property WHERE Property='ProductVersion'")
        $view.Execute()
        $rec = $view.Fetch()
        if ($rec) { return [string]$rec.StringData(1) }
    } catch { return $null }
    return $null
}

function Get-VersionFromMetadata([string]$path) {
    $tmpDir = $null
    try {
        $ext = [System.IO.Path]::GetExtension($path).ToLower()
        if ($ext -eq '.exe') { return (Get-PeVersion $path) }
        if ($ext -eq '.zip') {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::OpenRead($path)
            try {
                $entry = $zip.Entries | Where-Object { $_.Name -match '(?i)\.(exe|msi)$' } | Sort-Object Length -Descending | Select-Object -First 1
                if (-not $entry) { return $null }
                $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('pagescan_' + [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $tmpDir | Out-Null
                $dest = Join-Path $tmpDir $entry.Name
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
                if ($dest -match '(?i)\.exe$') { return (Get-PeVersion $dest) }
                if ($dest -match '(?i)\.msi$') { return (Get-MsiVersion $dest) }
            } finally {
                if ($zip) { $zip.Dispose() }
            }
        }
    } catch {
        return $null
    } finally {
        if ($tmpDir -and (Test-Path -LiteralPath $tmpDir)) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    return $null
}

function Get-WezTermNightlyLocalVersion([string]$path) {
    $tmpDir = $null
    try {
        $exe = $path
        if ([System.IO.Path]::GetExtension($path).ToLower() -eq '.zip') {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::OpenRead($path)
            try {
                $entry = $zip.Entries | Where-Object { $_.Name -match '(?i)\.exe$' } | Sort-Object Length -Descending | Select-Object -First 1
                if (-not $entry) { return $null }
                $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('pagescan_' + [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $tmpDir | Out-Null
                $exe = Join-Path $tmpDir $entry.Name
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $exe, $true)
            } finally {
                if ($zip) { $zip.Dispose() }
            }
        }
        $pv = ([string](Get-Item -LiteralPath $exe).VersionInfo.ProductVersion).Trim()
        if ($pv -match '^\d{8}-\d{6}-[0-9a-f]+$') { return $pv }
    } catch { return $null } finally {
        if ($tmpDir -and (Test-Path -LiteralPath $tmpDir)) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    return $null
}

function Get-PsiphonLocalVersion([string]$path) {
    try {
        $r = Invoke-RestMethod -Uri 'https://api.github.com/repos/Psiphon-Inc/psiphon-windows/releases?per_page=10' -TimeoutSec 20 `
            -Headers @{ 'User-Agent' = 'PageScan'; 'Accept' = 'application/vnd.github+json' }
        $rels = @($r | Where-Object { $_.tag_name -and $_.published_at } | Sort-Object { [datetime]$_.published_at })
        if ($rels.Count -eq 0) { return $null }
        $mtime = (Get-Item -LiteralPath $path).LastWriteTimeUtc
        $best = $null
        foreach ($rel in $rels) { if ([datetime]$rel.published_at -le $mtime) { $best = $rel } }
        if (-not $best) { return $null }
        return ($best.tag_name -replace '^[vV]\.?', '').Trim()
    } catch { return $null }
}

$script:OpenCodeReleasesCache = $null
function Get-OpenCodeReleases {
    if ($null -eq $script:OpenCodeReleasesCache) {
        $lastErr = $null
        for ($i = 1; $i -le 3; $i++) {
            try {
                $script:OpenCodeReleasesCache = @(Invoke-RestMethod -Uri 'https://api.github.com/repos/anomalyco/opencode/releases?per_page=100' -TimeoutSec 30 `
                    -Headers @{ 'User-Agent' = 'PageScan'; 'Accept' = 'application/vnd.github+json' })
                $lastErr = $null
                break
            } catch {
                $lastErr = $_
                $script:OpenCodeReleasesCache = $null
                if ($i -lt 3) { Start-Sleep -Seconds 2 }
            }
        }
        if ($null -eq $script:OpenCodeReleasesCache -and $lastErr) { throw $lastErr }
    }
    return $script:OpenCodeReleasesCache
}

function Get-OpenCodeTerminalVersion([string]$path) {
    # Los zip de OpenCode terminal no llevan la version en el nombre y el opencode.exe
    # embebido reporta la version de Bun (1.4.4); se identifica por SHA-256 contra los assets.
    $script:OpenCodeLookupFailed = $false
    try {
        $name = [System.IO.Path]::GetFileName($path)
        $size = (Get-Item -LiteralPath $path).Length
        $sha = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
        foreach ($rel in (Get-OpenCodeReleases)) {
            if (-not $rel.tag_name -or $rel.draft -or $rel.prerelease) { continue }
            if ($rel.tag_name -notmatch '^v\d') { continue }
            foreach ($a in @($rel.assets)) {
                if ($a.name -ne $name) { continue }
                if ($a.size -and [int64]$a.size -ne $size) { continue }
                $digest = ([string]$a.digest) -replace '^(?i)sha256:', ''
                if ($digest -and $digest.ToLower() -eq $sha) {
                    return ($rel.tag_name -replace '^[vV]\.?', '').Trim()
                }
            }
        }
    } catch { $script:OpenCodeLookupFailed = $true }
    return $null
}

function Get-LocalInfo($entry) {
    $info = [pscustomobject]@{ Version = $null; File = ''; Note = '' }
    if ([string]::IsNullOrWhiteSpace($entry.Folder)) { $info.Note = 'sin carpeta'; return $info }
    if (-not (Test-Path -LiteralPath $entry.Folder)) { $info.Note = "carpeta no encontrada: $($entry.Folder)"; return $info }

    $files = @(Get-ChildItem -LiteralPath $entry.Folder -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -notmatch '(?i)\.(ini|txt|xml|reg|fac|log|jpe?g|png|lnk|md|json|cfg|url|pdf)$' -and
        $_.Name -notmatch '(?i)^(key\.|BonusPresets|Updater\.exe$|td-portable)'
    })
    if ($entry.Filter) { $files = @($files | Where-Object { $_.Name -match $entry.Filter }) }
    if ($files.Count -eq 0) { $info.Note = 'sin archivos que coincidan'; return $info }

    $best = $null
    $bestFile = ''
    foreach ($f in $files) {
        $v = Get-VersionFromFileName -Id $entry.Id -Name $f.Name
        if ($v -and (-not $best -or (Compare-Versions $v $best) -gt 0)) { $best = $v; $bestFile = $f.Name }
    }
    if ($entry.Id -eq 'wezterm') {
        # El instalador nightly no lleva version en el nombre; se lee el
        # ProductVersion del PE (o del .exe dentro del .zip).
        $files = @($files | Sort-Object Name -Descending)
        foreach ($f in $files) {
            $v = Get-WezTermNightlyLocalVersion $f.FullName
            if ($v) { $best = $v; $bestFile = $f.Name; break }
        }
    }
    if (-not $best -and $entry.Id -eq 'psiphon') {
        foreach ($f in ($files | Sort-Object Length -Descending)) {
            $v = Get-PsiphonLocalVersion $f.FullName
            if ($v) { $best = $v; $bestFile = $f.Name; break }
        }
    }
    if (-not $best -and $entry.Id -eq 'opencode-terminal') {
        # Normal y baseline deben estar en la misma version: se toma la menor de las dos.
        $min = $null
        foreach ($f in ($files | Sort-Object Name)) {
            $v = Get-OpenCodeTerminalVersion $f.FullName
            if (-not $v) { $min = $null; $bestFile = $f.Name; break }
            if (-not $min -or (Compare-Versions $v $min) -lt 0) { $min = $v; $bestFile = $f.Name }
        }
        if ($min) { $best = $min }
        elseif ($script:OpenCodeLookupFailed) {
            $info.Note = 'no se pudo consultar GitHub para identificar la version del zip'
            return $info
        }
        else {
            $info.Note = 'no se pudo identificar la version del zip (hash sin coincidencia)'
            return $info
        }
    }
    if (-not $best) {
        foreach ($f in ($files | Sort-Object Length -Descending)) {
            $v = Get-VersionFromMetadata $f.FullName
            if ($v) { $best = $v; $bestFile = $f.Name; break }
        }
    }
    if ($best) {
        $info.Version = $best
        $info.File = $bestFile
    } else {
        $info.Note = 'no se pudo determinar la version'
    }
    return $info
}

# ============================================================
#  Recoleccion (PC recolectora)
# ============================================================
function Ensure-GitSafeRepo {
    # Si el proyecto se copio desde otra PC, NTFS conserva el dueño anterior y git
    # falla con "detected dubious ownership". Se registra la carpeta en safe.directory.
    $ErrorActionPreference = 'Continue'
    $probe = (& git -C $Root rev-parse --is-inside-work-tree 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -and $probe -match 'dubious ownership') {
        $path = ($Root -replace '\\', '/')
        $current = @(& git config --global --get-all safe.directory 2>$null)
        if ($current -notcontains $path) {
            & git config --global --add safe.directory $path 2>&1 | Out-Null
        }
    }
}

function Invoke-GitPull {
    $ErrorActionPreference = 'Continue'
    $res = [pscustomobject]@{ Ok = $false; Msg = '' }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { $res.Msg = 'git no esta instalado'; return $res }
    $oldPrompt = $env:GIT_TERMINAL_PROMPT
    $env:GIT_TERMINAL_PROMPT = '0'
    Push-Location -LiteralPath $Root
    try {
        Ensure-GitSafeRepo
        $out = (& git pull --ff-only origin main 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) {
            $res.Msg = ($out -replace '\s+', ' ').Trim()
            return $res
        }
        $res.Ok = $true
        $res.Msg = ($out -replace '\s+', ' ').Trim()
        return $res
    } catch {
        $res.Msg = $_.Exception.Message
        return $res
    } finally {
        Pop-Location
        if ($null -eq $oldPrompt) { Remove-Item Env:GIT_TERMINAL_PROMPT -ErrorAction SilentlyContinue } else { $env:GIT_TERMINAL_PROMPT = $oldPrompt }
    }
}

function Invoke-GitPush([string]$message) {
    $ErrorActionPreference = 'Continue'
    $res = [pscustomobject]@{ Ok = $false; Msg = '' }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { $res.Msg = 'git no esta instalado'; return $res }
    $oldPrompt = $env:GIT_TERMINAL_PROMPT
    $env:GIT_TERMINAL_PROMPT = '0'
    Push-Location -LiteralPath $Root
    try {
        Ensure-GitSafeRepo
        $branch = (& git symbolic-ref --short HEAD 2>$null)
        if ($branch -and $branch.Trim() -ne 'main') { & git branch -M main 2>&1 | Out-Null }
        & git add estado.json 2>&1 | Out-Null
        $status = (& git status --porcelain -- estado.json 2>$null)
        if ($status) { & git commit -m $message 2>&1 | Out-Null }
        $pushOut = (& git push -u origin main 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) {
            $res.Msg = ($pushOut -replace '\s+', ' ').Trim()
            return $res
        }
        $res.Ok = $true
        $res.Msg = 'ok'
        return $res
    } catch {
        $res.Msg = $_.Exception.Message
        return $res
    } finally {
        Pop-Location
        if ($null -eq $oldPrompt) { Remove-Item Env:GIT_TERMINAL_PROMPT -ErrorAction SilentlyContinue } else { $env:GIT_TERMINAL_PROMPT = $oldPrompt }
    }
}

function Invoke-Collector {
    if (-not $NoPush -and $Cfg.git_push) {
        $pull = Invoke-GitPull
        if ($pull.Ok) { Write-Host 'Repositorio actualizado desde GitHub.' -ForegroundColor DarkGray }
        else { Write-Host "No se pudo actualizar el repositorio desde GitHub: $($pull.Msg)" -ForegroundColor DarkYellow }
    }
    $entries = Read-Pages
    $manual = Read-Manual
    $items = @()
    $curiosear = @()
    $n = 0
    $total = @($entries | Where-Object { -not $_.Browse }).Count

    foreach ($e in $entries) {
        if ($e.Browse) {
            $curiosear += [ordered]@{ id = $e.Id; nombre = $e.Name; url = $e.Url }
            continue
        }
        $n++
        Write-Host ("  [{0,2}/{1}] {2,-16} " -f $n, $total, $e.Id) -NoNewline

        $local = Get-LocalInfo $e
        $localVer = $local.Version
        $file = $local.File
        $note = $local.Note
        if ($manual.ContainsKey($e.Id)) {
            $localVer = $manual[$e.Id]
            $note = 'version manual (manual.txt)'
        }

        $webVer = $null
        $webDl = $e.Url
        try {
            $wi = Get-WebInfo $e
            $webVer = $wi.Version
            if ($wi.Download) { $webDl = $wi.Download }
        } catch { $webVer = $null }

        $revisar = $false
        $nota = ''
        if ([string]::IsNullOrWhiteSpace($localVer) -and [string]::IsNullOrWhiteSpace($webVer)) {
            $revisar = $true; $nota = 'sin version local ni web'
        } elseif ([string]::IsNullOrWhiteSpace($localVer)) {
            $revisar = $true; $nota = if ($note) { $note } else { 'no se pudo determinar la version local' }
        } elseif ([string]::IsNullOrWhiteSpace($webVer)) {
            $revisar = $true; $nota = 'no se pudo consultar la version web'
        } else {
            $cmp = Compare-Versions $webVer $localVer
            if ($cmp -gt 0) { $status = 'actualizacion' }
            elseif ($cmp -lt 0) { $revisar = $true; $nota = "la web ($webVer) es menor que la local ($localVer)" }
            else { $status = 'aldia' }
        }

        if ($revisar) { $status = 'revisar' }

        $action = if ($status -eq 'actualizacion' -and $webDl) { $webDl } else { $e.Url }
        if ($status -eq 'revisar' -and $e.Folder -and (Test-Path -LiteralPath $e.Folder)) { $action = $e.Folder }

        $r = [pscustomobject]@{
            Id = $e.Id; Name = $e.Name; Group = $e.Group
            Local = $localVer; Web = $webVer; Url = $e.Url; Descarga = $webDl; File = $file
            Revisar = $revisar; Note = $nota; Status = $status; Action = $action
        }
        $items += $r

        switch ($status) {
            'actualizacion' { Write-Host "$localVer -> $webVer" -ForegroundColor Green }
            'revisar'       { Write-Host "REVISAR: $nota" -ForegroundColor Yellow }
            default         { Write-Host "al dia $localVer" -ForegroundColor DarkGray }
        }
    }

    $doc = [ordered]@{
        generado  = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
        programas = @($items | ForEach-Object {
            [ordered]@{
                id      = $_.Id
                nombre  = $_.Name
                grupo   = $_.Group
                local    = $_.Local
                web      = $_.Web
                url      = $_.Url
                descarga = $_.Descarga
                archivo  = $_.File
                revisar = $_.Revisar
                nota    = $_.Note
            }
        })
        curiosear = @($curiosear)
    }
    [System.IO.File]::WriteAllText($StatePath, ($doc | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

    $push = [pscustomobject]@{ Ok = $true; Msg = ''; Skipped = $true }
    if (-not $NoPush -and $Cfg.git_push) {
        $push = Invoke-GitPush ("estado.json " + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
    }

    return [pscustomobject]@{
        Mode      = 'recolector'
        Items     = $items
        Curiosear = $curiosear
        Generated = $doc.generado
        Source    = 'local'
        Push      = $push
    }
}

# ============================================================
#  Descarga (cualquier otra PC)
# ============================================================
function Invoke-Downloader {
    if ([string]::IsNullOrWhiteSpace($Cfg.estado_url)) {
        throw 'config.json no tiene estado_url'
    }
    $doc = $null
    $source = 'github'
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('pagescan_estado_' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        $sep = if ($Cfg.estado_url.Contains('?')) { '&' } else { '?' }
        $url = $Cfg.estado_url + $sep + 't=' + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        Invoke-WebRequest -UseBasicParsing -Uri $url -Headers @{ 'User-Agent' = 'PageScan' } -TimeoutSec 25 -OutFile $tmp
        $doc = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        if (Test-Path -LiteralPath $StatePath) {
            $doc = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $source = 'local'
        } else {
            throw "No se pudo descargar estado.json de GitHub ni hay copia local: $($_.Exception.Message)"
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }

    $items = @()
    foreach ($p in @($doc.programas)) {
        $local = [string]$p.local
        $web = [string]$p.web
        $revisar = [bool]$p.revisar
        $nota = [string]$p.nota
        $status = 'aldia'
        if ($revisar) {
            $status = 'revisar'
        } elseif ([string]::IsNullOrWhiteSpace($local) -or [string]::IsNullOrWhiteSpace($web)) {
            $status = 'revisar'; $revisar = $true
            if (-not $nota) { $nota = 'faltan datos de version' }
        } elseif ((Compare-Versions $web $local) -gt 0) {
            $status = 'actualizacion'
        }
        $pageUrl = [string]$p.url
        $descarga = $pageUrl
        if ($p.PSObject.Properties.Name -contains 'descarga' -and -not [string]::IsNullOrWhiteSpace([string]$p.descarga)) {
            $descarga = [string]$p.descarga
        }
        $action = if ($status -eq 'actualizacion' -and $descarga) { $descarga } else { $pageUrl }
        $items += [pscustomobject]@{
            Id = [string]$p.id; Name = [string]$p.nombre; Group = [string]$p.grupo
            Local = $local; Web = $web; Url = $pageUrl; Descarga = $descarga; File = [string]$p.archivo
            Revisar = $revisar; Note = $nota; Status = $status; Action = $action
        }
    }
    $curiosear = @()
    foreach ($c in @($doc.curiosear)) {
        if ($c) { $curiosear += [ordered]@{ id = [string]$c.id; nombre = [string]$c.nombre; url = [string]$c.url } }
    }

    return [pscustomobject]@{
        Mode      = 'descarga'
        Items     = $items
        Curiosear = $curiosear
        Generated = [string]$doc.generado
        Source    = $source
        Push      = $null
    }
}

# ============================================================
#  Informe HTML
# ============================================================
function New-Report($data) {
    $items = @($data.Items)
    $upd = @($items | Where-Object { $_.Status -eq 'actualizacion' } | Sort-Object Group, Name)
    $rev = @($items | Where-Object { $_.Status -eq 'revisar' } | Sort-Object Group, Name)
    $ok  = @($items | Where-Object { $_.Status -eq 'aldia' } | Sort-Object Group, Name)
    $brw = @($data.Curiosear)
    $multiGroup = @($items | Where-Object { $_.Group -and $_.Group -ne 'Instalados' } | Select-Object -ExpandProperty Group -Unique).Count -gt 0
    $now = Get-Date -Format 'dd/MM/yyyy HH:mm'
    $title = if ($data.Mode -eq 'recolector') { 'PageScan - Recolectora' } else { 'PageScan - Descarga' }

    $css = @'
*{box-sizing:border-box}
body{font-family:"Segoe UI",system-ui,-apple-system,sans-serif;background:#f4f6f9;color:#1d2330;margin:0;padding:32px 16px}
.wrap{max-width:920px;margin:0 auto}
h1{font-size:22px;margin:0 0 4px}
h2{font-size:16px;margin:28px 0 10px;padding-bottom:6px;border-bottom:1px solid #dfe4ec}
h3{font-size:12px;margin:20px 0 4px;color:#465b80;text-transform:uppercase;letter-spacing:.05em}
.sub{color:#65708a;font-size:13px;margin-bottom:18px}
.chips{display:flex;gap:8px;flex-wrap:wrap;margin:14px 0 0}
.chip{padding:6px 12px;border-radius:999px;font-size:13px;font-weight:600}
.c-up{background:#e3f6e9;color:#177a3c}
.c-ok{background:#e8eef8;color:#334a73}
.c-no{background:#fdf0dc;color:#8a5a00}
.card{background:#fff;border:1px solid #e3e8f0;border-radius:10px;padding:4px 18px 14px;margin-top:14px}
table{width:100%;border-collapse:collapse;font-size:14px}
th{text-align:left;font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:#7b8599;padding:10px 8px;border-bottom:1px solid #eef1f6}
td{padding:10px 8px;border-bottom:1px solid #f2f4f8;vertical-align:middle}
tr:last-child td{border-bottom:none}
.muted{color:#8b95a8}
.badge{display:inline-block;padding:2px 8px;border-radius:6px;font-size:11px;font-weight:600;background:#eef2f8;color:#465b80}
.badge.mirror{background:#f0e9fb;color:#6a3fb5}
a{color:#1a63d8;text-decoration:none;font-weight:600}
a:hover{text-decoration:underline}
ul{list-style:none;padding:0;margin:8px 0}
li{padding:7px 0;border-bottom:1px solid #f2f4f8;font-size:14px}
li:last-child{border-bottom:none}
.note{background:#fff8e6;border:1px solid #f0dfae;border-radius:8px;padding:10px 14px;font-size:13px;color:#6d5510;margin-top:16px}
.err{background:#fdecec;border:1px solid #f2b8b8;border-radius:8px;padding:10px 14px;font-size:13px;color:#8a1f1f;margin-top:16px}
.foot{margin-top:22px;font-size:12px;color:#8b95a8}
'@

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="es"><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$sb.AppendLine("<title>$title</title>")
    [void]$sb.AppendLine("<style>$css</style></head><body><div class=""wrap"">")
    [void]$sb.AppendLine("<h1>$title</h1>")
    $sub = "Generado el $now"
    if ($data.Generated) { $sub += " &middot; estado.json del $($data.Generated)" }
    if ($data.Mode -eq 'descarga') {
        if ($data.Source -eq 'github') { $sub += ' &middot; origen: GitHub' }
        else { $sub += ' &middot; origen: copia local (no se pudo bajar de GitHub)' }
    }
    [void]$sb.AppendLine("<div class=""sub"">$sub</div>")
    [void]$sb.AppendLine('<div class="chips">')
    [void]$sb.AppendLine("<span class=""chip c-up"">$($upd.Count) actualizaciones</span>")
    [void]$sb.AppendLine("<span class=""chip c-no"">$($rev.Count) a revisar</span>")
    [void]$sb.AppendLine("<span class=""chip c-ok"">$($ok.Count) al dia</span>")
    [void]$sb.AppendLine('</div>')

    if ($data.Mode -eq 'recolector' -and $data.Push) {
        if ($data.Push.Skipped) {
            [void]$sb.AppendLine('<div class="note">Recoleccion local completada. No se subio a GitHub (-NoPush o git_push=false).</div>')
        } elseif (-not $data.Push.Ok) {
            [void]$sb.AppendLine("<div class=""err"">estado.json se escribio, pero fallo el push a GitHub: $(HtmlEnc $data.Push.Msg)</div>")
        } else {
            [void]$sb.AppendLine('<div class="note" style="background:#e9f7ee;border-color:#b7e2c4;color:#177a3c">estado.json subido a GitHub.</div>')
        }
    }
    if ($data.Mode -eq 'descarga' -and $data.Source -eq 'local') {
        [void]$sb.AppendLine('<div class="note">No se pudo descargar estado.json de GitHub; se uso la copia local.</div>')
    }

    if ($upd.Count -gt 0) {
        [void]$sb.AppendLine("<h2>Actualizaciones disponibles ($($upd.Count))</h2>")
        $groups = @($upd | Group-Object Group)
        foreach ($g in $groups) {
            if ($multiGroup) { [void]$sb.AppendLine("<h3>$(HtmlEnc $g.Name) ($($g.Count))</h3>") }
            [void]$sb.AppendLine('<div class="card"><table>')
            [void]$sb.AppendLine('<tr><th>Programa</th><th>Tengo</th><th>Ultima</th><th></th></tr>')
            foreach ($r in $g.Group) {
                $dl = if ($r.Descarga) { $r.Descarga } else { $r.Url }
                [void]$sb.AppendLine(('<tr><td><b>{0}</b></td><td class="muted">{1}</td><td><b>{2}</b></td><td><a href="{3}" target="_blank">Descargar</a></td></tr>' -f (HtmlEnc $r.Name), (HtmlEnc $r.Local), (HtmlEnc $r.Web), (HtmlEnc $dl)))
            }
            [void]$sb.AppendLine('</table></div>')
        }
    } else {
        [void]$sb.AppendLine('<h2>Actualizaciones disponibles</h2><div class="card"><p style="padding:8px 0;color:#177a3c;font-weight:600">Todo al dia.</p></div>')
    }

    if ($rev.Count -gt 0) {
        [void]$sb.AppendLine("<h2>A revisar ($($rev.Count))</h2><div class=""card""><table>")
        [void]$sb.AppendLine('<tr><th>Programa</th><th>Tengo</th><th>Ultima</th><th>Motivo</th><th></th></tr>')
        foreach ($r in $rev) {
            $l = if ($r.Local) { HtmlEnc $r.Local } else { '<span class="muted">&mdash;</span>' }
            $w = if ($r.Web) { HtmlEnc $r.Web } else { '<span class="muted">&mdash;</span>' }
            [void]$sb.AppendLine(('<tr><td><b>{0}</b></td><td class="muted">{1}</td><td class="muted">{2}</td><td class="muted">{3}</td><td><a href="{4}" target="_blank">Abrir</a></td></tr>' -f (HtmlEnc $r.Name), $l, $w, (HtmlEnc $r.Note), (HtmlEnc $r.Url)))
        }
        [void]$sb.AppendLine('</table></div>')
    }

    if ($brw.Count -gt 0) {
        [void]$sb.AppendLine("<h2>Para curiosear ($($brw.Count))</h2><div class=""card""><ul>")
        foreach ($r in $brw) { [void]$sb.AppendLine(('<li><a href="{0}" target="_blank">{1}</a></li>' -f (HtmlEnc $r.url), (HtmlEnc $r.nombre))) }
        [void]$sb.AppendLine('</ul></div>')
    }

    if ($ok.Count -gt 0) {
        [void]$sb.AppendLine("<h2>Al dia ($($ok.Count))</h2><div class=""card""><ul>")
        foreach ($r in $ok) {
            $ver = if ($r.Local) { " <span class=""muted"">$(HtmlEnc $r.Local)</span>" } else { '' }
            $gtag = if ($multiGroup -and $r.Group) { ' <span class="badge">' + (HtmlEnc $r.Group) + '</span>' } else { '' }
            [void]$sb.AppendLine(('<li><a href="{0}" target="_blank">{1}</a>{2}{3}</li>' -f (HtmlEnc $r.Url), (HtmlEnc $r.Name), $ver, $gtag))
        }
        [void]$sb.AppendLine('</ul></div>')
    }

    [void]$sb.AppendLine('<div class="foot">PageScan &middot; paginas.txt &middot; config.json &middot; estado.json</div>')
    [void]$sb.AppendLine('</div></body></html>')

    [System.IO.File]::WriteAllText($ReportPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
    return $ReportPath
}

# ============================================================
#  Ventana resumen
# ============================================================
function Show-Summary($data, [string]$reportPath) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $items = @($data.Items)
    $upd = @($items | Where-Object { $_.Status -eq 'actualizacion' } | Sort-Object Group, Name)
    $rev = @($items | Where-Object { $_.Status -eq 'revisar' } | Sort-Object Group, Name)
    $ok  = @($items | Where-Object { $_.Status -eq 'aldia' })
    $brw = @($data.Curiosear)

    $script:GuiItems = @()
    foreach ($r in $upd) { $script:GuiItems += $r }
    foreach ($r in $rev) { $script:GuiItems += $r }

    $title = if ($data.Mode -eq 'recolector') { 'PageScan - Recolectora' } else { 'PageScan - Descarga' }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = $title
    $form.Size = New-Object System.Drawing.Size(740, 510)
    $form.StartPosition = 'CenterScreen'
    $form.MinimumSize = New-Object System.Drawing.Size(580, 430)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = $title
    $lblTitle.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
    $lblTitle.AutoSize = $true
    $lblTitle.Location = New-Object System.Drawing.Point(16, 12)
    $form.Controls.Add($lblTitle)

    $sub = "Actualizaciones: $($upd.Count)   |   A revisar: $($rev.Count)   |   Al dia: $($ok.Count)"
    if ($data.Mode -eq 'descarga') {
        $srcTxt = if ($data.Source -eq 'github') { 'estado.json de GitHub' } else { 'copia local (no se pudo bajar de GitHub)' }
        $sub = "$srcTxt  |  " + $sub
    } elseif ($data.Push) {
        if ($data.Push.Skipped) { $sub = 'Sin subir a GitHub  |  ' + $sub }
        elseif (-not $data.Push.Ok) { $sub = 'Fallo el push a GitHub  |  ' + $sub }
        else { $sub = 'estado.json subido a GitHub  |  ' + $sub }
    }
    $lblSub = New-Object System.Windows.Forms.Label
    $lblSub.Text = $sub
    $lblSub.ForeColor = [System.Drawing.Color]::FromArgb(90, 100, 120)
    $lblSub.AutoSize = $true
    $lblSub.Location = New-Object System.Drawing.Point(18, 44)
    $form.Controls.Add($lblSub)

    $list = New-Object System.Windows.Forms.CheckedListBox
    $list.Location = New-Object System.Drawing.Point(16, 70)
    $list.Size = New-Object System.Drawing.Size(692, 310)
    $list.Anchor = 'Top,Left,Right,Bottom'
    $list.CheckOnClick = $true
    $list.IntegralHeight = $false
    $form.Controls.Add($list)

    foreach ($r in $script:GuiItems) {
        $gpre = if ($r.Group -and $r.Group -notin @('General', 'Instalados')) { "[$($r.Group)] " } else { '' }
        if ($r.Status -eq 'actualizacion') {
            $text = '{0}{1}   {2}  ->  {3}' -f $gpre, $r.Name, $(if ($r.Local) { $r.Local } else { '?' }), $r.Web
        } else {
            $text = '{0}{1}   (revisar) {2}' -f $gpre, $r.Name, $r.Note
        }
        [void]$list.Items.Add($text, ($r.Status -eq 'actualizacion'))
    }
    if ($list.Items.Count -eq 0) { [void]$list.Items.Add('No hay actualizaciones nuevas.', $false) }

    $btnOpen = New-Object System.Windows.Forms.Button
    $btnOpen.Text = 'Abrir seleccionadas'
    $btnOpen.Location = New-Object System.Drawing.Point(16, 392)
    $btnOpen.Size = New-Object System.Drawing.Size(150, 32)
    $btnOpen.Anchor = 'Bottom,Left'
    $form.Controls.Add($btnOpen)

    $btnReport = New-Object System.Windows.Forms.Button
    $btnReport.Text = 'Ver informe'
    $btnReport.Location = New-Object System.Drawing.Point(174, 392)
    $btnReport.Size = New-Object System.Drawing.Size(110, 32)
    $btnReport.Anchor = 'Bottom,Left'
    $form.Controls.Add($btnReport)

    $btnBrowse = New-Object System.Windows.Forms.Button
    $btnBrowse.Text = "Curiosear ($($brw.Count))"
    $btnBrowse.Location = New-Object System.Drawing.Point(292, 392)
    $btnBrowse.Size = New-Object System.Drawing.Size(120, 32)
    $btnBrowse.Anchor = 'Bottom,Left'
    $btnBrowse.Enabled = ($brw.Count -gt 0)
    $form.Controls.Add($btnBrowse)

    $btnVpn = New-Object System.Windows.Forms.Button
    $btnVpn.Text = 'Abrir Psiphon'
    $btnVpn.Location = New-Object System.Drawing.Point(420, 392)
    $btnVpn.Size = New-Object System.Drawing.Size(120, 32)
    $btnVpn.Anchor = 'Bottom,Left'
    $form.Controls.Add($btnVpn)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = 'Cerrar'
    $btnClose.Location = New-Object System.Drawing.Point(588, 392)
    $btnClose.Size = New-Object System.Drawing.Size(120, 32)
    $btnClose.Anchor = 'Bottom,Right'
    $form.Controls.Add($btnClose)

    $lblStatus = New-Object System.Windows.Forms.Label
    $vpnTxt = if (Test-PsiphonRunning) { 'Psiphon activo' } else { 'Psiphon inactivo' }
    $lblStatus.Text = "$vpnTxt  |  doble clic en un elemento para abrirlo"
    $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(120, 128, 145)
    $lblStatus.AutoSize = $true
    $lblStatus.Location = New-Object System.Drawing.Point(18, 434)
    $lblStatus.Anchor = 'Bottom,Left'
    $form.Controls.Add($lblStatus)

    $btnOpen.Add_Click({
        $sel = @()
        for ($i = 0; $i -lt $list.Items.Count; $i++) {
            if ($list.GetItemChecked($i) -and $i -lt $script:GuiItems.Count) { $sel += $script:GuiItems[$i] }
        }
        if ($sel.Count -eq 0) {
            [void][System.Windows.Forms.MessageBox]::Show('No hay nada seleccionado.', 'Aviso', 'OK', 'Information')
            return
        }
        $needsVpn = @($sel | Where-Object { $_.Status -eq 'actualizacion' -and $_.Url -notmatch 'uptodown' })
        if ($needsVpn.Count -gt 0 -and -not (Test-PsiphonRunning)) {
            $ans = [System.Windows.Forms.MessageBox]::Show(
                "Psiphon no parece estar activo.`n`nAlgunos enlaces son oficiales y pueden estar bloqueados desde Cuba.`n¿Abrir igual?",
                'VPN', 'YesNo', 'Question')
            if ($ans -ne 'Yes') { return }
        }
        foreach ($r in $sel) { Open-Action $r.Action }
    })
    $list.Add_DoubleClick({
        $i = $list.SelectedIndex
        if ($i -ge 0 -and $i -lt $script:GuiItems.Count) { Open-Action $script:GuiItems[$i].Action }
    })
    $btnReport.Add_Click({ Open-Action $reportPath })
    $btnBrowse.Add_Click({ foreach ($r in $brw) { Open-Action $r.url } })
    $btnVpn.Add_Click({
        Start-Psiphon
        $lblStatus.Text = 'Lanzando Psiphon...'
    })
    $btnClose.Add_Click({ $form.Close() })
    $form.AcceptButton = $btnOpen
    $form.CancelButton = $btnClose
    $form.Add_Shown({ $form.Activate() })

    [void]$form.ShowDialog()
}

function Start-SummaryWindow($data, [string]$reportPath) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('pagescan_gui_' + [guid]::NewGuid().ToString('N') + '.json')
    $payload = [ordered]@{
        Items = @($data.Items | ForEach-Object {
            [ordered]@{ Id = $_.Id; Name = $_.Name; Group = $_.Group; Local = $_.Local; Web = $_.Web; Url = $_.Url; Descarga = $_.Descarga; File = $_.File; Revisar = $_.Revisar; Note = $_.Note; Status = $_.Status; Action = $_.Action }
        })
        Curiosear = @($data.Curiosear | ForEach-Object { [ordered]@{ id = $_.id; nombre = $_.nombre; url = $_.url } })
        Mode      = $data.Mode
        Source    = $data.Source
        Generated = $data.Generated
        Push      = $data.Push
        ReportPath = $reportPath
    }
    [System.IO.File]::WriteAllText($tmp, ($payload | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"", '-GuiFile', "`"$tmp`"") -WindowStyle Hidden
}

# ============================================================
#  Deteccion de la PC recolectora (MachineGuid / serial de volumen)
# ============================================================
function Get-MachineGuid {
    try { return [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction Stop).MachineGuid }
    catch { return '' }
}

function Get-VolumeSerial([string]$drive) {
    try { return [string](Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$drive`:'" -ErrorAction Stop).VolumeSerialNumber }
    catch { return '' }
}

function Resolve-Mode([string]$requested) {
    if ($requested -ne 'auto') { return $requested }
    $guid = Get-MachineGuid
    $serial = Get-VolumeSerial 'D'
    $byGuid = ($guid -and $Cfg.recolectora_guid -and ($guid -eq [string]$Cfg.recolectora_guid))
    $bySerial = ($serial -and $Cfg.recolectora_volumen -and ($serial -eq [string]$Cfg.recolectora_volumen))
    if ($byGuid -or $bySerial) { return 'recolector' }
    return 'descarga'
}

# ============================================================
#  Main
# ============================================================
if ($GuiFile) {
    try {
        $payload = Get-Content -LiteralPath $GuiFile -Raw -Encoding UTF8 | ConvertFrom-Json
        Remove-Item -LiteralPath $GuiFile -Force -ErrorAction SilentlyContinue
        Show-Summary $payload ([string]$payload.ReportPath)
    } catch {
        try { [void][System.Windows.Forms.MessageBox]::Show("PageScan: $($_.Exception.Message)", 'Error', 'OK', 'Error') } catch {}
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $PagesPath)) {
    Write-Host "No encuentro $PagesPath" -ForegroundColor Red
    exit 1
}

$modoReal = Resolve-Mode $Modo
Write-Host "PageScan - modo: $modoReal" -ForegroundColor Cyan

try {
    if ($modoReal -eq 'recolector') {
        $data = Invoke-Collector
        $reportPath = New-Report $data
        $upd = @($data.Items | Where-Object { $_.Status -eq 'actualizacion' })
        $rev = @($data.Items | Where-Object { $_.Status -eq 'revisar' })
        Write-Host ''
        Write-Host ("Listo: {0} actualizacion(es), {1} a revisar, {2} al dia." -f $upd.Count, $rev.Count, @($data.Items | Where-Object { $_.Status -eq 'aldia' }).Count) -ForegroundColor Cyan
        if ($data.Push.Skipped) { Write-Host 'estado.json escrito (sin subir a GitHub).' -ForegroundColor DarkYellow }
        elseif (-not $data.Push.Ok) { Write-Host "estado.json escrito, pero fallo el push: $($data.Push.Msg)" -ForegroundColor Red }
        else { Write-Host 'estado.json subido a GitHub.' -ForegroundColor Green }
        Write-Host "Informe: $reportPath" -ForegroundColor DarkGray
    } else {
        $data = Invoke-Downloader
        $reportPath = New-Report $data
        $upd = @($data.Items | Where-Object { $_.Status -eq 'actualizacion' })
        $rev = @($data.Items | Where-Object { $_.Status -eq 'revisar' })
        Write-Host ''
        Write-Host ("Listo: {0} actualizacion(es), {1} a revisar, {2} al dia. Origen: {3}" -f $upd.Count, $rev.Count, @($data.Items | Where-Object { $_.Status -eq 'aldia' }).Count, $data.Source) -ForegroundColor Cyan
        foreach ($r in ($upd | Sort-Object Group, Name)) {
            Write-Host ("  {0,-18} {1} -> {2}" -f $r.Name, $r.Local, $r.Web) -ForegroundColor Green
            Write-Host ("  {0,-18} {1}" -f '', $r.Action) -ForegroundColor DarkGray
        }
        foreach ($r in ($rev | Sort-Object Group, Name)) {
            Write-Host ("  {0,-18} REVISAR: {1}" -f $r.Name, $r.Note) -ForegroundColor Yellow
        }
        Write-Host "Informe: $reportPath" -ForegroundColor DarkGray
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

if (-not $NoWindow) {
    Start-SummaryWindow $data $reportPath
}
