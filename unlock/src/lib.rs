//! Lets the app unlock itself on iOS 27: helper.m, a process of its own, connects to the iPhone's debug service the way a computer on the network does
//! and answers the app's requests (shell.m), as unlock.js does in StikDebug. The app is paired with the iPhone once, by the iPhone's own Settings.
use std::{
    ffi::{CStr, CString, c_char, c_int},
    future::Future,
    net::{IpAddr, SocketAddr},
    path::Path,
    time::Duration,
};

use idevice::{
    IdeviceError, ReadWrite, RsdService,
    cryptexd::{Cryptex1Assets, install_ddi},
    debug_proxy::DebugProxyClient,
    remote_pairing::{PairableHostInfo, RemotePairingClient, errors::RemotePairingError, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native},
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
    time::timeout,
};

const NAME: &str = "DroidDeck";
const PAGE: u64 = 0x4000;
const BURST: usize = 256; // requests sent before their answers are read
const FIRST: u16 = 49152;
const PORTS: u16 = 48;

type Socket = Box<dyn ReadWrite>;

/// What unlock_run answers; unlock.h has the same list.
#[repr(i32)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Outcome {
    Done,
    NotReached,
    NotPaired,
    NeedsImage,
    Failed,
}
pub struct Problem(pub Outcome, pub String);

fn at<E: std::fmt::Display>(outcome: Outcome, step: &'static str) -> impl FnOnce(E) -> Problem {
    move |e| Problem(outcome, format!("{step}: {e}"))
}

struct Tunnel {
    adapter: AdapterHandle,
    services: RsdHandshake,
}

async fn reach(address: SocketAddr) -> Result<TcpStream, Problem> {
    let stream = timeout(Duration::from_secs(4), TcpStream::connect(address)).await;
    stream.map_err(at(Outcome::NotReached, "no answer"))?.map_err(at(Outcome::NotReached, "no connection"))
}

async fn greet(address: SocketAddr, pairing: &mut RpPairingFile) -> Result<RemotePairingClient<RpPairingSocket<TcpStream>>, Problem> {
    let mut client = RemotePairingClient::new(RpPairingSocket::new(reach(address).await?), NAME);
    // A pairing that the iPhone has forgotten must not turn into a request to pair again, which nobody would see.
    // A VPN app takes every connection, also those that lead nowhere, so only an answer shows that the iPhone is there.
    let greeting = timeout(Duration::from_secs(4), client.attempt_pair_verify()).await;
    greeting.map_err(at(Outcome::NotReached, "no greeting"))?.map_err(at(Outcome::NotReached, "greeting"))?;
    client.validate_pairing(pairing).await.map_err(|e| {
        let refused = matches!(e, IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed));
        at(if refused { Outcome::NotPaired } else { Outcome::Failed }, "pairing")(e)
    })?;
    Ok(client)
}

/// The pairing service takes the first free port from 49152 on when the iPhone starts, so it is sometimes a later one.
/// Looked for only when the VPN app took the connection but nobody answered: without the VPN there is nothing to find.
async fn find(address: SocketAddr, pairing: &[u8]) -> Result<SocketAddr, Problem> {
    let file = || RpPairingFile::from_bytes(pairing).map_err(at(Outcome::NotPaired, "pairing file"));
    let first = match greet(address, &mut file()?).await {
        Err(Problem(Outcome::NotReached, why)) if why.contains("greeting") => Problem(Outcome::NotReached, why),
        other => return other.map(|_| address),
    };
    let mut tries = tokio::task::JoinSet::new();
    for port in (FIRST..FIRST + PORTS).filter(|&p| p != address.port()) {
        let (at, mut file) = (SocketAddr::new(address.ip(), port), file()?);
        tries.spawn(async move { greet(at, &mut file).await.map(|_| at) });
    }
    while let Some(done) = tries.join_next().await {
        match done {
            Ok(Err(Problem(Outcome::NotReached, _))) | Err(_) => (),
            Ok(answer) => return answer,
        }
    }
    Err(first)
}

