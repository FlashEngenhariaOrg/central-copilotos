#!/bin/sh
# Trava de modelo do subagente (gancho PreToolUse da ferramenta Agent), para sh/bash.
# ARQUIVO COPIADO pelo scripts/build.py para plugins/flash-central/scripts/: edite o de core/.
#
# Uso (pelo gancho): trava_modelo.sh URL_BASE_DO_A2A. O JSON do gancho vem na entrada padrão.
# Regra: subagente opus ou fable só para a Central da dupla, ou para a frente cujo card tem exceção de
# modelo vigente no A2A. Fork (herda o modelo da aba), sonnet, haiku e sem `model` passam sem consulta.
# FALHA SEGURA: se o A2A não responde (ou falta a chave), opus e fable são recusados.
#
# Como o papel é lido: o `PreCompact` do /hook responde com o texto da Central, o da frente (com o card) ou
# vazio (avulsa), e no servidor só bate o ponto da sessão. Ver src/hook.rs do A2A.

RAIZ="$(cd "$(dirname "$0")" && pwd)"
BASE="${1%/}"
ENTRADA="$(cat)"
CHAMADA="${ENTRADA#*\"tool_input\"}"

# Aspas dentro de um texto JSON vêm escapadas (\"), então o prompt do subagente não forja estes padrões.
printf '%s' "$CHAMADA" | grep -Eq '"subagent_type"[[:space:]]*:[[:space:]]*"fork"' && exit 0
PEDIDO="$(printf '%s' "$CHAMADA" | grep -Eio '"model"[[:space:]]*:[[:space:]]*"[^"]*(opus|fable)' | head -n 1 \
    | grep -Eio '(opus|fable)$' | tr 'A-Z' 'a-z')"
[ -n "$PEDIDO" ] || exit 0

# Git Bash no Windows sem a chave no ambiente: o PowerShell a lê no Cofre (como no lancar.sh).
if [ -z "$CLAUDE_PLUGIN_OPTION_ATOR_TOKEN" ]; then
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*)
            printf '%s' "$ENTRADA" | powershell -NoProfile -ExecutionPolicy Bypass -File "$RAIZ/trava_modelo.ps1" "$BASE"
            exit 0 ;;
    esac
fi

negar() {
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Trava de modelo (flash-central): subagente %s recusado%s. Esta aba usa sonnet ou haiku (refaça a chamada com um deles); opus e fable são da Central. Exceção se pede à Central (aba_avisar para=central), que a registra no A2A com modelo_excecao no card."}}\n' "$PEDIDO" "$1"
    exit 0
}
SEM_A2A=", porque o A2A não respondeu para conferir o papel desta aba"

[ -n "$CLAUDE_PLUGIN_OPTION_ATOR_TOKEN" ] || negar "$SEM_A2A"
SESSAO="$(printf '%s' "$ENTRADA" | grep -Eo '"session_id"[[:space:]]*:[[:space:]]*"[A-Za-z0-9_.-]+"' | head -n 1 \
    | sed 's/.*:[[:space:]]*"//; s/"$//')"
[ -n "$SESSAO" ] || negar ""
VERSAO="$(cat "$RAIZ/VERSION" 2>/dev/null || echo 0)"

enviar() {
    curl -s -f -m "$1" -X POST -H "Content-Type: application/json" \
        -H "Accept: application/json, text/event-stream" \
        -H "X-Ator-Token: ${CLAUDE_PLUGIN_OPTION_ATOR_TOKEN}" \
        -H "X-Plugin-Versao: ${VERSAO}" -H "X-Plugin-Cliente: claude-code" \
        --data-binary "$3" "$BASE$2"
}

POSTO="$(enviar 8 /hook "{\"hook_event_name\":\"PreCompact\",\"session_id\":\"$SESSAO\"}")" || negar "$SEM_A2A"
case "$POSTO" in
    *"(a Central da dupla)"*) exit 0 ;;
esac
FRENTE="$(printf '%s' "$POSTO" | grep -Eo 'a frente central:card/[0-9]+ \(sessao_id' | head -n 1 \
    | grep -Eo 'central:card/[0-9]+')"
[ -n "$FRENTE" ] || negar ""

RESPOSTA="$(enviar 5 /mcp "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"modelos_ver\",\"arguments\":{\"frente\":\"$FRENTE\"}}}")" || negar "$SEM_A2A"
# A exceção vigente do card (no máximo uma): o texto do resultado é um JSON escapado dentro do JSON-RPC.
EXCECAO="$(printf '%s' "$RESPOSTA" | tr -d '\n' | grep -Eo 'excecoes\\": ?\[ ?\{[^}]*' | head -n 1 \
    | grep -Eio 'modelo\\": ?\\"[^\\]*' | tr 'A-Z' 'a-z')"
case "$PEDIDO:$EXCECAO" in
    opus:*opus*|opus:*fable*|fable:*fable*) exit 0 ;;
esac
negar ""
