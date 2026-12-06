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
    Só informa se as duas credenciais existem no Cofre, sem mostrar valor.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1
#>
[CmdletBinding()]
param([switch]$Conferir)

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

if ($Conferir) {
    foreach ($c in $Chaves) {
        $ok = [FlashCofreChaves]::Existe('flash/' + $c.Nome)
        Write-Host ("  {0}: {1}" -f $c.Nome, $(if ($ok) { 'gravada' } else { 'AUSENTE' }))
    }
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
