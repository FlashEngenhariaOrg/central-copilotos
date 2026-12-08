#!/bin/sh
# Lançador do ajudante flash-gancho (card #1509) para sh/bash (macOS, Linux e Git Bash no Windows).
# ARQUIVO COPIADO pelo scripts/build.py para plugins/flash-central/scripts/: edite o de ajudante/.
#
# Uso (pelo gancho): lancar.sh SEGUNDOS URL. O corpo do gancho vem na entrada padrão.
#   lancar.sh --sessao SEGUNDOS URL   SessionStart: pede e guarda a credencial da sessão (card #1563).
#   lancar.sh --pre-ferramenta        PreToolUse: acrescenta _sessao à chamada da ferramenta do A2A.
#   Nesses dois modos o FALHA ABERTO é não fazer nada (sem credencial), em silêncio.
# * O binário da plataforma mora em $CLAUDE_PLUGIN_DATA/flash-gancho/<versão>/ e só roda se o SHA256
#   bater com o SHA256SUMS ao lado (cópia de ajudante/SHA256SUMS da main).
# * FALHA ABERTO: binário ausente, hash diferente ou erro do ajudante, tudo cai no caminho antigo (curl,
#   em claro), que o A2A aceita na transição: o acordar nunca quebra. Sem o binário, baixa do release
#   em segundo plano (o gancho tem timeout curto) e usa o caminho antigo desta vez.
# * As falhas vão para $CLAUDE_PLUGIN_DATA/flash-gancho.log (sem chave, sem corpo).
# * A chave do ator vem de CLAUDE_PLUGIN_OPTION_ATOR_TOKEN (o campo sensível do plugin); no Git Bash,
#   sem ela, o lancar.ps1 assume e lê a chave no Cofre.

RAIZ="$(cd "$(dirname "$0")" && pwd)"
DADOS="${CLAUDE_PLUGIN_DATA:-${HOME:-/tmp}/.flash-central}"
LOG="$DADOS/flash-gancho.log"
VERSAO_PLUGIN="$(cat "$RAIZ/VERSION" 2>/dev/null || echo 0)"
VERSAO="$(cat "$RAIZ/AJUDANTE_VERSAO" 2>/dev/null)"
mkdir -p "$DADOS" 2>/dev/null
# O ajudante guarda as credenciais da sessão na mesma pasta que o lançador usa.
export CLAUDE_PLUGIN_DATA="$DADOS"

registrar() {
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG" 2>/dev/null
}

case "$(uname -s 2>/dev/null)-$(uname -m 2>/dev/null)" in
    Darwin-arm64) NOME=flash-gancho-macos-aarch64 ;;
    Darwin-*) NOME=flash-gancho-macos-x86_64 ;;
    Linux-x86_64) NOME=flash-gancho-linux-x86_64 ;;
    MINGW*-*|MSYS*-*|CYGWIN*-*) NOME=flash-gancho-windows-x86_64.exe ;;
    *) NOME="" ;;
esac
ESPERADO="$(grep " $NOME\$" "$RAIZ/SHA256SUMS" 2>/dev/null | cut -d' ' -f1)"
BIN="$DADOS/flash-gancho/$VERSAO/$NOME"

sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# Modo de baixar (em segundo plano): baixa, confere e só então põe no lugar.
if [ "$1" = "--baixar" ]; then
    mkdir -p "$(dirname "$BIN")" || exit 0
    PARCIAL="$BIN.$$.baixando"
    if curl -s -f -L -m 60 -o "$PARCIAL" \
        "https://github.com/FlashEngenhariaOrg/central-copilotos/releases/download/ajudante-v$VERSAO/$NOME" \
        && [ "$(sha "$PARCIAL")" = "$ESPERADO" ]; then
        chmod +x "$PARCIAL" && mv -f "$PARCIAL" "$BIN" && registrar "$NOME $VERSAO baixado e conferido"
    else
        rm -f "$PARCIAL"; registrar "download de $NOME $VERSAO falhou ou o SHA256 não bateu"
    fi
    exit 0
