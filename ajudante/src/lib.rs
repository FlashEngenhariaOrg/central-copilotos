//! Cifra da resposta da Central no cliente (card #1509, entrega 2).
//!
//! * A chave é da dupla: 32 bytes em base64, no cofre do sistema de cada máquina (a mesma chave em
//!   todas). O servidor nunca a vê; o `kid` (8 hex do sha256 da chave) diz qual chave cifrou.
//! * Envelope: `a2a1.<kid>.<sessão de origem>.<nonce>.<cifra>`, em base64url sem preenchimento, com
//!   XChaCha20-Poly1305 (nonce de 24 bytes aleatório). O AAD é `a2a1|<kid>|<sessão de origem>`: a
//!   sessão vai dentro do envelope, porque quem decifra é uma sessão nova (a Central seguinte).
//! * No Stop, o ajudante acrescenta `last_assistant_message_cifrado` ao corpo; na retomada, troca cada
//!   marca `[[a2a1.…]]` que o A2A devolve pelo texto (ou por um aviso, sem a chave).

use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine;
use chacha20poly1305::aead::{Aead, AeadCore, KeyInit, OsRng, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use serde_json::Value;
use sha2::{Digest, Sha256};

pub const VERSAO: &str = "a2a1";
/// O campo que o A2A lê no Stop.
pub const CAMPO_CIFRADO: &str = "last_assistant_message_cifrado";
/// Onde a chave mora no cofre do sistema (e a variável que a substitui, para teste).
pub const ALVO_DO_COFRE: &str = "flash/CHAVE_CENTRAL";
pub const VAR_CHAVE: &str = "FLASH_CHAVE_CENTRAL";

/// A chave da dupla (32 bytes). Não implementa Debug nem Display: não vaza em log.
pub struct Chave([u8; 32]);

impl Chave {
    /// Lê a chave em base64 (padrão), como o instalar_chaves.ps1 grava.
    pub fn de_texto(t: &str) -> Result<Chave, String> {
        let b = STANDARD
            .decode(t.trim())
            .map_err(|_| "a chave da Central não é base64 válido".to_string())?;
        let b: [u8; 32] = b
            .try_into()
            .map_err(|_| "a chave da Central precisa ter 32 bytes".to_string())?;
        Ok(Chave(b))
    }

    /// O id público da chave: os 8 primeiros hex do sha256. Não revela a chave.
    pub fn kid(&self) -> String {
        Sha256::digest(self.0)
            .iter()
            .take(4)
            .map(|b| format!("{b:02x}"))
            .collect()
    }
}

fn aad(kid: &str, sessao: &str) -> Vec<u8> {
    format!("{VERSAO}|{kid}|{sessao}").into_bytes()
}

/// Cifra o texto da resposta da Central da sessão `sessao`.
pub fn cifrar(chave: &Chave, sessao: &str, texto: &str) -> String {
    let kid = chave.kid();
    let c = XChaCha20Poly1305::new((&chave.0).into());
    let nonce = XChaCha20Poly1305::generate_nonce(&mut OsRng);
    let cifra = c
        .encrypt(
            &nonce,
            Payload {
                msg: texto.as_bytes(),
                aad: &aad(&kid, sessao),
            },
        )
        .expect("XChaCha20-Poly1305 não falha ao cifrar");
    format!(
        "{VERSAO}.{kid}.{}.{}.{}",
        URL_SAFE_NO_PAD.encode(sessao),
        URL_SAFE_NO_PAD.encode(nonce),
        URL_SAFE_NO_PAD.encode(cifra)
    )
}

#[derive(Debug, PartialEq)]
pub enum Falha {
    SemChave,
    /// A chave desta máquina é outra (kid do envelope, kid local).
    OutraChave(String, String),
    /// Envelope malformado, adulterado ou de outra sessão.
    Invalido,
}

impl Falha {
    pub fn aviso(&self) -> String {
        match self {
            Falha::SemChave => "(resposta da Central cifrada: esta máquina não tem a chave da dupla; grave-a com scripts/instalar_chaves.ps1 -ChaveCentral, a mesma das outras máquinas)".into(),
            Falha::OutraChave(e, l) => format!("(resposta da Central cifrada com a chave {e}; esta máquina tem a chave {l}: grave a mesma chave da dupla com scripts/instalar_chaves.ps1 -ChaveCentral)"),
            Falha::Invalido => "(resposta da Central cifrada, mas não decifrou: o envelope veio adulterado ou corrompido)".into(),
        }
    }
}

/// Decifra o envelope. A sessão de origem vem do próprio envelope (entra no AAD).
pub fn decifrar(chave: Option<&Chave>, envelope: &str) -> Result<String, Falha> {
    let partes: Vec<&str> = envelope.split('.').collect();
    let [versao, kid, sessao, nonce, cifra] = partes.as_slice() else {
        return Err(Falha::Invalido);
    };
    if *versao != VERSAO {
        return Err(Falha::Invalido);
    }
    let chave = chave.ok_or(Falha::SemChave)?;
    let local = chave.kid();
    if *kid != local {
        return Err(Falha::OutraChave(kid.to_string(), local));
    }
    let sessao = URL_SAFE_NO_PAD
        .decode(sessao)
        .ok()
        .and_then(|s| String::from_utf8(s).ok())
        .ok_or(Falha::Invalido)?;
    let nonce = URL_SAFE_NO_PAD.decode(nonce).map_err(|_| Falha::Invalido)?;
    if nonce.len() != 24 {
        return Err(Falha::Invalido);
    }
    let cifra = URL_SAFE_NO_PAD.decode(cifra).map_err(|_| Falha::Invalido)?;
    let c = XChaCha20Poly1305::new((&chave.0).into());
    let claro = c
        .decrypt(
            XNonce::from_slice(&nonce),
            Payload {
                msg: &cifra,
                aad: &aad(kid, &sessao),
            },
        )
        .map_err(|_| Falha::Invalido)?;
    String::from_utf8(claro).map_err(|_| Falha::Invalido)
}

/// Troca cada marca `[[a2a1.…]]` do texto pelo texto decifrado (ou pelo aviso da falha).
pub fn trocar_marcas(texto: &str, chave: Option<&Chave>) -> String {
    let abre = format!("[[{VERSAO}.");
    let mut out = String::with_capacity(texto.len());
    let mut resto = texto;
    while let Some(i) = resto.find(&abre) {
        out.push_str(&resto[..i]);
        let depois = &resto[i + 2..];
        match depois.find("]]") {
            Some(f) => {
                let envelope = &depois[..f];
                out.push_str(&decifrar(chave, envelope).unwrap_or_else(|e| e.aviso()));
                resto = &depois[f + 2..];
            }
            None => {
                out.push_str(&resto[i..]);
                resto = "";
            }
        }
    }
    out.push_str(resto);
    out
}

/// Troca as marcas em todos os textos de um JSON (a resposta do gancho).
pub fn trocar_no_json(v: &mut Value, chave: Option<&Chave>) {
    match v {
        Value::String(s) if s.contains("[[a2a1.") => *s = trocar_marcas(s, chave),
        Value::Array(a) => a.iter_mut().for_each(|x| trocar_no_json(x, chave)),
        Value::Object(m) => m.values_mut().for_each(|x| trocar_no_json(x, chave)),
        _ => {}
    }
}

/// No Stop, acrescenta a resposta cifrada ao corpo (com a chave). Devolve se acrescentou.
pub fn preparar_stop(corpo: &mut Value, chave: Option<&Chave>) -> bool {
    let Some(chave) = chave else { return false };
    if corpo.get("hook_event_name").and_then(Value::as_str) != Some("Stop") {
        return false;
    }
    let sessao = corpo
        .get("session_id")
        .and_then(Value::as_str)
        .unwrap_or("");
    let msg = corpo
        .get("last_assistant_message")
        .and_then(Value::as_str)
        .unwrap_or("");
    if sessao.is_empty() || msg.trim().is_empty() {
        return false;
    }
    let e = cifrar(chave, sessao, msg);
    corpo[CAMPO_CIFRADO] = Value::String(e);
    true
}

/// A resposta do A2A com as marcas trocadas: JSON continua JSON; texto (PreCompact) continua texto.
pub fn tratar_resposta(corpo: &str, chave: Option<&Chave>) -> String {
    if !corpo.contains("[[a2a1.") {
        return corpo.to_string();
    }
    match serde_json::from_str::<Value>(corpo) {
        Ok(mut v) if v.is_object() || v.is_array() => {
            trocar_no_json(&mut v, chave);
            v.to_string()
        }
        _ => trocar_marcas(corpo, chave),
    }
}

// ---------------------------------------------------------------------------------------------------
// Credencial da sessão (card #1563): o A2A emite uma credencial por sessão no SessionStart; o ajudante a
// guarda em `$CLAUDE_PLUGIN_DATA/sessoes/<session_id>`, manda no cabeçalho `X-A2A-Sessao` dos POSTs ao
// /hook e acrescenta `_sessao` a cada chamada das ferramentas MCP do A2A (gancho PreToolUse).
// A credencial nunca vai para a saída padrão do `sessao`, nem para o log.
// ---------------------------------------------------------------------------------------------------

/// O cabeçalho que leva a credencial ao A2A.
pub const CABECALHO_SESSAO: &str = "X-A2A-Sessao";
/// O argumento extra de cada chamada de ferramenta MCP.
pub const CAMPO_SESSAO: &str = "_sessao";

/// O id da sessão só entra num caminho se for `[A-Za-z0-9_-]`, de 1 a 200 caracteres.
pub fn sessao_valida(id: &str) -> bool {
    (1..=200).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// Formato da credencial: `^fls_[a-z0-9]{8}\.[A-Za-z0-9_-]{43}$`.
pub fn credencial_valida(c: &str) -> bool {
    let Some(resto) = c.strip_prefix("fls_") else {
        return false;
    };
    let Some((curto, longo)) = resto.split_once('.') else {
        return false;
    };
    curto.len() == 8
        && curto
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        && longo.len() == 43
        && longo
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// A pasta de dados do plugin: `CLAUDE_PLUGIN_DATA`; sem ela, a mesma regra dos lançadores
/// (`%LOCALAPPDATA%\flash-central` no Windows, `$HOME/.flash-central` nos demais, `/tmp` por último).
pub fn pasta_dados(
    plugin_data: Option<&str>,
    local_app_data: Option<&str>,
    home: Option<&str>,
) -> std::path::PathBuf {
    use std::path::PathBuf;
    let nao_vazio = |o: Option<&str>| o.filter(|t| !t.trim().is_empty()).map(PathBuf::from);
    if let Some(p) = nao_vazio(plugin_data) {
        return p;
    }
    if cfg!(windows) {
        if let Some(p) = nao_vazio(local_app_data) {
            return p.join("flash-central");
        }
    }
    nao_vazio(home)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
        .join(".flash-central")
}

/// O arquivo da credencial da sessão; `None` se o id não for válido (nunca monta caminho com id solto).
pub fn caminho_credencial(dados: &std::path::Path, sessao: &str) -> Option<std::path::PathBuf> {
    sessao_valida(sessao).then(|| dados.join("sessoes").join(sessao))
}

/// Grava a credencial por arquivo temporário + renomeação (atômico); no Unix, com modo 0600.
pub fn gravar_credencial(
    dados: &std::path::Path,
    sessao: &str,
    credencial: &str,
) -> std::io::Result<()> {
    use std::io::Write;
    let invalido = |m: &str| std::io::Error::new(std::io::ErrorKind::InvalidInput, m.to_string());
    if !credencial_valida(credencial) {
        return Err(invalido("credencial fora do formato"));
    }
    let destino = caminho_credencial(dados, sessao).ok_or_else(|| invalido("sessão inválida"))?;
    let pasta = destino.parent().ok_or_else(|| invalido("sem pasta"))?;
    std::fs::create_dir_all(pasta)?;
    let temp = pasta.join(format!(".{sessao}.{}.tmp", std::process::id()));
    let mut o = std::fs::OpenOptions::new();
    o.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        o.mode(0o600);
    }
    let r = o.open(&temp).and_then(|mut f| {
        f.write_all(credencial.as_bytes())?;
        f.sync_all()
    });
    let r = r.and_then(|_| std::fs::rename(&temp, &destino));
    if r.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    r
}

/// Lê a credencial guardada da sessão (só se o id e o conteúdo estiverem no formato).
pub fn ler_credencial(dados: &std::path::Path, sessao: &str) -> Option<String> {
    let t = std::fs::read_to_string(caminho_credencial(dados, sessao)?).ok()?;
    let t = t.trim();
    credencial_valida(t).then(|| t.to_string())
}

/// O que interessa da resposta do `/sessao`: (credencial nova, instruções do método).
pub fn tratar_sessao(corpo: &str) -> (Option<String>, Option<String>) {
    let Ok(v) = serde_json::from_str::<Value>(corpo) else {
        return (None, None);
    };
    let cred = v
        .get("credencial")
        .and_then(Value::as_str)
        .filter(|c| credencial_valida(c))
        .map(str::to_string);
    let instrucoes = v
        .pointer("/metodo/instrucoes")
        .and_then(Value::as_str)
        .filter(|t| !t.trim().is_empty())
        .map(str::to_string);
    (cred, instrucoes)
}

/// A saída do SessionStart: as instruções do método como contexto adicional.
pub fn saida_session_start(instrucoes: &str) -> String {
    serde_json::json!({"hookSpecificOutput": {
        "hookEventName": "SessionStart",
        "additionalContext": instrucoes
    }})
    .to_string()
}

/// A saída do PreToolUse: o `tool_input` original com `_sessao` acrescentado. `None` se o `tool_input`
/// não for um objeto.
pub fn saida_pre_ferramenta(corpo: &Value, credencial: &str) -> Option<String> {
    let mut entrada = corpo.get("tool_input")?.as_object()?.clone();
    entrada.insert(CAMPO_SESSAO.into(), Value::String(credencial.into()));
    Some(
        serde_json::json!({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "updatedInput": entrada
        }})
        .to_string(),
    )
}

#[cfg(test)]
mod testes {
    use super::*;
    use serde_json::json;

    fn chave(b: u8) -> Chave {
        Chave([b; 32])
    }

    #[test]
    fn ida_e_volta_com_a_sessao_de_origem_dentro_do_envelope() {
        let k = chave(1);
        let e = cifrar(
            &k,
            "sessao-de-origem",
            "Plano da noite: subir o #112. Ação!",
        );
        assert!(e.starts_with(&format!("a2a1.{}.", k.kid())));
        assert!(!e.contains("Plano"));
        // decifrar não depende da sessão que decifra: ela está no envelope
        assert_eq!(
            decifrar(Some(&k), &e).unwrap(),
            "Plano da noite: subir o #112. Ação!"
        );
        // dois envelopes do mesmo texto diferem (nonce aleatório)
        assert_ne!(
            e,
            cifrar(
                &k,
                "sessao-de-origem",
                "Plano da noite: subir o #112. Ação!"
            )
        );
    }

    #[test]
    fn forma_bate_com_o_que_o_a2a_aceita() {
        let e = cifrar(&chave(2), "s1", "x");
        let p: Vec<&str> = e.split('.').collect();
        assert_eq!(p.len(), 5);
        assert_eq!(p[1].len(), 8);
        assert_eq!(p[3].len(), 32);
        assert!(p[4].len() >= 22);
        assert!(e
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.')));
    }

    #[test]
    fn chave_errada_sem_chave_e_adulterado() {
        let e = cifrar(&chave(1), "s1", "segredo");
        let outra = chave(9);
        assert_eq!(
            decifrar(Some(&outra), &e),
            Err(Falha::OutraChave(chave(1).kid(), outra.kid()))
        );
        assert_eq!(decifrar(None, &e), Err(Falha::SemChave));
        // trocar a sessão de origem quebra o AAD
        let p: Vec<&str> = e.split('.').collect();
        let outra_sessao = format!(
            "{}.{}.{}.{}.{}",
            p[0],
            p[1],
            URL_SAFE_NO_PAD.encode("s2"),
            p[3],
            p[4]
        );
        assert_eq!(
            decifrar(Some(&chave(1)), &outra_sessao),
            Err(Falha::Invalido)
        );
        assert_eq!(decifrar(Some(&chave(1)), "a2a1.x"), Err(Falha::Invalido));
    }

    #[test]
    fn troca_as_marcas_no_texto_e_no_json() {
        let k = chave(3);
        let e = cifrar(&k, "s1", "linha 1\n\"aspas\"");
        let texto = format!("Última resposta da Central (q): [[{e}]]\nfim");
        assert_eq!(
            trocar_marcas(&texto, Some(&k)),
            "Última resposta da Central (q): linha 1\n\"aspas\"\nfim"
        );
        // sem a chave, o aviso no lugar; o resto do texto fica
        let sem = trocar_marcas(&texto, None);
        assert!(
            sem.contains("esta máquina não tem a chave da dupla"),
            "{sem}"
        );
        assert!(!sem.contains("a2a1."), "{sem}");
        // JSON continua JSON válido mesmo com aspas e quebras no texto decifrado
        let corpo = json!({"hookSpecificOutput": {"additionalContext": texto}}).to_string();
        let r: Value = serde_json::from_str(&tratar_resposta(&corpo, Some(&k))).unwrap();
        assert_eq!(
            r["hookSpecificOutput"]["additionalContext"],
            "Última resposta da Central (q): linha 1\n\"aspas\"\nfim"
        );
        // PreCompact é texto puro
        assert!(tratar_resposta(&texto, Some(&k)).contains("linha 1"));
        // sem marca, nada muda; marca sem fechamento fica como está
        assert_eq!(tratar_resposta("{}", Some(&k)), "{}");
        assert_eq!(trocar_marcas("[[a2a1.abc", Some(&k)), "[[a2a1.abc");
    }

    #[test]
    fn stop_ganha_a_resposta_cifrada_so_com_chave() {
        let k = chave(4);
        let mut corpo =
            json!({"hook_event_name": "Stop", "session_id": "s1", "last_assistant_message": "oi"});
        assert!(!preparar_stop(&mut corpo, None));
        assert!(corpo.get(CAMPO_CIFRADO).is_none());
        assert!(preparar_stop(&mut corpo, Some(&k)));
        let e = corpo[CAMPO_CIFRADO].as_str().unwrap();
        assert_eq!(decifrar(Some(&k), e).unwrap(), "oi");
        let mut outro =
            json!({"hook_event_name": "UserPromptSubmit", "session_id": "s1", "prompt": "oi"});
        assert!(!preparar_stop(&mut outro, Some(&k)));
        let mut vazio =
            json!({"hook_event_name": "Stop", "session_id": "s1", "last_assistant_message": " "});
        assert!(!preparar_stop(&mut vazio, Some(&k)));
    }

    #[test]
    fn chave_em_texto() {
        let t = STANDARD.encode([7u8; 32]);
        assert_eq!(
            Chave::de_texto(&format!(" {t}\n")).unwrap().kid(),
            chave(7).kid()
        );
        assert!(Chave::de_texto("curta").is_err());
        assert!(Chave::de_texto(&STANDARD.encode([1u8; 16])).is_err());
        assert_eq!(chave(7).kid().len(), 8);
    }
    // 56 caracteres depois do ponto: longo demais.
    const CRED: &str = "fls_ab12cd34.ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq_";

    fn cred_ok() -> String {
        format!("fls_ab12cd34.{}", &"A1_-".repeat(11)[..43])
    }

    #[test]
    fn id_de_sessao_estrito() {
        assert!(sessao_valida("abc-DEF_123"));
        assert!(sessao_valida(&"a".repeat(200)));
        assert!(!sessao_valida(""));
        assert!(!sessao_valida(&"a".repeat(201)));
        for ruim in ["../x", "a/b", "a\\b", "a.b", "a b", "á", "a\0b", ".."] {
            assert!(!sessao_valida(ruim), "{ruim}");
        }
    }

    #[test]
    fn formato_da_credencial() {
        assert!(credencial_valida(&cred_ok()));
        assert!(!credencial_valida(CRED));
        assert!(!credencial_valida("fls_AB12CD34.".to_string().as_str()));
        assert!(!credencial_valida(&cred_ok().replace("fls_", "flx_")));
        assert!(!credencial_valida(
            &cred_ok().replace("ab12cd34", "ab12cd3")
        ));
        assert!(!credencial_valida(
            &cred_ok().replace("ab12cd34", "AB12CD34")
        ));
        assert!(!credencial_valida(&format!("{}x", cred_ok())));
        assert!(!credencial_valida(&format!("{}\n", cred_ok())));
        assert!(!credencial_valida(&cred_ok().replace('A', "+")));
    }

    #[test]
    fn caminho_e_pasta_de_dados() {
        let d = std::path::Path::new("dados");
        assert_eq!(
            caminho_credencial(d, "s-1"),
            Some(d.join("sessoes").join("s-1"))
        );
        assert_eq!(caminho_credencial(d, "../s"), None);
        assert_eq!(
            pasta_dados(Some("/p"), Some("/l"), Some("/h")),
            std::path::PathBuf::from("/p")
        );
        assert_eq!(
            pasta_dados(Some(" "), None, Some("/h")),
            std::path::PathBuf::from("/h").join(".flash-central")
        );
        assert_eq!(
            pasta_dados(None, None, None),
            std::path::PathBuf::from("/tmp").join(".flash-central")
        );
    }

    #[test]
    fn guarda_e_le_a_credencial() {
        let d = std::env::temp_dir().join(format!("fg-teste-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        assert_eq!(ler_credencial(&d, "s1"), None);
        gravar_credencial(&d, "s1", &cred_ok()).unwrap();
        assert_eq!(ler_credencial(&d, "s1"), Some(cred_ok()));
        // sobrescreve e não deixa temporário
        gravar_credencial(&d, "s1", &cred_ok().replace("ab12", "zz99")).unwrap();
        assert_eq!(
            ler_credencial(&d, "s1"),
            Some(cred_ok().replace("ab12", "zz99"))
        );
        assert_eq!(std::fs::read_dir(d.join("sessoes")).unwrap().count(), 1);
        assert!(gravar_credencial(&d, "../s1", &cred_ok()).is_err());
        assert!(gravar_credencial(&d, "s2", "lixo").is_err());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let m = std::fs::metadata(d.join("sessoes").join("s1")).unwrap();
            assert_eq!(m.permissions().mode() & 0o777, 0o600);
        }
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn resposta_do_sessao() {
        let c = cred_ok();
        let corpo = json!({"sessao": {}, "metodo": {"id": "m", "instrucoes": "Siga o método."},
            "credencial": c, "nova": true, "reemitida": false})
        .to_string();
        assert_eq!(
            tratar_sessao(&corpo),
            (Some(c), Some("Siga o método.".to_string()))
        );
        let mantida = json!({"metodo": {"instrucoes": "  "}, "credencial": null}).to_string();
        assert_eq!(tratar_sessao(&mantida), (None, None));
        let ruim = json!({"credencial": "lixo"}).to_string();
        assert_eq!(tratar_sessao(&ruim), (None, None));
        assert_eq!(tratar_sessao("não é json"), (None, None));
    }

    #[test]
    fn saidas_dos_ganchos() {
        let s: Value = serde_json::from_str(&saida_session_start("oi \"você\"")).unwrap();
        assert_eq!(s["hookSpecificOutput"]["hookEventName"], "SessionStart");
        assert_eq!(s["hookSpecificOutput"]["additionalContext"], "oi \"você\"");

        let c = cred_ok();
        let corpo = json!({"session_id": "s", "tool_input": {"a": 1, "b": {"c": [1, 2]}}});
        let s: Value = serde_json::from_str(&saida_pre_ferramenta(&corpo, &c).unwrap()).unwrap();
        assert_eq!(s["hookSpecificOutput"]["hookEventName"], "PreToolUse");
        assert_eq!(
            s["hookSpecificOutput"]["updatedInput"],
            json!({"a": 1, "b": {"c": [1, 2]}, "_sessao": c})
        );
        assert!(saida_pre_ferramenta(&json!({"tool_input": "texto"}), &c).is_none());
        assert!(saida_pre_ferramenta(&json!({"tool_input": [1]}), &c).is_none());
        assert!(saida_pre_ferramenta(&json!({}), &c).is_none());
    }
}
