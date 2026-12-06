param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("SessionStart", "PreInvocation", "Stop")]
    [string]$Evento
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-SafeJsonOutput {
    param([hashtable]$Payload)
    if ($null -eq $Payload -or $Payload.Count -eq 0) {
        [Console]::Out.WriteLine("{}")
        return
    }
    $json = $Payload | ConvertTo-Json -Depth 10 -Compress
    if ([string]::IsNullOrWhiteSpace($json)) {
        [Console]::Out.WriteLine("{}")
    } else {
        [Console]::Out.WriteLine($json)
    }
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

try {
    $rawInput = [Console]::In.ReadToEnd()
    $inputObj = $null
    if (-not [string]::IsNullOrWhiteSpace($rawInput)) {
        try {
            $inputObj = $rawInput | ConvertFrom-Json -ErrorAction Stop
        } catch {
            $inputObj = $null
        }
    }

    $atorToken = Get-WindowsSecret -Target "flash/FLASH_ATOR_TOKEN"
    $mcpApiKey = Get-WindowsSecret -Target "flash/MCP_API_KEY"

    if ([string]::IsNullOrWhiteSpace($atorToken)) {
        Write-SafeJsonOutput @{}
        exit 0
    }

    $mappedEvent = switch ($Evento) {
        "SessionStart"  { "SessionStart" }
        "PreInvocation" { "UserPromptSubmit" }
        "Stop"          { "Stop" }
    }

    $payload = @{}
    if ($null -ne $inputObj) {
        foreach ($prop in $inputObj.PSObject.Properties) {
            $payload[$prop.Name] = $prop.Value
        }
    }
    $payload["hook_event_name"] = $mappedEvent
    $payload["antigravity_event"] = $Evento
    if ($payload.ContainsKey("conversationId") -and -not $payload.ContainsKey("session_id")) {
        $payload["session_id"] = $payload["conversationId"]
    }
    if ($payload.ContainsKey("lastUserInput") -and -not $payload.ContainsKey("prompt")) {
        $payload["prompt"] = $payload["lastUserInput"]
    }
    if ($payload.ContainsKey("transcriptPath") -and -not $payload.ContainsKey("transcript_path")) {
        $payload["transcript_path"] = $payload["transcriptPath"]
    }

    $bodyJson = $payload | ConvertTo-Json -Depth 10 -Compress

    $centralUrl = "https://api.flashengenharia.com.br/flash-central-mcp/1.0.0/mcp/hook"
    $a2aUrl = "https://a2a.flashengenharia.com.br/hook"

    $a2aHeaders = @{ "X-Ator-Token" = $atorToken }
    $centralHeaders = @{
        "X-Ator-Token" = $atorToken
        "ApiKey"       = $mcpApiKey
    }

    if ($Evento -eq "Stop") {
        $a2aResp = Invoke-HookPost -Url $a2aUrl -Headers $a2aHeaders -BodyJson $bodyJson -TimeoutSec 3
        if ($null -ne $a2aResp -and $a2aResp.PSObject.Properties["decision"] -and $a2aResp.decision -eq "continue") {
            $out = @{ decision = "continue" }
            if ($a2aResp.PSObject.Properties["reason"] -and -not [string]::IsNullOrWhiteSpace($a2aResp.reason)) {
                $out["reason"] = [string]$a2aResp.reason
            }
            Write-SafeJsonOutput $out
            exit 0
        }
        Write-SafeJsonOutput @{}
        exit 0
    }

    $injectSteps = New-Object System.Collections.Generic.List[hashtable]
    $collectedTexts = New-Object System.Collections.Generic.List[string]

    if (-not [string]::IsNullOrWhiteSpace($mcpApiKey)) {
        $centralTimeout = if ($Evento -eq "SessionStart") { 6 } else { 5 }
        $centralResp = Invoke-HookPost -Url $centralUrl -Headers $centralHeaders -BodyJson $bodyJson -TimeoutSec $centralTimeout
        if ($null -ne $centralResp -and $centralResp.PSObject.Properties["injectSteps"] -and $null -ne $centralResp.injectSteps) {
            foreach ($step in $centralResp.injectSteps) {
                $injectSteps.Add($step)
            }
        } else {
            $txt = Extract-HookText -Response $centralResp
            if (-not [string]::IsNullOrWhiteSpace($txt)) {
                $collectedTexts.Add($txt)
            }
        }
    }

    $a2aTimeout = if ($Evento -eq "SessionStart") { 6 } else { 4 }
    $a2aResp = Invoke-HookPost -Url $a2aUrl -Headers $a2aHeaders -BodyJson $bodyJson -TimeoutSec $a2aTimeout
    if ($null -ne $a2aResp -and $a2aResp.PSObject.Properties["injectSteps"] -and $null -ne $a2aResp.injectSteps) {
        foreach ($step in $a2aResp.injectSteps) {
            $injectSteps.Add($step)
        }
    } else {
        $txt = Extract-HookText -Response $a2aResp
        if (-not [string]::IsNullOrWhiteSpace($txt)) {
            $collectedTexts.Add($txt)
        }
    }

    foreach ($t in $collectedTexts) {
        $injectSteps.Add(@{
            systemMessage = @{
                systemMessage = $t
            }
        })
    }

    if ($injectSteps.Count -gt 0) {
        Write-SafeJsonOutput @{ injectSteps = $injectSteps.ToArray() }
    } else {
        Write-SafeJsonOutput @{}
    }
    exit 0
} catch {
    Write-SafeJsonOutput @{}
    exit 0
}
