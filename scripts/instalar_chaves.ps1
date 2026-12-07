<#
.SYNOPSIS
    Grava no Cofre do Windows as duas chaves dos plugins flash-central e flash-central-antigravity.

.DESCRIPTION
    Pede, com a entrada mascarada, a chave do ator da sua dupla e a chave dos copilotos, e grava cada
    uma como credencial genérica do seu usuário do Windows (protegida pelo DPAPI):
      flash/FLASH_ATOR_TOKEN
      flash/MCP_API_KEY
    Nada aparece na tela, em arquivo de texto ou na linha de comando. Rodar de novo troca os valores.
    Quem entrega as chaves é a equipe de Dev e Automação. Não cole chave no chat do copiloto.
    O plugin do Claude Code pede as mesmas chaves num formulário próprio; este script é o caminho do
    plugin do Antigravity, que lê direto do Cofre.

.PARAMETER Conferir
    Só informa se as credenciais existem no Cofre, sem mostrar valor (da chave da Central, só o id público).

.PARAMETER ChaveCentral
    A chave da Central da dupla (card #1509): cifra a resposta da Central no cliente, para que nem quem
    administra o banco a leia. É a MESMA em todas as máquinas da dupla e fica em flash/CHAVE_CENTRAL.
    Na primeira máquina o script gera a chave (32 bytes aleatórios) e a copia para a área de transferência,
    sem mostrar na tela: guarde no seu cofre de senhas. Nas outras máquinas, escolha colar e cole a mesma.
    No fim mostra só o id público da chave (8 hex), para conferir que as máquinas usam a mesma.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1 -ChaveCentral
#>
[CmdletBinding()]
param([switch]$Conferir, [switch]$ChaveCentral)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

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

    public static void Gravar(string alvo, string usuario, string segredo) {
        byte[] bytes = Encoding.Unicode.GetBytes(segredo);
        if (bytes.Length > 2560) throw new ArgumentException("Segredo grande demais para o cofre: " + alvo);
        IntPtr blob = Marshal.AllocHGlobal(Math.Max(bytes.Length, 1));
        try {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            CREDENTIAL c = new CREDENTIAL();
            c.Type = 1;
            c.Persist = 2;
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

$Chaves = @(
    @{ Nome = 'FLASH_ATOR_TOKEN'; Rotulo = 'Chave do ator da sua dupla' },
    @{ Nome = 'MCP_API_KEY';      Rotulo = 'Chave dos copilotos' }
)

# O id público da chave da Central: os 8 primeiros hex do sha256 dos 32 bytes (o mesmo do ajudante).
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

if ($Conferir) {
    foreach ($c in $Chaves) {
        $ok = [FlashCofreChaves]::Existe('flash/' + $c.Nome)
        Write-Host ("  {0}: {1}" -f $c.Nome, $(if ($ok) { 'gravada' } else { 'AUSENTE' }))
    }
    $central = [FlashCofreChaves]::Ler('flash/CHAVE_CENTRAL')
    if ($null -eq $central) {
        Write-Host '  CHAVE_CENTRAL: ausente (opcional; sem ela a resposta da Central não é cifrada)'
    } else {
        $b = Get-BytesDaChave $central
        $central = $null
        if ($null -eq $b) { Write-Host '  CHAVE_CENTRAL: INVALIDA (grave de novo com -ChaveCentral)' -ForegroundColor Yellow }
        else { Write-Host ("  CHAVE_CENTRAL: gravada (id {0})" -f (Get-KidDaChave $b)) }
    }
    return
}

if ($ChaveCentral) {
    Write-Host ''
    Write-Host 'Flash - chave da Central da dupla (a mesma em todas as maquinas)' -ForegroundColor Cyan
    Write-Host '  [G] gerar uma chave nova (primeira maquina da dupla)'
    Write-Host '  [C] colar a chave que a dupla ja tem (outra maquina)'
    $op = (Read-Host -Prompt 'G ou C').Trim().ToUpperInvariant()
    if ($op -eq 'G') {
        if ([FlashCofreChaves]::Existe('flash/CHAVE_CENTRAL')) {
            $conf = Read-Host -Prompt 'Ja existe uma chave nesta maquina. Trocar por uma nova? As respostas cifradas com a antiga deixam de abrir (s/N)'
            if ($conf.Trim().ToLowerInvariant() -ne 's') { Write-Host 'Nada mudou.'; return }
        }
        $b = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($b) } finally { $rng.Dispose() }
        $valor = [Convert]::ToBase64String($b)
        [FlashCofreChaves]::Gravar('flash/CHAVE_CENTRAL', 'CHAVE_CENTRAL', $valor)
        Set-Clipboard -Value $valor
        $valor = $null
        Write-Host ''
        Write-Host 'Chave gerada e gravada no Cofre. Ela foi copiada para a area de transferencia (nao aparece na tela).' -ForegroundColor Green
        Write-Host 'Agora cole no seu cofre de senhas: e de la que ela vai para as outras maquinas da dupla.'
        Write-Host 'No Mac ou no Linux, cole no campo "Chave da Central" do plugin (/plugin configure flash-central@flash).'
        [void](Read-Host -Prompt 'Tecle Enter depois de guardar (a area de transferencia sera limpa)')
        Set-Clipboard -Value ' '
    } elseif ($op -eq 'C') {
        $seguro = Read-Host -Prompt 'Chave da Central' -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($seguro)
        try {
            $valor = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
            $b = Get-BytesDaChave $valor
            if ($null -eq $b) {
                Write-Host 'Chave invalida: precisa ser a mesma das outras maquinas (base64 de 32 bytes). Nada gravado.' -ForegroundColor Yellow
                return
            }
            [FlashCofreChaves]::Gravar('flash/CHAVE_CENTRAL', 'CHAVE_CENTRAL', $valor.Trim())
        } finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
            $valor = $null
        }
    } else {
        Write-Host 'Nada mudou.'
        return
    }
    Write-Host ("Pronto: chave da Central gravada (id {0}). As outras maquinas da dupla devem mostrar o mesmo id em -Conferir." -f (Get-KidDaChave $b)) -ForegroundColor Cyan
    return
}

Write-Host ''
Write-Host 'Flash - gravar as chaves dos plugins no Cofre do Windows' -ForegroundColor Cyan
Write-Host 'Nada do que voce digitar aparece na tela.' -ForegroundColor DarkGray
Write-Host ''

foreach ($c in $Chaves) {
    $seguro = Read-Host -Prompt $c.Rotulo -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($seguro)
    try {
        $valor = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
        if ([string]::IsNullOrWhiteSpace($valor)) {
            Write-Host ("  - {0}: vazia, nada gravado." -f $c.Nome) -ForegroundColor Yellow
            continue
        }
        [FlashCofreChaves]::Gravar('flash/' + $c.Nome, $c.Nome, $valor.Trim())
        Write-Host ("  - {0}: gravada." -f $c.Nome) -ForegroundColor Green
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        $valor = $null
    }
}
Write-Host ''
Write-Host 'Pronto. Reinicie o Antigravity para valer.' -ForegroundColor Cyan
