<#
.SYNOPSIS
    Instala as chaves da Flash no Cofre do Windows e configura os plugins da Central (script unico).

.DESCRIPTION
    Caminho normal (sem parametros): voce digita o usuario e a senha do app Flash, com a entrada
    mascarada, e o script:
      1. chama POST /minhas-credenciais da API com o seu login: recebe as credenciais de servico e o
         token do seu login no app;
      2. com esse token, pede ao A2A a chave do ator DESTA maquina (rodar de novo aqui troca so a chave
         daqui, e as das suas outras maquinas seguem valendo). Se o A2A ainda nao emitir a chave, ou a API
         for de antes desta troca, a chave vem da propria API, como antes;
      3. grava cada credencial no Cofre do Windows como flash/<NOME> (credencial generica do seu usuario
         do Windows, protegida pelo DPAPI): FLASH_ATOR_TOKEN, MCP_API_KEY e o que mais for seu, como as chaves
         da API no gateway (FLASH_API_KEY, producao; FLASH_API_KEY_QA, QA);
      4. se voce quiser, grava o usuario e a senha do ERP (Protheus), que sao seus e nao passam pela API;
      5. escreve %USERPROFILE%\.flash\flash.env so com as REFERENCIAS ao Cofre (nunca os valores);
      6. configura o plugin flash-central do Claude Code com as duas chaves (o do Antigravity le do Cofre).
    Nenhum segredo aparece na tela, em arquivo de texto ou na linha de comando. Nao cole senha nem chave
    no chat do copiloto.

.PARAMETER Url
    Endereco da API (padrao: o gateway publico).

.PARAMETER UrlA2A
    Endereco do A2A, que emite e revoga a chave do ator com o token do seu login (padrao: o publico).

.PARAMETER Maquina
    Nome desta maquina para a chave (padrao: o nome do computador). Letras, numeros, '.', '_' e '-'.

.PARAMETER Revogar
    Revoga a chave da maquina informada (ex.: um computador perdido ou trocado), com o seu login do app.
    As chaves das outras maquinas seguem valendo. Nada e gravado no Cofre.

.PARAMETER ColarChaves
    Plano B: em vez do login, cola as duas chaves prontas (entregues pela equipe de Dev e Automacao).

