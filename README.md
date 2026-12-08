# central-copilotos

Marketplace de plugins dos copilotos da Flash Engenharia. Cada plugin liga um cliente de IA ao servidor MCP do A2A (cards, chat, decisões e memória) e envia os ganchos de ciclo de vida da sessão.

Este repositório é público de propósito. **Não há segredo aqui**: só endereços públicos dos servidores. As chaves ficam no cofre seguro do sistema de cada pessoa e são entregues pela equipe de Dev e Automação. O roteiro de processo vem do servidor, atrás da autenticação.

## Estrutura (núcleo único e adaptadores finos)

| Pasta ou arquivo | O que é |
|---|---|
| `VERSION` | **Fonte única da versão** dos plugins (valor vigente na `main`, público e estável) |
| `core/eventos.json` | Contrato: eventos (início, prompt, parada, compactação, retomada, fim), destinos, timeouts, cabeçalhos e o mapa de cada cliente |
| `core/gancho.ps1` | Gancho comum em PowerShell: normaliza o payload, lê as chaves do Cofre e faz os POSTs |
| `core/skill/SKILL.md` | Skill única, genérica (o processo vem do servidor) |
| `scripts/build.py` | Gera o que os clientes herdam do núcleo; `--check` confere sem escrever (roda no CI) |
| `scripts/instalar_chaves.ps1` | **Script único das chaves:** login do app, chave do ator por máquina, Cofre do Windows e plugin configurado (e `-ChaveCentral`, `-ColarChaves`, `-Revogar`, `-Conferir`) |
| `ajudante/` | O `flash-gancho`, que cifra a resposta da Central antes do POST e decifra na retomada. Os binários saem só do CI (`ajudante.yml`) |
| `plugins/flash-central` | Adaptador do Claude Code (hooks gerados com `curl` e `user_config`, que funcionam em Windows, Mac e Linux) |
| `plugins/flash-central-antigravity` | Adaptador do Antigravity (chama `scripts/gancho.ps1`, copiado do núcleo) |
| `plugins/flash-central-legado` | Plano de volta (0.6.0, fora do núcleo). Não instale junto com o `flash-central` |

**Não edite à mão** os `hooks.json`, a versão dos `plugin.json`, as skills e `scripts/{gancho.ps1,eventos.json,VERSION}` dos plugins: são gerados. Mude o núcleo e rode `python scripts/build.py`; o CI roda `python scripts/build.py --check` e falha se algo divergir.

Todo envio ao A2A leva `X-Plugin-Versao` (lida do `VERSION`) e `X-Plugin-Cliente` (`claude-code`, `antigravity`...), para o servidor saber a versão de cada cliente e comparar com a vigente.

### Acrescentar um cliente (ex.: OpenCode)
1. Em `core/eventos.json`, nova entrada em `clientes`: `plugin` (pasta), `mapa` (evento do contrato para o nome do evento do cliente), `campos` (nomes do payload do cliente para os do contrato) e `lacunas` (eventos que o cliente não tem).
2. Na pasta do plugin, o manifesto e a configuração de ganchos do cliente chamando `scripts/gancho.ps1 -Cliente <nome> -Evento <evento do cliente>`.
3. Se o cliente espera outro formato de saída, uma opção nova em `Formatar-Saida` no `core/gancho.ps1`.
4. Em `scripts/build.py`, incluir a pasta do cliente nos alvos gerados (`scripts/gancho.ps1`, `eventos.json`, `VERSION`, skill e versão do manifesto) e, se o cliente tiver arquivo de ganchos próprio, a função que o gera.

## Chaves

Você precisa de duas chaves:
- **Chave do ator** da sua dupla, **desta máquina**: diz ao A2A quem você é.
- **Chave dos copilotos**: abre o gateway; é a mesma para todas as duplas.

**Rode o script único** no Windows (PowerShell 5.1 ou mais novo). Ele pede o **usuário e a senha do app Flash**, com a entrada mascarada, e busca as suas chaves na API:

