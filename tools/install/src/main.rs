//! install login            signs in with an Apple ID; the password is typed here and kept in the system's credential store
//! install check            tries the connections that signing in needs, without an Apple ID
//! install logout           forgets the login; the signing key stays, so that signing in again does not need another certificate
//! install certs            lists the account's signing certificates
//! install revoke <serial>  takes one back, for when Apple allows no more; apps signed with it stop starting
//! install <app.ipa>        signs the app and installs it on the iPhone connected over USB; prints the id it has there
//!
//! A free Apple ID will do. An existing certificate is never revoked: when Apple allows no more, this stops and says so.

use std::{
    io::{Write, stdin, stdout},
    sync::Arc,
};

use idevice::usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection};
use isideload::{
    anisette::{AnisetteDataGenerator, remote_v3::RemoteV3AnisetteProvider},
    auth::{
        apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
        grandslam::GrandSlam,
    },
    dev::{certificates::CertificatesApi, developer_session::DeveloperSession},
    sideload::{
        SideloaderBuilder,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
        sideloader::Sideloader,
    },
    SideloadError,
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        keyring_storage::KeyringStorage,
    },
};
use keyring::Entry;
use rootcause::prelude::*;
use tokio::sync::RwLock;

const SERVICE: &str = "droiddeck-install";
const ANISETTE: &str = "https://mac-ani.jkcoxson.com";

type Signer = Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>;

fn ask(what: &str) -> Result<String, Report> {
    print!("{what}: ");
    stdout().flush()?;
    let mut line = String::new();
    if stdin().read_line(&mut line)? == 0 {
        bail!("No input");
    }
    Ok(line.trim().to_string())
}

// last: what was typed before, which Enter keeps
fn ask_apple_id(last: &str) -> Result<String, Report> {
    loop {
        let typed = ask(&if last.is_empty() { "Apple ID (the whole email address)".into() } else { format!("Apple ID (Enter for {last})") })?;
        let id = if typed.is_empty() { last.into() } else { typed.to_lowercase() };
        if id.contains('@') || id.trim_start_matches('+').parse::<u64>().is_ok() {
            return Ok(id);
        }
        println!("That is not a whole email address, such as name@example.com.");
    }
}

async fn code(asked: TwoFactorCallbackParams) -> Result<TwoFactorCallbackResponse, Report> {
    if let Some(e) = asked.last_error {
        println!("{e}");
    }
    let code = ask("Code from Apple")?;
    Ok(if code.is_empty() { TwoFactorCallbackResponse::Abort } else { TwoFactorCallbackResponse::SubmitCode(code) })
}

fn storage() -> Box<KeyringStorage> {
    Box::new(KeyringStorage::new(SERVICE.into()))
}

// Apple only lets a Mac sign in. This server answers for one; it never gets the Apple ID or the password.
fn anisette() -> Result<RemoteV3AnisetteProvider, Report> {
    let url = std::env::var("ANISETTE").unwrap_or(ANISETTE.into());
    Ok(RemoteV3AnisetteProvider::default_provider()?.set_serial_number("0".into()).set_storage(storage()).set_url(&url))
}

async fn check() -> Result<(), Report> {
    let mut data = AnisetteDataGenerator::new(Arc::new(RwLock::new(anisette()?)));
    let apple = Arc::new(GrandSlam::new(data.get_client_info().await?, false, None).await?);
    data.get_anisette_data(apple).await?;
    Ok(())
}

async fn sign_in(email: &str, password: &str) -> Result<Signer, Report> {
    let mut account = AppleAccount::builder(email)
        .anisette_provider(anisette()?)
        .login(password, Box::new(|asked| Box::pin(code(asked))))
        .await?;
    let session = DeveloperSession::from_account(&mut account).await?;
    Ok(SideloaderBuilder::new(session, email.into())
        .machine_name("DroidDeck".into())
        .storage(storage())
        .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::ReuseMain))
        .max_certs_behavior(MaxCertsBehavior::Error)
        .build())
}