fi

MODO=post
case "$1" in
    --sessao) MODO=sessao; shift ;;
    --pre-ferramenta) MODO=pre; shift ;;
esac
SEGUNDOS="${1:-8}"
URL="$2"
ENTRADA="$(mktemp 2>/dev/null || echo "$DADOS/entrada.$$")"
trap 'rm -f "$ENTRADA"' EXIT
cat >"$ENTRADA"
if [ "$MODO" != pre ] && [ -z "$CLAUDE_PLUGIN_OPTION_ATOR_TOKEN" ]; then
    case "$NOME" in
        *.exe)
            # Git Bash no Windows: o lançador PowerShell lê a chave do ator no Cofre (flash/FLASH_ATOR_TOKEN).
            registrar "CLAUDE_PLUGIN_OPTION_ATOR_TOKEN ausente: lancar.ps1 (Cofre)"
            case "$MODO" in
                sessao) powershell -NoProfile -ExecutionPolicy Bypass -File "$RAIZ/lancar.ps1" -Sessao "$SEGUNDOS" "$URL" <"$ENTRADA" ;;
                *) powershell -NoProfile -ExecutionPolicy Bypass -File "$RAIZ/lancar.ps1" "$SEGUNDOS" "$URL" <"$ENTRADA" ;;
            esac
            exit 0 ;;
        *) registrar "CLAUDE_PLUGIN_OPTION_ATOR_TOKEN ausente" ;;
    esac
fi

caminho_antigo() {
    # Falha aberta dos modos da credencial: não fazer nada (a sessão segue sem credencial).
    [ "$MODO" = post ] || exit 0
    curl -s -f -m "$SEGUNDOS" -X POST -H "Content-Type: application/json" \
        -H "X-Ator-Token: ${CLAUDE_PLUGIN_OPTION_ATOR_TOKEN}" \
        -H "X-Plugin-Versao: ${VERSAO_PLUGIN}" -H "X-Plugin-Cliente: claude-code" \
        --data-binary "@$ENTRADA" "$URL"
    exit 0
}

if [ -z "$NOME" ] || [ -z "$ESPERADO" ] || [ -z "$VERSAO" ]; then
    registrar "sem binário/SHA256SUMS para $(uname -sm 2>/dev/null) (ajudante $VERSAO)"
    caminho_antigo
fi
if [ ! -f "$BIN" ]; then
    registrar "$NOME $VERSAO ausente: baixando em segundo plano, caminho antigo desta vez"
    (sh "$RAIZ/lancar.sh" --baixar </dev/null >/dev/null 2>&1 &)
    caminho_antigo
fi
if [ "$(sha "$BIN")" != "$ESPERADO" ]; then
    rm -f "$BIN"; registrar "SHA256 de $NOME $VERSAO não bateu: binário removido"
    caminho_antigo
fi

case "$MODO" in
    sessao)
        "$BIN" sessao -m "$SEGUNDOS" -H "X-Ator-Token: ${CLAUDE_PLUGIN_OPTION_ATOR_TOKEN}" \
            -H "X-Plugin-Versao: ${VERSAO_PLUGIN}" -H "X-Plugin-Cliente: claude-code" "$URL" <"$ENTRADA" ;;
    pre) "$BIN" pre-ferramenta <"$ENTRADA" ;;
    *)
        "$BIN" -m "$SEGUNDOS" -H "X-Ator-Token: ${CLAUDE_PLUGIN_OPTION_ATOR_TOKEN}" \
            -H "X-Plugin-Versao: ${VERSAO_PLUGIN}" -H "X-Plugin-Cliente: claude-code" "$URL" <"$ENTRADA" ;;
esac
CODIGO=$?
# O ajudante sai 0 até quando a rede falha (como o curl -s -f); outro código é falha dele.
[ "$CODIGO" -eq 0 ] || { registrar "$NOME saiu com $CODIGO: caminho antigo"; caminho_antigo; }
exit 0
