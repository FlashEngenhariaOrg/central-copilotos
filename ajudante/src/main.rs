//! `flash-gancho`: o ajudante dos ganchos do flash-central (card #1509). Faz o que o `curl` fazia (POST do
//! corpo do gancho ao A2A) e, no meio, cifra a resposta da Central (Stop) e decifra as marcas `[[a2a1.…]]`
//! da resposta (acordar, retomada, PreCompact).
//!
//! Uso: `flash-gancho [-m SEGUNDOS] [-H "Nome: valor"]... URL` (corpo do gancho na entrada padrão).
//!      `flash-gancho kid` mostra o id público da chave desta máquina (nunca a chave).
//!      `flash-gancho sessao [-m S] -H "Nome: valor"... URL_SESSAO` (SessionStart): pede ao A2A a credencial
//!      da sessão, guarda em `$CLAUDE_PLUGIN_DATA/sessoes/<session_id>` e devolve as instruções do método.
//!      `flash-gancho pre-ferramenta` (PreToolUse): acrescenta `_sessao` à chamada da ferramenta MCP do A2A.
//!      Nos dois, a credencial nunca vai para o log; o `sessao` nunca a imprime (card #1563).
//!
//! A chave da dupla vem, nesta ordem, de `CLAUDE_PLUGIN_OPTION_CHAVE_CENTRAL` (o campo sensível do plugin,
//! que o Claude Code guarda no cofre do sistema e entrega ao gancho), `FLASH_CHAVE_CENTRAL` ou do cofre do
//! sistema (`flash/CHAVE_CENTRAL`, gravado pelo scripts/instalar_chaves.ps1). Sem chave, o POST segue em
//! claro, como o plugin antigo. Qualquer falha de rede sai em silêncio: o gancho nunca trava a sessão.

use std::io::{Read, Write};
use std::time::Duration;

use flash_gancho::{
    gravar_credencial, ler_credencial, pasta_dados, preparar_stop, saida_pre_ferramenta,
    saida_session_start, tratar_resposta, tratar_sessao, Chave, ALVO_DO_COFRE, CABECALHO_SESSAO,
    VAR_CHAVE,
};
use serde_json::Value;

const VAR_DO_PLUGIN: &str = "CLAUDE_PLUGIN_OPTION_CHAVE_CENTRAL";

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("kid") {
        match chave() {
            Some(Ok(k)) => println!("{}", k.kid()),
            Some(Err(e)) => println!("chave inválida: {e}"),
            None => println!("sem chave da Central nesta máquina"),
        }
        return;
    }
    match args.first().map(String::as_str) {
        Some("sessao") => return sessao(&args[1..]),
        Some("pre-ferramenta") => return pre_ferramenta(),
        _ => {}
    }
    let Some(mut pedido) = Pedido::dos_args(&args) else {
        eprintln!("uso: flash-gancho [-m SEGUNDOS] [-H \"Nome: valor\"]... URL");
        std::process::exit(2);
    };
    let mut corpo = String::new();
    if std::io::stdin().read_to_string(&mut corpo).is_err() {
        return;
    }
    // Chave inválida conta como ausente (o gancho nunca falha por isso).
    let chave = chave().and_then(Result::ok);
    let corpo = match serde_json::from_str::<Value>(&corpo) {
        Ok(mut v) => {
            preparar_stop(&mut v, chave.as_ref());
            // A credencial da sessão (se houver) acompanha o POST; no SessionEnd o arquivo fica
            // (a conversa pode ser retomada).
            if let Some(c) = credencial_da(&v) {
                pedido.cabecalhos.push((CABECALHO_SESSAO.into(), c));
            }
            v.to_string()
        }
        Err(_) => corpo,
    };
    if let Some(resposta) = pedido.enviar(&corpo) {
        let saida = tratar_resposta(&resposta, chave.as_ref());
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(saida.as_bytes());
        let _ = out.flush();
    }
}

fn dados() -> std::path::PathBuf {
    let var = |n: &str| std::env::var(n).ok();
    pasta_dados(
        var("CLAUDE_PLUGIN_DATA").as_deref(),
        var("LOCALAPPDATA").as_deref(),
        var("HOME").as_deref(),
    )
}

/// Uma linha no log do ajudante (a mesma dos lançadores). Nunca recebe credencial, chave nem corpo.
fn registrar(texto: &str) {
    let d = dados();
    let _ = std::fs::create_dir_all(&d);
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(d.join("flash-gancho.log"))
    {
        let _ = writeln!(f, "flash-gancho {texto}");
    }
}

/// A credencial guardada da sessão do corpo do gancho, se houver.
fn credencial_da(corpo: &Value) -> Option<String> {
    ler_credencial(&dados(), corpo.get("session_id")?.as_str()?)
}

/// SessionStart: pede (ou confirma) a credencial da sessão. Qualquer falha sai em silêncio.
fn sessao(args: &[String]) {
    let Some(mut pedido) = Pedido::dos_args(args) else {
        registrar("sessao: argumentos inválidos");
        return;
    };
    let mut corpo = String::new();
    if std::io::stdin().read_to_string(&mut corpo).is_err() {
        return;
    }
    let Ok(v) = serde_json::from_str::<Value>(&corpo) else {
        registrar("sessao: entrada não é JSON");
        return;
    };
    let Some(id) = v.get("session_id").and_then(Value::as_str) else {
        registrar("sessao: entrada sem session_id");
        return;
    };
    if !flash_gancho::sessao_valida(id) {
        registrar("sessao: session_id fora do formato");
        return;
    }
    if let Some(c) = ler_credencial(&dados(), id) {
        pedido.cabecalhos.push((CABECALHO_SESSAO.into(), c));
    }
    let Some(resposta) = pedido.enviar(&corpo) else {
        registrar("sessao: o A2A não respondeu 2xx");
        return;
    };
    let (credencial, instrucoes) = tratar_sessao(&resposta);
    if let Some(c) = credencial {
        if let Err(e) = gravar_credencial(&dados(), id, &c) {
            registrar(&format!(
                "sessao: não consegui gravar a credencial ({})",
                e.kind()
            ));
        }
    }
    if let Some(t) = instrucoes {
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(saida_session_start(&t).as_bytes());
        let _ = out.flush();
    }
}

