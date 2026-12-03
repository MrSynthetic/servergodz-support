//! ServerGodz Support additions.
//!
//! 1. Managed-connection lock. A ServerGodz client only accepts an incoming
//!    session when the controller presents a proof signed by the ServerGodz
//!    dashboard (servergodz.co.uk). Stock RustDesk cannot produce one, so it is
//!    refused, unless the dashboard has switched this device to
//!    "allow other RustDesk apps" (option `sg-allow-foreign` = "Y").
//!
//!    proof  = "v1:" + unix_ts + ":" + base64(ed25519_sign(message))
//!    message = "sgctl1|" + target_id + "|" + controller_id + "|" + challenge + "|" + unix_ts
//!
//!    `challenge` is the per-connection challenge this device sent in its
//!    `Hash` message, so a proof cannot be replayed on another connection.
//!    The private key never leaves the dashboard server; the controller (the
//!    owner's own ServerGodz Support app, signed in to the dashboard) asks for a
//!    proof each time it connects.
//!
//! 2. Enrollment. A personal download carries a one-time token (Android: an
//!    asset written by the dashboard; Windows/Linux: `sgenroll-<TOKEN>` in the
//!    file name). On first run the device registers itself with the dashboard,
//!    which links it to the customer's account and the access mode the customer
//!    chose (unattended or ask-every-time).

use base::message_proto::LoginRequest;
use hbb_common::{
    base64::{engine::general_purpose::STANDARD, Engine as _},
    config::{Config, LocalConfig},
    log,
    sodiumoxide::crypto::sign,
    tokio::time::Instant,
};
use serde_json::{json, Value};
use std::sync::Mutex;

/// Ed25519 public key of the ServerGodz dashboard (servergodz.co.uk).
const HUB_PUBLIC_KEY_B64: &str = "IEvFGuSNudsuiNL+NUarRJEDGuvaPD1IudG9WFGtqAE=";
/// How far a proof's timestamp may be from this device's clock.
const PROOF_MAX_SKEW_SECS: i64 = 15 * 60;

pub const OPTION_ALLOW_FOREIGN: &str = "sg-allow-foreign";
pub const OPTION_ENROLL_TOKEN: &str = "sg-enroll-token";
pub const OPTION_ENROLLED: &str = "sg-enrolled";
pub const OPTION_CUSTOMER_NAME: &str = "sg-customer-name";
pub const OPTION_ENROLL_FAILED: &str = "sg-enroll-failed";
/// Lets the app post help requests to the customer's support inbox.
pub const OPTION_DEVICE_TOKEN: &str = "sg-device-token";

fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn proof_message(target_id: &str, controller_id: &str, challenge: &str, ts: i64) -> String {
    format!("sgctl1|{target_id}|{controller_id}|{challenge}|{ts}")
}

fn hub_public_key() -> Option<sign::PublicKey> {
    let bytes = STANDARD.decode(HUB_PUBLIC_KEY_B64).ok()?;
    sign::PublicKey::from_slice(&bytes)
}

/// True when the dashboard has allowed stock RustDesk apps on this device.
pub fn foreign_allowed() -> bool {
    Config::get_option(OPTION_ALLOW_FOREIGN) == "Y"
}

/// Controlled side: may this login proceed?
pub fn login_allowed(lr: &LoginRequest, challenge: &str) -> bool {
    if foreign_allowed() {
        return true;
    }
    let ok = verify_proof(
        &lr.sg_controller_proof,
        &Config::get_id(),
        &lr.my_id,
        challenge,
    );
    if !ok {
        log::warn!(
            "ServerGodz: refused connection from {} ({}): no valid dashboard proof",
            lr.my_id,
            lr.my_platform
        );
    }
    ok
}

fn verify_proof(proof: &[u8], target_id: &str, controller_id: &str, challenge: &str) -> bool {
    let Ok(proof) = std::str::from_utf8(proof) else {
        return false;
    };
    let mut parts = proof.splitn(3, ':');
    let (Some("v1"), Some(ts), Some(sig)) = (parts.next(), parts.next(), parts.next()) else {
        return false;
    };
    let Ok(ts) = ts.parse::<i64>() else {
        return false;
    };
    if (now_secs() - ts).abs() > PROOF_MAX_SKEW_SECS {
        return false;
    }
    let Ok(sig) = STANDARD.decode(sig) else {
        return false;
    };
    let (Some(pk), Ok(sig)) = (hub_public_key(), sign::Signature::from_bytes(&sig)) else {
        return false;
    };
    let msg = proof_message(target_id, controller_id, challenge, ts);
    sign::verify_detached(&sig, msg.as_bytes(), &pk)
}

