# MA3 Wing - most: strona WWW (iPad) -> OSC -> grandMA3 onPC
# Uruchamiaj przez "Uruchom MA3 Wing.bat". Zamkniecie okna = koniec.

# ===== USTAWIENIA =====
$HttpPorts    = @(8080, 8090, 8888, 9080, 18080)   # porty strony dla iPada - wybierany pierwszy wolny
$ConsoleIP    = '127.0.0.1'   # gdzie dziala onPC (ten sam laptop = 127.0.0.1)
$OscPort      = 8000          # port OSC ustawiony w onPC (Receive)
$Prefix       = 'gma3'        # prefix ustawiony w onPC
$ShortcutsOn  = $true         # czy w onPC sa wlaczone skroty klawiszowe (ShCuts / F10). Jesli tak, skrypt
                              # na czas wpisywania je wylacza (F10) i potem wlacza z powrotem.
$FeedbackPorts = @(9000, 9100, 19000)   # porty feedbacku z onPC (Send) - pierwszy wolny; @() = wylacz
# ======================
# Plik MA3Wing-ustawienia.txt obok skryptu nadpisuje powyzsze (np. praca z konsola grandMA3):
#   KONSOLA=192.168.1.10     (IP konsoli; 127.0.0.1 = onPC na tym laptopie)
#   PORT_OSC=8000
#   PREFIX=gma3
$SettingsFile = Join-Path $PSScriptRoot 'MA3Wing-ustawienia.txt'
if (-not (Test-Path $SettingsFile)) {
    @('# MA3 Wing - ustawienia',
      '# KONSOLA: 127.0.0.1 = grandMA3 onPC na tym laptopie; dla konsoli wpisz jej adres IP, np. 192.168.1.10',
      '# auto = onPC gdy dziala na tym laptopie, inaczej konsola z KONSOLA_SIEC',
      'KONSOLA=auto',
      'PORT_OSC=8000',
      'KONSOLA_SIEC=192.168.200.2',
      'PORT_SIEC=9000',
      'PREFIX=gma3') | Set-Content -Path $SettingsFile -Encoding ASCII
}
$NetConsoleIP = '192.168.200.2'; $NetPort = 9000
foreach ($l in (Get-Content $SettingsFile)) {
    if ($l -match '^\s*KONSOLA\s*=\s*(\S+)') { $ConsoleIP = $Matches[1] }
    elseif ($l -match '^\s*PORT_OSC\s*=\s*(\d+)') { $OscPort = [int]$Matches[1] }
    elseif ($l -match '^\s*PREFIX\s*=\s*(\S*)') { $Prefix = $Matches[1] }
    elseif ($l -match '^\s*KONSOLA_SIEC\s*=\s*(\S+)') { $NetConsoleIP = $Matches[1] }
    elseif ($l -match '^\s*PORT_SIEC\s*=\s*(\d+)') { $NetPort = [int]$Matches[1] }
}
# KONSOLA=auto: onPC uruchomiony na tym laptopie -> onPC (127.0.0.1, PORT_OSC), inaczej konsola (KONSOLA_SIEC, PORT_SIEC)
if ($ConsoleIP -eq 'auto') {
    if (Get-Process -Name 'app_gma3' -ErrorAction SilentlyContinue) {
        $ConsoleIP = '127.0.0.1'
        Write-Host "Tryb auto: widze onPC na tym laptopie -> pracuje z onPC (127.0.0.1:$OscPort)" -ForegroundColor Cyan
    } else {
        $ConsoleIP = $NetConsoleIP; $OscPort = $NetPort
        Write-Host "Tryb auto: brak onPC na tym laptopie -> pracuje z KONSOLA ($ConsoleIP`:$OscPort)" -ForegroundColor Cyan
        Write-Host "  (jesli chcesz onPC: uruchom najpierw onPC, potem ten most)" -ForegroundColor DarkGray
    }
}
$IsConsole = ($ConsoleIP -ne '127.0.0.1' -and $ConsoleIP -ne 'localhost')
$CacheFile = Join-Path $PSScriptRoot 'MA3Wing-show.txt'   # ostatnie dane show (nazwy, pule, layouty) - dla konsoli / bez wtyczki

$ErrorActionPreference = 'Stop'

# --- uprawnienia administratora (potrzebne dla strony w sieci i zapory) ---
$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -NoExit -File `"$PSCommandPath`""
    exit
}
$Host.UI.RawUI.WindowTitle = 'MA3 Wing - most OSC'
try { Start-Transcript -Path (Join-Path $PSScriptRoot 'MA3Wing-log.txt') -Force | Out-Null } catch {}
$IndexPath = Join-Path $PSScriptRoot 'index.html'
if (-not (Test-Path $IndexPath)) { Write-Host "Brak pliku index.html obok skryptu." -ForegroundColor Red; return }

# --- OSC: kodowanie / dekodowanie ---
function Write-OscString([System.IO.MemoryStream]$ms, [string]$s) {
    $b = [Text.Encoding]::UTF8.GetBytes($s)
    $ms.Write($b, 0, $b.Length)
    $pad = 4 - ($b.Length % 4)                 # zawsze co najmniej jeden bajt 0
    $ms.Write((New-Object byte[] $pad), 0, $pad)
}
function New-OscMessage([string]$addr, [string]$type, [string]$val) {
    $ms = New-Object System.IO.MemoryStream
    Write-OscString $ms $addr
    Write-OscString $ms (',' + $type)
    switch ($type) {
        'i' { $b = [BitConverter]::GetBytes([int32][math]::Round([double]$val)); [Array]::Reverse($b); $ms.Write($b, 0, 4) }
        'f' { $b = [BitConverter]::GetBytes([single][double]$val); [Array]::Reverse($b); $ms.Write($b, 0, 4) }
        's' { Write-OscString $ms $val }
    }
    return ,$ms.ToArray()
}
function Read-Osc([byte[]]$d) {
    $i = [Array]::IndexOf($d, [byte]0)
    if ($i -lt 1) { return $null }
    $addr = [Text.Encoding]::UTF8.GetString($d, 0, $i)
    $p = ($i + 4) -band -4
    $val = ''
    if ($p -lt $d.Length -and $d[$p] -eq 44) {
        $j = [Array]::IndexOf($d, [byte]0, $p)
        if ($j -gt $p) {
            $tags = [Text.Encoding]::ASCII.GetString($d, $p + 1, $j - $p - 1)
            $p = ($j + 4) -band -4
            if ($tags.Length -gt 0) {
                switch ([string]$tags[0]) {
                    'i' { if ($p + 4 -le $d.Length) { [byte[]]$b = $d[$p..($p + 3)]; [Array]::Reverse($b); $val = [string][BitConverter]::ToInt32($b, 0) } }
                    'f' { if ($p + 4 -le $d.Length) { [byte[]]$b = $d[$p..($p + 3)]; [Array]::Reverse($b); $val = [BitConverter]::ToSingle($b, 0).ToString([Globalization.CultureInfo]::InvariantCulture) } }
                    's' { $k = [Array]::IndexOf($d, [byte]0, $p); if ($k -ge $p) { $val = [Text.Encoding]::UTF8.GetString($d, $p, $k - $p) } }
                    'T' { $val = '1' }
                    'F' { $val = '0' }
                }
            }
        }
    }
    return ,@($addr, $val)
}

