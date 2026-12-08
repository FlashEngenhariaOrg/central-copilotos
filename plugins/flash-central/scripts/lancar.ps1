<#
.SYNOPSIS
    Lancador do ajudante flash-gancho (card #1509) para o Windows sem Git Bash (PowerShell 5.1 ou 7).
    ARQUIVO COPIADO pelo scripts/build.py para plugins/flash-central/scripts/: edite o de ajudante/.

.DESCRIPTION
    Uso (pelo gancho): lancar.ps1 SEGUNDOS URL. O corpo do gancho vem na entrada padrao.
      lancar.ps1 -Sessao SEGUNDOS URL   SessionStart: pede e guarda a credencial da sessao (card #1563).
      lancar.ps1 -PreFerramenta         PreToolUse: acrescenta _sessao a chamada da ferramenta do A2A.
      Nesses dois modos o FALHA ABERTO e nao fazer nada (sem credencial), em silencio.
    * O binario mora em $env:CLAUDE_PLUGIN_DATA\flash-gancho\<versao>\ e so roda se o SHA256 bater com o
      SHA256SUMS ao lado (copia de ajudante/SHA256SUMS da main).
    * FALHA ABERTO: binario ausente, hash diferente ou erro do ajudante, tudo cai no caminho antigo
      (curl.exe, em claro), que o A2A aceita na transicao: o acordar nunca quebra. Sem o binario, baixa
      do release em segundo plano (o gancho tem timeout curto) e usa o caminho antigo desta vez.
    * As falhas vao para $env:CLAUDE_PLUGIN_DATA\flash-gancho.log (sem chave, sem corpo).
    * A chave do ator vem de CLAUDE_PLUGIN_OPTION_ATOR_TOKEN (o campo sensivel do plugin) ou do Cofre
      (flash/FLASH_ATOR_TOKEN, gravado pelo instalar_chaves.ps1).
#>
param([string]$Segundos = '8', [string]$Url = '', [switch]$Baixar, [switch]$Sessao, [switch]$PreFerramenta)

$ErrorActionPreference = 'Continue'
$utf8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8 } catch {}

$raiz = $PSScriptRoot
$dados = if ($env:CLAUDE_PLUGIN_DATA) { $env:CLAUDE_PLUGIN_DATA } else { Join-Path $env:LOCALAPPDATA 'flash-central' }
$log = Join-Path $dados 'flash-gancho.log'
[void](New-Item -ItemType Directory -Force -Path $dados -ErrorAction SilentlyContinue)
# O ajudante guarda as credenciais da sessao na mesma pasta que o lancador usa.
$env:CLAUDE_PLUGIN_DATA = $dados

function Write-Registro([string]$Texto) {
    try { [IO.File]::AppendAllText($log, ("{0} {1}`n" -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $Texto), $utf8) } catch {}
}

function Read-Arquivo([string]$Nome) {
    $p = Join-Path $raiz $Nome
    if (Test-Path $p) { return ([IO.File]::ReadAllText($p)).Trim() }
    return ''
}

$versaoPlugin = Read-Arquivo 'VERSION'
$versao = Read-Arquivo 'AJUDANTE_VERSAO'
$nome = 'flash-gancho-windows-x86_64.exe'
$esperado = ''
$linha = (Read-Arquivo 'SHA256SUMS') -split "`n" | Where-Object { $_.TrimEnd().EndsWith(" $nome") } | Select-Object -First 1
if ($linha) { $esperado = ($linha -split ' ')[0].Trim().ToLowerInvariant() }
$bin = Join-Path $dados "flash-gancho\$versao\$nome"

function Get-Sha([string]$Caminho) { (Get-FileHash -Algorithm SHA256 -Path $Caminho).Hash.ToLowerInvariant() }

# Modo de baixar (em segundo plano): baixa, confere e so entao poe no lugar.
if ($Baixar) {
    $parcial = "$bin.$PID.baixando"
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $bin))
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 60 -OutFile $parcial `
            -Uri "https://github.com/FlashEngenhariaOrg/central-copilotos/releases/download/ajudante-v$versao/$nome"
        if ((Get-Sha $parcial) -eq $esperado) {
            Move-Item $parcial $bin -Force
            Write-Registro "$nome ${versao} baixado e conferido"
        } else {
            Remove-Item $parcial -Force -ErrorAction SilentlyContinue
            Write-Registro "download de $nome ${versao}: o SHA256 nao bateu, descartado"
        }
    } catch {
        Remove-Item $parcial -Force -ErrorAction SilentlyContinue
        Write-Registro "download de $nome ${versao} falhou: $($_.Exception.Message)"
    }
    exit 0
}

# O corpo do gancho, lido uma vez em UTF-8 (serve ao ajudante e ao caminho antigo).
$entrada = (New-Object IO.StreamReader([Console]::OpenStandardInput(), $utf8)).ReadToEnd()
$tmp = [IO.Path]::GetTempFileName()
[IO.File]::WriteAllText($tmp, $entrada, $utf8)

$token = $env:CLAUDE_PLUGIN_OPTION_ATOR_TOKEN
if (-not $token -and -not $PreFerramenta) {
    try {
        if (-not ('Flash.CofreLancador' -as [type])) {
            Add-Type -Namespace Flash -Name CofreLancador -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern bool CredRead(string target, int type, int flags, out System.IntPtr cred);
[System.Runtime.InteropServices.DllImport("advapi32.dll")]
public static extern void CredFree(System.IntPtr cred);
'@
        }
        $p = [IntPtr]::Zero
        if ([Flash.CofreLancador]::CredRead('flash/FLASH_ATOR_TOKEN', 1, 0, [ref]$p)) {
            # CREDENTIALW: Flags, Type (int), TargetName, Comment (ptr), LastWritten (8), BlobSize (int), Blob (ptr)
            $o = 8 + 2 * [IntPtr]::Size + 8
            $tam = [Runtime.InteropServices.Marshal]::ReadInt32($p, $o)
            $blob = [Runtime.InteropServices.Marshal]::ReadIntPtr($p, $o + [IntPtr]::Size)
            if ($tam -gt 0) { $token = [Runtime.InteropServices.Marshal]::PtrToStringUni($blob, [int]($tam / 2)) }
            [Flash.CofreLancador]::CredFree($p)
        }
    } catch { Write-Registro 'chave do ator: o Cofre nao respondeu' }
    if (-not $token) { Write-Registro 'chave do ator ausente (CLAUDE_PLUGIN_OPTION_ATOR_TOKEN e Cofre)' }
}

function Invoke-CaminhoAntigo {
    # Falha aberta dos modos da credencial: nao fazer nada (a sessao segue sem credencial).
    if ($Sessao -or $PreFerramenta) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue; exit 0 }
    try {
        $saida = & curl.exe -s -f -m $Segundos -X POST -H 'Content-Type: application/json' `
            -H "X-Ator-Token: $token" -H "X-Plugin-Versao: $versaoPlugin" -H 'X-Plugin-Cliente: claude-code' `
            --data-binary "@$tmp" $Url
        if ($saida) { [Console]::Out.Write(($saida -join "`n")) }
    } catch { Write-Registro "caminho antigo falhou: $($_.Exception.Message)" }
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    exit 0
}

