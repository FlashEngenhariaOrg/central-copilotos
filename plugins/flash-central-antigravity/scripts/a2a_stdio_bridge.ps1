$ErrorActionPreference = "Stop"

# Garantir TLS 1.2+ no Windows PowerShell 5.1
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

# Configurar stdin/stdout em UTF-8 sem BOM
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom

Add-Type -AssemblyName System.Net.Http

$credHelperCode = @"
using System;
using System.Runtime.InteropServices;

public static class WinCredBridgeReader {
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
    param([Parameter(Mandatory = $true)][string]$Target)
    try {
        if (-not ("WinCredBridgeReader" -as [type])) {
            Add-Type -TypeDefinition $credHelperCode -Language CSharp -ErrorAction Stop | Out-Null
        }
        $val = [WinCredBridgeReader]::ReadSecret($Target)
        if ($null -eq $val) { return $null }
        return $val.Trim([char]0).Trim()
    } catch {
        return $null
    }
}

function Write-StdoutLine {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    [Console]::Out.WriteLine($Text)
    [Console]::Out.Flush()
}

function Write-JsonRpcError {
    param(
        $Id,
        [int]$Code,
        [string]$Message
    )
    $errObj = @{
        jsonrpc = "2.0"
        id      = $Id
        error   = @{
            code    = $Code
            message = $Message
        }
    }
    $json = $errObj | ConvertTo-Json -Depth 5 -Compress
    Write-StdoutLine $json
}

function Emit-SsePayloads {
    param([string]$RawBody)
    $normalized = $RawBody -replace "`r`n", "`n" -replace "`r", "`n"
    $lines = $normalized -split "`n"
    $dataBuffer = New-Object System.Collections.Generic.List[string]

    $flushEvent = {
        if ($dataBuffer.Count -eq 0) { return }
        $payload = ($dataBuffer -join "`n").Trim()
        $dataBuffer.Clear()
        if ([string]::IsNullOrWhiteSpace($payload) -or $payload -eq "[DONE]") {
            return
        }
        # Em JSON RFC 8259, \r/\n crus sao apenas espacos estruturais; compactar para 1 linha
        $singleLine = ($payload -replace "[\r\n]+", " ").Trim()
        Write-StdoutLine $singleLine
    }

    foreach ($l in $lines) {
        if ($l -eq "") {
            & $flushEvent
        } elseif ($l.StartsWith("data:")) {
            $content = $l.Substring(5)
            if ($content.StartsWith(" ")) {
                $content = $content.Substring(1)
            }
            $dataBuffer.Add($content)
        }
    }
    & $flushEvent
}

$atorToken = Get-WindowsSecret -Target "flash/FLASH_ATOR_TOKEN"
if ([string]::IsNullOrWhiteSpace($atorToken)) {
    [Console]::Error.WriteLine("ERRO: Credencial 'flash/FLASH_ATOR_TOKEN' nao encontrada no Gerenciador de Credenciais do Windows. Execute o script instalar_chaves.ps1 para grava-la antes de usar o plugin Flash Central (A2A).")
    exit 1
}

$endpoint = "https://a2a.flashengenharia.com.br/mcp"
$sessionId = $null

$handler = New-Object System.Net.Http.HttpClientHandler
$httpClient = New-Object System.Net.Http.HttpClient($handler)
$httpClient.Timeout = [TimeSpan]::FromSeconds(120)

try {
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }

        $hasId = $false
        $reqId = $null
        try {
            $parsedReq = $trimmed | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $parsedReq -and $parsedReq.PSObject.Properties["id"]) {
                $reqId = $parsedReq.id
                $hasId = $true
            }
        } catch {
            # Mantem envio ao servidor ou deixa o servidor responder erro JSON-RPC
        }

        $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $endpoint)
        $request.Headers.Accept.Clear()
        $null = $request.Headers.Accept.Add((New-Object System.Net.Http.Headers.MediaTypeWithQualityHeaderValue("application/json")))
        $null = $request.Headers.Accept.Add((New-Object System.Net.Http.Headers.MediaTypeWithQualityHeaderValue("text/event-stream")))
        $request.Headers.Add("X-Ator-Token", $atorToken)
        if (-not [string]::IsNullOrWhiteSpace($sessionId)) {
            $request.Headers.Add("Mcp-Session-Id", $sessionId)
        }
        $request.Content = New-Object System.Net.Http.StringContent($trimmed, $utf8NoBom, "application/json")

        $response = $null
        try {
            $response = $httpClient.SendAsync($request).GetAwaiter().GetResult()

            $headerValues = $null
            if ($response.Headers.TryGetValues("Mcp-Session-Id", [ref]$headerValues)) {
                foreach ($hv in $headerValues) {
                    if (-not [string]::IsNullOrWhiteSpace($hv)) {
                        $sessionId = $hv.Trim()
                        break
                    }
                }
            }

            $statusCode = [int]$response.StatusCode
            $respBody = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()

            if ($statusCode -eq 202 -or [string]::IsNullOrWhiteSpace($respBody)) {
                if ($statusCode -ge 400 -and $hasId) {
                    Write-JsonRpcError -Id $reqId -Code -32603 -Message ("Erro HTTP {0} do servidor A2A." -f $statusCode)
                }
                continue
            }

            $contentType = ""
            if ($null -ne $response.Content.Headers.ContentType) {
                $contentType = $response.Content.Headers.ContentType.MediaType
            }

            if ($statusCode -ge 400) {
                [Console]::Error.WriteLine(("HTTP {0} de {1}: {2}" -f $statusCode, $endpoint, $respBody))
                if ($hasId) {
                    $isJsonRpc = $false
                    try {
                        $errParsed = $respBody | ConvertFrom-Json -ErrorAction Stop
                        if ($null -ne $errParsed -and $errParsed.PSObject.Properties["jsonrpc"] -and $errParsed.PSObject.Properties["error"]) {
                            $isJsonRpc = $true
                        }
                    } catch {
                        $isJsonRpc = $false
                    }
                    if ($isJsonRpc) {
                        Write-StdoutLine (($respBody -replace "[\r\n]+", " ").Trim())
                    } else {
                        Write-JsonRpcError -Id $reqId -Code -32603 -Message ("Erro HTTP {0} do servidor A2A: {1}" -f $statusCode, $respBody)
                    }
                }
                continue
            }

            if ($contentType -ieq "text/event-stream") {
                Emit-SsePayloads -RawBody $respBody
            } else {
                $singleLine = ($respBody -replace "[\r\n]+", " ").Trim()
                Write-StdoutLine $singleLine
            }
        } catch {
            $errMsg = $_.Exception.Message
            if ($null -ne $_.Exception.InnerException) {
                $errMsg = $_.Exception.InnerException.Message
            }
            [Console]::Error.WriteLine(("Erro de rede/HTTP na ponte A2A: {0}" -f $errMsg))
            if ($hasId) {
                Write-JsonRpcError -Id $reqId -Code -32603 -Message ("Erro de comunicacao com o servidor A2A: {0}" -f $errMsg)
            }
        } finally {
            if ($null -ne $response) { $response.Dispose() }
            if ($null -ne $request) { $request.Dispose() }
        }
    }
} finally {
    if ($null -ne $httpClient) { $httpClient.Dispose() }
    if ($null -ne $handler) { $handler.Dispose() }
}