/// Controller side: ask the dashboard to sign this connection. Only works when
/// this app is signed in to the dashboard as a ServerGodz technician.
pub async fn fetch_controller_proof(target_id: &str, challenge: &str) -> Option<Vec<u8>> {
    let token = LocalConfig::get_option("access_token");
    if token.is_empty() {
        return None;
    }
    let api = crate::ui_interface::get_api_server();
    if api.is_empty() {
        return None;
    }
    let body = json!({
        "target_id": target_id,
        "controller_id": Config::get_id(),
        "challenge": challenge,
    });
    let fut = crate::post_request(
        format!("{api}/api/sg/proof"),
        body.to_string(),
        &format!("Authorization: Bearer {token}"),
    );
    match hbb_common::tokio::time::timeout(std::time::Duration::from_secs(8), fut).await {
        Ok(Ok(resp)) => {
            let v: Value = serde_json::from_str(&resp).ok()?;
            match v["proof"].as_str() {
                Some(p) if !p.is_empty() => Some(p.as_bytes().to_vec()),
                _ => {
                    log::warn!("ServerGodz: dashboard refused proof: {}", v["error"]);
                    None
                }
            }
        }
        Ok(Err(e)) => {
            log::warn!("ServerGodz: proof request failed: {e}");
            None
        }
        Err(_) => {
            log::warn!("ServerGodz: proof request timed out");
            None
        }
    }
}

/// Extracts an enrollment token from a file name such as
/// `ServerGodz-Support-sgenroll-AB12CD34EF56GH78 (1).exe`.
pub fn token_from_name(name: &str) -> Option<String> {
    let lower = name.to_ascii_lowercase();
    let start = lower.find("sgenroll-")? + "sgenroll-".len();
    let token: String = name[start..]
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric())
        .collect();
    if token.len() >= 16 && token.len() <= 64 {
        Some(token.to_ascii_uppercase())
    } else {
        None
    }
}

fn pending_token() -> Option<String> {
    let t = Config::get_option(OPTION_ENROLL_TOKEN);
    if !t.trim().is_empty() {
        return Some(t.trim().to_ascii_uppercase());
    }
    #[cfg(windows)]
    {
        let mut exe = std::env::current_exe()
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().to_string()))
            .unwrap_or_default();
        if let Ok(portable) = std::env::var(crate::common::PORTABLE_APPNAME_RUNTIME_ENV_KEY) {
            exe = portable;
        }
        if let Some(t) = token_from_name(&exe) {
            return Some(t);
        }
    }
    #[cfg(target_os = "linux")]
    if let Ok(appimage) = std::env::var("APPIMAGE") {
        if let Some(t) = token_from_name(&appimage) {
            return Some(t);
        }
    }
    None
}

lazy_static::lazy_static! {
    static ref LAST_ATTEMPT: Mutex<Option<Instant>> = Mutex::new(None);
}