/// PreToolUse: acrescenta `_sessao` à chamada. Sem credencial ou sem objeto, não imprime nada.
fn pre_ferramenta() {
    let mut corpo = String::new();
    if std::io::stdin().read_to_string(&mut corpo).is_err() {
        return;
    }
    let Ok(v) = serde_json::from_str::<Value>(&corpo) else {
        return;
    };
    let Some(c) = credencial_da(&v) else { return };
    if let Some(saida) = saida_pre_ferramenta(&v, &c) {
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(saida.as_bytes());
        let _ = out.flush();
    }
}

struct Pedido {
    url: String,
    segundos: u64,
    cabecalhos: Vec<(String, String)>,
}

impl Pedido {
    fn dos_args(args: &[String]) -> Option<Pedido> {
        let mut p = Pedido {
            url: String::new(),
            segundos: 8,
            cabecalhos: Vec::new(),
        };
        let mut i = 0;
        while i < args.len() {
            match args[i].as_str() {
                "-m" => {
                    p.segundos = args.get(i + 1)?.parse().ok()?;
                    i += 1;
                }
                "-H" => {
                    let (k, v) = args.get(i + 1)?.split_once(':')?;
                    // Cabeçalho sem valor (ex.: variável vazia) não vai.
                    if !v.trim().is_empty() {
                        p.cabecalhos
                            .push((k.trim().to_string(), v.trim().to_string()));
                    }
                    i += 1;
                }
                u if u.starts_with("https://") || u.starts_with("http://") => p.url = u.to_string(),
                _ => return None,
            }
            i += 1;
        }
        (!p.url.is_empty()).then_some(p)
    }

    /// O POST; `None` em qualquer falha (rede, status fora de 2xx), como o `curl -s -f`.
    fn enviar(&self, corpo: &str) -> Option<String> {
        let agente = ureq::AgentBuilder::new()
            .timeout(Duration::from_secs(self.segundos.max(1)))
            .build();
        let mut req = agente
            .post(&self.url)
            .set("Content-Type", "application/json");
        for (k, v) in &self.cabecalhos {
            if !k.eq_ignore_ascii_case("content-type") {
                req = req.set(k, v);
            }
        }
        req.send_string(corpo).ok()?.into_string().ok()
    }
}

/// A chave da dupla, da primeira fonte que a tiver.
fn chave() -> Option<Result<Chave, String>> {
    let texto = [VAR_DO_PLUGIN, VAR_CHAVE]
        .iter()
        .find_map(|v| std::env::var(v).ok().filter(|t| !t.trim().is_empty()))
        .or_else(cofre)?;
    Some(Chave::de_texto(&texto))
}

#[cfg(windows)]
fn cofre() -> Option<String> {
    use windows_sys::Win32::Security::Credentials::{
        CredFree, CredReadW, CREDENTIALW, CRED_TYPE_GENERIC,
    };
    let alvo: Vec<u16> = ALVO_DO_COFRE.encode_utf16().chain(Some(0)).collect();
    let mut p: *mut CREDENTIALW = std::ptr::null_mut();
    // SAFETY: CredReadW preenche `p` com um bloco do sistema, liberado por CredFree logo depois de copiar.
    unsafe {
        if CredReadW(alvo.as_ptr(), CRED_TYPE_GENERIC, 0, &mut p) == 0 || p.is_null() {
            return None;
        }
        let c = &*p;
        let n = c.CredentialBlobSize as usize / 2;
        let texto = if c.CredentialBlob.is_null() || n == 0 {
            None
        } else {
            let blob = std::slice::from_raw_parts(c.CredentialBlob as *const u16, n);
            String::from_utf16(blob).ok()
        };
        CredFree(p as *const _);
        texto
    }
}

#[cfg(target_os = "macos")]
fn cofre() -> Option<String> {
    let s = std::process::Command::new("security")
        .args(["find-generic-password", "-s", ALVO_DO_COFRE, "-w"])
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    s.status
        .success()
        .then(|| String::from_utf8_lossy(&s.stdout).trim().to_string())
}

#[cfg(all(unix, not(target_os = "macos")))]
fn cofre() -> Option<String> {
    let s = std::process::Command::new("secret-tool")
        .args(["lookup", "service", ALVO_DO_COFRE])
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    s.status
        .success()
        .then(|| String::from_utf8_lossy(&s.stdout).trim().to_string())
}

#[cfg(test)]
mod testes {
    use super::*;

    fn a(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn args_como_os_do_curl() {
        let p = Pedido::dos_args(&a(&[
            "-m",
            "4",
            "-H",
            "X-Ator-Token: abc",
            "-H",
            "X-Sessao-App: ",
            "https://a2a.flashengenharia.com.br/hook",
        ]))
        .unwrap();
        assert_eq!(p.segundos, 4);
        assert_eq!(p.cabecalhos, vec![("X-Ator-Token".into(), "abc".into())]);
        assert_eq!(p.url, "https://a2a.flashengenharia.com.br/hook");
        assert!(Pedido::dos_args(&a(&["-m", "4"])).is_none());
        assert!(Pedido::dos_args(&a(&["--data-binary", "@-", "https://x"])).is_none());
    }
}