async fn signed_in() -> Result<Signer, Report> {
    let get = |name: &str| Entry::new(SERVICE, name).and_then(|e| e.get_password());
    let (Ok(email), Ok(password)) = (get("apple-id"), get("password")) else {
        bail!("Not signed in: run `install login` first");
    };
    sign_in(&email, &password).await
}

#[tokio::main]
async fn main() -> Result<(), Report> {
    tracing_subscriber::fmt().with_writer(std::io::stderr).with_target(false).without_time().init();
    let entry = |name: &str| Entry::new(SERVICE, name);
    match std::env::args().nth(1).as_deref() {
        Some("login") => {
            let mut email = String::new();
            let password = loop {
                email = ask_apple_id(&email)?;
                let password = rpassword::prompt_password("Password (not shown): ")?;
                match sign_in(&email, &password).await {
                    Ok(_) => break password,
                    Err(e) => match e.iter_reports().find_map(|r| r.downcast_current_context::<SideloadError>()) {
                        Some(SideloadError::AuthWithMessage(_, said)) => println!("\nApple says: {said}\nTry again, or press Ctrl+C to stop.\n"),
                        _ => return Err(e),
                    },
                }
            };
            entry("apple-id")?.set_password(&email)?;
            entry("password")?.set_password(&password)?;
            println!("Signed in. The login is in the system's credential store as {SERVICE}; `install logout` removes it.");
        }
        Some("check") => {
            check().await?;
            println!("Everything up to the Apple ID works.");
        }
        Some("logout") => {
            for name in ["apple-id", "password"] {
                let _ = entry(name)?.delete_credential();
            }
            println!("Forgotten.");
        }
        Some("certs") => {
            let mut signer = signed_in().await?;
            let team = signer.get_team().await?;
            for c in signer.get_dev_session().list_all_development_certs(&team, None).await? {
                let until = c.expiration_date.map(|d| d.to_xml_format()).unwrap_or_default();
                println!("{}  until {until}  {}  {}", c.serial_number.unwrap_or_default(), c.machine_name.unwrap_or_default(), c.name.unwrap_or_default());
            }
        }
        Some("revoke") => {
            let Some(serial) = std::env::args().nth(2) else { bail!("install revoke <serial>, as `install certs` shows it") };
            let mut signer = signed_in().await?;
            let team = signer.get_team().await?;
            signer.get_dev_session().revoke_development_cert(&team, &serial, None).await?;
            println!("Revoked {serial}.");
        }
        Some(app) if !app.starts_with('-') => {
            let mut usb = UsbmuxdConnection::default().await?;
            let phones = usb.get_devices().await?;
            let phones: Vec<_> = phones.iter().filter(|p| matches!(p.connection_type, Connection::Usb)).collect();
            let phone = match (std::env::var("PHONE").ok(), phones.as_slice()) {
                (Some(udid), _) => match phones.iter().find(|p| p.udid == udid) {
                    Some(phone) => phone,
                    None => bail!("The iPhone {udid} is not connected over USB"),
                },
                (None, [phone]) => phone,
                (None, []) => bail!("No iPhone is connected over USB"),
                (None, many) => bail!(
                    "More than one iPhone is connected. Leave one, or name one with PHONE=<udid>: {}",
                    many.iter().map(|p| p.udid.as_str()).collect::<Vec<_>>().join(", ")
                ),
            };
            let mut signer = signed_in().await?;
            let phone = phone.to_provider(UsbmuxdAddr::from_env_var()?, SERVICE);
            signer.install_app(&phone, app.into(), true, None::<fn(f32) -> std::future::Ready<()>>, None).await?;
            println!("{}", signer.get_team().await?.team_id);
        }
        _ => bail!("install login | check | logout | certs | revoke <serial> | <app.ipa>"),
    }
    Ok(())
}