.PARAMETER ChaveCentral
    A chave da Central da dupla (card #1509): cifra a resposta da Central no cliente, para que nem quem
    administra o banco a leia. E a MESMA em todas as maquinas da dupla e fica em flash/CHAVE_CENTRAL.
    Na primeira maquina o script gera a chave (32 bytes aleatorios) e a copia para a area de transferencia,
    sem mostrar na tela: guarde no seu cofre de senhas. Nas outras maquinas, escolha colar e cole a mesma.
    No fim mostra so o id publico da chave (8 hex), para conferir que as maquinas usam a mesma.

.PARAMETER Conferir
    So informa se as credenciais existem no Cofre, sem mostrar valor (da chave da Central, so o id publico).

.PARAMETER SemProtheus
    Nao pergunta nem grava o usuario e a senha do ERP.

.PARAMETER SemPlugin
    Nao mexe na configuracao do plugin flash-central do Claude Code.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1 -ChaveCentral

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1 -Revogar NOTEBOOK-ANTIGO
#>
[CmdletBinding(DefaultParameterSetName = 'Login')]
param(
    [Parameter(ParameterSetName = 'Login')]
    [Parameter(ParameterSetName = 'Revogar')]
    [string]$Url = 'https://api.flashengenharia.com.br/rpas-flash/1.0.0',

    [Parameter(ParameterSetName = 'Login')]
    [Parameter(ParameterSetName = 'Revogar')]
    [string]$UrlA2A = 'https://a2a.flashengenharia.com.br',

    [Parameter(ParameterSetName = 'Login')]
    [string]$Maquina = $env:COMPUTERNAME,

    [Parameter(ParameterSetName = 'Revogar', Mandatory = $true)]
    [string]$Revogar,

    [Parameter(ParameterSetName = 'Colar', Mandatory = $true)]
    [switch]$ColarChaves,

    [Parameter(ParameterSetName = 'Central', Mandatory = $true)]
    [switch]$ChaveCentral,

    [Parameter(ParameterSetName = 'Conferir', Mandatory = $true)]
    [switch]$Conferir,

    [Parameter(ParameterSetName = 'Login')]
    [switch]$SemProtheus,

    [Parameter(ParameterSetName = 'Login')]
    [Parameter(ParameterSetName = 'Colar')]
    [switch]$SemPlugin
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Prefixo = 'flash/'

# ---------------------------------------------------------------------------
# Cofre do Windows (advapi32): o segredo vai direto da memoria para o cofre.
# ---------------------------------------------------------------------------
if (-not ('FlashCofreChaves' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class FlashCofreChaves {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDENTIAL {
        public int Flags;
        public int Type;
        public string TargetName;
        public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist;
        public int AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredWrite(ref CREDENTIAL cred, int flags);

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredRead(string target, int type, int flags, out IntPtr cred);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern void CredFree(IntPtr buffer);

    public static string Ler(string alvo) {
        IntPtr p;
        if (!CredRead(alvo, 1, 0, out p)) return null;
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            if (c.CredentialBlob == IntPtr.Zero || c.CredentialBlobSize == 0) return null;
            return Marshal.PtrToStringUni(c.CredentialBlob, c.CredentialBlobSize / 2);
        } finally {
            CredFree(p);
        }
    }

    public static bool Existe(string alvo) {
        IntPtr p;
        if (!CredRead(alvo, 1, 0, out p)) return false;
        CredFree(p);
        return true;
    }

    // Grava (ou substitui) uma credencial generica do usuario atual, persistente entre logons.
    public static void Gravar(string alvo, string usuario, string segredo) {
        byte[] bytes = Encoding.Unicode.GetBytes(segredo);
        if (bytes.Length > 2560) throw new ArgumentException("Segredo grande demais para o cofre: " + alvo);
        IntPtr blob = Marshal.AllocHGlobal(Math.Max(bytes.Length, 1));
        try {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            CREDENTIAL c = new CREDENTIAL();
            c.Type = 1;            // CRED_TYPE_GENERIC
            c.Persist = 2;         // CRED_PERSIST_LOCAL_MACHINE (deste usuario, nesta maquina)
            c.TargetName = alvo;
            c.UserName = usuario;
            c.Comment = "Flash (instalar_chaves.ps1)";
            c.CredentialBlobSize = bytes.Length;
            c.CredentialBlob = blob;
            if (!CredWrite(ref c, 0)) {
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "CredWrite falhou para " + alvo);
            }
        } finally {
            for (int i = 0; i < bytes.Length; i++) { Marshal.WriteByte(blob, i, 0); bytes[i] = 0; }
            Marshal.FreeHGlobal(blob);
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
# Utilitarios
# ---------------------------------------------------------------------------
function Read-Segredo([string]$Rotulo) {
    $s = Read-Host -Prompt $Rotulo -AsSecureString
    $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
}

function Read-Texto([string]$Rotulo) {
    do { $v = (Read-Host -Prompt $Rotulo).Trim() } while ([string]::IsNullOrEmpty($v))
    return $v
}

function Save-NoCofre([string]$Nome, [string]$Valor) {
    if ([string]::IsNullOrWhiteSpace($Valor)) { return $false }
    [FlashCofreChaves]::Gravar($Prefixo + $Nome, $Nome, $Valor.Trim())
    return $true
}

# O mesmo formato que a API aceita: maiusculo, 1 a 63 de letras, numeros, '.', '_' e '-'.
function Get-NomeMaquina([string]$Nome) {
    $n = ([string]$Nome).Trim()
    if ($n -ieq 'legado') { return 'legado' }
    $n = $n.ToUpperInvariant()
    if ($n -cmatch '^[A-Z0-9][A-Z0-9._-]{0,62}$') { return $n }
    return $null
}

# O id publico da chave da Central: os 8 primeiros hex do sha256 dos 32 bytes (o mesmo do ajudante).
function Get-KidDaChave([byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $h = $sha.ComputeHash($Bytes) } finally { $sha.Dispose() }
    return (($h[0..3] | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-BytesDaChave([string]$Texto) {
    try { $b = [Convert]::FromBase64String($Texto.Trim()) } catch { return $null }
    if ($b.Length -ne 32) { return $null }
    return ,$b
}

# POST JSON na API. Em erro, escreve a mensagem para a pessoa (nunca o corpo inteiro) e sai.
function Invoke-Api([string]$Rota, [hashtable]$Corpo) {
    $json = $Corpo | ConvertTo-Json -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $json = $null
    try {
        return Invoke-RestMethod -Method Post -Uri ($Url.TrimEnd('/') + $Rota) `
            -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 60
    } catch {
        $codigo = $null; $detalhe = $null
        $httpResp = $null
        if ($_.Exception.PSObject.Properties['Response']) { $httpResp = $_.Exception.Response }
        if ($httpResp) {
            $codigo = [int]$httpResp.StatusCode
            try {
                $leitor = New-Object IO.StreamReader($httpResp.GetResponseStream())
                $detalhe = [string](($leitor.ReadToEnd() | ConvertFrom-Json).detail)
            } catch { }
        }
        $msg = switch ($codigo) {
            401 { 'Usuario ou senha do app incorretos.' }
            403 { if ($detalhe) { $detalhe } else { 'Sem acesso.' } }
            422 { if ($detalhe) { $detalhe } else { 'Pedido incompleto.' } }
            429 { 'Muitas tentativas. Espere uns minutos e rode de novo.' }
            503 { 'O servico de credenciais esta indisponivel no servidor. Avise a equipe de Dev e Automacao.' }
            default { if ($codigo) { "A API respondeu $codigo." } else { 'Nao consegui falar com a API (rede ou VPN?).' } }
        }
        Write-Host "Falhou: $msg" -ForegroundColor Red
        exit 1
    } finally {
        for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = 0 }
    }
}

# POST JSON no A2A com o token do login do app. Nunca sai do script: devolve Ok, ou o motivo e se da para
# voltar ao caminho antigo (Recuar: A2A ainda sem a rota, sem conferir o login ou fora do ar).
function Invoke-A2A([string]$Rota, [string]$Token, [hashtable]$Corpo) {
    $json = $Corpo | ConvertTo-Json -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $json = $null
    try {
        $r = Invoke-RestMethod -Method Post -Uri ($UrlA2A.TrimEnd('/') + $Rota) `
            -Headers @{ Authorization = "Bearer $Token" } `
            -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 60
        return @{ Ok = $true; Resp = $r }
    } catch {
        $codigo = $null; $cod = $null; $detalhe = $null
        $httpResp = $null
        if ($_.Exception.PSObject.Properties['Response']) { $httpResp = $_.Exception.Response }
        if ($httpResp) {
            $codigo = [int]$httpResp.StatusCode
            try {
                $leitor = New-Object IO.StreamReader($httpResp.GetResponseStream())
                $j = $leitor.ReadToEnd() | ConvertFrom-Json
                $cod = [string]$j.codigo
                $detalhe = [string]$j.detail
            } catch { }
        }
        # 404 sem o codigo do A2A = rota ainda nao publicada; 401 = o A2A nao reconheceu o login (segredo
        # ainda nao configurado); 409 = casa dos atores ainda na Central; 5xx ou sem resposta = fora do ar.
        $recuar = ($null -eq $codigo) -or ($codigo -ge 500) -or ($codigo -eq 401) -or ($codigo -eq 409) -or `
            ($codigo -eq 404 -and $cod -ne 'SEM_ATOR')
        return @{ Ok = $false; Recuar = $recuar; Codigo = $codigo; Detalhe = $detalhe }
    } finally {
        for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = 0 }
    }
}

function Stop-ComErroDoA2A($Falha) {
    $msg = switch ($Falha.Codigo) {
        429 { 'Muitas tentativas. Espere uns minutos e rode de novo.' }
        default { if ($Falha.Detalhe) { $Falha.Detalhe } else { "O A2A respondeu $($Falha.Codigo)." } }
    }
    Write-Host "Falhou: $msg" -ForegroundColor Red
    exit 1
}

function Show-Maquinas($Lista) {
    $itens = @($Lista)
    if ($itens.Count -eq 0) { return }
    Write-Host 'Suas maquinas com chave ativa:'
    foreach ($m in $itens) {
        if ($null -eq $m) { continue }
        $uso = if ($m.ultimo_uso_em) { "ultimo uso $($m.ultimo_uso_em)" } else { 'sem uso registrado' }
        Write-Host ("  - {0} ({1})" -f $m.maquina, $uso)
    }
}

# ---------------------------------------------------------------------------
# Plugin flash-central do Claude Code: as chaves ficam em ~/.claude/.credentials.json (pluginSecrets),
# o mesmo lugar onde o formulario do plugin as grava no Windows. Mescla sem tocar no resto do arquivo.
# ---------------------------------------------------------------------------
function Set-PluginClaude([string]$AtorToken, [string]$McpKey) {
    $dirClaude = Join-Path $env:USERPROFILE '.claude'
    if (-not (Test-Path $dirClaude)) {
        Write-Host '  - Claude Code nao encontrado neste usuario: plugin nao configurado.' -ForegroundColor Yellow
        return
    }
    $arq = Join-Path $dirClaude '.credentials.json'
    $temPlugin = Test-Path (Join-Path $dirClaude 'plugins\cache\flash\flash-central')
    Add-Type -AssemblyName System.Web.Extensions
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $js.MaxJsonLength = [int]::MaxValue
    $dados = $null
    if (Test-Path $arq) {
        $texto = [IO.File]::ReadAllText($arq, [Text.Encoding]::UTF8)
        if ($texto.Trim()) { $dados = $js.DeserializeObject($texto) }
        $texto = $null
    }
    if ($null -eq $dados) { $dados = New-Object 'System.Collections.Generic.Dictionary[string,object]' }
    if (-not $dados.ContainsKey('pluginSecrets') -or $null -eq $dados['pluginSecrets']) {
        $dados['pluginSecrets'] = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    }
    $segredos = $dados['pluginSecrets']
    $chavePlugin = @($segredos.Keys | Where-Object { $_ -like 'flash-central@*' } | Select-Object -First 1)
    $nomePlugin = if ($chavePlugin.Count -gt 0 -and $chavePlugin[0]) { $chavePlugin[0] } else { 'flash-central@flash' }
    if (-not $segredos.ContainsKey($nomePlugin) -or $null -eq $segredos[$nomePlugin]) {
        $segredos[$nomePlugin] = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    }
    if ($AtorToken) { $segredos[$nomePlugin]['ator_token'] = $AtorToken }
    if ($McpKey) { $segredos[$nomePlugin]['mcp_api_key'] = $McpKey }
    $saida = $js.Serialize($dados)
    $dados = $null
    $tmp = "$arq.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $saida, (New-Object Text.UTF8Encoding($false)))
    $saida = $null
    if (Test-Path $arq) { [IO.File]::Replace($tmp, $arq, [NullString]::Value) } else { Move-Item -LiteralPath $tmp -Destination $arq }
    if ($temPlugin) {
        Write-Host "  - plugin flash-central configurado ($nomePlugin). Abra uma sessao nova do Claude Code para valer." -ForegroundColor Green
    } else {
        Write-Host '  - chaves do plugin flash-central gravadas; instale o plugin (marketplace FlashEngenhariaOrg/central-copilotos) e abra uma sessao nova.' -ForegroundColor Yellow
    }
}

# Arquivo de referencias: diz ONDE esta cada segredo, nunca o valor.
function Save-Referencias([string[]]$Nomes) {
    $dirFlash = Join-Path $env:USERPROFILE '.flash'
    if (-not (Test-Path $dirFlash)) { New-Item -ItemType Directory -Path $dirFlash | Out-Null }
    $arqEnv = Join-Path $dirFlash 'flash.env'
    $antigas = @()
    if (Test-Path $arqEnv) {
        $antigas = @(Get-Content -LiteralPath $arqEnv | Where-Object { $_ -match '^[A-Z0-9_]+=cofre:' })
    }
    $todas = New-Object 'System.Collections.Generic.SortedDictionary[string,string]'
    foreach ($l in $antigas) { $n = $l.Split('=')[0]; $todas[$n] = $l }
    foreach ($n in $Nomes) { $todas[$n] = "$n=cofre:$Prefixo$n" }
    $linhas = @(
        '# Credenciais da Flash: so REFERENCIAS ao Cofre do Windows. Os valores ficam no cofre.',
        "# Gerado por instalar_chaves.ps1 em $(Get-Date -Format 'yyyy-MM-dd HH:mm')."
    ) + @($todas.Values)
    [IO.File]::WriteAllLines($arqEnv, $linhas, (New-Object Text.UTF8Encoding($false)))
    try {
        # So a parte de acesso (o Get-Acl traz a auditoria, e regravar a auditoria pede privilegio de administrador).
        $pasta = Get-Item -LiteralPath $dirFlash
        $acl = $pasta.GetAccessControl('Access')
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($r in @($acl.Access)) { [void]$acl.RemoveAccessRule($r) }
        $eu = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($eu, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        $pasta.SetAccessControl($acl)
    } catch { Write-Host '  - nao consegui restringir a permissao da pasta .flash (ela nao tem segredo).' -ForegroundColor Yellow }
    return $arqEnv
}

# ---------------------------------------------------------------------------
# -Conferir
# ---------------------------------------------------------------------------
if ($PSCmdlet.ParameterSetName -eq 'Conferir') {
    foreach ($n in @('FLASH_ATOR_TOKEN', 'MCP_API_KEY')) {
        $ok = [FlashCofreChaves]::Existe($Prefixo + $n)
        Write-Host ("  {0}: {1}" -f $n, $(if ($ok) { 'gravada' } else { 'AUSENTE' }))
    }
    # Chaves da API no gateway: chegam pelo login do app (rode o script sem parametros para busca-las).
    foreach ($n in @('FLASH_API_KEY', 'FLASH_API_KEY_QA')) {
        $ok = [FlashCofreChaves]::Existe($Prefixo + $n)
        Write-Host ("  {0}: {1}" -f $n, $(if ($ok) { 'gravada' } else { 'ausente' }))
    }
    $central = [FlashCofreChaves]::Ler($Prefixo + 'CHAVE_CENTRAL')
    if ($null -eq $central) {
        Write-Host '  CHAVE_CENTRAL: ausente (opcional; sem ela a resposta da Central nao e cifrada)'
    } else {
        $b = Get-BytesDaChave $central
        $central = $null
        if ($null -eq $b) { Write-Host '  CHAVE_CENTRAL: INVALIDA (grave de novo com -ChaveCentral)' -ForegroundColor Yellow }
        else { Write-Host ("  CHAVE_CENTRAL: gravada (id {0})" -f (Get-KidDaChave $b)) }
    }
    return
}

# ---------------------------------------------------------------------------
# -ChaveCentral
# ---------------------------------------------------------------------------
if ($PSCmdlet.ParameterSetName -eq 'Central') {
    Write-Host ''
    Write-Host 'Flash - chave da Central da dupla (a mesma em todas as maquinas)' -ForegroundColor Cyan
    Write-Host '  [G] gerar uma chave nova (primeira maquina da dupla)'
    Write-Host '  [C] colar a chave que a dupla ja tem (outra maquina)'
    $op = (Read-Host -Prompt 'G ou C').Trim().ToUpperInvariant()
    if ($op -eq 'G') {
        if ([FlashCofreChaves]::Existe($Prefixo + 'CHAVE_CENTRAL')) {
            $conf = Read-Host -Prompt 'Ja existe uma chave nesta maquina. Trocar por uma nova? As respostas cifradas com a antiga deixam de abrir (s/N)'
            if ($conf.Trim().ToLowerInvariant() -ne 's') { Write-Host 'Nada mudou.'; return }
        }
        $b = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($b) } finally { $rng.Dispose() }
        $valor = [Convert]::ToBase64String($b)
        [FlashCofreChaves]::Gravar($Prefixo + 'CHAVE_CENTRAL', 'CHAVE_CENTRAL', $valor)
        Set-Clipboard -Value $valor
        $valor = $null
        Write-Host ''
        Write-Host 'Chave gerada e gravada no Cofre. Ela foi copiada para a area de transferencia (nao aparece na tela).' -ForegroundColor Green
        Write-Host 'Agora cole no seu cofre de senhas: e de la que ela vai para as outras maquinas da dupla.'
        Write-Host 'No Mac ou no Linux, cole no campo "Chave da Central" do plugin (/plugin configure flash-central@flash).'
        [void](Read-Host -Prompt 'Tecle Enter depois de guardar (a area de transferencia sera limpa)')
        Set-Clipboard -Value ' '
    } elseif ($op -eq 'C') {
        $valor = Read-Segredo 'Chave da Central'
        try {
            $b = Get-BytesDaChave $valor
            if ($null -eq $b) {
                Write-Host 'Chave invalida: precisa ser a mesma das outras maquinas (base64 de 32 bytes). Nada gravado.' -ForegroundColor Yellow
                return
            }
            [FlashCofreChaves]::Gravar($Prefixo + 'CHAVE_CENTRAL', 'CHAVE_CENTRAL', $valor.Trim())
        } finally {
            $valor = $null
        }
    } else {
        Write-Host 'Nada mudou.'
        return
    }
    Write-Host ("Pronto: chave da Central gravada (id {0}). As outras maquinas da dupla devem mostrar o mesmo id em -Conferir." -f (Get-KidDaChave $b)) -ForegroundColor Cyan
    return
}

# ---------------------------------------------------------------------------
# -ColarChaves (plano B)
# ---------------------------------------------------------------------------
if ($PSCmdlet.ParameterSetName -eq 'Colar') {
    Write-Host ''
    Write-Host 'Flash - colar as chaves prontas no Cofre do Windows (plano B)' -ForegroundColor Cyan
    Write-Host 'Nada do que voce colar aparece na tela.' -ForegroundColor DarkGray
    Write-Host ''
    $ator = Read-Segredo 'Chave do ator da sua dupla'
    $mcp = Read-Segredo 'Chave dos copilotos'
    $gravados = New-Object System.Collections.Generic.List[string]
    if (Save-NoCofre 'FLASH_ATOR_TOKEN' $ator) { $gravados.Add('FLASH_ATOR_TOKEN') } else { Write-Host '  - FLASH_ATOR_TOKEN: vazia, nada gravado.' -ForegroundColor Yellow }
    if (Save-NoCofre 'MCP_API_KEY' $mcp) { $gravados.Add('MCP_API_KEY') } else { Write-Host '  - MCP_API_KEY: vazia, nada gravado.' -ForegroundColor Yellow }
    foreach ($n in $gravados) { Write-Host "  - $Prefixo${n}: gravada." -ForegroundColor Green }
    if ($gravados.Count -gt 0) { [void](Save-Referencias $gravados.ToArray()) }
    if (-not $SemPlugin -and $gravados.Count -gt 0) {
        try { Set-PluginClaude ([string]$ator).Trim() ([string]$mcp).Trim() }
        catch { Write-Host "  - nao consegui configurar o plugin flash-central: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    $ator = $null; $mcp = $null
    [GC]::Collect()
    Write-Host ''
    Write-Host 'Pronto. Abra uma sessao nova do Claude Code ou reinicie o Antigravity.' -ForegroundColor Cyan
    return
}

# ---------------------------------------------------------------------------
# -Revogar <maquina>
# ---------------------------------------------------------------------------
if ($PSCmdlet.ParameterSetName -eq 'Revogar') {
    $alvo = Get-NomeMaquina $Revogar
    if (-not $alvo) { Write-Host 'Nome de maquina invalido (letras, numeros, ".", "_" e "-").' -ForegroundColor Red; exit 1 }
    Write-Host ''
    Write-Host "Flash - revogar a chave da maquina $alvo" -ForegroundColor Cyan
    $usuarioApp = Read-Texto 'Usuario do app Flash'
    $senhaApp = Read-Segredo 'Senha do app Flash'
    $resp = $null
    try {
        # O token do login vem da API sem tocar na chave do ator (chave_ator = false). Uma API de antes desta
        # troca ignora o campo e troca a chave da maquina alvo: a revogacao logo abaixo tira essa tambem.
        $login = Invoke-Api '/minhas-credenciais' @{ username = $usuarioApp; password = $senhaApp; maquina = $alvo; chave_ator = $false }
        $token = if ($login.PSObject.Properties['access_token']) { [string]$login.access_token } else { $null }
        $login = $null
        if ($token) {
            $a = Invoke-A2A '/minhas-credenciais/revogar' $token @{ maquina = $alvo }
            $token = $null
            if ($a.Ok) {
                $resp = $a.Resp
                $aviso = if ([int]$resp.revogadas -gt 0) { 'A chave desta maquina foi revogada. As das outras maquinas seguem valendo.' } else { 'Esta maquina nao tinha chave ativa: nada mudou.' }
                $resp | Add-Member -NotePropertyName aviso -NotePropertyValue $aviso -Force
            } elseif (-not $a.Recuar) {
                Stop-ComErroDoA2A $a
            }
        }
        if ($null -eq $resp) {
            $resp = Invoke-Api '/minhas-credenciais/revogar' @{ username = $usuarioApp; password = $senhaApp; maquina = $alvo }
        }
    } finally { $senhaApp = $null; $token = $null }
    Write-Host ''
    Write-Host ([string]$resp.aviso) -ForegroundColor $(if ([int]$resp.revogadas -gt 0) { 'Green' } else { 'Yellow' })
    Show-Maquinas $resp.maquinas
    return
}

# ---------------------------------------------------------------------------
# Caminho normal: login do app
# ---------------------------------------------------------------------------
$nomeMaquina = Get-NomeMaquina $Maquina
if (-not $nomeMaquina) {
    Write-Host 'O nome deste computador nao serve como nome de maquina. Rode de novo com -Maquina <NOME> (letras, numeros, ".", "_" e "-").' -ForegroundColor Red
    exit 1
}

Write-Host ''
Write-Host 'Flash - instalar as suas chaves no Cofre do Windows' -ForegroundColor Cyan
Write-Host "Maquina: $nomeMaquina (a chave do ator e desta maquina; as das suas outras maquinas seguem valendo)." -ForegroundColor DarkGray
Write-Host 'Nada do que voce digitar aparece na tela. Nao cole senha no chat do copiloto.' -ForegroundColor DarkGray
Write-Host ''

$usuarioApp = Read-Texto 'Usuario do app Flash'
$senhaApp = Read-Segredo 'Senha do app Flash'

$usuarioErp = $null; $senhaErp = $null
if (-not $SemProtheus) {
    $querErp = Read-Host -Prompt 'Gravar tambem o usuario e a senha do ERP (Protheus) no Cofre? (s/N)'
    if ($querErp.Trim() -match '^(s|sim)$') {
        $mesmo = Read-Host -Prompt 'Sao os mesmos do app? (S/n)'
        if ($mesmo.Trim() -match '^(n|nao)$') {
            $usuarioErp = Read-Texto 'Usuario do ERP'
            $senhaErp = Read-Segredo 'Senha do ERP'
        } else {
            $usuarioErp = $usuarioApp
            $senhaErp = $senhaApp
        }
    }
}

Write-Host ''
Write-Host 'Pedindo as suas chaves a API...' -ForegroundColor DarkGray
$valores = [ordered]@{}
$maquinas = $null
try {
    # Sem a chave do ator (chave_ator = false): a API devolve as credenciais de servico e o token do login,
    # e a chave desta maquina vem do A2A. Uma API de antes desta troca ignora o campo e ja traz a chave
    # desta maquina, como sempre.
    $resp = Invoke-Api '/minhas-credenciais' @{ username = $usuarioApp; password = $senhaApp; maquina = $nomeMaquina; chave_ator = $false }
    $token = if ($resp.PSObject.Properties['access_token']) { [string]$resp.access_token } else { $null }
    $resp.PSObject.Properties.Remove('access_token')
    if ($token) {
        Write-Host 'Pedindo a chave desta maquina ao A2A...' -ForegroundColor DarkGray
        $a = Invoke-A2A '/minhas-credenciais' $token @{ maquina = $nomeMaquina }
        $token = $null
        if ($a.Ok) {
            $valores['FLASH_ATOR_TOKEN'] = [string]$a.Resp.FLASH_ATOR_TOKEN
            $maquinas = $a.Resp.maquinas
            $a = $null
        } elseif ($a.Recuar) {
            Write-Host '  - o A2A ainda nao emite a chave por aqui: pedindo pela API, como antes.' -ForegroundColor DarkGray
            $resp = Invoke-Api '/minhas-credenciais' @{ username = $usuarioApp; password = $senhaApp; maquina = $nomeMaquina }
        } else {
            Stop-ComErroDoA2A $a
        }
    }
} finally { $senhaApp = $null; $token = $null }

foreach ($p in $resp.credenciais.PSObject.Properties) { $valores[$p.Name] = [string]$p.Value }
if ($null -eq $maquinas -and $resp.PSObject.Properties['maquinas']) { $maquinas = $resp.maquinas }
$gravados = New-Object System.Collections.Generic.List[string]
foreach ($n in @($valores.Keys)) {
    if (Save-NoCofre $n $valores[$n]) { $gravados.Add($n) }
}
if ($usuarioErp -and $senhaErp) {
    if (Save-NoCofre 'PROTHEUS_USER' $usuarioErp) { $gravados.Add('PROTHEUS_USER') }
    if (Save-NoCofre 'PROTHEUS_PASS' $senhaErp) { $gravados.Add('PROTHEUS_PASS') }
}
$senhaErp = $null
$arqEnv = Save-Referencias $gravados.ToArray()

Write-Host ''
Write-Host "Pronto, $($resp.ator_nome)! Gravado no Cofre do Windows:" -ForegroundColor Green
foreach ($n in $gravados) { Write-Host "  - $Prefixo$n" }
foreach ($a in @($resp.avisos)) { if ($a) { Write-Host "  ! $a" -ForegroundColor Yellow } }
if ($null -ne $maquinas) { Show-Maquinas $maquinas }

if (-not $SemPlugin) {
    try { Set-PluginClaude ([string]$valores['FLASH_ATOR_TOKEN']) ([string]$valores['MCP_API_KEY']) }
    catch { Write-Host "  - nao consegui configurar o plugin flash-central: $($_.Exception.Message)" -ForegroundColor Yellow }
}
$valores = $null; $resp = $null
[GC]::Collect()

Write-Host ''
Write-Host "Referencias em $arqEnv (sem valores)." -ForegroundColor DarkGray
Write-Host 'Para trocar so a chave desta maquina, rode de novo. Para tirar uma maquina: -Revogar <NOME>.' -ForegroundColor DarkGray