# --- gniazda ---
$udp = New-Object System.Net.Sockets.UdpClient
$udpIn = $null
$FeedbackPort = 0
# onPC sam zajmuje port linii Send (0.0.0.0:port). Bindujemy sie konkretnie na 127.0.0.1:port -
# Windows przekazuje wtedy pakiety wyslane na 127.0.0.1 do bardziej konkretnego gniazda (naszego).
function New-FeedbackSocket([int]$port, [Net.IPAddress]$ip = [Net.IPAddress]::Loopback) {
    $s = New-Object System.Net.Sockets.UdpClient
    try {
        $s.ExclusiveAddressUse = $false
        $s.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::Socket, [Net.Sockets.SocketOptionName]::ReuseAddress, $true)
        $s.Client.Bind((New-Object Net.IPEndPoint($ip, $port)))
        return $s
    } catch { try { $s.Close() } catch {}; throw }
}
$udpIns = New-Object System.Collections.ArrayList
foreach ($fp in $FeedbackPorts) {
    try { $udpIn = New-FeedbackSocket $fp; $FeedbackPort = $fp; [void]$udpIns.Add([pscustomobject]@{ Sock = $udpIn; Task = $null; Ip = '127.0.0.1' }); break }
    catch { Write-Host "Port feedbacku $fp niedostepny ($($_.Exception.InnerException.Message)), probuje nastepny..." -ForegroundColor DarkGray }
}
$listener = $null
$HttpPort = 0
foreach ($p in $HttpPorts) {
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add("http://+:$p/")
    try { $l.Start(); $listener = $l; $HttpPort = $p; break }
    catch { Write-Host "Port $p zajety przez inny program, probuje nastepny..." -ForegroundColor DarkGray; try { $l.Close() } catch {} }
}
if (-not $listener) { Write-Host "Wszystkie porty ($($HttpPorts -join ', ')) sa zajete. Wpisz inny port w MA3Wing.ps1." -ForegroundColor Red; return }

# --- zapora: pozwol iPadowi wejsc na port strony ---
try {
    Get-NetFirewallRule -DisplayName 'MA3 Wing' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName 'MA3 Wing' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $HttpPort -Profile Any | Out-Null
} catch { Write-Host "Nie udalo sie ustawic zapory: $_" -ForegroundColor Yellow }

# --- diagnostyka: kto nasluchuje na porcie OSC onPC ---
function Show-PortOwner([string]$proto, [int]$port) {
    $eps = if ($proto -eq 'UDP') { @(Get-NetUDPEndpoint -LocalPort $port -ErrorAction SilentlyContinue) }
           else { @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) }
    foreach ($e in $eps) {
        $pn = '?'; try { $pn = (Get-Process -Id $e.OwningProcess -ErrorAction Stop).ProcessName } catch {}
        Write-Host ("  [diag] {0} {1}: adres {2}, program '{3}'" -f $proto, $port, $e.LocalAddress, $pn) -ForegroundColor DarkGray
    }
    return ,$eps
}
Write-Host ''
$oscEps = Show-PortOwner 'UDP' $OscPort
if ($oscEps.Count -eq 0) {
    Write-Host "  UWAGA: nic nie nasluchuje na UDP $OscPort." -ForegroundColor Yellow
    Write-Host "  onPC nie odbiera OSC na tym porcie: sprawdz w onPC Menu > In & Out > OSC:" -ForegroundColor Yellow
    Write-Host "  'Enable Input' wlaczone, linia z Port $OscPort i Receive = Yes." -ForegroundColor Yellow
    Write-Host "  Sprawdz tez, czy onPC jest w sesji - poza sesja onPC nie odbiera OSC." -ForegroundColor Yellow
} else {
    $specific = @($oscEps | Where-Object { $_.LocalAddress -notin @('0.0.0.0', '::', '127.0.0.1', '::1') } | Select-Object -First 1)
    if ($specific.Count -gt 0 -and $ConsoleIP -eq '127.0.0.1') {
        $ConsoleIP = $specific[0].LocalAddress
        Write-Host "  onPC nasluchuje tylko na $ConsoleIP - wysylam OSC na ten adres." -ForegroundColor DarkGray
    }
}
$gmaIds = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '*gma3*' -or $_.ProcessName -like 'app_*' } | Select-Object -ExpandProperty Id)
if ($gmaIds.Count -eq 0) {
    Write-Host "  [diag] Nie widze procesu onPC (app_gma3) - czy onPC jest uruchomiony?" -ForegroundColor Yellow
} else {
    $u = @(Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object { $gmaIds -contains $_.OwningProcess } | Sort-Object LocalPort)
    $list = ($u | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" }) -join ', '
    Write-Host "  [diag] onPC nasluchuje na UDP: $list" -ForegroundColor Cyan
}
[void](Show-PortOwner 'UDP' 9000)
[void](Show-PortOwner 'TCP' 8080)

if ($FeedbackPort -gt 0) {
    $lan = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -ExpandProperty IPAddress)
    foreach ($ip in $lan) {
        try { $sx = New-FeedbackSocket $FeedbackPort ([Net.IPAddress]::Parse($ip)); [void]$udpIns.Add([pscustomobject]@{ Sock = $sx; Task = $null; Ip = $ip }) }
        catch { Write-Host "  [diag] nie moge sluchac feedbacku na ${ip}:$FeedbackPort" -ForegroundColor DarkGray }
    }
    Write-Host ("  [diag] feedback slucham na: " + (($udpIns | ForEach-Object { "$($_.Ip):$FeedbackPort" }) -join ', ')) -ForegroundColor Cyan
}

