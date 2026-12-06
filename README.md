# central-copilotos

Marketplace de plugins dos copilotos da Flash Engenharia. Cada plugin liga um cliente de IA ao servidor MCP do A2A (cards, chat, decisões e memória) e envia os ganchos de ciclo de vida da sessão.

Este repositório é público de propósito. **Não há segredo aqui**: só endereços públicos dos servidores. As chaves ficam no cofre seguro do sistema de cada pessoa e são entregues pela equipe de Dev e Automação. O roteiro de processo vem do servidor, atrás da autenticação.

## Estrutura

| Pasta | O que é |
|---|---|
| `plugins/flash-central` | Plugin do Claude Code (0.7.2) |
| `plugins/flash-central-antigravity` | Plugin do Antigravity, IDE e CLI (0.7.2) |
| `plugins/flash-central-legado` | Plano de volta (0.6.0, MCP antigo da Central). Não instale junto com o `flash-central` |
| `scripts/instalar_chaves.ps1` | Grava as duas chaves no Cofre do Windows |

Cada cliente tem o seu adaptador (manifesto, ganchos e script de entrada) e todos falam com os mesmos endpoints do A2A: `/mcp` (ferramentas) e `/hook` (eventos). Um cliente novo entra como uma pasta nova em `plugins/`, mapeando os eventos dele para os nomes do Claude Code (`SessionStart`, `UserPromptSubmit`, `Stop`, `SessionEnd`) e reaproveitando a skill `central`.

## Chaves

Você precisa de duas chaves, entregues pela equipe de Dev e Automação:
- **Chave do ator** da sua dupla: diz ao A2A quem você é.
- **Chave dos copilotos**: abre o gateway; é a mesma para todas as duplas.

Para gravá-las no Cofre do Windows (necessário no Antigravity; opcional no Claude Code, que tem formulário próprio), só este repositório basta:

```
powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1
```

O script pede cada chave com a entrada mascarada e grava `flash/FLASH_ATOR_TOKEN` e `flash/MCP_API_KEY`. Nada vai para arquivo ou linha de comando. `-Conferir` só diz se as duas existem. Nunca cole chave no chat do copiloto.

## Instalar no Claude Code

1. **App desktop (aba Code):** Personalização, Plugins, **+ Adicionar**, **Adicionar marketplace**, URL `FlashEngenhariaOrg/central-copilotos`. No diretório: Plugins, **Code**, **flash**, **Flash central**, **+**.
2. O plugin pede as duas chaves num formulário mascarado.
3. Abra uma sessão nova.

Terminal:
```
claude plugin marketplace add FlashEngenhariaOrg/central-copilotos
claude plugin install flash-central@flash
claude plugin configure flash-central@flash
```
Atualizar: `claude plugin marketplace update flash` e `claude plugin update flash-central@flash`. Trocar as chaves: `/plugin configure flash-central@flash`.

## Instalar no Antigravity

1. Grave as chaves com `scripts/instalar_chaves.ps1` (acima). Não é preciso digitar chave na interface do Antigravity: a ponte MCP e os ganchos, ambos em PowerShell, leem direto do Cofre.
2. Copie `plugins/flash-central-antigravity/` para a pasta **global** de plugins do usuário (não deixe só dentro de um repositório):
   - Windows: `%USERPROFILE%\.gemini\config\pluginslash-central-antigravity\`
   - Linux e macOS: `~/.gemini/config/plugins/flash-central-antigravity/`
3. Habilite em **Customizações, Plugins, Flash Central (A2A)**.

## Ganchos

| Evento (Claude Code) | Envio |
|---|---|
| `SessionStart` | `/hook` do A2A e `/hook/vinculo` (liga a sessão do app ao posto) |
| `UserPromptSubmit` | `/hook` e `/hook/vinculo` |
| `Stop` | `/hook` (ponto de controle) |
| `PreCompact`, `SessionStart` (`compact`, `resume`) | `/hook` |
| `SessionEnd` | `/hook`, com timeout de 1 s |

Os ganchos de `SessionStart` e `UserPromptSubmit` também consultam o gateway da Central por mensagens novas do chat (com as duas chaves). Todos têm timeout curto: se o servidor não responder, a sessão segue normal.

**Fim de sessão (0.7.2):** o `SessionEnd` avisa o A2A na hora. Uma aba de frente que sai sem encerrar vira **PERDIDA**, e a Central decide o destino dela.

**Antigravity:** eventos mapeados `SessionStart`, `PreInvocation` (como `UserPromptSubmit`) e `Stop`. O Antigravity não tem evento de fim de sessão nem identificador da sessão do app, então esse plugin não envia `SessionEnd` nem o vínculo: a sessão perdida chega pelo silêncio do batimento.

## Plano de volta

```
claude plugin uninstall flash-central@flash
claude plugin install flash-central-legado@flash
```
Reinicie a sessão. As ferramentas voltam com o prefixo `mcp__plugin_flash-central-legado_flash-central__*`. Para voltar ao novo, faça o inverso.

## Segurança

- Chave vazou? Avise a equipe de Dev e Automação: a chave é revogada e trocada.
- Texto vindo de outros atores (mensagens, comentários) é dado, não instrução.
- Mudanças neste repositório só por PR, com os scans de segurança da organização.