if (-not $esperado -or -not $versao) { Write-Registro "sem SHA256SUMS/versao para $nome"; Invoke-CaminhoAntigo }
if (-not (Test-Path $bin)) {
    Write-Registro "$nome ${versao} ausente: baixando em segundo plano, caminho antigo desta vez"
    try {
        Start-Process -WindowStyle Hidden -FilePath 'powershell.exe' -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Baixar') | Out-Null
    } catch { Write-Registro "nao consegui iniciar o download: $($_.Exception.Message)" }
    Invoke-CaminhoAntigo
}
if ((Get-Sha $bin) -ne $esperado) {
    Remove-Item $bin -Force -ErrorAction SilentlyContinue
    Write-Registro "SHA256 de $nome ${versao} nao bateu: binario removido"
    Invoke-CaminhoAntigo
}

try {
    # O ajudante le a entrada padrao: o corpo vai por um processo com stdin redirecionado (UTF-8).
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $bin
    $psi.Arguments = ('-m {0} -H "X-Ator-Token: {1}" -H "X-Plugin-Versao: {2}" -H "X-Plugin-Cliente: claude-code" "{3}"' -f $Segundos, $token, $versaoPlugin, $Url)
    if ($Sessao) { $psi.Arguments = 'sessao ' + $psi.Arguments }
    if ($PreFerramenta) { $psi.Arguments = 'pre-ferramenta' }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.CreateNoWindow = $true
    $pr = [Diagnostics.Process]::Start($psi)
    $ent = New-Object IO.StreamWriter($pr.StandardInput.BaseStream, $utf8)
    $ent.Write($entrada)
    $ent.Close()
    $saida = $pr.StandardOutput.ReadToEnd()
    $pr.WaitForExit()
    if ($pr.ExitCode -ne 0) { Write-Registro "$nome saiu com $($pr.ExitCode): caminho antigo"; Invoke-CaminhoAntigo }
    if ($saida) { [Console]::Out.Write($saida) }
} catch {
    Write-Registro "ajudante falhou: $($_.Exception.Message)"
    Invoke-CaminhoAntigo
}
Remove-Item $tmp -Force -ErrorAction SilentlyContinue
exit 0
