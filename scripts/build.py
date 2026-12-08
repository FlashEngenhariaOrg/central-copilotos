#!/usr/bin/env python3
"""Gera (ou confere, com --check) tudo o que os plugins herdam do núcleo em core/.

Fonte única: VERSION, core/eventos.json, core/gancho.ps1, core/skill/SKILL.md e core/skills/<nome>/SKILL.md.
Gerados (não edite à mão): hooks de cada cliente, versão nos plugin.json, scripts/ do Antigravity e a skill
de cada plugin. `--check` não escreve nada e sai com erro se algo divergir (usado no CI).
"""
import json, pathlib, shutil, sys

RAIZ = pathlib.Path(__file__).resolve().parent.parent
CHECK = "--check" in sys.argv
erros = []


def ler_json(p):
    return json.loads((RAIZ / p).read_text(encoding="utf-8"))


def dump(obj):
    return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"


VERSAO = (RAIZ / "VERSION").read_text(encoding="utf-8").strip()
C = ler_json("core/eventos.json")


def envios(nome_logico, cliente):
    return [e for e in C["eventos"][nome_logico]["envios"] if cliente in e.get("so_clientes", [cliente])]


def cab_a2a(cliente):
    return {k: v.replace("{{versao}}", VERSAO).replace("{{cliente}}", cliente) for k, v in C["cabecalhos_a2a"].items()}


# Gancho poliglota (#1509): o mesmo texto roda em sh (macOS e Linux), no Git Bash e no PowerShell (o shell do
# Claude Code no Windows sem Git Bash). O sh lê até o `exit`; o PowerShell joga a 1ª linha fora (--% até o |)
# e pula o bloco <# … #>. Cada lançador falha aberto para o curl.
def comando_poliglota(script, args, ps_args=None):
    # ps_args: argumentos do PowerShell quando diferem dos do sh (#1563).
    ps_args = args if ps_args is None else ps_args
    raiz = "${CLAUDE_PLUGIN_ROOT}/scripts"
    return "\n".join([
        "echo --% >/dev/null;: ' | out-null",
        "<#'",
        f'sh "{raiz}/{script}.sh" {args}',
        "exit 0",
        "#>",
        f'powershell -NoProfile -ExecutionPolicy Bypass -File "{raiz}/{script}.ps1" {ps_args}',
        "exit 0",
    ])


def comando_ajudante(m, url, modo=True):
    # modo True: POST ao /hook; "sessao" e "pre-ferramenta": credencial da sessão (#1563).
    if modo == "sessao":
        return comando_poliglota("lancar", f"--sessao {m} {url}", f"-Sessao {m} {url}")
    if modo == "pre-ferramenta":
        return comando_poliglota("lancar", "--pre-ferramenta", "-PreFerramenta")
    return comando_poliglota("lancar", f"{m} {url}")


def hooks_claude():
    cliente = "claude-code"
    saida = {}
    for logico, evento in C["clientes"][cliente]["mapa"].items():
        def_ = C["eventos"][logico]
        for e in envios(logico, cliente):
            if e.get("ajudante") or e.get("trava_modelo"):
                url = C["destinos"][e["destino"]] if "destino" in e else ""
                if e.get("trava_modelo"):
                    comando = comando_poliglota("trava_modelo", url)
                else:
                    comando = comando_ajudante(e.get("m", 0), url, e["ajudante"])
                h = {"type": "command", "command": comando, "timeout": e["timeout"]}
                entrada = {"matcher": def_["matcher"], "hooks": [h]} if "matcher" in def_ else {"hooks": [h]}
                saida.setdefault(evento, []).append(entrada)
                continue
            args = ["-s", "-f", "-m", str(e["m"]), "-X", "POST", "-H", "Content-Type: application/json",
                    "-H", "X-Ator-Token: ${user_config.ator_token}"]
            if e["destino"] == "central":
                args += ["-H", "ApiKey: ${user_config.mcp_api_key}"]
            else:
                for k, v in cab_a2a(cliente).items():
                    args += ["-H", f"{k}: {v}"]
            if e["destino"] == "vinculo":
                args += ["--variable", "%CLAUDE_CODE_HOST_SESSION_ID=", "--expand-header",
                         "X-Sessao-App: {{CLAUDE_CODE_HOST_SESSION_ID}}"]
            args += ["--data-binary", "@-", C["destinos"][e["destino"]]]
            h = {"type": "command", "command": "curl", "args": args, "timeout": e["timeout"]}
            if e.get("assincrono"):
                h["async"] = True
            entrada = {"hooks": [h]}
            if "matcher" in def_:
                entrada = {"matcher": def_["matcher"], "hooks": [h]}
            saida.setdefault(evento, []).append(entrada)
    return {"hooks": saida}


