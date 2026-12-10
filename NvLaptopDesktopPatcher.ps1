#requires -Version 5.1
<#
    NV Laptop-Desktop Patcher (a parte que faz o trabalho pesado)
    =============================================================

    O problema
    ----------
    Existem placas "chinesas": o chip de uma GPU de notebook (por exemplo a RTX 3060
    Laptop GPU, DEV_2520) soldado numa placa PCI-e de desktop. O Windows enxerga a placa
    com um ID assim:

        PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE
            |         |        |
            |         |        +-- subsystem: quem fabricou a placa (aqui, "genérico NVIDIA")
            |         +----------- o chip (2520 = RTX 3060 Laptop)
            +--------------------- fabricante do chip (10DE = NVIDIA)

    O driver da NVIDIA só instala se esse ID exato estiver listado num arquivo .INF do
    pacote. Os INFs de notebook listam o chip 2520 com o SUBSYS de cada fabricante de
    notebook (ASUS, Lenovo...), e ninguém lista o SUBSYS_000010DE dessas placas
    adaptadas. Resultado: "nenhum hardware compatível encontrado".

    O jeito manual
    --------------
    Extrair o driver, abrir um INF de notebook (eu usava o nvami.inf), copiar a linha da
    "RTX 3060 Laptop GPU" e trocar o SUBSYS pelo da minha placa. Só que mexer no INF
    quebra a assinatura digital do pacote, então era preciso reiniciar com a verificação
    de assinatura desligada (F7) toda vez que atualizava o driver.

    O que este script faz (e por quê)
    ---------------------------------
      1. Extrai o .exe do driver com o 7-Zip.
      2. Adiciona o ID da placa no INF, exatamente como no jeito manual.
      3. Gera um catálogo (.cat) novo pro pacote e assina com um certificado criado
         aqui mesmo no PC, que o Windows passa a considerar confiável.
         => o instalador aceita o pacote sem precisar desligar a verificação.
      4. Registra no Windows o catálogo ORIGINAL da NVIDIA (assinado pela Microsoft),
         pra que o kernel continue reconhecendo os .sys como drivers oficiais.

    A explicação longa, com os detalhes da assinatura, está em docs/COMO-FUNCIONA.md.

    Uso direto (sem a interface):
        powershell -ExecutionPolicy Bypass -File NvLaptopDesktopPatcher.ps1 -DriverPath "C:\...\driver.exe" -Install