/// Called from the dashboard sync loop. Registers this device with the
/// customer's account the first time a personal download runs.
pub async fn maybe_enroll(api: &str) {
    let Some(token) = pending_token() else {
        return;
    };
    if Config::get_option(OPTION_ENROLLED) == token
        || Config::get_option(OPTION_ENROLL_FAILED) == token
    {
        return;
    }
    let id = Config::get_id();
    if id.is_empty() {
        return;
    }
    {
        let mut last = LAST_ATTEMPT.lock().unwrap();
        if last.map_or(false, |t| t.elapsed().as_secs() < 60) {
            return;
        }
        *last = Some(Instant::now());
    }
    // The device chooses its own unattended password. It is sent once, over
    // HTTPS, to the dashboard, which stores it encrypted for the technician.
    let password = Config::get_auto_password(16);
    let mut info = crate::get_sysinfo();
    info["id"] = json!(id);
    info["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
    info["version"] = json!(crate::VERSION);
    info["token"] = json!(token);
    info["password"] = json!(password);
    info["salt"] = json!(Config::get_salt());
    let resp = match crate::post_request(format!("{api}/api/sg/enroll"), info.to_string(), "").await
    {
        Ok(r) => r,
        Err(e) => {
            log::warn!("ServerGodz: enrollment request failed: {e}");
            return;
        }
    };
    let Ok(v) = serde_json::from_str::<Value>(&resp) else {
        log::warn!("ServerGodz: enrollment: bad response");
        return;
    };
    if let Some(err) = v["error"].as_str() {
        log::warn!("ServerGodz: enrollment refused: {err}");
        if v["final"].as_bool() == Some(true) {
            // Token unknown, revoked or already used by another device: stop retrying.
            Config::set_option(OPTION_ENROLL_FAILED.to_owned(), token);
        }
        return;
    }
    // The password is always stored; whether it is accepted is decided by
    // approve-mode, which the dashboard can change later (customer's choice):
    // "password" = unattended, "click" = the customer must accept each time.
    if !Config::set_permanent_password(&password) {
        log::error!("ServerGodz: could not set the managed password");
        return;
    }
    let unattended = v["mode"].as_str() == Some("unattended");
    if unattended {
        Config::set_option("approve-mode".to_owned(), "password".to_owned());
        Config::set_option(
            "verification-method".to_owned(),
            "use-permanent-password".to_owned(),
        );
    } else {
        Config::set_option("approve-mode".to_owned(), "click".to_owned());
    }
    if let Some(name) = v["customer"].as_str() {
        Config::set_option(OPTION_CUSTOMER_NAME.to_owned(), name.to_owned());
    }
    if let Some(device_token) = v["device_token"].as_str() {
        Config::set_option(OPTION_DEVICE_TOKEN.to_owned(), device_token.to_owned());
    }
    Config::set_option(OPTION_ENROLLED.to_owned(), token);
    mark_customer_mode();
    log::info!(
        "ServerGodz: device enrolled ({})",
        if unattended { "unattended" } else { "attended" }
    );
}

/// A customer's device: linked to a ServerGodz account, or a personal download
/// about to link itself. It only shares its screen; it never connects out, so
/// the app hides the "Connect" side (desktop: compact ID/password window;
/// Android: opens on "Share screen" with a Help tab, no Connection tab).
pub fn is_customer_device() -> bool {
    let enrolled = |v: String| !v.is_empty();
    if enrolled(Config::get_option(OPTION_ENROLLED)) {
        return true;
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    if enrolled(crate::ui_interface::get_option(OPTION_ENROLLED)) {
        return true;
    }
    match pending_token() {
        Some(t) => Config::get_option(OPTION_ENROLL_FAILED) != t,
        None => false,
    }
}

/// Switches the core to incoming-only (no outgoing sessions) on customer devices.
pub fn mark_customer_mode() {
    if is_customer_device() {
        hbb_common::config::HARD_SETTINGS
            .write()
            .unwrap()
            .insert("conn-type".to_owned(), "incoming".to_owned());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_parsing() {
        assert_eq!(
            token_from_name("ServerGodz-Support-sgenroll-AB12CD34EF56GH78JK.exe").as_deref(),
            Some("AB12CD34EF56GH78JK")
        );
        assert_eq!(
            token_from_name(
                "C:\\Users\\x\\Downloads\\ServerGodz-Support-sgenroll-ab12cd34ef56gh78jk (1).exe"
            )
            .as_deref(),
            Some("AB12CD34EF56GH78JK")
        );
        assert_eq!(token_from_name("ServerGodz-Support-1.5.3-x86_64.exe"), None);
        assert_eq!(token_from_name("sgenroll-SHORT.exe"), None);
    }

    #[test]
    fn proof_roundtrip() {
        let (pk, sk) = sign::gen_keypair();
        let ts = now_secs();
        let msg = proof_message("123456789", "987654321", "abcdef", ts);
        let sig = sign::sign_detached(msg.as_bytes(), &sk);
        assert!(sign::verify_detached(&sig, msg.as_bytes(), &pk));
        let other = proof_message("123456780", "987654321", "abcdef", ts);
        assert!(!sign::verify_detached(&sig, other.as_bytes(), &pk));
    }
}
