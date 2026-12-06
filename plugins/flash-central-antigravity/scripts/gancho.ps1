<#
.SYNOPSIS
    Gancho comum dos plugins flash-central (núcleo). ARQUIVO GERADO por scripts/build.py a partir de core/gancho.ps1: não edite a cópia.

.DESCRIPTION
    Lê o evento do cliente, traduz para o contrato (eventos.json), normaliza o payload, lê as chaves do
    Cofre do Windows (flash/FLASH_ATOR_TOKEN e flash/MCP_API_KEY) e faz os POSTs ao A2A (e à Central, para o
    aviso de chat). Cada POST ao A2A leva X-Plugin-Versao e X-Plugin-Cliente.
    Um cliente novo (ex.: OpenCode) só precisa de: entrada em clientes (eventos.json), um hooks do cliente
    chamando este script com -Cliente e -Evento, e (se o formato de saída for novo) uma função Formatar-Saida.
#>
param(
    [Parameter(Mandatory = $true)][string]$Cliente,
    [Parameter(Mandatory = $true)][string]$Evento
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-SafeJsonOutput {
    param([hashtable]$Payload)
    if ($null -eq $Payload -or $Payload.Count -eq 0) { [Console]::Out.WriteLine("{}"); return }
    $json = $Payload | ConvertTo-Json -Depth 10 -Compress
    if ([string]::IsNullOrWhiteSpace($json)) { [Console]::Out.WriteLine("{}") } else { [Console]::Out.WriteLine($json) }
}

$credHelperCode = @"
using System;
using System.Runtime.InteropServices;

public static class WinCredReader {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDENTIAL {
        public UInt32 Flags;
        public UInt32 Type;
        public IntPtr TargetName;
        public IntPtr Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public UInt32 CredentialBlobSize;
        public IntPtr CredentialBlob;
        public UInt32 Persist;
        public UInt32 AttributeCount;
        public IntPtr Attributes;
        public IntPtr TargetAlias;
        public IntPtr UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredRead(string target, int type, int reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool CredFree(IntPtr buffer);

    public static string ReadSecret(string target) {
        IntPtr credPtr = IntPtr.Zero;
        try {
            if (!CredRead(target, 1, 0, out credPtr) || credPtr == IntPtr.Zero) {
                return null;
            }
            CREDENTIAL cred = (CREDENTIAL)Marshal.PtrToStructure(credPtr, typeof(CREDENTIAL));
            if (cred.CredentialBlob == IntPtr.Zero || cred.CredentialBlobSize == 0) {
                return null;
            }
            return Marshal.PtrToStringUni(cred.CredentialBlob, (int)(cred.CredentialBlobSize / 2));
        } catch {
            return null;
        } finally {
            if (credPtr != IntPtr.Zero) {
                CredFree(credPtr);
            }
        }
    }
}
"@

function Get-WindowsSecret {
    param([string]$Target)
    try {
        if (-not ("WinCredReader" -as [type])) {
            Add-Type -TypeDefinition $credHelperCode -Language CSharp -ErrorAction Stop | Out-Null
        }
        return [WinCredReader]::ReadSecret($Target)
    } catch {
        return $null
    }
}

function Invoke-HookPost {
    param(
        [string]$Url,
        [hashtable]$Headers,
        [string]$BodyJson,
        [int]$TimeoutSec
    )
    try {
        $resp = Invoke-RestMethod -Uri $Url -Method Post -Headers $Headers -Body ([System.Text.Encoding]::UTF8.GetBytes($BodyJson)) -ContentType "application/json; charset=utf-8" -TimeoutSec $TimeoutSec -ErrorAction Stop
        return $resp
    } catch {
        return $null
    }
}

function Extract-HookText {
    param($Response)
    if ($null -eq $Response) { return $null }
    if ($Response -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Response)) { return $null }
        try {
            $parsed = $Response | ConvertFrom-Json -ErrorAction Stop
            $Response = $parsed
        } catch {
            return $Response.Trim()
        }
    }

    $parts = New-Object System.Collections.Generic.List[string]
    if ($Response.PSObject.Properties["hookSpecificOutput"] -and $null -ne $Response.hookSpecificOutput) {
        $hso = $Response.hookSpecificOutput
        if ($hso.PSObject.Properties["additionalContext"] -and -not [string]::IsNullOrWhiteSpace($hso.additionalContext)) {
            $parts.Add([string]$hso.additionalContext)
        }
    }
    foreach ($field in @("additionalContext", "systemMessage", "message", "context")) {
        if ($Response.PSObject.Properties[$field] -and -not [string]::IsNullOrWhiteSpace($Response.$field)) {
            $val = [string]$Response.$field
            if (-not $parts.Contains($val)) {
                $parts.Add($val)
            }
        }
    }
    if ($parts.Count -eq 0) { return $null }
    return ($parts -join "`n`n")
}


# Ponto de extensão da saída: como cada cliente recebe o texto e a decisão do A2A.
function Formatar-Saida {
    param([string]$Cliente, [System.Collections.Generic.List[hashtable]]$Passos, [System.Collections.Generic.List[string]]$Textos, $Continuar)
    switch ($Cliente) {
        "antigravity" {
            if ($null -ne $Continuar) { Write-SafeJsonOutput $Continuar; return }
            foreach ($t in $Textos) { $Passos.Add(@{ systemMessage = @{ systemMessage = $t } }) }
            if ($Passos.Count -gt 0) { Write-SafeJsonOutput @{ injectSteps = $Passos.ToArray() } } else { Write-SafeJsonOutput @{} }
        }
        default { Write-SafeJsonOutput @{} }
    }
}

try {
    $rawInput = [Console]::In.ReadToEnd()
    $inputObj = $null
    if (-not [string]::IsNullOrWhiteSpace($rawInput)) {
        try { $inputObj = $rawInput | ConvertFrom-Json -ErrorAction Stop } catch { $inputObj = $null }
    }

    $contrato = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot "eventos.json") | ConvertFrom-Json
    $versao = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "VERSION")).Trim()
    $cli = $contrato.clientes.$Cliente
    if ($null -eq $cli) { Write-SafeJsonOutput @{}; exit 0 }

    $atorToken = Get-WindowsSecret -Target "flash/FLASH_ATOR_TOKEN"
    $mcpApiKey = Get-WindowsSecret -Target "flash/MCP_API_KEY"
    if ([string]::IsNullOrWhiteSpace($atorToken)) { Write-SafeJsonOutput @{}; exit 0 }

    # Evento lógico do contrato que corresponde ao evento do cliente.
    $logico = $null
    foreach ($p in $cli.mapa.PSObject.Properties) { if ($p.Value -eq $Evento) { $logico = $p.Name; break } }
    if ($null -eq $logico) { Write-SafeJsonOutput @{}; exit 0 }
    $def = $contrato.eventos.$logico

    # Payload normalizado: nomes do contrato (hook_event_name, session_id, prompt, transcript_path).
    $payload = @{}
    if ($null -ne $inputObj) { foreach ($prop in $inputObj.PSObject.Properties) { $payload[$prop.Name] = $prop.Value } }
    $payload["hook_event_name"] = $def.nome
    $payload["plugin_cliente_evento"] = $Evento
    foreach ($c in $cli.campos.PSObject.Properties) {
        if ($payload.ContainsKey($c.Name) -and -not $payload.ContainsKey($c.Value)) { $payload[$c.Value] = $payload[$c.Name] }
    }
    $bodyJson = $payload | ConvertTo-Json -Depth 10 -Compress

    $passos = New-Object System.Collections.Generic.List[hashtable]
    $textos = New-Object System.Collections.Generic.List[string]
    $continuar = $null

    foreach ($envio in $def.envios) {
        if ($envio.PSObject.Properties["so_clientes"] -and ($envio.so_clientes -notcontains $Cliente)) { continue }
        $url = $contrato.destinos.($envio.destino)
        if ($envio.destino -eq "vinculo") { continue }   # exige o id da sessão do app, que este núcleo não recebe
        if ($envio.destino -eq "central") {
            if ([string]::IsNullOrWhiteSpace($mcpApiKey)) { continue }
            $hdr = @{ "X-Ator-Token" = $atorToken; "ApiKey" = $mcpApiKey }
        } else {
            $hdr = @{ "X-Ator-Token" = $atorToken }
            foreach ($h in $contrato.cabecalhos_a2a.PSObject.Properties) {
                $hdr[$h.Name] = ([string]$h.Value).Replace("{{versao}}", $versao).Replace("{{cliente}}", $Cliente)
            }
        }
        $resp = Invoke-HookPost -Url $url -Headers $hdr -BodyJson $bodyJson -TimeoutSec ([int]$envio.m)
        if ($logico -eq "parada") {
            if ($null -ne $resp -and $resp.PSObject.Properties["decision"] -and $resp.decision -eq "continue") {
                $continuar = @{ decision = "continue" }
                if ($resp.PSObject.Properties["reason"] -and -not [string]::IsNullOrWhiteSpace($resp.reason)) { $continuar["reason"] = [string]$resp.reason }
            }
            continue
        }
        if ($null -ne $resp -and $resp.PSObject.Properties["injectSteps"] -and $null -ne $resp.injectSteps) {
            foreach ($s in $resp.injectSteps) { $passos.Add($s) }
        } else {
            $txt = Extract-HookText -Response $resp
            if (-not [string]::IsNullOrWhiteSpace($txt)) { $textos.Add($txt) }
        }
    }

    Formatar-Saida -Cliente $Cliente -Passos $passos -Textos $textos -Continuar $continuar
    exit 0
} catch {
    Write-SafeJsonOutput @{}
    exit 0
}