#>
[CmdletBinding()]
param(
    [string]$DriverPath,        # o .exe baixado do site da NVIDIA, ou uma pasta já extraída
    [string]$HardwareId,        # se não passar, descobre sozinho pela placa instalada
    [string]$TargetInf = 'nvami.inf',
    [string]$WorkRoot,          # onde extrair (padrão: do lado do .exe do driver)
    [switch]$Install,           # no fim, abre o setup.exe da NVIDIA
    [switch]$RemoveTrust,       # desfaz tudo que este script colocou no Windows
    [switch]$Machine,           # usado pelo app: troca o texto bonito por linhas @@COMANDO|...
    [switch]$NoGui,             # sobrou de uma versão antiga; não faz nada
    [switch]$TestOnly           # pra testar sem mexer no Windows (certificado só do usuário)
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
$AppName     = 'NV Laptop-Desktop Patcher'
$CertSubject = 'CN=NV Laptop-Desktop Patcher (assinatura local)'
$DataDir     = Join-Path $env:ProgramData 'NvLaptopDesktopPatcher'
$DefaultHwid = 'PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE'
try { New-Item -ItemType Directory -Force -Path $DataDir | Out-Null } catch {}
$script:LogFile = Join-Path $DataDir 'patcher.log'
if ($Machine) { [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) }

# =============================================================================
#  Administrador
# =============================================================================
# Mexer nos certificados da máquina e no catálogo do sistema exige admin. Se alguém
# rodar o script direto sem admin, ele se reabre pedindo elevação (UAC).
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not $TestOnly -and -not (Test-Admin)) {
    if ($Machine) { [Console]::Out.WriteLine('@@ERROR|O app precisa rodar como administrador.'); exit 1 }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"")
    foreach ($k in $PSBoundParameters.Keys) {
        $v = $PSBoundParameters[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) { if ($v.IsPresent) { $argList += "-$k" } }
        else { $argList += @("-$k", "`"$v`"") }
    }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit
}

# =============================================================================
#  Catálogos (.cat) sem precisar instalar o Windows SDK
# =============================================================================
# Um catálogo é basicamente uma lista de hashes ("o arquivo X tem o hash Y") com uma
# assinatura digital em cima. O Windows confere cada arquivo do pacote contra essa
# lista. O makecat.exe da Microsoft gera catálogos, mas vem com o Windows SDK (vários
# GB). Só que ele é só uma casca em volta de funções que já existem no Windows
# (wintrust.dll), então chamo elas direto daqui, via C# embutido.
if (-not ('NvCat' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class NvCat {
    [UnmanagedFunctionPointer(CallingConvention.Winapi, CharSet = CharSet.Unicode)]
    public delegate void ParseErrorCb(uint area, uint localError, IntPtr line);

    // As funções "CDF" leem um arquivo de definição (o mesmo formato do makecat) e geram o .cat
    [DllImport("wintrust.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    internal static extern IntPtr CryptCATCDFOpen(string path, ParseErrorCb cb);
    [DllImport("wintrust.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    internal static extern IntPtr CryptCATCDFEnumMembersByCDFTagEx(IntPtr cdf, IntPtr prevTag, ParseErrorCb cb, out IntPtr member, bool cont, IntPtr reserved);
    [DllImport("wintrust.dll", SetLastError = true)]
    internal static extern bool CryptCATCDFClose(IntPtr cdf);

    // Estas abrem um .cat existente pra ler o que tem dentro
    [DllImport("wintrust.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CryptCATOpen(string path, uint flags, IntPtr prov, uint ver, uint enc);
    [DllImport("wintrust.dll", SetLastError = true)]
    static extern bool CryptCATClose(IntPtr h);
    [DllImport("wintrust.dll", SetLastError = true)]
    static extern IntPtr CryptCATEnumerateMember(IntPtr h, IntPtr prev);

    // E estas colocam/tiram um .cat do banco de catálogos do sistema (C:\Windows\System32\CatRoot)
    [DllImport("wintrust.dll", SetLastError = true)]
    static extern bool CryptCATAdminAcquireContext(out IntPtr h, IntPtr subsystem, uint flags);
    [DllImport("wintrust.dll", SetLastError = true)]
    static extern bool CryptCATAdminReleaseContext(IntPtr h, uint flags);
    [DllImport("wintrust.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CryptCATAdminAddCatalog(IntPtr h, string path, string name, uint flags);
    [DllImport("wintrust.dll", SetLastError = true)]
    static extern bool CryptCATAdminReleaseCatalogContext(IntPtr h, IntPtr info, uint flags);
    [DllImport("wintrust.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CryptCATAdminRemoveCatalog(IntPtr h, string name, uint flags);

    public static List<string> Errors = new List<string>();
    internal static ParseErrorCb Callback = OnError;   // fica num campo estático pro GC não recolher
    static void OnError(uint area, uint err, IntPtr line) {
        Errors.Add(String.Format("area={0} erro=0x{1:X8} linha={2}", area, err,
            line == IntPtr.Zero ? "" : Marshal.PtrToStringUni(line)));
    }

    // Devolve a "tag" de cada arquivo do catálogo. Nos catálogos de driver a tag é o
    // próprio hash do arquivo em hexadecimal, o que permite comparar dois catálogos.
    public static List<string> ListTags(string catPath) {
        var list = new List<string>();
        IntPtr h = CryptCATOpen(catPath, 0x4 /*CRYPTCAT_OPEN_EXISTING*/, IntPtr.Zero, 0, 0);
        if (h == IntPtr.Zero || h == new IntPtr(-1))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATOpen falhou: " + catPath);
        try {
            IntPtr m = IntPtr.Zero;
            while ((m = CryptCATEnumerateMember(h, m)) != IntPtr.Zero) {
                // CRYPTCATMEMBER começa com um DWORD e logo depois o ponteiro da tag
                IntPtr tag = Marshal.ReadIntPtr(m, IntPtr.Size);
                list.Add(Marshal.PtrToStringUni(tag));
            }
        } finally { CryptCATClose(h); }
        return list;
    }

    public static void AddSystemCatalog(string path, string name) {
        IntPtr h;
        if (!CryptCATAdminAcquireContext(out h, IntPtr.Zero, 0))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATAdminAcquireContext falhou");
        try {
            IntPtr info = CryptCATAdminAddCatalog(h, path, name, 0);
            if (info == IntPtr.Zero)
                throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATAdminAddCatalog falhou");
            CryptCATAdminReleaseCatalogContext(h, info, 0);
        } finally { CryptCATAdminReleaseContext(h, 0); }
    }

    public static void RemoveSystemCatalog(string name) {
        IntPtr h;
        if (!CryptCATAdminAcquireContext(out h, IntPtr.Zero, 0))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATAdminAcquireContext falhou");
        try {
            if (!CryptCATAdminRemoveCatalog(h, name, 0))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATAdminRemoveCatalog falhou");
        } finally { CryptCATAdminReleaseContext(h, 0); }
    }
}

// Faz o mesmo que o makecat.exe, mas um arquivo por vez. Assim dá pra mostrar o
// progresso (calcular o hash de ~2,7 GB de driver leva uns segundos).
public class NvCatMaker {
    IntPtr cdf, tag = IntPtr.Zero;
    public int Count;
    public NvCatMaker(string cdfPath) {
        NvCat.Errors.Clear();
        cdf = NvCat.CryptCATCDFOpen(cdfPath, NvCat.Callback);
        if (cdf == IntPtr.Zero)
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATCDFOpen falhou");
    }
    public bool Next() {
        IntPtr member;
        tag = NvCat.CryptCATCDFEnumMembersByCDFTagEx(cdf, tag, NvCat.Callback, out member, true, IntPtr.Zero);
        if (tag == IntPtr.Zero) return false;
        Count++;
        return true;
    }
    public void Close() {   // é aqui que o .cat é de fato gravado no disco
        if (!NvCat.CryptCATCDFClose(cdf))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CryptCATCDFClose falhou");
    }
}
'@
}

# =============================================================================
#  Log e comunicação com o app
# =============================================================================
# Quando roda pelo app (-Machine), cada linha que sai daqui é um pequeno comando que a
# interface entende:
#   @@STEP|extract|run       etapa começou / terminou (done) / foi pulada (skip)
#   @@PROG|42|texto          barra de progresso geral
#   @@LOG|INFO|texto         uma linha pro "Mostrar detalhes"
#   @@RESULT|pasta|0         deu certo (1 = o driver já suportava a placa)
#   @@ERROR|mensagem         deu errado
# Rodando direto no console, sai texto colorido normal.
function Send-Line([string]$s) { [Console]::Out.WriteLine($s); [Console]::Out.Flush() }

function Write-Log([string]$Msg, [string]$Level = 'INFO') {
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Msg
    try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 } catch {}
    if ($Machine) { Send-Line ("@@LOG|$Level|" + ($Msg -replace "`r?`n", ' / ')) }
    else {
        $c = switch ($Level) { 'ERR' { 'Red' } 'WARN' { 'Yellow' } 'OK' { 'Green' } default { 'Gray' } }
        Write-Host $line -ForegroundColor $c
    }
}
function Send-Step([string]$Id, [string]$State) { if ($Machine) { Send-Line "@@STEP|$Id|$State" } }
function Send-Progress([double]$Pct, [string]$Text) {
    if ($Machine) { Send-Line ('@@PROG|{0}|{1}' -f [int][Math]::Round($Pct), $Text) }
}

# =============================================================================
#  Descobrir a placa e extrair o driver
# =============================================================================

# Procura uma placa NVIDIA (VEN_10DE) que seja controladora de vídeo (classe CC_03) e
# devolve o ID no formato PCI\VEN_xxxx&DEV_xxxx&SUBSYS_xxxxxxxx.
function Get-NvidiaHardwareId {
    $devs = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'PCI\VEN_10DE*' }
    foreach ($d in $devs) {
        $compat = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName DEVPKEY_Device_CompatibleIds -ErrorAction SilentlyContinue).Data
        if (-not ($compat -match 'CC_03')) { continue }   # pula o áudio HDMI e afins
        $ids = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName DEVPKEY_Device_HardwareIds).Data
        $hit = $ids | Where-Object { $_ -match '^PCI\\VEN_10DE&DEV_[0-9A-F]{4}&SUBSYS_[0-9A-F]{8}$' } | Select-Object -First 1
        if ($hit) { return $hit.ToUpper() }
    }
    return $null
}

function Find-7Zip {
    $c = @()
    try { $p = (Get-ItemProperty 'HKLM:\SOFTWARE\7-Zip' -ErrorAction Stop).Path; if ($p) { $c += (Join-Path $p '7z.exe') } } catch {}
    $c += "$env:ProgramFiles\7-Zip\7z.exe"
    if (${env:ProgramFiles(x86)}) { $c += "${env:ProgramFiles(x86)}\7-Zip\7z.exe" }
    foreach ($x in $c) { if (Test-Path -LiteralPath $x) { return $x } }
    $cmd = Get-Command 7z.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-DirSize([string]$Dir) {
    $s = [int64]0
    try { foreach ($f in [IO.Directory]::EnumerateFiles($Dir, '*', 'AllDirectories')) { try { $s += (New-Object IO.FileInfo $f).Length } catch {} } } catch {}
    return $s
}

# O .exe da NVIDIA é um arquivo 7-Zip auto-extraível, então o 7-Zip abre ele direto.
# Pra ter uma barra de progresso, pergunto antes o tamanho total descompactado e vou
# medindo quanto já foi escrito na pasta. A extração ocupa de 0% a 55% da barra.
function Expand-DriverPackage([string]$Exe, [string]$Dest) {
    $7z = Find-7Zip
    if (-not $7z) { throw '7-Zip não encontrado. Instale o 7-Zip (7-zip.org) e tente de novo.' }
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null

    $total = [int64]0
    try {
        # a última linha do "7z l" é o resumo: "<tamanho> <compactado> N files"
        $sum = & $7z l $Exe 2>$null | Where-Object { $_ -match '(\d+)\s+(\d+)\s+\d+\s+files' } | Select-Object -Last 1
        if ($sum -match '(\d+)\s+(\d+)\s+\d+\s+files') { $total = [int64]$Matches[1] }
    } catch {}
    Write-Log ("Extraindo para $Dest" + $(if ($total) { (' ({0:N1} GB)' -f ($total / 1GB)) } else { '' }))

    $p = Start-Process -FilePath $7z -ArgumentList @('x', '-y', "-o`"$Dest`"", "`"$Exe`"") -WindowStyle Hidden -PassThru
    $null = $p.Handle   # sem isso o PowerShell às vezes "esquece" o ExitCode
    while (-not $p.HasExited) {
        Start-Sleep -Milliseconds 700
        if ($total -gt 0) {
            $done = [Math]::Min(1.0, (Get-DirSize $Dest) / $total)
            Send-Progress (55 * $done) ('Extraindo o driver... {0:N0}%' -f (100 * $done))
        }
    }
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { throw "7-Zip falhou (código $($p.ExitCode)). O arquivo do driver pode estar corrompido." }
    # marcador pra saber, numa próxima vez, que a extração terminou inteira
    Set-Content -LiteralPath (Join-Path $Dest '_extraido.ok') -Value (Get-Date).ToString('s')
    Write-Log 'Extração concluída.' 'OK'
}

# Os INFs e o catálogo de vídeo ficam na pasta Display.Driver do pacote.
function Find-DisplayDriverDir([string]$Root) {
    foreach ($d in @((Join-Path $Root 'Display.Driver'), $Root)) {
        if ((Test-Path -LiteralPath $d) -and (Get-ChildItem -LiteralPath $d -Filter *.cat -File -ErrorAction SilentlyContinue)) {
            if (Get-ChildItem -LiteralPath $d -Filter *.inf -File) { return (Resolve-Path -LiteralPath $d).Path }
        }
    }
    $cat = Get-ChildItem -LiteralPath $Root -Recurse -Filter 'nv_disp.cat' -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cat) { return $cat.DirectoryName }
    throw "Não achei a pasta Display.Driver (com NV_DISP.CAT) dentro de $Root. Isso é mesmo um driver NVIDIA?"
}