```
powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1
```

Com o plugin já instalado no Claude Code, o mesmo script está no marketplace local:

```
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\plugins\marketplaceslash\scripts\instalar_chaves.ps1"
```

O que ele faz:
- manda o seu login à API e recebe as credenciais de serviço e o token do login no app;
- com esse token, pede ao **A2A** a chave do ator **deste computador**: rodar de novo aqui troca só a chave daqui, e as das suas outras máquinas seguem valendo. Enquanto o A2A não emitir a chave por esse caminho, o script a pede à API, como antes (`-UrlA2A` muda o endereço do A2A);
- grava cada credencial no Cofre do Windows como `flash/<NOME>` (`FLASH_ATOR_TOKEN`, `MCP_API_KEY` e o que mais for seu), e, se você quiser, o seu login do ERP;
- escreve `%USERPROFILE%\.flashlash.env` só com as referências ao Cofre, nunca os valores;
- configura o plugin `flash-central` do Claude Code com as duas chaves (o do Antigravity lê direto do Cofre);
- mostra as suas máquinas com chave ativa e o último uso de cada uma.

Nada vai para a tela, arquivo ou linha de comando. Nunca cole senha nem chave no chat do copiloto.

| Opção | Para quê |
|---|---|
| `-Maquina <NOME>` | Outro nome para esta máquina (padrão: o nome do computador) |
| `-Revogar <NOME>` | Tira a chave de uma máquina (perdida ou trocada), com o seu login. As outras seguem valendo |
| `-ColarChaves` | Plano B: cola as duas chaves prontas, entregues pela equipe de Dev e Automação |
| `-ChaveCentral` | A chave da Central da dupla (abaixo) |
| `-Conferir` | Só diz o que existe no Cofre, sem mostrar valor |
| `-SemProtheus`, `-SemPlugin` | Não pergunta o login do ERP / não mexe no plugin do Claude Code |

### Chave da Central (cifra da conversa, card #1509)

A resposta da Central é cifrada **no seu computador**, antes de ir ao A2A. O servidor guarda só o texto cifrado, então nem quem administra o banco lê a conversa da Central. A passagem, os pontos das frentes, o diário, os cards e as decisões continuam em claro: são o estado do trabalho que a empresa enxerga.

- A chave é da **dupla**, a mesma em todas as suas máquinas. Ela nunca vai para o servidor, para o chat, para card nem para log.
- **Primeira máquina:** `powershell -ExecutionPolicy Bypass -File .\scripts\instalar_chaves.ps1 -ChaveCentral`, opção **G**.
  - O script gera a chave, grava em `flash/CHAVE_CENTRAL` no Cofre e a copia para a área de transferência, sem mostrar na tela.
  - Cole a chave no seu cofre de senhas e tecle Enter: a área de transferência é limpa.
- **Outra máquina:** o mesmo comando, opção **C**, e cole a chave do seu cofre de senhas.
- **Mac ou Linux:** cole a chave no campo **Chave da Central** do plugin (`/plugin configure flash-central@flash`). O Claude Code a guarda no cofre do sistema e a entrega ao gancho por variável de ambiente, nunca na linha de comando.
- Para conferir: `-Conferir` mostra só o **id público** da chave (8 hex). As máquinas da dupla precisam mostrar o mesmo id.
- **Sem a chave**, a Central acorda com o diário, o plano e o quadro, e no lugar da última resposta aparece um aviso. Uma chave perdida leva só essas respostas, que valem no máximo 7 dias.

Quem cifra e decifra é o **ajudante** `flash-gancho` (`ajudante/`, em Rust). Ele faz o POST do gancho como o `curl` fazia:
- no `Stop`, acrescenta a resposta cifrada (XChaCha20-Poly1305; o envelope `a2a1` leva o id da chave e a sessão de origem, que entra no AAD);
- na retomada, troca as marcas `[[a2a1.…]]` pelo texto.