# --- komunikat startowy ---
$ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
         Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
         Select-Object -ExpandProperty IPAddress)
Write-Host ''
Write-Host '  MA3 Wing dziala.' -ForegroundColor Green
Write-Host '  Na iPadzie (ta sama siec Wi-Fi) otworz w Safari:' -ForegroundColor White
foreach ($ip in $ips) { Write-Host "     http://${ip}:$HttpPort" -ForegroundColor Cyan }
Write-Host "  OSC -> ${ConsoleIP}:$OscPort  prefix '/$Prefix'" -ForegroundColor DarkGray
if ($IsConsole) {
    Write-Host "  TRYB KONSOLI: grandMA3 pod $ConsoleIP" -ForegroundColor Yellow
    Write-Host "  W konsoli (Menu - In & Out - OSC): linia z adresem tego laptopa, port $($FeedbackPorts[0]), Send=Yes, Receive=Yes, Receive Command=Yes, prefix '$Prefix'" -ForegroundColor Yellow
}
if ($udpIn) { Write-Host "  Feedback z onPC: ustaw w onPC linie OSC z Send na porcie $FeedbackPort (IP 127.0.0.1)" -ForegroundColor DarkGray }
else { Write-Host "  Feedback wylaczony (porty zajete)." -ForegroundColor Yellow }
Write-Host '  Ponizej widac kazda wiadomosc. Aby zakonczyc, zamknij to okno.' -ForegroundColor DarkGray
Write-Host ''