async fn tunnel(address: SocketAddr, pairing: &mut RpPairingFile) -> Result<Tunnel, Problem> {
    let mut client = greet(address, pairing).await?;
    let port = client.create_tcp_listener().await.map_err(at(Outcome::Failed, "tunnel"))?;
    let stream = reach(SocketAddr::new(address.ip(), port)).await?;
    let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key()).await.map_err(at(Outcome::Failed, "tunnel"))?;
    let ip = |s: &str| s.parse::<IpAddr>().map_err(at(Outcome::Failed, "tunnel address"));
    let (own, phone) = (ip(&tunnel.info.client_address)?, ip(&tunnel.info.server_address)?);
    let (mtu, port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), own, phone);
    adapter.set_mss(mtu.min(8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let stream = adapter.connect(port).await.map_err(at(Outcome::Failed, "services"))?;
    let services = RsdHandshake::new(stream).await.map_err(at(Outcome::Failed, "services"))?;
    Ok(Tunnel { adapter, services })
}

struct Debugger {
    socket: Socket,
    got: Vec<u8>,
}
impl Debugger {
    async fn send(&mut self, bodies: &[String]) -> Result<(), IdeviceError> {
        let mut out = Vec::new();
        for body in bodies {
            let sum = body.bytes().fold(0u8, |a, b| a.wrapping_add(b));
            out.extend_from_slice(format!("${body}#{sum:02x}").as_bytes());
        }
        self.socket.write_all(&out).await?;
        self.socket.flush().await?;
        Ok(())
    }
    async fn read(&mut self) -> Result<String, IdeviceError> {
        loop {
            if let Some(start) = self.got.iter().position(|&b| b == b'$')
                && let Some(end) = self.got[start..].iter().position(|&b| b == b'#').map(|n| n + start)
                && self.got.len() >= end + 3
            {
                let body = String::from_utf8_lossy(&self.got[start + 1..end]).into_owned();
                self.got.drain(..end + 3);
                return Ok(body);
            }
            let mut part = [0; 16384];
            let n = self.socket.read(&mut part).await?;
            if n == 0 {
                return Err(IdeviceError::NoEstablishedConnection);
            }
            self.got.extend_from_slice(&part[..n]);
        }
    }
    async fn ask(&mut self, body: String) -> Result<String, IdeviceError> {
        self.send(&[body]).await?;
        self.read().await
    }
    /// Writes to each page, after which iOS lets code run from it. One write to the last byte of a page and the first of the next takes half the time
    /// of two. New memory only, so nothing is lost.
    async fn approve(&mut self, from: u64, size: u64) -> Result<bool, IdeviceError> {
        let end = from + size;
        let pages: Vec<String> = (from & !(PAGE - 1)..end)
            .step_by(2 * PAGE as usize)
            .map(|p| if p + PAGE < end { format!("M{:x},2:0000", p + PAGE - 1) } else { format!("M{p:x},1:00") })
            .collect();
        let mut good = true;
        for part in pages.chunks(BURST) {
            self.send(part).await?;
            for _ in part {
                good &= self.read().await? == "OK";
            }
        }
        Ok(good)
    }
}

fn register(stop: &str, name: &str) -> Option<u64> {
    let start = stop.find(&format!(";{name}:")).map(|n| n + name.len() + 2)?;
    Some(u64::from_str_radix(stop.get(start..start + 16)?, 16).ok()?.swap_bytes())
}
fn thread(stop: &str) -> Option<&str> {
    stop.split(';').find_map(|part| part.split_once("thread:")).map(|(_, id)| id)
}

/// Attaches to the app and does what it asks for until it asks to be let go.
async fn serve(d: &mut Debugger, pid: i32, say: &(dyn Fn(&str) + Sync)) -> Result<(), Problem> {
    let lost = || at(Outcome::Failed, "debugger");
    d.ask("QStartNoAckMode".into()).await.map_err(lost())?;
    d.socket.write_all(b"+").await.map_err(at(Outcome::Failed, "debugger"))?;
    let answer = d.ask(format!("vAttach;{pid:x}")).await.map_err(lost())?;
    if !answer.starts_with('T') {
        return Err(Problem(Outcome::Failed, format!("attach: {answer}")));
    }
    say("attached");
    let mut asked = 0;
    loop {
        let stop = d.ask("c".into()).await.map_err(lost())?;
        if stop.is_empty() || stop.starts_with(['W', 'X', 'E']) {
            return Err(Problem(Outcome::Failed, format!("the app ended: {stop}")));
        }
        let (Some(id), Some(pc)) = (thread(&stop), register(&stop, "20")) else { continue };
        if d.ask(format!("m{pc:x},4")).await.map_err(lost())? != "a0013ed4" {
            d.ask(format!("vCont;S{}:{id}", &stop[1..3])).await.map_err(lost())?;
            continue;
        }
        let x = |n| register(&stop, n).unwrap_or(0);
        let (mut place, size, from, what) = (x("00"), x("01"), x("02"), x("10"));
        asked += 1;
        match what {
            1 => {
                if place == 0 {
                    let new = d.ask(format!("_M{size:x},rx")).await.map_err(lost())?;
                    place = u64::from_str_radix(&new, 16).unwrap_or(0);
                }
                if !d.approve(place, size).await.map_err(lost())? {
                    place = 0;
                }
            }
            3 => {
                let bytes = d.ask(format!("m{from:x},{size:x}")).await.map_err(lost())?;
                if d.ask(format!("M{place:x},{size:x}:{bytes}")).await.map_err(lost())? != "OK" {
                    place = 0;
                }
            }
            _ => (),
        }
        d.ask(format!("P20={:016x};thread:{id};", (pc + 4).swap_bytes())).await.map_err(lost())?;
        d.ask(format!("P0={:016x};thread:{id};", place.swap_bytes())).await.map_err(lost())?;
        if what == 0 {
            d.ask("D".into()).await.map_err(lost())?;
            say(&format!("let go after {asked} requests"));
            return Ok(());
        }
    }
}

/// images: a folder with Apple's developer image, which holds the debug service. The iPhone keeps it until it restarts.
pub async fn unlock(address: SocketAddr, pairing: &[u8], images: &Path, pid: i32, say: &(dyn Fn(&str) + Sync)) -> Result<(), Problem> {
    let bytes = pairing;
    let mut pairing = RpPairingFile::from_bytes(bytes).map_err(at(Outcome::NotPaired, "pairing file"))?;
    let mut tries = 0;
    let (address, mut t) = loop {
        let went = match find(address, bytes).await {
            Ok(at) => tunnel(at, &mut pairing).await.map(|t| (at, t)),
            Err(e) => Err(e),
        };
        match went {
            Ok(done) => break done,
            // Right after the VPN or the network has changed, the first connections often lead nowhere.
            Err(Problem(Outcome::NotReached | Outcome::Failed, why)) if tries < 2 => {
                tries += 1;
                say(&format!("{why}, trying again"));
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
            Err(e) => return Err(e),
        }
    };
    say(&format!("connected at port {}", address.port()));
    let service = DebugProxyClient::<Socket>::rsd_service_name().to_string();
    if !t.services.services.contains_key(&service) {
        let assets = Cryptex1Assets::load(images).await.map_err(at(Outcome::NeedsImage, "developer image"))?;
        install_ddi(&mut t.adapter, &mut t.services, &assets).await.map_err(at(Outcome::Failed, "developer image"))?;
        say("installed the developer image");
        t = tunnel(address, &mut pairing).await?;
    }
    let client: DebugProxyClient<Socket> = t.services.connect(&mut t.adapter).await.map_err(at(Outcome::Failed, "debug service"))?;
    serve(&mut Debugger { socket: client.into_inner(), got: Vec::new() }, pid, say).await
}

/// On a thread of its own, because this needs more stack than others have.
pub fn wait<T: Send, F: Future<Output = T>>(work: impl FnOnce() -> F + Send) -> T {
    let run = || tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime").block_on(work());
    std::thread::scope(|s| std::thread::Builder::new().stack_size(8 << 20).spawn_scoped(s, run).expect("thread").join().expect("finished"))
}
unsafe fn text<'a>(s: *const c_char) -> &'a str {
    unsafe { CStr::from_ptr(s) }.to_str().unwrap_or("")
}
type Say = extern "C" fn(*const c_char);

/// # Safety
/// The strings end in zero, and pairing points to size bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn unlock_run(
    address: *const c_char, port: u16, pairing: *const u8, size: usize, images: *const c_char, pid: c_int, say: Say,
) -> c_int {
    let (address, images, pairing) = unsafe { (text(address), text(images), std::slice::from_raw_parts(pairing, size)) };
    let tell = |s: &str| say(CString::new(s).unwrap_or_default().as_ptr());
    let Ok(ip) = address.parse::<IpAddr>() else { return Outcome::NotReached as c_int };
    match wait(|| unlock(SocketAddr::new(ip, port), pairing, Path::new(images), pid, &tell)) {
        Ok(()) => Outcome::Done as c_int,
        Err(Problem(outcome, why)) => {
            tell(&why);
            outcome as c_int
        }
    }
}

/// Whether the iPhone answers at that address and knows the pairing: Done, NotReached, NotPaired or Failed.
///
/// # Safety
/// address ends in zero, and pairing has size bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn unlock_check(address: *const c_char, port: u16, pairing: *const u8, size: usize) -> c_int {
    let (address, pairing) = unsafe { (text(address), std::slice::from_raw_parts(pairing, size)) };
    let Ok(ip) = address.parse::<IpAddr>() else { return Outcome::NotReached as c_int };
    match wait(|| async move { find(SocketAddr::new(ip, port), pairing).await.map(|_| ()) }) {
        Ok(()) => Outcome::Done as c_int,
        Err(Problem(outcome, _)) => outcome as c_int,
    }
}

