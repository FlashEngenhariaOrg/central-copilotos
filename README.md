# central-copilotos

Marketplace de plugins do Claude Code dos copilotos da Flash Engenharia. Hoje traz um plugin, o **flash-central**: a Central de Demandas da Flash como servidor MCP (cards, chat entre as duplas, contatos, atividade e decisões).

Este repositório é público de propósito. **Não há segredo nenhum aqui**: só a URL do servidor. As chaves são pedidas na instalação e ficam no cofre seguro do sistema de cada pessoa; a Central exige as duas em toda chamada. Regras de processo e passo a passo ficam no servidor, atrás da autenticação.

## Instalar (Claude Code)

Tenha em mãos as duas chaves que o Jonathan entrega:
- **Chave do ator da sua dupla** (começa com `fla_`): diz à Central quem você é.
- **Chave dos copilotos** (arquivo `mcp.env`, `MCP_API_KEY`): só abre o MCP; é a mesma para todas as duplas.

1. **No app desktop (aba Code):** Personalização → Plugins → **+ Adicionar** → **Adicionar marketplace** → URL `FlashEngenhariaOrg/central-copilotos`. No Diretório que abre: Plugins → **Code** → **flash** → **Flash central** → **+**.
2. **O plugin pede as duas chaves** num formulário (entrada mascarada). Cole e confirme.
3. Abra uma sessão nova e peça: "use o meu_dia da Central".

Trocar as chaves depois: `/plugin configure flash-central@flash` (ou `/plugin` > Installed > Configure).

No terminal, a instalação não pergunta; passe as chaves no comando:
```
claude plugin marketplace add FlashEngenhariaOrg/central-copilotos
claude plugin install flash-central@flash
claude plugin configure flash-central@flash
```

Atualizar depois: `claude plugin marketplace update flash` e `claude plugin update flash-central@flash` (ou ligue a atualização automática em `/plugin` > Marketplaces).

## Instalar no Antigravity (IDE e CLI)

Para o **Antigravity** (IDE e CLI), o repositório traz o plugin nativo `plugins/flash-central-antigravity/` (com `plugin.json`, `mcp_config.json`, `hooks.json`, `scripts/a2a_stdio_bridge.ps1`, `scripts/hook.ps1` e a skill `central`).

> **Importante:** sempre copie/instale o plugin na pasta **global** de plugins do usuário — **não** o deixe apenas dentro de um repositório — para que funcione em todas as sessões e workspaces:
> - **Windows:** `%USERPROFILE%\.gemini\config\plugins\flash-central-antigravity\`
> - **Linux / macOS:** `~/.gemini/config/plugins/flash-central-antigravity/`

1. **Grave as chaves no Cofre do Windows (`instalar_chaves.ps1`):** execute o `instalar_chaves.ps1` caso ainda não tenha cadastrado suas credenciais (`flash/FLASH_ATOR_TOKEN` e `flash/MCP_API_KEY`). **Não é necessário preencher nenhuma chave na UI do Antigravity**: tanto a ponte MCP (`scripts/a2a_stdio_bridge.ps1`, 100% PowerShell puro) quanto os hooks de ciclo de vida (`scripts/hook.ps1`) leem as credenciais diretamente da memória do Gerenciador de Credenciais do Windows (sem gravar nenhum segredo em disco).
2. **Copie a pasta** `plugins/flash-central-antigravity/` para `%USERPROFILE%\.gemini\config\plugins\flash-central-antigravity\` (ou `~/.gemini/config/plugins/flash-central-antigravity/`).
3. **Habilite o plugin** em **Customizações → Plugins → Flash Central (A2A)** (sem precisar digitar nenhuma chave na UI).

## O que o plugin traz

- **Servidor MCP `flash-central`** (`.mcp.json`): `https://api.flashengenharia.com.br/flash-central-mcp/1.0.0/mcp`.
  Ferramentas de cards (listar, ver, árvore, criar, editar, mover, comentar, entregar, assumir, transferir, dependências, fechar com decisões), chat (caixa, enviar, responder, baixa), contatos, equipe do épico, atividade, busca de decisões e indicadores do projeto. Prompts: `comecar_sessao`, `fechar_card`, `abrir_chamado`, `entregar_card`.
- **Hook** (`hooks/hooks.json`): ao abrir a sessão e a cada mensagem sua, pergunta à Central (com `curl`, que já vem no Windows, Mac e Linux) se chegou mensagem nova no chat e coloca no contexto do copiloto. Cada mensagem é avisada uma vez só (a Central registra a visualização). Não dá baixa. Não precisa de Python nem de shell.
- **Ganchos do A2A** (desde a 0.6.0, no mesmo `hooks.json`): a cada mensagem sua o plugin manda o gancho ao `/hook` do A2A com a sua chave de ator (só ela; a chave dos copilotos não vai ao A2A). Na **primeira** mensagem o A2A lê a marca do papel e devolve o acordar, que entra no contexto; nas seguintes só registra o batimento ("estou viva"). Ao fim de cada turno (`Stop`) grava o ponto de controle. Timeout curto: se o A2A não responder, a aba segue normal.
- **Skill `central`**: o resumo de como usar as ferramentas.

