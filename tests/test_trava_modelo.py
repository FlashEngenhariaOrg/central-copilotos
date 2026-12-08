"""Decisão da trava de modelo (PreToolUse da ferramenta Agent) contra um A2A de mentira local.

Roda os dois lançadores que existirem na máquina (sh e PowerShell) e, com o sh, o comando do hooks.json.
    python -m unittest discover -s tests -v
"""
import json, os, pathlib, shutil, subprocess, threading, unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RAIZ = pathlib.Path(__file__).resolve().parent.parent
PLUGIN = RAIZ / "plugins" / "flash-central"
CENTRAL, FRENTE, FRENTE_COM_EXCECAO, AVULSA = "s-central", "s-frente", "s-excecao", "s-avulsa"
CARDS = {FRENTE: "central:card/10", FRENTE_COM_EXCECAO: "central:card/20"}
pedidos = []


class A2A(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        corpo = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        pedidos.append((self.path, corpo, self.headers.get("X-Ator-Token")))
        if self.path == "/hook":
            s = corpo["session_id"]
            if s == CENTRAL:
                # O texto da Central cita frentes: o marcador dela tem de vencer.
                texto = ("Ao resumir esta conversa, preserve: o papel desta aba (a Central da dupla), o "
                         "sessao_id. esta aba é a frente central:card/10 (sessao_id x)")
            elif s in CARDS:
                texto = (f"Ao resumir esta conversa, preserve: esta aba é a frente {CARDS[s]} "
                         f"(sessao_id {s}), o passo do plano.")
            else:
                texto = "{}" if s == "s-vazio-json" else ""
            return self.responder(texto)
        frente = corpo["params"]["arguments"]["frente"]
        excecoes = []
        if frente == CARDS[FRENTE_COM_EXCECAO]:
            excecoes = [{"desde": "x", "frente": frente, "modelo": "Opus", "motivo": "a } e ] no motivo", "por": "y"}]
        dados = {"aviso": "dado", "excecoes": excecoes, "padroes": [{"modelo": "Opus", "papel": "DECIDE"}]}
        texto = json.dumps(dados, separators=(",", ":"))
        self.responder(json.dumps({"jsonrpc": "2.0", "id": 1, "result": {"content": [{"type": "text", "text": texto}]}}))

    def responder(self, texto):
        b = texto.encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)


def achar_sh():
    if os.name == "nt":  # o sh do Git, não o bash do WSL
        git = shutil.which("git")
        for base in pathlib.Path(git).parents if git else []:
            if (base / "usr" / "bin" / "sh.exe").exists():
                return str(base / "bin" / "sh.exe")
        return None
    return shutil.which("sh")


SH = achar_sh()
PS = shutil.which("powershell") if os.name == "nt" else None


def entrada(sessao, **tool_input):
    tool_input.setdefault("description", "d")
    tool_input.setdefault("prompt", 'texto com "model":"opus" e "subagent_type":"fork" dentro')
    return json.dumps({"session_id": sessao, "hook_event_name": "PreToolUse", "tool_name": "Agent",
                       "tool_input": tool_input}, separators=(",", ":"))


class Servidor:
    @classmethod
    def setUpClass(cls):
        cls.servidor = ThreadingHTTPServer(("127.0.0.1", 0), A2A)
        threading.Thread(target=cls.servidor.serve_forever, daemon=True).start()
        cls.url = f"http://127.0.0.1:{cls.servidor.server_port}"

    @classmethod
    def tearDownClass(cls):
        cls.servidor.shutdown()
        cls.servidor.server_close()

    def rodar(self, corpo, url=None):
        pedidos.clear()
        amb = dict(os.environ, CLAUDE_PLUGIN_OPTION_ATOR_TOKEN="chave-de-teste", NO_PROXY="127.0.0.1")
        r = subprocess.run(self.comando(url or self.url), input=corpo.encode(), capture_output=True,
                           env=amb, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr.decode(errors="replace"))
        saida = r.stdout.decode("utf-8").strip()
        if not saida:
            return None
        h = json.loads(saida)["hookSpecificOutput"]
        self.assertEqual((h["hookEventName"], h["permissionDecision"]), ("PreToolUse", "deny"))
        return h["permissionDecisionReason"]


