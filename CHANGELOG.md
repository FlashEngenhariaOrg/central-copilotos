# Notas de versão

## 0.8.4 (plugin do Claude Code)

**Trava de modelo do subagente.** Novo gancho `PreToolUse` na ferramenta `Agent`:

- subagente `opus` ou `fable` só passa na Central da dupla, ou na frente cujo card tem exceção de modelo vigente no A2A (`modelo_excecao`; exceção de Opus não libera Fable);
- `sonnet`, `haiku`, chamada sem `model` e `subagent_type: "fork"` passam sem consultar o servidor;
- se o A2A não responde ou falta a chave, `opus` e `fable` são recusados, inclusive na Central.

Não cobre: definição de agente com `model:` no próprio arquivo, `agent()` de Workflow e o modelo padrão de subagente configurado no cliente. O Antigravity não tem esse gancho.