def hooks_antigravity():
    cliente = "antigravity"
    saida = {}
    for logico, evento in C["clientes"][cliente]["mapa"].items():
        t = sum(e["timeout"] for e in envios(logico, cliente))
        saida[evento] = [{
            "type": "command",
            "command": f"powershell -NoProfile -ExecutionPolicy Bypass -File ./scripts/gancho.ps1 -Cliente {cliente} -Evento {evento}",
            "timeout": t,
        }]
    return {"flash-central-hooks": saida}


def plugin_json(p, atual):
    j = json.loads(atual)
    j["version"] = VERSAO
    return dump(j)


alvos = {}  # caminho relativo -> conteúdo (texto)
cl, ag = C["clientes"]["claude-code"]["plugin"], C["clientes"]["antigravity"]["plugin"]
alvos[f"{cl}/hooks/hooks.json"] = dump(hooks_claude())
alvos[f"{ag}/hooks.json"] = dump(hooks_antigravity())
alvos[f"{cl}/.claude-plugin/plugin.json"] = plugin_json(cl, (RAIZ / f"{cl}/.claude-plugin/plugin.json").read_text(encoding="utf-8"))
alvos[f"{ag}/plugin.json"] = plugin_json(ag, (RAIZ / f"{ag}/plugin.json").read_text(encoding="utf-8"))
skill = (RAIZ / "core/skill/SKILL.md").read_text(encoding="utf-8")
for p in (cl, ag):
    alvos[f"{p}/skills/central/SKILL.md"] = skill
# Skills extras (#1573): cada core/skills/<nome>/SKILL.md vai para os dois plugins com o mesmo nome.
for extra in sorted((RAIZ / "core/skills").glob("*/SKILL.md")):
    for p in (cl, ag):
        alvos[f"{p}/skills/{extra.parent.name}/SKILL.md"] = extra.read_text(encoding="utf-8")
alvos[f"{ag}/scripts/gancho.ps1"] = (RAIZ / "core/gancho.ps1").read_text(encoding="utf-8")
alvos[f"{ag}/scripts/eventos.json"] = (RAIZ / "core/eventos.json").read_text(encoding="utf-8")
alvos[f"{ag}/scripts/VERSION"] = VERSAO + "\n"
# O lançador do ajudante (#1509): o Claude Code instala só a pasta do plugin, então vai tudo para scripts/.
cargo = (RAIZ / "ajudante/Cargo.toml").read_text(encoding="utf-8")
versao_ajudante = next(l.split('"')[1] for l in cargo.splitlines() if l.startswith("version"))
for arq in ("lancar.sh", "lancar.ps1", "SHA256SUMS"):
    alvos[f"{cl}/scripts/{arq}"] = (RAIZ / "ajudante" / arq).read_text(encoding="utf-8").replace("\r\n", "\n")
for arq in ("trava_modelo.sh", "trava_modelo.ps1"):
    alvos[f"{cl}/scripts/{arq}"] = (RAIZ / "core" / arq).read_text(encoding="utf-8").replace("\r\n", "\n")
alvos[f"{cl}/scripts/AJUDANTE_VERSAO"] = versao_ajudante + "\n"
alvos[f"{cl}/scripts/VERSION"] = VERSAO + "\n"

# Coerência do contrato.
for nome, cli in C["clientes"].items():
    for logico in cli["mapa"]:
        if logico not in C["eventos"]:
            erros.append(f"{nome}: evento lógico desconhecido {logico}")
    for logico in cli.get("lacunas", []):
        if logico in cli["mapa"]:
            erros.append(f"{nome}: {logico} está em mapa e em lacunas")
mk = ler_json(".claude-plugin/marketplace.json")
for pl in mk["plugins"]:
    if not (RAIZ / pl["source"]).is_dir():
        erros.append(f"marketplace aponta para pasta inexistente: {pl['source']}")

for rel, conteudo in alvos.items():
    f = RAIZ / rel
    atual = f.read_bytes().decode("utf-8") if f.exists() else None
    if atual is not None:
        atual = atual.replace("\r\n", "\n")
    if atual != conteudo:
        if CHECK:
            erros.append(f"diverge do núcleo (rode scripts/build.py): {rel}")
        else:
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(conteudo.encode("utf-8"))
            print("gerado", rel)

if erros:
    print("\n".join(erros))
    sys.exit(1)
print(f"ok: núcleo {VERSAO}, {len(alvos)} arquivos conferidos" if CHECK else f"ok: núcleo {VERSAO}")