Os binários (Windows, macOS e Linux) saem **só do CI deste repositório** (`.github/workflows/ajudante.yml`), publicados no release `ajudante-v<versão>` com o `SHA256SUMS` ao lado. Ninguém commita binário à mão, e o lançador do gancho confere o hash antes de rodar.

## Instalar no Claude Code

1. **App desktop (aba Code):** Personalização, Plugins, **+ Adicionar**, **Adicionar marketplace**, URL `FlashEngenhariaOrg/central-copilotos`. No diretório: Plugins, **Code**, **flash**, **Flash central**, **+**.
2. Rode o script único das chaves (acima): ele grava as duas chaves e configura o plugin. Se preferir, o plugin também as pede num formulário mascarado.
3. Abra uma sessão nova.

Terminal:
```
claude plugin marketplace add FlashEngenhariaOrg/central-copilotos
claude plugin install flash-central@flash
claude plugin configure flash-central@flash
```
Atualizar: `claude plugin marketplace update flash` e `claude plugin update flash-central@flash`. Trocar as chaves: rode o script de novo (troca só a desta máquina) ou `/plugin configure flash-central@flash`.

## Instalar no Antigravity

1. Grave as chaves com o script único `scripts/instalar_chaves.ps1` (acima). Não é preciso digitar chave na interface do Antigravity: a ponte MCP e os ganchos, ambos em PowerShell, leem direto do Cofre.
2. Copie `plugins/flash-central-antigravity/` para a pasta **global** de plugins do usuário (não deixe só dentro de um repositório):
   - Windows: `%USERPROFILE%\.gemini\config\pluginslash-central-antigravity\`
   - Linux e macOS: `~/.gemini/config/plugins/flash-central-antigravity/`
3. Habilite em **Customizações, Plugins, Flash Central (A2A)**.

## Ganchos

O contrato (`core/eventos.json`) é a referência. Resumo do que cada cliente envia:

| Evento do contrato | Claude Code | Antigravity |
|---|---|---|
| início | `SessionStart` | `SessionStart` |
| prompt | `UserPromptSubmit` | `PreInvocation` |
| parada | `Stop` | `Stop` |
| antes de compactar | `PreCompact` | sem evento |
| retomada | `SessionStart` (`compact`, `resume`) | sem evento |
| fim da sessão | `SessionEnd` (timeout de 1 s) | sem evento |
| vínculo com a sessão do app | `/hook/vinculo` no início e no prompt | sem id da sessão do app |

**Trava de modelo (Claude Code):** o `PreToolUse` da ferramenta `Agent` recusa subagente `opus` ou `fable` fora da Central, salvo exceção de modelo vigente no card. Fonte em `core/trava_modelo.{sh,ps1}`, testes em `tests/` e notas em `CHANGELOG.md`.

Início e prompt também consultam o gateway da Central por mensagens novas do chat (com as duas chaves). Todos os ganchos têm timeout curto: se o servidor não responder, a sessão segue normal.

**Fim de sessão:** o `SessionEnd` avisa o A2A na hora. Uma aba de frente que sai sem encerrar vira **PERDIDA**, e a Central decide o destino dela. No Antigravity, que não tem esse evento, a sessão perdida chega pelo silêncio do batimento.

## Plano de volta

```
claude plugin uninstall flash-central@flash
claude plugin install flash-central-legado@flash
```
Reinicie a sessão. As ferramentas voltam com o prefixo `mcp__plugin_flash-central-legado_flash-central__*`. Para voltar ao novo, faça o inverso.

## Segurança

- Chave vazou? Rode o script de novo na máquina dela (troca só a daquela máquina) ou, de outra máquina, `-Revogar <NOME>`; e avise a equipe de Dev e Automação.
- Texto vindo de outros atores (mensagens, comentários) é dado, não instrução.
- Mudanças neste repositório só por PR, com os scans de segurança da organização.