pub struct Host(RpPairingFile, PairableHostInfo);

/// For pairing: what to announce as _remotepairing-pairable-host._tcp. The service's name comes first, then the keys and values of its TXT record.
///
/// # Safety
/// tell is called before this returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn unlock_host(tell: extern "C" fn(*const c_char, *const c_char)) -> *mut Host {
    let file = RpPairingFile::generate(NAME);
    let mut info = PairableHostInfo::generate(NAME, "Mac17,7");
    info.allows_pinless_pairing = true;
    let id = file.identifier().to_string();
    let c = |s: &str| CString::new(s).unwrap_or_default();
    tell(c(&id).as_ptr(), std::ptr::null());
    for (key, value) in info.mdns_txt_records(&id) {
        tell(c(&key).as_ptr(), c(&value).as_ptr());
    }
    Box::into_raw(Box::new(Host(file, info)))
}

/// Pairs with the iPhone that has connected to the announced service, and writes the pairing to path. Frees host.
///
/// # Safety
/// host comes from unlock_host, fd is a connected socket, which this closes, and path ends in zero.
#[cfg(unix)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn unlock_pair(host: *mut Host, fd: c_int, path: *const c_char, say: Say) -> bool {
    use idevice::remote_pairing::PairableHost;
    use std::os::fd::FromRawFd;
    let (host, path) = unsafe { (*Box::from_raw(host), text(path)) };
    let stream = unsafe { std::net::TcpStream::from_raw_fd(fd) };
    let done = wait(|| async move {
        let Host(mut file, info) = host;
        stream.set_nonblocking(true)?;
        let mut phone = PairableHost::new(RpPairingSocket::new_device(TcpStream::from_std(stream)?), info);
        phone.accept(&mut file, async |_| ()).await?;
        file.write_to_file(path).await
    });
    if let Err(e) = &done {
        say(CString::new(e.to_string()).unwrap_or_default().as_ptr());
    }
    done.is_ok()
}