class Casos(Servidor):
    def test_aba_pede_opus_ou_fable_e_e_negada(self):
        for sessao in (FRENTE, AVULSA, "s-vazio-json"):
            for modelo in ("opus", "fable", "claude-opus-5-5"):
                motivo = self.rodar(entrada(sessao, model=modelo))
                self.assertIsNotNone(motivo, (sessao, modelo))
                self.assertIn("sonnet ou haiku", motivo)
                self.assertIn("modelo_excecao", motivo)
                self.assertIn("Exceção", motivo)
                self.assertNotIn("não respondeu", motivo)

    def test_central_pede_opus_e_fable_e_passa(self):
        for modelo in ("opus", "fable"):
            self.assertIsNone(self.rodar(entrada(CENTRAL, model=modelo)))
            self.assertEqual(pedidos[0][2], "chave-de-teste")

    def test_sonnet_haiku_e_sem_modelo_passam_sem_consulta(self):
        for extra in ({"model": "sonnet"}, {"model": "haiku"}, {}):
            self.assertIsNone(self.rodar(entrada(AVULSA, **extra)))
            self.assertEqual(pedidos, [])

    def test_fork_passa(self):
        self.assertIsNone(self.rodar(entrada(AVULSA, subagent_type="fork", model="opus")))
        self.assertEqual(pedidos, [])

    def test_excecao_vigente_passa_so_ate_o_modelo_dela(self):
        self.assertIsNone(self.rodar(entrada(FRENTE_COM_EXCECAO, model="opus")))
        self.assertIsNotNone(self.rodar(entrada(FRENTE_COM_EXCECAO, model="fable")))

    def test_a2a_fora_do_ar_recusa_so_opus_e_fable(self):
        morto = "http://127.0.0.1:9"
        for sessao in (AVULSA, CENTRAL):
            for modelo in ("opus", "fable"):
                self.assertIn("não respondeu", self.rodar(entrada(sessao, model=modelo), morto))
        self.assertIsNone(self.rodar(entrada(AVULSA, model="sonnet"), morto))
        self.assertIsNone(self.rodar(entrada(AVULSA, subagent_type="fork"), morto))


@unittest.skipUnless(SH, "sem sh")
class Sh(Casos, unittest.TestCase):
    def comando(self, url):
        return [SH, (PLUGIN / "scripts" / "trava_modelo.sh").as_posix(), url]


@unittest.skipUnless(PS, "sem powershell")
class PowerShell(Casos, unittest.TestCase):
    def comando(self, url):
        return [PS, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                str(PLUGIN / "scripts" / "trava_modelo.ps1"), url]


class Registro(Servidor, unittest.TestCase):
    """O comando poliglota do hooks.json, em cada shell que o Claude Code usa."""

    def test_comando_do_hooks_json(self):
        hooks = json.loads((PLUGIN / "hooks" / "hooks.json").read_text(encoding="utf-8"))["hooks"]
        (item,) = hooks["PreToolUse"]
        self.assertEqual(item["matcher"], "Agent|Task")
        bruto = item["hooks"][0]["command"]
        shells = ([[SH, "-c"]] if SH else []) + ([[PS, "-NoProfile", "-Command"]] if PS else [])
        for shell in shells:
            texto = bruto.replace("${CLAUDE_PLUGIN_ROOT}", PLUGIN.as_posix())
            texto = texto.replace("https://a2a.flashengenharia.com.br", self.url)
            self.comando = lambda url, s=shell, t=texto: s + [t]
            self.assertIsNotNone(self.rodar(entrada(AVULSA, model="opus")), shell)
            self.assertIsNone(self.rodar(entrada(CENTRAL, model="opus")), shell)
            self.assertIsNone(self.rodar(entrada(AVULSA, model="sonnet")), shell)


if __name__ == "__main__":
    unittest.main()
