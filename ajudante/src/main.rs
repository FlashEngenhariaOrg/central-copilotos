//! `flash-gancho`: o ajudante dos ganchos do flash-central (card #1509). Faz o que o `curl` fazia (POST do
//! corpo do gancho ao A2A) e, no meio, cifra a resposta da Central (Stop) e decifra as marcas `[[a2a1.…]]`
//! da resposta (acordar, retomada, PreCompact).
//!
//! Uso: `flash-gancho [-m SEGUNDOS] [-H "Nome: valor"]... URL` (corpo do gancho na entrada padrão).
//!      `flash-gancho kid` mostra o id público da chave desta máquina (nunca a chave).
//!
//! A chave da dupla vem, nesta ordem, de `CLAUDE_PLUGIN_OPTION_CHAVE_CENTRAL` (o campo sensível do plugin,
//! que o Claude Code guarda no cofre do sistema e entrega ao gancho), `FLASH_CHAVE_CENTRAL` ou do cofre do
//! sistema (`flash/CHAVE_CENTRAL`, gravado pelo scripts/instalar_chaves.ps1). Sem chave, o POST segue em
//! claro, como o plugin antigo. Qualquer falha de rede sai em silêncio: o gancho nunca trava a sessão.

use std::io::{Read, Write};
use std::time::Duration;

use flash_gancho::{preparar_stop, tratar_resposta, Chave, ALVO_DO_COFRE, VAR_CHAVE};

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
    let Some(pedido) = Pedido::dos_args(&args) else {
        eprintln!("uso: flash-gancho [-m SEGUNDOS] [-H \"Nome: valor\"]... URL");
        std::process::exit(2);
    };
    let mut corpo = String::new();
    if std::io::stdin().read_to_string(&mut corpo).is_err() {
        return;
    }
    // Chave inválida conta como ausente (o gancho nunca falha por isso).
    let chave = chave().and_then(Result::ok);
    let corpo = match serde_json::from_str::<serde_json::Value>(&corpo) {
        Ok(mut v) => {
            preparar_stop(&mut v, chave.as_ref());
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