# =============================================================================
#  Mexendo no INF
# =============================================================================

# INF pode vir em ANSI, UTF-8 ou UTF-16. Leio e gravo na mesma codificação pra não
# estragar nenhum caractere. Pra ANSI uso Latin-1, que devolve exatamente os bytes que leu.
function Get-TextEncoding([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    try { $b = New-Object byte[] 3; $n = $fs.Read($b, 0, 3) } finally { $fs.Close() }
    if ($n -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { return New-Object Text.UnicodeEncoding($false, $true) }
    if ($n -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { return New-Object Text.UTF8Encoding($true) }
    return [Text.Encoding]::GetEncoding(28591)
}

function Get-InfValue([string]$InfPath, [string]$Pattern) {
    $m = Select-String -LiteralPath $InfPath -Pattern $Pattern | Select-Object -First 1
    if ($m) { return $m.Matches[0].Groups[1].Value }
    return $null
}

# O coração do "jeito manual", automatizado.
#
# Num INF da NVIDIA as placas suportadas ficam em seções como
# [NVIDIA_Devices.NTamd64.10.0...17134], uma por versão de Windows, com linhas assim:
#
#     %NVIDIA_DEV.2520.101C.1043% = Section097, PCI\VEN_10DE&DEV_2520&SUBSYS_101C1043
#      ^ nome que aparece no Windows  ^ o que instalar  ^ o ID que essa linha aceita
#
# Pra cada seção dessas, pego a primeira linha do mesmo chip (DEV_2520) e coloco uma
# cópia logo acima, trocando só o SUBSYS pelo da tua placa. Assim a tua placa ganha
# exatamente a mesma configuração de uma 3060 Laptop "de verdade".
function Add-HwidToInf([string]$InfPath, [string]$Hwid) {
    $null = $Hwid -match '^(PCI\\VEN_10DE&DEV_[0-9A-F]{4})&SUBSYS_[0-9A-F]{8}$'
    $prefix  = $Matches[1]                                       # PCI\VEN_10DE&DEV_2520
    $idRx    = [regex]::Escape($prefix) + '&SUBSYS_[0-9A-Fa-f]{8}'
    $lineRx  = '(?i)^\s*%[^%]+%\s*=\s*[^,]+,\s*' + $idRx + '\s*(;.*)?$'
    $exactRx = '(?i),\s*' + [regex]::Escape($Hwid) + '\s*(;.*)?$'

    $enc   = Get-TextEncoding $InfPath
    $text  = [IO.File]::ReadAllText($InfPath, $enc)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.AddRange([string[]]($text -split "`r?`n"))

    # primeiro passo: anotar em que linha de cada seção aparece o nosso chip
    $sections = [ordered]@{}
    $cur = ''
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*\[([^\]]+)\]') { $cur = $Matches[1]; continue }
        if ($l -match $lineRx) {
            if (-not $sections.Contains($cur)) { $sections[$cur] = New-Object 'System.Collections.Generic.List[int]' }
            $sections[$cur].Add($i)
        }
    }

    # segundo passo: montar as linhas novas (pulando seções que já têm o ID)
    $inserts = @(); $already = 0
    foreach ($s in $sections.Keys) {
        $idx = $sections[$s]
        if (@($idx | Where-Object { $lines[$_] -match $exactRx }).Count -gt 0) {
            Write-Log "  [$s] já contém o ID, nada a fazer."; $already++; continue
        }
        $tpl = $lines[$idx[0]]
        $new = [regex]::Replace($tpl, $idRx, $Hwid.Replace('$', '$$'), 'IgnoreCase')
        $inserts += [pscustomobject]@{ Index = $idx[0]; Line = $new; Section = $s }
    }
    # insiro de baixo pra cima pra não bagunçar os números das linhas que ainda faltam
    foreach ($ins in ($inserts | Sort-Object Index -Descending)) {
        $lines.Insert($ins.Index, $ins.Line)
        Write-Log "  [$($ins.Section)] + $($ins.Line.Trim())"
    }
    if ($inserts.Count -gt 0) { [IO.File]::WriteAllText($InfPath, ($lines -join "`r`n"), $enc) }
    [pscustomobject]@{ Sections = $sections.Count; Added = $inserts.Count; Already = $already }
}

# =============================================================================
#  A parte da assinatura
# =============================================================================
#
# Por que mexer no INF quebra tudo: o pacote da NVIDIA vem com um catálogo (NV_DISP.CAT)
# assinado pela Microsoft, que guarda o hash de TODOS os arquivos, INFs inclusive. Mudou
# uma letra no INF, o hash não bate mais e o Windows recusa o pacote ("o hash do arquivo
# não está presente no catálogo especificado").
#
# A saída é dividida em duas partes, porque o Windows confere a assinatura em dois
# momentos diferentes:
#
#   1) Na INSTALAÇÃO (PnP), ele confere o pacote inteiro contra o catálogo. Aqui
#      qualquer assinatura vale, desde que o certificado seja confiável na máquina.
#      => gero um catálogo novo e assino com um certificado próprio que coloco em
#         "Autoridades de Certificação Raiz Confiáveis" e "Fornecedores Confiáveis".
#
#   2) No CARREGAMENTO do driver no kernel, o Windows 10/11 exige que o .sys seja
#      assinado pela Microsoft. Um certificado caseiro NÃO serve aqui (sem modo de teste).
#      Mas eu não mexi em nenhum .sys! O nvlddmkm.sys continua idêntico, com a
#      assinatura dele, e o hash dele continua no catálogo original da Microsoft.
#      => registro esse catálogo original no Windows, pra garantir que o kernel ache
#         uma assinatura Microsoft válida pros .sys.

# Cria (só na primeira vez) o certificado que assina os catálogos e marca ele como confiável.
function Get-SigningCert {
    $store = if ($TestOnly) { 'Cert:\CurrentUser\My' } else { 'Cert:\LocalMachine\My' }
    $cert = Get-ChildItem $store | Where-Object { $_.Subject -eq $CertSubject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
            Sort-Object NotAfter -Descending | Select-Object -First 1
    if (-not $cert) {
        Write-Log 'Criando certificado de assinatura local (só na primeira vez)...'
        # NonExportable: a chave privada não pode ser copiada pra fora deste PC.
        # CodeSigningCert: o certificado só serve pra assinar código, nada além disso.
        $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $CertSubject -FriendlyName $AppName `
                    -CertStoreLocation $store -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
                    -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(25)
    }
    if (-not $TestOnly) {
        # Root: "confio em quem emitiu esse certificado". TrustedPublisher: "pode instalar
        # driver desse fornecedor sem perguntar". O PnP precisa dos dois.
        foreach ($sn in 'Root', 'TrustedPublisher') {
            $st = New-Object Security.Cryptography.X509Certificates.X509Store($sn, 'LocalMachine')
            $st.Open('ReadWrite')
            try {
                if (-not ($st.Certificates | Where-Object Thumbprint -eq $cert.Thumbprint)) {
                    # só a parte pública vai pra essas lojas; a chave privada fica em "My"
                    $st.Add((New-Object Security.Cryptography.X509Certificates.X509Certificate2(, $cert.RawData)))
                    Write-Log "  certificado confiado em LocalMachine\$sn"
                }
            } finally { $st.Close() }
        }
    }
    return $cert
}

# Gera o catálogo novo com o hash de todos os arquivos do pacote (já com o INF modificado).
# Escrevo um arquivo .cdf (o "roteiro" do makecat) e deixo o Windows calcular os hashes.
# Ocupa de 60% a 90% da barra.
function New-PackageCatalog([string]$DDir, [string]$CatName, [string]$OutDir) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $out = Join-Path $OutDir $CatName
    if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
    $files = @(Get-ChildItem -LiteralPath $DDir -Recurse -File | Where-Object { $_.Extension -ne '.cat' })
    $sb = New-Object Text.StringBuilder
    # CatalogVersion=2 + SHA256: formato moderno, aceito pelo Windows 10/11
    # OSAttr 2:10.0: "vale pro Windows 10 e acima" (o mesmo que o inf2cat colocaria)
    foreach ($l in @('[CatalogHeader]', "Name=$CatName", "ResultDir=$OutDir", 'PublicVersion=0x0000001',
                     'EncodingType=0x00010001', 'CatalogVersion=2', 'HashAlgorithms=SHA256', 'PageHashes=false',
                     'CATATTR1=0x10010001:OSAttr:2:10.0', '', '[CatalogFiles]')) { [void]$sb.AppendLine($l) }
    foreach ($f in $files) {
        # "<hash>" na frente faz a tag do arquivo ser o próprio hash, como nos catálogos da NVIDIA
        $rel = $f.FullName.Substring($DDir.Length).TrimStart('\')
        [void]$sb.AppendLine("<hash>$rel=$($f.FullName)")
    }
    $cdf = Join-Path $OutDir 'catalogo.cdf'
    [IO.File]::WriteAllText($cdf, $sb.ToString(), [Text.Encoding]::Default)

    Write-Log "Gerando catálogo novo com $($files.Count) arquivos..."
    $maker = New-Object NvCatMaker($cdf)
    $last = [DateTime]::MinValue
    while ($maker.Next()) {
        if (((Get-Date) - $last).TotalMilliseconds -ge 400) {
            Send-Progress (60 + 30 * $maker.Count / [Math]::Max(1, $files.Count)) ("Calculando hashes... $($maker.Count)/$($files.Count) arquivos")
            $last = Get-Date
        }
    }
    $maker.Close()
    if ([NvCat]::Errors.Count -gt 0) { throw ("Erros ao gerar catálogo: " + ([NvCat]::Errors -join ' / ')) }
    if (-not (Test-Path -LiteralPath $out)) { throw 'O catálogo não foi gerado.' }
    Remove-Item -LiteralPath $cdf -Force
    return $out
}

# Registra o NV_DISP.CAT original (o da Microsoft) no banco de catálogos do Windows,
# com outro nome pra não colidir com nada. É a parte 2) da explicação lá em cima.
function Register-WhqlCatalog([string]$OrigCat, [string]$VersionTag) {
    $s = Get-AuthenticodeSignature -FilePath $OrigCat
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'Microsoft') {
        Write-Log "Catálogo original sem assinatura Microsoft válida ($($s.Status)); não vou registrar." 'WARN'; return $false
    }
    $name = "nvldp_$VersionTag.cat"
    $dst = Join-Path $DataDir $name
    Copy-Item -LiteralPath $OrigCat -Destination $dst -Force
    [NvCat]::AddSystemCatalog($dst, $name)
    Write-Log "Catálogo WHQL original registrado no Windows como $name" 'OK'
    return $true
}

# Desfaz o que o script colocou no Windows: o certificado (nas três lojas, chave privada
# junto) e os catálogos originais registrados. O driver que já está instalado continua
# funcionando; só não dá pra instalar outro modificado sem rodar o script de novo.
function Remove-PatcherTrust {
    foreach ($sn in 'Root', 'TrustedPublisher') {
        $st = New-Object Security.Cryptography.X509Certificates.X509Store($sn, 'LocalMachine')
        $st.Open('ReadWrite')
        try { @($st.Certificates | Where-Object Subject -eq $CertSubject) | ForEach-Object { $st.Remove($_); Write-Log "Removido de LocalMachine\$sn : $($_.Thumbprint)" } }
        finally { $st.Close() }
    }
    Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq $CertSubject | ForEach-Object {
        Remove-Item -LiteralPath $_.PSPath -DeleteKey; Write-Log "Removido de LocalMachine\My (com a chave privada): $($_.Thumbprint)"
    }
    Get-ChildItem -LiteralPath $DataDir -Filter 'nvldp_*.cat' -ErrorAction SilentlyContinue | ForEach-Object {
        try { [NvCat]::RemoveSystemCatalog($_.Name); Write-Log "Catálogo $($_.Name) removido do Windows" } catch { Write-Log "Não removi $($_.Name): $($_.Exception.Message)" 'WARN' }
        Remove-Item -LiteralPath $_.FullName -Force
    }
    Write-Log 'Certificado e catálogos removidos. O driver já instalado continua funcionando.' 'OK'
}

# =============================================================================
#  O passo a passo completo
# =============================================================================
function Invoke-Patch([string]$DriverPath, [string]$Hwid, [string]$TargetInf) {
    if (-not $DriverPath) { throw 'Escolha o .exe do driver (ou a pasta já extraída).' }
    if (-not (Test-Path -LiteralPath $DriverPath)) { throw "Arquivo não encontrado: $DriverPath" }
    $Hwid = "$Hwid".Trim().ToUpper()
    if ($Hwid -notmatch '^PCI\\VEN_10DE&DEV_[0-9A-F]{4}&SUBSYS_[0-9A-F]{8}$') {
        throw "Hardware ID em formato inesperado: '$Hwid'. Esperado: PCI\VEN_10DE&DEV_xxxx&SUBSYS_xxxxxxxx"
    }
    Write-Log "===== $AppName =====  ID: $Hwid"

    # --- 1. extrair (ou reaproveitar uma extração anterior completa)
    Send-Step extract run
    Send-Progress 0 'Preparando a extração...'
    $item = Get-Item -LiteralPath $DriverPath
    if ($item.PSIsContainer) { $root = $item.FullName }
    else {
        $base = if ($WorkRoot) { $WorkRoot } else { $item.DirectoryName }
        $root = Join-Path $base ($item.BaseName + '_patcher')
        if (Test-Path -LiteralPath (Join-Path $root '_extraido.ok')) { Write-Log "Já estava extraído em $root, reaproveitando." }
        else { Expand-DriverPackage $item.FullName $root }
    }
    $ddir = Find-DisplayDriverDir $root
    Write-Log "Pasta do driver: $ddir"
    Send-Step extract done
    Send-Progress 55 'Driver extraído.'

    # --- 2. se já rodou antes nessa pasta, volta os arquivos originais primeiro.
    #        Assim rodar duas vezes dá o mesmo resultado que rodar uma.
    Send-Step inf run
    $backup = Join-Path (Split-Path $ddir -Parent) '_patcher_backup'
    if (Test-Path -LiteralPath $backup) {
        Get-ChildItem -LiteralPath $backup -File | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $ddir $_.Name) -Force }
        Write-Log 'Restaurei INF/catálogo originais de uma execução anterior.'
    } else { New-Item -ItemType Directory -Path $backup | Out-Null }

    # --- 3. vai que a NVIDIA passou a suportar a placa oficialmente? Aí nem precisa mexer.
    $exactRx = [regex]::Escape($Hwid) + '\s*(;.*)?$'
    $native = @(Get-ChildItem -LiteralPath $ddir -Filter *.inf -File | Where-Object { Select-String -LiteralPath $_.FullName -Pattern $exactRx -Quiet })
    if ($native.Count -gt 0) {
        Write-Log "Esse driver JÁ suporta tua GPU nativamente ($($native.Name -join ', ')). Não precisa de patch." 'OK'
        Send-Step inf skip; Send-Step catalog skip; Send-Step register skip
        Send-Progress 100 'Pronto!'
        if ($Machine) { Send-Line "@@RESULT|$root|1" }
        return $root
    }

    # --- 4. escolher o INF: o pedido (nvami.inf por padrão) se ele tiver o chip,
    #        senão o primeiro INF que tiver
    Send-Progress 56 'Procurando o INF da tua GPU...'
    $prefix = ($Hwid -split '&SUBSYS_')[0]
    $cands = @(Get-ChildItem -LiteralPath $ddir -Filter *.inf -File | Where-Object { Select-String -LiteralPath $_.FullName -Pattern ([regex]::Escape($prefix) + '&SUBSYS_') -Quiet })
    if ($cands.Count -eq 0) { throw "Nenhum INF desse driver tem entradas para $prefix. Esse driver não serve para essa GPU." }
    $inf = $cands | Where-Object Name -eq $TargetInf | Select-Object -First 1
    if (-not $inf) {
        $inf = $cands[0]
        Write-Log "INF '$TargetInf' não tem tua GPU (ou não existe); usando $($inf.Name). Candidatos: $($cands.Name -join ', ')" 'WARN'
    }
    Write-Log "INF alvo: $($inf.Name)"
    $catName = Get-InfValue $inf.FullName '(?i)^\s*CatalogFile(?:\.[^\s=]+)?\s*=\s*([^\s;]+)'
    if (-not $catName) { throw "Não achei 'CatalogFile' no $($inf.Name)." }
    $catPath = Join-Path $ddir $catName
    if (-not (Test-Path -LiteralPath $catPath)) { throw "Catálogo $catName não encontrado." }
    $ver = Get-InfValue $inf.FullName '(?i)^\s*DriverVer\s*=\s*[^,]+,\s*([\d\.]+)'
    Write-Log "Versão do driver: $ver   Catálogo: $catName"

    # guarda os originais antes de mexer em qualquer coisa
    foreach ($f in @($inf.FullName, $catPath)) {
        $b = Join-Path $backup (Split-Path $f -Leaf)
        if (-not (Test-Path -LiteralPath $b)) { Copy-Item -LiteralPath $f -Destination $b }
    }
    $origCat = Join-Path $backup $catName

    # --- 5. colocar a placa no INF
    $r = Add-HwidToInf $inf.FullName $Hwid
    if ($r.Added -eq 0 -and $r.Already -eq 0) { throw 'Não consegui inserir o ID no INF.' }
    Write-Log "INF modificado: $($r.Added) seção(ões) alteradas." 'OK'
    Send-Step inf done
    Send-Progress 60 'INF modificado.'

    # --- 6. catálogo novo, assinado com o certificado local, no lugar do original
    Send-Step catalog run
    $tmp = Join-Path (Split-Path $ddir -Parent) '_patcher_tmp'
    $newCat = New-PackageCatalog $ddir $catName $tmp
    Send-Progress 91 'Assinando o catálogo...'
    $cert = Get-SigningCert
    $sig = Set-AuthenticodeSignature -FilePath $newCat -Certificate $cert -HashAlgorithm SHA256
    if (-not $sig.SignerCertificate) { throw "Falha ao assinar o catálogo: $($sig.StatusMessage)" }
    Copy-Item -LiteralPath $newCat -Destination $catPath -Force
    Remove-Item -LiteralPath $tmp -Recurse -Force

    # --- 7. conferência: tirando o INF, todo arquivo tem que ter o mesmo hash que a
    #        Microsoft assinou. Se não tiver, alguma coisa estranha aconteceu no pacote.
    #        (cada arquivo entra com 2 tags no catálogo novo, por isso o INF conta 2)
    Send-Progress 94 'Conferindo o catálogo...'
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($t in [NvCat]::ListTags($origCat)) { [void]$set.Add($t) }
    $newTags = [NvCat]::ListTags($catPath)
    $diff = @($newTags | Where-Object { -not $set.Contains($_) })
    Write-Log "Conferência: $($newTags.Count - $diff.Count)/$($newTags.Count) hashes idênticos ao pacote WHQL original (só o INF muda)."
    if ($diff.Count -gt 2) { Write-Log "Atenção: $($diff.Count) hashes diferem do catálogo original (esperado: 2, do INF). A instalação pode ser recusada." 'WARN' }

    $v = Get-AuthenticodeSignature -FilePath $catPath
    if ($TestOnly) { Write-Log "Assinatura (modo teste, certificado não confiado): $($v.Status)" }
    elseif ($v.Status -ne 'Valid') { throw "Catálogo assinado mas o Windows não confia: $($v.Status) - $($v.StatusMessage)" }
    else { Write-Log "Catálogo assinado e válido ($($cert.Thumbprint))." 'OK' }
    Send-Step catalog done

    # --- 8. registrar o catálogo original da Microsoft (pros .sys no kernel)
    Send-Step register run
    Send-Progress 97 'Registrando a assinatura original da NVIDIA...'
    if ($TestOnly) { Write-Log 'Modo teste: não registrei o catálogo WHQL.'; Send-Step register skip }
    elseif (Register-WhqlCatalog $origCat ($ver -replace '\.', '_')) { Send-Step register done }
    else { Send-Step register skip }

    Send-Progress 100 'Pronto!'
    Write-Log "Driver pronto em: $root" 'OK'
    if ($Machine) { Send-Line "@@RESULT|$root|0" }
    return $root
}

# =============================================================================
#  Ponto de entrada
# =============================================================================
try {
    if ($RemoveTrust) { Remove-PatcherTrust }
    else {
        if (-not $HardwareId) { $HardwareId = Get-NvidiaHardwareId; if (-not $HardwareId) { $HardwareId = $DefaultHwid } }
        $root = Invoke-Patch $DriverPath $HardwareId $TargetInf
        if ($Install -and -not $TestOnly) {
            $setup = Join-Path $root 'setup.exe'
            if (Test-Path -LiteralPath $setup) { Write-Log 'Abrindo o instalador da NVIDIA...'; Start-Process -FilePath $setup -WorkingDirectory $root }
            else { Write-Log "setup.exe não encontrado em $root." 'WARN' }
        }
    }
    if ($Machine) { Send-Line '@@EXIT|0' }
    exit 0
} catch {
    Write-Log $_.Exception.Message 'ERR'
    if ($Machine) { Send-Line ('@@ERROR|' + ($_.Exception.Message -replace "`r?`n", ' ')) }
    exit 1
}