$clients = New-Object System.Collections.ArrayList
$cancel = [Threading.CancellationToken]::None
$lastFaderLog = [DateTime]::MinValue
$lastFbLog = @{}
$fbCache = [ordered]@{}   # ostatnie pozycje faderow z MA, dla nowo podlaczonych iPadow
$cacheDirty = $false; $lastCacheSave = [DateTime]::Now
if (Test-Path $CacheFile) {
    try {
        foreach ($l in [IO.File]::ReadAllLines($CacheFile)) { $i = $l.IndexOf('='); if ($i -gt 0) { $kk = $l.Substring(0, $i); if ($kk -notmatch '^(SCRDBG|SEQPROPS)$') { $fbCache[$kk] = $l.Substring($i + 1) } } }
        Write-Host "  wczytano zapamietane dane show ($($fbCache.Count) pozycji) - layouty, pule, nazwy" -ForegroundColor DarkGray
    } catch {}
}
# --- obrazki gobo: indeks plikow z instalacji / biblioteki MA (budowany przy pierwszym zapytaniu) ---
$goboIndex = $null
$goboLoose = $null
$goboMiss = 0
# obrazek z pliku .gdtf (zip): "mac viper xip_gobo_1_1.png" -> plik GDTF z "macviperxip" w nazwie, w srodku wheels/gobo_1_1.*
$gdtfFiles = $null
$gdtfOut = Join-Path $env:TEMP 'MA3Wing-gdtf'
function Get-GdtfImage([string]$leaf) {
    if (-not $script:gdtfFiles -or $script:gdtfFiles.Count -eq 0) { return $null }
    $stem = [IO.Path]::GetFileNameWithoutExtension($leaf)
    $i = $stem.IndexOf('_')
    if ($i -lt 1) { return $null }
    $fix = ($stem.Substring(0, $i)) -replace '[^a-z0-9]', ''
    $inner = $stem.Substring($i + 1).ToLowerInvariant()
    $cached = Join-Path $script:gdtfOut ($stem -replace '[^a-zA-Z0-9_]', '_')
    foreach ($ext in '.png', '.jpg', '.svg') { if (Test-Path ($cached + $ext)) { return ($cached + $ext) } }
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue } catch {}
    foreach ($g in ($script:gdtfFiles | Where-Object { ([IO.Path]::GetFileNameWithoutExtension($_).ToLowerInvariant() -replace '[^a-z0-9]', '') -like "*$fix*" })) {
        try {
            $zip = [IO.Compression.ZipFile]::OpenRead($g)
            try {
                foreach ($e in $zip.Entries) {
                    if ([IO.Path]::GetFileNameWithoutExtension($e.Name).ToLowerInvariant() -eq $inner) {
                        if (-not (Test-Path $script:gdtfOut)) { [void](New-Item -ItemType Directory -Path $script:gdtfOut) }
                        $dest = $cached + [IO.Path]::GetExtension($e.Name).ToLowerInvariant()
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
                        return $dest
                    }
                }
            } finally { $zip.Dispose() }
        } catch {}
    }
    return $null
}
# miniatury gobo: pelne obrazki z GDTF/MA potrafia miec ~1-2 MB, a most wysyla je w tej samej petli co dane do iPada
# -> na slabym Wi-Fi iPad "gubil" polaczenie. Wysylamy male PNG (max 128 px), robione raz i trzymane w %TEMP%.
$goboFound = @{}
$thumbDir = Join-Path $env:TEMP 'MA3Wing-thumbs'
function Get-GoboThumb([string]$file) {
    if ($file -match '\.svg$') { return $file }
    try {
        if (-not (Test-Path $script:thumbDir)) { [void](New-Item -ItemType Directory -Path $script:thumbDir) }
        $key = ($file.ToLowerInvariant() -replace '[^a-z0-9]', '_')
        if ($key.Length -gt 120) { $key = $key.Substring($key.Length - 120) }
        $dest = Join-Path $script:thumbDir ($key + '.png')
        if (Test-Path $dest) { return $dest }
        Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
        $img = [System.Drawing.Image]::FromFile($file)
        try {
            $sc = [Math]::Min(1.0, 128.0 / [Math]::Max($img.Width, $img.Height))
            $w = [Math]::Max(1, [int]($img.Width * $sc)); $h = [Math]::Max(1, [int]($img.Height * $sc))
            $bmp = New-Object System.Drawing.Bitmap $w, $h
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.DrawImage($img, 0, 0, $w, $h); $g.Dispose()
            $bmp.Save($dest, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        } finally { $img.Dispose() }
        return $dest
    } catch { return $file }
}
function Find-GoboImage([string]$name) {
    if ($null -eq $script:goboIndex) {
        $script:goboIndex = @{}
        $roots = New-Object System.Collections.ArrayList
        # katalog instalacji onPC (z uruchomionego procesu) - tam MA trzyma biblioteke obrazkow
        Get-Process app_gma3, gma3* -ErrorAction SilentlyContinue | ForEach-Object {
            try { $d = Split-Path (Split-Path $_.Path -Parent) -Parent; if ($d -and -not $roots.Contains($d)) { [void]$roots.Add($d) } } catch {}
        }
        foreach ($r in @("$env:ProgramData\MALightingTechnology", "$env:USERPROFILE\Documents\MALightingTechnology", "$env:PUBLIC\Documents\MALightingTechnology", "$env:LOCALAPPDATA\MALightingTechnology", "$env:APPDATA\MALightingTechnology",
                         "$env:USERPROFILE\MALightingTechnology", "${env:ProgramFiles}\MALightingTechnology", "${env:ProgramFiles}\MA Lighting Technologies")) {
            if ($r -and (Test-Path $r) -and -not $roots.Contains($r)) { [void]$roots.Add($r) }
        }
        if ($PSScriptRoot -and -not $roots.Contains($PSScriptRoot)) { [void]$roots.Add($PSScriptRoot) }
        $script:gdtfFiles = New-Object System.Collections.ArrayList
        foreach ($r in $roots) {
            Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.gdtf -ErrorAction SilentlyContinue | ForEach-Object { [void]$script:gdtfFiles.Add($_.FullName) }
        }
        Write-Host "  obrazki gobo: plikow .gdtf: $($script:gdtfFiles.Count), w tym z 'viper': $(@($script:gdtfFiles | Where-Object { $_ -match 'viper' }).Count)" -ForegroundColor DarkGray
        foreach ($r in $roots) {
            Get-ChildItem -LiteralPath $r -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -match '^\.(png|jpe?g|svg|bmp)$' } |
                ForEach-Object { $k = $_.Name.ToLowerInvariant(); if (-not $script:goboIndex.ContainsKey($k)) { $script:goboIndex[$k] = New-Object System.Collections.ArrayList }; [void]$script:goboIndex[$k].Add($_.FullName) }
        }
        Write-Host "  obrazki gobo: znaleziono $($script:goboIndex.Count) plikow w: $($roots -join ' | ')" -ForegroundColor DarkGray
        $robe = @($script:goboIndex.Keys | Where-Object { $_ -like 'robe@*' }).Count
        Write-Host "  obrazki gobo: w tym Robe@*: $robe" -ForegroundColor DarkGray
        $vip = @($script:goboIndex.Keys | Where-Object { $_ -match 'viper|usergobo|user_gobo' })
        Write-Host "  obrazki gobo: pliki z 'viper' w nazwie: $($vip.Count)" -ForegroundColor DarkGray
        $vip | Select-Object -First 8 | ForEach-Object { Write-Host "    $_ -> $($script:goboIndex[$_][0])" -ForegroundColor DarkGray }
        # indeks bez rozszerzenia i znakow specjalnych (gdy MA zapisze plik pod troche inna nazwa)
        $script:goboLoose = @{}
        foreach ($k in $script:goboIndex.Keys) { $l = ([IO.Path]::GetFileNameWithoutExtension($k)) -replace '[^a-z0-9]', ''; if (-not $script:goboLoose.ContainsKey($l)) { $script:goboLoose[$l] = $script:goboIndex[$k][0] } }
    }
    # $name = sciezka z MA, np. gobo/martin/xyz.png -> szukamy po nazwie pliku, przy kilku trafieniach po koncowce sciezki
    $rel = $name.Replace('/', '\')
    $base = Split-Path $rel -Leaf
    $f = $null
    $list = $script:goboIndex[$base]
    if ($list) {
        $f = $list | Where-Object { $_.ToLowerInvariant().EndsWith('\' + $rel) } | Select-Object -First 1
        if (-not $f) { $f = $list[0] }
    }
    if (-not $f -and $script:goboLoose) {
        $l = ([IO.Path]::GetFileNameWithoutExtension($base)) -replace '[^a-z0-9]', ''
        if ($script:goboLoose.ContainsKey($l)) { $f = $script:goboLoose[$l] }
    }
    if (-not $f) { $f = Get-GdtfImage $base }
    if (-not $f -and $script:goboMiss -lt 5) { $script:goboMiss++; Write-Host "  obrazek gobo nie znaleziony: $name" -ForegroundColor Yellow }
    return $f
}
function Save-Cache {
    if (-not $script:cacheDirty) { return }
    if (([DateTime]::Now - $script:lastCacheSave).TotalSeconds -lt 10) { return }
    $script:cacheDirty = $false; $script:lastCacheSave = [DateTime]::Now
    try {
        $sb = New-Object System.Text.StringBuilder
        foreach ($k in $script:fbCache.Keys) { if ($k -notmatch '^/Page') { [void]$sb.Append($k).Append('=').Append($script:fbCache[$k]).Append("`r`n") } }
        [IO.File]::WriteAllText($script:CacheFile, $sb.ToString(), (New-Object Text.UTF8Encoding $false))
    } catch {}
}
# dane z wtyczki przez siec (konsola): OSC /ma3wing ,s "KLUCZ=WARTOSC%0AKLUCZ=WARTOSC..." (%xx = znaki specjalne)
$netParts = @{}
function Read-NetState([string]$payload) {
    if (-not $script:netSeen) { $script:netSeen = $true; Write-Host "<- wtyczka MA3Wing przez siec (SendOSC) dziala" -ForegroundColor Green }
    $batch = New-Object System.Text.StringBuilder; $n = 0
    foreach ($l in ([Uri]::UnescapeDataString($payload) -split "`n")) {
        $i = $l.IndexOf('='); if ($i -le 0) { continue }
        $k = $l.Substring(0, $i); $v = $l.Substring($i + 1)
        if ($k -eq 'HELLO') { continue }
        # v79: dluga wartosc przychodzi w czesciach "KLUCZ#i/n" - skladamy
        $pm = [regex]::Match($k, '^(.+)#(\d+)/(\d+)$')
        if ($pm.Success) {
            $base = $pm.Groups[1].Value; $pi = [int]$pm.Groups[2].Value; $pn = [int]$pm.Groups[3].Value
            if ($pi -eq 1 -or -not $script:netParts.ContainsKey($base)) { $script:netParts[$base] = @{ n = $pn; p = @{} } }
            $e = $script:netParts[$base]; $e.p[$pi] = $v
            if ($e.p.Count -lt $e.n) { continue }
            $sbp = New-Object System.Text.StringBuilder
            for ($j = 1; $j -le $e.n; $j++) { [void]$sbp.Append($e.p[$j]) }
            $script:netParts.Remove($base); $k = $base; $v = $sbp.ToString()
        }
        if ($k -eq 'SCRDBG' -or $k -eq 'SEQPROPS') { [void]$script:fbCache.Remove($k); continue }   # diagnostyka - nie do iPada
        if ($script:fbCache[$k] -ne $v) {
            $script:fbCache[$k] = $v; $n++
            if ($batch.Length) { [void]$batch.Append("`n") }
            [void]$batch.Append(("fb`t{0}`t{1}" -f $k, $v))
        }
    }
    if ($batch.Length) { Send-ToClients $batch.ToString(); $script:cacheDirty = $true }
}
$StateFile = Join-Path $env:TEMP 'MA3Wing-faders.txt'
$CmdLineFile = Join-Path $env:TEMP 'MA3Wing-cmdline.txt'
$EscFile = Join-Path $env:TEMP 'MA3Wing-esc.txt'
$EncFile = Join-Path $env:TEMP 'MA3Wing-enc.txt'
$EncFnFile = Join-Path $env:TEMP 'MA3Wing-encfn.txt'
try { Write-Host '  przygotowuje indeks obrazkow gobo...' -ForegroundColor DarkGray; $goboMiss = 99; [void](Find-GoboImage 'x.png'); $goboMiss = 0 } catch {}   # raz na starcie, a nie w trakcie pracy
try { [IO.File]::WriteAllText($EncFile, '', (New-Object Text.UTF8Encoding $false)) } catch {}   # linia komend z iPada, czyta ja wtyczka
try { [IO.File]::WriteAllText($CmdLineFile, '', (New-Object Text.UTF8Encoding $false)) } catch {}   # zapisuje go wtyczka MA3Wing.lua w onPC
$stateStamp = [DateTime]::MinValue
$stateSeen = $false
$lastStateLog = [DateTime]::MinValue
function Read-StateFile {
    if ($IsConsole) { return }   # konsola: dane ida siecia; stary plik po onPC wstawialby nieaktualne pozycje faderow
    if (-not [IO.File]::Exists($script:StateFile)) { return }
    $t = [IO.File]::GetLastWriteTimeUtc($script:StateFile)
    if ($t -eq $script:stateStamp) { return }
    try { $lines = [IO.File]::ReadAllLines($script:StateFile) } catch { return }
    if ($lines.Count -eq 0 -or $lines[-1] -ne 'END') { return }   # plik w trakcie zapisu - sprobuj za chwile
    $script:stateStamp = $t
    if (-not $script:stateSeen) { $script:stateSeen = $true; Write-Host "<- wtyczka MA3Wing w onPC dziala (plik $($script:StateFile))" -ForegroundColor Green }
    $n = 0
    $batch = New-Object System.Text.StringBuilder
    foreach ($l in $lines) {
        $kv = $l.Split('=')
        if ($kv.Count -ne 2) { continue }
        if ($script:fbCache[$kv[0]] -ne $kv[1]) {
            $script:fbCache[$kv[0]] = $kv[1]
            if ($batch.Length) { [void]$batch.Append("`n") }
            [void]$batch.Append(("fb`t{0}`t{1}" -f $kv[0], $kv[1]))
            $n++
        }
    }
    if ($batch.Length) { Send-ToClients $batch.ToString(); $script:cacheDirty = $true }
    $now = [DateTime]::Now
    if ($n -gt 0 -and ($now - $script:lastStateLog).TotalMilliseconds -gt 1000) {
        $script:lastStateLog = $now
        Write-Host "<- MA: zmiana $n pozycji (np. $($lines[0]))" -ForegroundColor DarkCyan
    }
}

# v68: "Na zywo" z onPC - osobny maly plik, czytany co petle (plynne efekty bez przepisywania duzego pliku stanu)
$LiveOutFile = Join-Path $env:TEMP 'MA3Wing-live-out.txt'
$liveOutStamp = [DateTime]::MinValue
function Read-LiveFile {
    if ($IsConsole) { return }
    if (-not [IO.File]::Exists($script:LiveOutFile)) { return }
    $t = [IO.File]::GetLastWriteTimeUtc($script:LiveOutFile)
    if ($t -eq $script:liveOutStamp) { return }
    try { $lines = [IO.File]::ReadAllLines($script:LiveOutFile) } catch { return }
    if ($lines.Count -lt 3 -or $lines[-1] -ne 'END') { return }
    $script:liveOutStamp = $t
    $batch = New-Object System.Text.StringBuilder
    foreach ($l in $lines) {
        $i = $l.IndexOf('=')
        if ($i -lt 1) { continue }
        $k = $l.Substring(0, $i); $v = $l.Substring($i + 1)
        if ($script:fbCache[$k] -ne $v) {
            $script:fbCache[$k] = $v
            if ($batch.Length) { [void]$batch.Append("`n") }
            [void]$batch.Append(("fb`t{0}`t{1}" -f $k, $v))
        }
    }
    if ($batch.Length) { Send-ToClients $batch.ToString() }
}

# v2: wysylanie z kolejka. Wczesniej: jesli poprzednie wysylanie trwalo > 300 ms (duza paczka na slabym Wi-Fi),
# most uznawal iPada za martwego i zrywal polaczenie -> iPad laczyl sie od nowa -> znowu cala paczka -> petla bez sterowania.
# Teraz kolejne wiadomosci czekaja w kolejce i ida razem, gdy poprzednia dojdzie; zrywamy dopiero po 25 s bez postepu.
function Send-Client($c, [string]$text) {
    if ($c.Dead) { return }
    if ($c.SendTask -and -not $c.SendTask.IsCompleted) {
        if (([DateTime]::Now - $c.SendAt).TotalSeconds -gt 25) { $c.Dead = $true; return }
        [void]$c.Queue.Add($text); return
    }
    if ($c.SendTask -and ($c.SendTask.IsFaulted -or $c.SendTask.IsCanceled)) { $c.Dead = $true; return }
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($text)
        $c.SendAt = [DateTime]::Now
        $c.SendTask = $c.Ws.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $cancel)
    } catch { $c.Dead = $true }
}
function Flush-Clients {
    foreach ($c in @($clients)) {
        if ($c.Dead -or $c.Queue.Count -eq 0) { continue }
        if ($c.SendTask -and -not $c.SendTask.IsCompleted) {
            if (([DateTime]::Now - $c.SendAt).TotalSeconds -gt 25) { $c.Dead = $true }
            continue
        }
        $t = ($c.Queue -join "`n"); $c.Queue.Clear()
        Send-Client $c $t
    }
}
function Send-ToClients([string]$text) {
    foreach ($c in @($clients)) { Send-Client $c $text }
}

# --- klawiatura: wpisywanie w linie komend onPC (jak klawisze konsoli) ---
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName Microsoft.VisualBasic
$script:maPid = 0
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class MA3WingKB {
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
}
"@
function Focus-MA {
    $p = $null
    if ($script:maPid) { $p = Get-Process -Id $script:maPid -ErrorAction SilentlyContinue }
    if (-not $p -or $p.MainWindowHandle -eq 0) {
        $p = Get-Process -ErrorAction SilentlyContinue | Where-Object { ($_.ProcessName -like '*gma3*') -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    }
    if (-not $p) { Write-Host "Nie widze okna onPC" -ForegroundColor Yellow; return $false }
    $script:maPid = $p.Id
    if ([MA3WingKB]::IsIconic($p.MainWindowHandle)) {
        # onPC zminimalizowany (np. otwarty wizualizer) - nie wyciagamy go na wierzch, iPad wysle cala komende przez OSC
        Write-Host "onPC zminimalizowany - klawisze pomijam, komenda pojdzie przez OSC" -ForegroundColor DarkGray
        return $false
    }
    try { [Microsoft.VisualBasic.Interaction]::AppActivate($p.Id) } catch {}
    Start-Sleep -Milliseconds 30
    return $true
}
# przytrzymanie prawdziwego klawisza MA przez jego skrot (Store = S, Update = U)
function Send-MAHold([string]$dir, [string]$letter) {
    if (-not $ShortcutsOn) {
        if ($dir -eq 'd') { $w = @{ 'S' = 'Store'; 'U' = 'Update' }[$letter]; if ($w) { Send-MAKeys 't' ($w + ' ') } }
        return
    }
    if ($dir -eq 'd' -and -not (Focus-MA)) { Send-KeysResult 'skipped'; return }
    if ($dir -eq 'd') { Send-KeysResult 'ok' }
    $vk = [byte][char]$letter.ToUpper()
    if ($dir -eq 'd') { [MA3WingKB]::keybd_event($vk, 0, 0, [UIntPtr]::Zero); Write-Host "-> klawisz MA: $letter (wcisniety)" }
    else { [MA3WingKB]::keybd_event($vk, 0, 2, [UIntPtr]::Zero); Write-Host "-> klawisz MA: $letter (puszczony)" }
}
$script:curClient = $null
function Send-KeysResult([string]$r) { if ($script:curClient) { Send-Client $script:curClient ("fb`tKEYS`t" + $r) } }
function Send-MAKeys([string]$mode, [string]$text) {
    if ($mode -eq 't') {
        # tekst: znaki specjalne SendKeys trzeba ujac w nawiasy klamrowe
        $sb = New-Object System.Text.StringBuilder
        foreach ($ch in $text.ToCharArray()) {
            if ('+^%~(){}[]'.IndexOf($ch) -ge 0) { [void]$sb.Append('{').Append($ch).Append('}') } else { [void]$sb.Append($ch) }
        }
        $keys = $sb.ToString()
    } else { $keys = $text }
    try {
        if (-not (Focus-MA)) { Send-KeysResult 'skipped'; return }
        if ($ShortcutsOn) { $keys = '{F10}' + $keys + '{F10}' }
        [System.Windows.Forms.SendKeys]::SendWait($keys)
        Write-Host ("-> klawiatura onPC: {0}" -f $text)
        Send-KeysResult 'ok'
    } catch { Write-Host "Blad wpisywania do onPC: $($_.Exception.Message)" -ForegroundColor Red }
}

function Invoke-Line([string]$line) {
    if ($line -eq 'ping') { if ($script:curClient) { Send-Client $script:curClient 'pong' }; return }   # iPad sprawdza, czy most zyje
    $parts = $line -split "`t", 3
    if ($parts.Count -lt 3) { return }
    if ($parts[0] -eq '!keys') { Send-MAKeys $parts[1] $parts[2]; return }
    if ($parts[0] -eq '!hold') { Send-MAHold $parts[1] $parts[2]; return }
    if (($parts[0] -eq '!enc' -or $parts[0] -eq '!encfn' -or $parts[0] -eq '!seq' -or $parts[0] -eq '!live') -and -not $IsConsole) {   # enkodery / okno egzekutora -> plik dla wtyczki
        $file = Join-Path $env:TEMP ('MA3Wing-' + $parts[0].Substring(1) + '.txt')
        try { [IO.File]::WriteAllText($file, $parts[2], (New-Object Text.UTF8Encoding $false)) } catch {}
        return
    }
    if ($parts[0] -eq '!resync' -and -not $IsConsole) { return }
    if ($IsConsole -and ($parts[0] -eq '!esc' -or $parts[0] -eq '!cmdline' -or $parts[0] -eq '!enc' -or $parts[0] -eq '!encfn' -or $parts[0] -eq '!seq' -or $parts[0] -eq '!live' -or $parts[0] -eq '!resync')) {
        # konsola: wtyczka nie widzi plikow laptopa -> przekazujemy przez zmienna uzytkownika w MA
        $v = $parts[2] -replace '%', '%25' -replace '"', '%22' -replace ';', '%3B'
        $var = if ($parts[0] -eq '!esc') { 'MA3W_ESC' } elseif ($parts[0] -eq '!enc') { 'MA3W_ENC' } elseif ($parts[0] -eq '!encfn') { 'MA3W_ENCFN' } elseif ($parts[0] -eq '!seq') { 'MA3W_SEQ' } elseif ($parts[0] -eq '!live') { 'MA3W_LIVE' } elseif ($parts[0] -eq '!resync') { 'MA3W_RESYNC' } else { 'MA3W_CL' }
        $parts = @('/cmd', 's', ('SetUserVariable "' + $var + '" "' + $v + '"'))
    }
    elseif ($parts[0] -eq '!esc') {          # klawisz Esc z iPada -> wtyczka naciska Esc w MA (zamyka okna)
        try { [IO.File]::WriteAllText($script:EscFile, $parts[2], (New-Object Text.UTF8Encoding $false)) } catch {}
        return
    }
    if ($parts[0] -eq '!cmdline') {      # linia komend z iPada -> plik dla wtyczki (pokazuje ja w linii komend onPC)
        try { [IO.File]::WriteAllText($script:CmdLineFile, $parts[2], (New-Object Text.UTF8Encoding $false)) } catch {}
        return
    }
    $addr = $parts[0]
    # onPC przestal odbierac OSC (np. inny show bez wlaczonego wejscia OSC): komendy i fadery idą przez wtyczke
    if (-not $IsConsole -and -not $script:oscOk) {
        $mc = $null
        if ($addr -eq '/cmd') { $mc = $parts[2] }
        elseif ($addr -match '^/Page(\d+)/Fader(\d+)$') { $mc = 'FaderMaster Page ' + $Matches[1] + '.' + $Matches[2] + ' At ' + [math]::Round([double]$parts[2], 1) }
        if ($mc) {
            $script:cmdqSeq++
            $script:cmdq.Add(("{0}`t{1}" -f $script:cmdqSeq, $mc)) | Out-Null
            while ($script:cmdq.Count -gt 60) { $script:cmdq.RemoveAt(0) }
            try { [IO.File]::WriteAllLines($script:CmdqFile, $script:cmdq, (New-Object Text.UTF8Encoding $false)) } catch {}
            if (-not ($addr -like '*Fader*')) { Write-Host ("-> (przez wtyczke) {0}" -f $mc) -ForegroundColor DarkYellow }
        } else { Write-Host ("  pominiete (OSC w onPC wylaczone): {0} {1}" -f $addr, $parts[2]) -ForegroundColor DarkGray }
        return
    }
    if ($Prefix) { $addr = '/' + $Prefix + $addr }
    try {
        $msg = New-OscMessage $addr $parts[1] $parts[2]
        [void]$udp.Send($msg, $msg.Length, $ConsoleIP, $OscPort)
    } catch { Write-Host "Blad wysylania OSC: $_" -ForegroundColor Red; return }
    $now = [DateTime]::Now
    if ($addr -like '*Fader*') {
        if (($now - $script:lastFaderLog).TotalMilliseconds -lt 250) { return }
        $script:lastFaderLog = $now
    }
    Write-Host ("-> {0} {1}" -f $addr, $parts[2])
}

# --- laptop nie zasypia i nie gasi ekranu, dopoki most dziala (po zamknieciu okna wraca normalne zachowanie) ---
try {
    Add-Type -Namespace MA3Wing -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'
    [void][MA3Wing.Power]::SetThreadExecutionState([uint32]2147483651)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED
    Write-Host "  Laptop nie przejdzie w uspienie ani wygaszacz, dopoki to okno jest otwarte." -ForegroundColor DarkGray
} catch { Write-Host "  Nie udalo sie zablokowac usypiania: $($_.Exception.Message)" -ForegroundColor Yellow }
# --- klikniecie w to okno wlaczalo zaznaczanie tekstu (QuickEdit) i ZATRZYMYWALO most, az do Esc - wylaczamy to tylko dla tego okna ---
try {
    Add-Type -Namespace MA3Wing -Name Con -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int h); [DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint m); [DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint m);'
    $hIn = [MA3Wing.Con]::GetStdHandle(-10); $cm = [uint32]0
    if ([MA3Wing.Con]::GetConsoleMode($hIn, [ref]$cm)) { [void][MA3Wing.Con]::SetConsoleMode($hIn, [uint32]((([uint64]$cm) -band 4294967231) -bor 128)) }
} catch {}
if ($IsConsole) { Invoke-Line ("!resync`t-`tA" + [DateTime]::Now.Ticks) }   # konsola: popros wtyczke o wszystkie dane od nowa
$ctxTask = $listener.GetContextAsync()
foreach ($u in $udpIns) { $u.Task = $u.Sock.ReceiveAsync() }

$CmdqFile = Join-Path $env:TEMP 'MA3Wing-cmdq.txt'
$cmdq = New-Object System.Collections.Generic.List[string]
$cmdqSeq = [int]([DateTime]::Now.TimeOfDay.TotalSeconds * 10)
$oscOk = $true
$oscCheckAt = [DateTime]::MinValue
function Test-OscInput {
    if ($IsConsole) { return }
    $eps = @(Get-NetUDPEndpoint -LocalPort $OscPort -ErrorAction SilentlyContinue)
    $ok = $eps.Count -gt 0
    if ($ok -ne $script:oscOk) {
        $script:oscOk = $ok
        if ($ok) { Write-Host "  onPC znowu odbiera OSC na UDP $OscPort - wysylam normalnie." -ForegroundColor Green }
        else {
            Write-Host "  UWAGA: onPC przestal odbierac OSC (UDP $OscPort). Komendy i fadery ida teraz przez wtyczke." -ForegroundColor Yellow
            Write-Host "  Sprawdz w onPC: czy jest w sesji (Session), i Menu > In & Out > OSC > Enable Input (zapisane w show)." -ForegroundColor Yellow
        }
        Send-ToClients ("fb`tOSCIN`t" + $(if ($ok) { '1' } else { '0' }))
    }
}
try {
    while ($true) {
        if (([DateTime]::Now - $script:oscCheckAt).TotalSeconds -ge 3) { $script:oscCheckAt = [DateTime]::Now; try { Test-OscInput } catch {} }
        Read-StateFile
        Read-LiveFile
        Flush-Clients
        Save-Cache
        foreach ($c in @($clients)) {
            if ($c.Dead) {
                try { $c.Ws.Abort() } catch {}
                $clients.Remove($c)
                Write-Host "Rozlaczono (nie nadazal): $($c.Who)" -ForegroundColor DarkYellow
            }
        }
        $tasks = New-Object 'System.Collections.Generic.List[System.Threading.Tasks.Task]'
        $tasks.Add($ctxTask)
        foreach ($u in $udpIns) { $tasks.Add($u.Task) }
        foreach ($c in $clients) { $tasks.Add($c.Task) }
        $offset = 1 + $udpIns.Count

        $idx = [System.Threading.Tasks.Task]::WaitAny($tasks.ToArray(), 30)
        if ($idx -lt 0) { continue }

        if ($idx -eq 0) {
            # --- nowe polaczenie HTTP / WebSocket ---
            try {
                $ctx = $ctxTask.Result
                if ($ctx.Request.IsWebSocketRequest) {
                    $wsc = $ctx.AcceptWebSocketAsync([NullString]::Value).GetAwaiter().GetResult()
                    $buf = New-Object byte[] 16384
                    $seg = [ArraySegment[byte]]::new($buf)
                    $c = [pscustomobject]@{ Ws = $wsc.WebSocket; Buf = $buf; Seg = $seg; Text = ''; Who = $ctx.Request.RemoteEndPoint.Address.ToString(); Task = $null; SendTask = $null; Dead = $false; Queue = (New-Object System.Collections.Generic.List[string]); SendAt = [DateTime]::Now }
                    $c.Task = $c.Ws.ReceiveAsync($seg, $cancel)
                    [void]$clients.Add($c)
                    Write-Host "Polaczono: $($c.Who)" -ForegroundColor Green
                    if ($IsConsole) { Invoke-Line ("!resync`t-`tF" + [DateTime]::Now.Ticks) }   # konsola: wtyczka odesle aktualne fadery
                    if ($fbCache.Count -gt 0) {
                        $all = (@($fbCache.Keys) | ForEach-Object { "fb`t{0}`t{1}" -f $_, $fbCache[$_] }) -join "`n"
                        Send-Client $c $all
                    }
                    if ($fbCache.Count -gt 0) { Write-Host "  wyslano iPadowi $($fbCache.Count) pozycji z MA" -ForegroundColor DarkGray }
                } else {
                    $res = $ctx.Response
                    $path = $ctx.Request.Url.AbsolutePath
                    if ($path -eq '/' -or $path -eq '/index.html') {
                        $bytes = [IO.File]::ReadAllBytes($IndexPath)
                        $res.ContentType = 'text/html; charset=utf-8'
                        $res.Headers.Add('Cache-Control', 'no-store')
                    } elseif ($path.StartsWith('/gobo/')) {
                        # obrazek gobo z biblioteki MA na tym laptopie (nazwa pliku ze slotu kola)
                        $name = [Uri]::UnescapeDataString($path.Substring(6)).ToLowerInvariant()
                        $full = $ctx.Request.QueryString['p']                 # pelna sciezka z MA (opcjonalnie)
                        if ($full) { $name = $full.ToLowerInvariant() }
                        if ($goboFound.ContainsKey($name)) { $file = $goboFound[$name] }   # tez zapamietane braki - bez ponownego przeszukiwania GDTF
                        else { $file = Find-GoboImage $name; if ($file) { $file = Get-GoboThumb $file }; $goboFound[$name] = $file }
                        if ($file) {
                            $bytes = [IO.File]::ReadAllBytes($file)
                            $res.ContentType = $(if ($file -match '\.jpe?g$') { 'image/jpeg' } elseif ($file -match '\.svg$') { 'image/svg+xml' } else { 'image/png' })
                            $res.Headers.Add('Cache-Control', 'max-age=86400')
                            $res.Headers.Add('Access-Control-Allow-Origin', '*')
                        } else {
                            $res.StatusCode = 404
                            $bytes = [Text.Encoding]::UTF8.GetBytes('404')
                        }
                    } else {
                        $res.StatusCode = 404
                        $bytes = [Text.Encoding]::UTF8.GetBytes('404')
                    }
                    $res.ContentLength64 = $bytes.Length
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                }
            } catch { Write-Host "Blad polaczenia: $($_.Exception.Message)" -ForegroundColor Yellow }
            $ctxTask = $listener.GetContextAsync()
        }
        elseif ($idx -lt $offset) {
            # --- feedback z onPC ---
            $u = $udpIns[$idx - 1]
            try {
                $r = $u.Task.Result
                $m = Read-Osc $r.Buffer
                if ($m) {
                    $a = $m[0]; $v = $m[1]
                    $local = $a
                    if ($Prefix -and $local.StartsWith('/' + $Prefix + '/')) { $local = $local.Substring($Prefix.Length + 1) }
                    if ($local -eq '/ma3wing') { Read-NetState $v; $u.Task = $u.Sock.ReceiveAsync(); continue }
                    if ($local -match '^/Page\d+/Fader\d+$') { $fbCache[$local] = $v }
                    if ($local -match '^/Page\d+/Fader\d+$') { Send-ToClients ("fb`t{0}`t{1}" -f $local, $v) }
                    $now = [DateTime]::Now
                    if (($local -notmatch '^/\d+\.') -and (-not $lastFbLog.ContainsKey($a) -or ($now - $lastFbLog[$a]).TotalMilliseconds -gt 1000)) {
                        $lastFbLog[$a] = $now
                        Write-Host ("<- {0} {1}" -f $a, $v) -ForegroundColor DarkCyan
                    }
                }
            } catch {}
            $u.Task = $u.Sock.ReceiveAsync()
        }
        else {
            # --- wiadomosc z iPada ---
            $c = $clients[$idx - $offset]
            $remove = $false
            try {
                $r = $c.Task.Result
                if ($r.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                    $remove = $true
                } else {
                    $c.Text += [Text.Encoding]::UTF8.GetString($c.Buf, 0, $r.Count)
                    if ($r.EndOfMessage) { $t = $c.Text; $c.Text = ''; $script:curClient = $c; Invoke-Line $t; $script:curClient = $null }
                    $c.Task = $c.Ws.ReceiveAsync($c.Seg, $cancel)
                }
            } catch { $remove = $true }
            if ($remove) {
                try { $c.Ws.CloseOutputAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, '', $cancel).Wait(500) | Out-Null } catch {}
                $clients.Remove($c)
                Write-Host "Rozlaczono: $($c.Who)" -ForegroundColor DarkYellow
            }
        }
    }
}
finally {
    try { Stop-Transcript | Out-Null } catch {}
    $listener.Stop()
    $udp.Close()
    foreach ($u in $udpIns) { try { $u.Sock.Close() } catch {} }
}