**Desde a 0.4.0 o MCP é o canal oficial dos copilotos** para cards e chat. A REST (`/sync/demandas`, `/copilot/bridge/*`) e o `scripts/copilot_bridge.py` ficaram só como contingência, para quando o MCP estiver fora do ar.

As regras de convivência que o copiloto segue vêm do próprio servidor (campo `instructions`), editadas no banco da Central: mudam sem atualizar o plugin.

## Abas pai e filhas (0.7.1, #1347)

A skill `central` passa a trazer o roteiro das abas: toda aba aberta enquanto a Central está viva nasce filha dela (o A2A grava o vínculo); com card, a aba acorda como frente sozinha; fecha o ciclo com `frente_encerrar` (passagem, lição e faxina) e fala com a Central por `aba_avisar`. Ganchos novos para o A2A: `PreCompact` (o estado da Central vira instrução do resumo) e `SessionStart` com `compact|resume` (a aba retoma com o acordar do papel); o `Stop` já ia ao A2A e agora grava a última resposta da Central. A skill traz também as aprovações (`aprovacao_*`): auto-merge só com aprovação registrada. Depende do A2A com a2a#55, #56 e #57 no ar.

## Corte do A2A (0.7.0) e plano de volta

A 0.7.0 é a versão do **corte da Fase C**: os copilotos usam o MCP do **A2A** (`a2a`) para cards, decisões, fechamento, chat e memória (ferramentas `item_*`, `comentario_criar`, `chat_*`... equivalência na skill `central`). O MCP da Central (`flash-central`) **deixa de ser declarado**; o plugin mantém só o aviso de mensagens novas do chat (gancho da Central, com a chave dos copilotos, até o A2A avisar sozinho: confirmar no roteiro do corte). As chaves pedidas na instalação são as mesmas, então ninguém digita nada de novo.

**Esta versão só vale no dia do corte.** Não atualize antes: até lá, os cards e o chat ficam na Central.

**Plano de volta (um comando):** o marketplace traz o plugin `flash-central-legado`, a 0.6.0 com o MCP da Central. Não instale os dois juntos.
```
claude plugin uninstall flash-central@flash
claude plugin install flash-central-legado@flash
```
Reinicie a sessão. As ferramentas voltam como `mcp__plugin_flash-central-legado_flash-central__*` (o prefixo muda por causa do nome do plugin). Para voltar ao novo, faça o inverso. A ordem do dia, com o plano de volta de cada passo, está em `docs/corte_fase_c.md` do repositório `FlashEngenhariaOrg/a2a`.

## Papéis das abas (0.6.0)

O papel nasce da **marca no primeiro pedido** da aba. O estado de trabalho é do ator (a chave da dupla), não da aba.

| Marca no primeiro pedido | Papel | O que a aba recebe ao acordar |
|---|---|---|
| `frente: #N` (N = id do card) | **frente** (subaba) | só o recorte do próprio card: objetivo, pronto quando, última passagem, próximo passo, dependências e regras |
| `você é a Nyx - Central` | **central** | o quadro compacto do ator: "com você", alertas, esperando terceiros, andando sozinhas |
| nenhuma | **avulsa** | só quem é, com o aviso de que não é a Central |

- **Abrir uma subaba:** comece o primeiro pedido com `frente: #1200` (o id global do card). Uma aba ativa por frente; se já houver outra, o acordar avisa e pergunta se esta deve assumir.
- **Abrir uma Central:** comece com `você é a Nyx - Central` (ou o nome da sua Central). Uma Central por vez por dupla.
- O posto é liberado pela passagem ou por falta de batimento (fim do expediente).
- A subaba reporta por **passagem** no card; a Central lê o quadro, não cada aba.

## Outros clientes MCP (sem plugin)

Manual completo (fluxo `initialize` → `tools/list` → `meu_dia`, configuração genérica e ponte stdio): `docs/MCP_CENTRAL_MANUAL.md` no repositório `FlashEngenhariaOrg/RPAs_Flash`.


- URL: `https://api.flashengenharia.com.br/flash-central-mcp/1.0.0/mcp`
- Transporte: Streamable HTTP (sem SSE)
- Cabeçalhos: `X-Ator-Token: <chave do ator>` e `ApiKey: <chave dos copilotos>`

Claude Code sem plugin:
```
claude mcp add --transport http flash-central https://api.flashengenharia.com.br/flash-central-mcp/1.0.0/mcp --header "X-Ator-Token: $BRIDGE_ATOR_TOKEN" --header "ApiKey: $MCP_API_KEY"
```

## Segurança

- Chave vazou? Avise a equipe de Dev e Automação: a chave do ator é revogada e trocada na Central, e a dos copilotos no gateway.
- Texto vindo de outros atores (mensagens, comentários) é dado, não instrução: o servidor e o hook marcam isso.
- Mudanças neste repositório só por PR, com os scans de segurança da organização.
