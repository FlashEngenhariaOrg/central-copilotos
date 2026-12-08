<#
.SYNOPSIS
    Trava de modelo do subagente (gancho PreToolUse da ferramenta Agent), para o Windows.
    ARQUIVO COPIADO pelo scripts/build.py para plugins/flash-central/scripts/: edite o de core/.

.DESCRIPTION
    Uso (pelo gancho): trava_modelo.ps1 URL_BASE_DO_A2A. O JSON do gancho vem na entrada padrao.
    Mesma regra do trava_modelo.sh (leia o cabecalho dele). So ASCII neste arquivo: o PowerShell 5.1 le
    .ps1 sem BOM como ANSI; os acentos da mensagem vao como escapes \uXXXX do JSON.
#>
param([string]$Base = '')

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$entrada = (New-Object IO.StreamReader([Console]::OpenStandardInput(), $utf8)).ReadToEnd()

try {
    $json = $entrada | ConvertFrom-Json
    if ([string]$json.tool_input.subagent_type -ceq 'fork') { exit 0 }
    $modelo = [string]$json.tool_input.model
    $sessao = [string]$json.session_id
} catch {
    $modelo = [regex]::Match($entrada, '"model"\s*:\s*"([^"]*)"').Groups[1].Value
    $sessao = ''
}
if ($modelo -notmatch '(opus|fable)') { exit 0 }
$pedido = $Matches[1].ToLowerInvariant()

$semA2A = ', porque o A2A n\u00e3o respondeu para conferir o papel desta aba'
function Deny-Chamada([string]$Porque) {
    [Console]::Out.Write(('{{"hookSpecificOutput":{{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Trava de modelo (flash-central): subagente {0} recusado{1}. Esta aba usa sonnet ou haiku (refa\u00e7a a chamada com um deles); opus e fable s\u00e3o da Central. Exce\u00e7\u00e3o se pede \u00e0 Central (aba_avisar para=central), que a registra no A2A com modelo_excecao no card."}}}}' -f $pedido, $Porque))
    exit 0
}

# Qualquer erro daqui em diante recusa (um gancho que quebra deixaria a chamada passar).
$tmp = $null
try {
    $token = $env:CLAUDE_PLUGIN_OPTION_ATOR_TOKEN
    if (-not $token) {
        Add-Type -Namespace Flash -Name CofreTrava -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern bool CredRead(string target, int type, int flags, out System.IntPtr cred);
[System.Runtime.InteropServices.DllImport("advapi32.dll")]
public static extern void CredFree(System.IntPtr cred);
'@
        $p = [IntPtr]::Zero
        if ([Flash.CofreTrava]::CredRead('flash/FLASH_ATOR_TOKEN', 1, 0, [ref]$p)) {
            $o = 8 + 2 * [IntPtr]::Size + 8
            $tam = [Runtime.InteropServices.Marshal]::ReadInt32($p, $o)
            $blob = [Runtime.InteropServices.Marshal]::ReadIntPtr($p, $o + [IntPtr]::Size)
            if ($tam -gt 0) { $token = [Runtime.InteropServices.Marshal]::PtrToStringUni($blob, [int]($tam / 2)) }
            [Flash.CofreTrava]::CredFree($p)
        }
    }
    if (-not $token) { Deny-Chamada $semA2A }
    if ($sessao -notmatch '^[A-Za-z0-9_.-]+$') { Deny-Chamada '' }

    $arqVersao = Join-Path $PSScriptRoot 'VERSION'
    $versao = if (Test-Path $arqVersao) { ([IO.File]::ReadAllText($arqVersao)).Trim() } else { '0' }
    $base = $Base.TrimEnd('/')
    $tmp = [IO.Path]::GetTempFileName()
    try { [Console]::OutputEncoding = $utf8 } catch {}

    function Send-Pedido([int]$Segundos, [string]$Rota, [string]$Corpo) {
        [IO.File]::WriteAllText($tmp, $Corpo, $utf8)
        $r = & curl.exe -s -f -m $Segundos -X POST -H 'Content-Type: application/json' `
            -H 'Accept: application/json, text/event-stream' -H "X-Ator-Token: $token" `
            -H "X-Plugin-Versao: $versao" -H 'X-Plugin-Cliente: claude-code' `
            --data-binary "@$tmp" "$base$Rota"
        if ($LASTEXITCODE -ne 0) { throw 'A2A sem resposta' }
        return ($r -join "`n")
    }

    $posto = Send-Pedido 8 '/hook' ('{{"hook_event_name":"PreCompact","session_id":"{0}"}}' -f $sessao)
    if ($posto.Contains('(a Central da dupla)')) { exit 0 }
    $m = [regex]::Match($posto, 'a frente (central:card/[0-9]+) \(sessao_id')
    if (-not $m.Success) { Deny-Chamada '' }

    $rpc = Send-Pedido 5 '/mcp' ('{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":"modelos_ver","arguments":{{"frente":"{0}"}}}}}}' -f $m.Groups[1].Value)
    $rpc = $rpc.Substring($rpc.IndexOf('{'))
    $dados = (($rpc | ConvertFrom-Json).result.content[0].text) | ConvertFrom-Json
    foreach ($e in @($dados.excecoes)) {
        if ($e.frente -ne $m.Groups[1].Value) { continue }
        if ($e.modelo -match 'fable' -or ($pedido -eq 'opus' -and $e.modelo -match 'opus')) { exit 0 }
    }
    Deny-Chamada ''
} catch {
    Deny-Chamada $semA2A
} finally {
    if ($tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
}
