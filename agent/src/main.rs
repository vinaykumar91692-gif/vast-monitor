mod controls;
mod amd_temperatures;
mod metrics;
mod nvidia_thermal;
mod nvidia_memory_type;

use axum::{
    extract::{ConnectInfo, DefaultBodyLimit, State},
    http::{header, HeaderMap, StatusCode},
    routing::get,
    Json, Router,
};
use axum_server::tls_rustls::RustlsConfig;
use metrics::{Container, Sampler};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, VecDeque},
    env, error::Error, fs, io,
    net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4},
    path::PathBuf,
    sync::{Arc, Mutex, OnceLock, RwLock, atomic::{AtomicBool, Ordering}},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use subtle::ConstantTimeEq;

#[derive(Clone, Serialize)]
struct Sample {
    created: u64,
    stats: Value,
    #[serde(rename = "container", skip_serializing_if = "Option::is_none")]
    containers: Option<Vec<Container>>,
}

#[derive(Default)]
struct Samples {
    latest: Option<Sample>,
    history: VecDeque<Sample>,
}

impl Samples {
    fn record(&mut self, sample: Sample) {
        if self.latest.as_ref().is_some_and(|last| last.created >= sample.created) {
            return;
        }
        let minute = sample.created / 60;
        if self.history.back().is_some_and(|last| last.created / 60 == minute) {
            self.history.pop_back();
        }
        self.history.push_back(sample.clone());
        while self.history.front().is_some_and(|first| minute - first.created / 60 >= 60) {
            self.history.pop_front();
        }
        self.latest = Some(sample);
    }
}

type SharedSamples = Arc<RwLock<Samples>>;

#[derive(Clone)]
struct Agent {
    name: String,
    salt: Arc<str>,
    token: Arc<str>,
    samples: SharedSamples,
    controls_enabled: bool,
}

async fn auth(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap) -> Result<([(header::HeaderName, &'static str); 1], Json<Value>), StatusCode> {
    agent.authorize(&headers, peer.ip())?;
    Ok(([(header::CACHE_CONTROL, "no-store")], Json(json!({ "version": 1, "salt": agent.salt.as_ref() }))))
}

// Limit expensive password verifications to one at a time, without queuing
// unbounded work on the blocking pool. Password must already be NFC-normalized.
static PAIRING_BUSY: AtomicBool = AtomicBool::new(false);
struct PairingGuard;
impl Drop for PairingGuard { fn drop(&mut self) { PAIRING_BUSY.store(false, Ordering::Release); } }

// Limit password attempts by the actual TCP peer, not forwarded headers. State is
// bounded; when full, the oldest window is evicted, never a global lockout. A
// distributed attacker can churn this cache, so network-level filtering is also needed.
struct FailureLimit { start: Instant, failures: u32 }
impl FailureLimit {
    fn check(&mut self, now: Instant) -> bool {
        if now.duration_since(self.start) >= Duration::from_secs(60) {
            self.start = now;
            self.failures = 0;
        }
        self.failures < 10
    }
    fn fail(&mut self) { self.failures = self.failures.saturating_add(1); }
}
const MAX_PAIR_PEERS: usize = 1024;
#[derive(Default)]
struct PairLimits { peers: HashMap<IpAddr, FailureLimit> }
impl PairLimits {
    fn check(&mut self, ip: IpAddr, now: Instant) -> bool {
        self.peers.get_mut(&ip).map_or(true, |limit| limit.check(now))
    }
    fn fail(&mut self, ip: IpAddr, now: Instant) {
        self.peers.retain(|_, entry| now.duration_since(entry.start) < Duration::from_secs(60));
        if !self.peers.contains_key(&ip) && self.peers.len() >= MAX_PAIR_PEERS {
            if let Some(oldest) = self.peers.iter().min_by_key(|(_, entry)| entry.start).map(|(ip, _)| *ip) {
                self.peers.remove(&oldest);
            }
        }
        self.peers.entry(ip).or_insert(FailureLimit { start: now, failures: 0 }).fail();
    }
}
static PAIR_FAILURES: OnceLock<Mutex<PairLimits>> = OnceLock::new();
static BEARER_FAILURES: OnceLock<Mutex<PairLimits>> = OnceLock::new();
fn pair_limits() -> &'static Mutex<PairLimits> { PAIR_FAILURES.get_or_init(|| Mutex::new(PairLimits::default())) }

fn decode_hex(value: &str) -> Option<Vec<u8>> {
    if value.len() != 64 { return None; }
    value.as_bytes().chunks_exact(2).map(|part| {
        let digit = |c: u8| (c as char).to_digit(16);
        Some((digit(part[0])? * 16 + digit(part[1])?) as u8)
    }).collect()
}

async fn pair(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, Json(body): Json<Value>) -> Result<([(header::HeaderName, &'static str); 1], Json<Value>), StatusCode> {
    let Some(password) = body.get("password").and_then(Value::as_str).filter(|p| !p.is_empty() && p.len() <= 1024) else {
        return Err(StatusCode::UNAUTHORIZED);
    };
    let ip = peer.ip();
    if !pair_limits().lock().map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?.check(ip, Instant::now()) {
        return Err(StatusCode::TOO_MANY_REQUESTS);
    }
    let password = password.to_owned();
    if PAIRING_BUSY.compare_exchange(false, true, Ordering::Acquire, Ordering::Relaxed).is_err() {
        return Err(StatusCode::SERVICE_UNAVAILABLE);
    }
    let guard = PairingGuard;
    let salt = decode_hex(&agent.salt).ok_or(StatusCode::INTERNAL_SERVER_ERROR)?;
    let expected = decode_hex(&agent.token).ok_or(StatusCode::INTERNAL_SERVER_ERROR)?;
    let valid = tokio::task::spawn_blocking(move || {
        let _guard = guard;
        let valid = ring::pbkdf2::verify(ring::pbkdf2::PBKDF2_HMAC_SHA256,
            std::num::NonZeroU32::new(600_000).unwrap(), &salt, password.as_bytes(), &expected).is_ok();
        if !valid { if let Ok(mut limits) = pair_limits().lock() { limits.fail(ip, Instant::now()); } }
        valid
    }).await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    if !valid { return Err(StatusCode::UNAUTHORIZED); }
    Ok(([(header::CACHE_CONTROL, "no-store")], Json(json!({ "version": 1, "salt": agent.salt.as_ref() }))))
}

impl Agent {
    fn authorize(&self, headers: &HeaderMap, ip: IpAddr) -> Result<(), StatusCode> {
        let token = headers.get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .unwrap_or_default();
        if bool::from(token.as_bytes().ct_eq(self.token.as_bytes())) {
            Ok(())
        } else {
            let mut limits = BEARER_FAILURES.get_or_init(|| Mutex::new(PairLimits::default())).lock().map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
            let now = Instant::now();
            if !limits.check(ip, now) { return Err(StatusCode::TOO_MANY_REQUESTS); }
            limits.fail(ip, now);
            Err(StatusCode::UNAUTHORIZED)
        }
    }
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs()
}

fn docker_observation(enabled: bool, result: Option<(Vec<Container>, bool)>) -> (Option<Vec<Container>>, &'static str, Option<&'static str>) {
    let status = if !enabled { "disabled" } else if result.is_some() { "ok" } else { "failed" };
    let metadata = result.as_ref().map(|(_, ok)| if *ok { "ok" } else { "failed" });
    (result.map(|(containers, _)| containers), status, metadata)
}

fn sample_forever(samples: SharedSamples, docker: bool) {
    let containers = Arc::new(RwLock::new((None, if docker { "starting" } else { "disabled" }, None)));
    if docker {
        let containers = Arc::clone(&containers);
        thread::spawn(move || {
            let mut docker = metrics::Docker::default();
            loop {
                *containers.write().unwrap() = docker_observation(true, docker.sample());
                thread::sleep(Duration::from_secs(5));
            }
        });
    }

    let mut sampler = Sampler::default();
    loop {
        let start = Instant::now();
        let mut stats = sampler.sample();
        let (containers, docker_status, metadata_status) = containers.read().unwrap().clone();
        if !stats.is_empty() {
            stats.insert("docker_status".into(), json!(docker_status));
            if let Some(status) = metadata_status { stats.insert("docker_metadata_status".into(), json!(status)); }
            samples.write().unwrap().record(Sample { created: now(), stats: Value::Object(stats), containers });
        }
        thread::sleep(Duration::from_secs(2).saturating_sub(start.elapsed()));
    }
}

async fn latest(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap) -> Result<Json<Value>, StatusCode> {
    agent.authorize(&headers, peer.ip())?;
    let state = agent.samples.read().map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
    let sample = state.latest.as_ref()
        .filter(|sample| now().saturating_sub(sample.created) <= 15)
        .ok_or(StatusCode::SERVICE_UNAVAILABLE)?;
    Ok(Json(json!({ "version": 1, "name": agent.name, "sample": sample })))
}

fn failure(status: StatusCode, message: &str) -> (StatusCode, Json<Value>) {
    (status, Json(json!({ "version": 1, "error": message })))
}

type ApiResult = Result<Json<Value>, (StatusCode, Json<Value>)>;

async fn power_get(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap) -> ApiResult {
    agent.authorize(&headers, peer.ip()).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(controls::power_state).await {
        Ok(mut value) => { mask_controls(&mut value, agent.controls_enabled); Ok(Json(value)) },
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not read the GPU power limits.")),
    }
}

async fn power_post(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap, Json(body): Json<Value>) -> ApiResult {
    agent.authorize(&headers, peer.ip()).map_err(|code| failure(code, "The agent did not accept this token."))?;
    if !agent.controls_enabled { return Err(failure(StatusCode::FORBIDDEN, "Power and fan controls are disabled.")); }
    match tokio::task::spawn_blocking(move || controls::set_power(&body)).await {
        Ok(Ok(value)) => Ok(Json(value)),
        Ok(Err(message)) => Err(failure(StatusCode::BAD_REQUEST, &message)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not change the GPU power limit.")),
    }
}

async fn fans_get(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap) -> ApiResult {
    agent.authorize(&headers, peer.ip()).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(controls::fans_state).await {
        Ok(mut value) => { mask_controls(&mut value, agent.controls_enabled); Ok(Json(value)) },
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not read the host fans.")),
    }
}

async fn fans_post(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap, Json(body): Json<Value>) -> ApiResult {
    agent.authorize(&headers, peer.ip()).map_err(|code| failure(code, "The agent did not accept this token."))?;
    if !agent.controls_enabled { return Err(failure(StatusCode::FORBIDDEN, "Power and fan controls are disabled.")); }
    match tokio::task::spawn_blocking(move || controls::set_fan(&body)).await {
        Ok(Ok(value)) => Ok(Json(value)),
        Ok(Err(message)) => Err(failure(StatusCode::BAD_REQUEST, &message)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not change the fan speed.")),
    }
}

async fn history(State(agent): State<Agent>, ConnectInfo(peer): ConnectInfo<SocketAddr>, headers: HeaderMap) -> Result<Json<Value>, StatusCode> {
    agent.authorize(&headers, peer.ip())?;
    let state = agent.samples.read().map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
    let cutoff = now().saturating_sub(3600);
    let samples: Vec<_> = state.history.iter().filter(|sample| sample.created >= cutoff).collect();
    Ok(Json(json!({ "version": 1, "name": agent.name, "samples": samples })))
}

fn local_address(value: &str) -> Result<SocketAddrV4, io::Error> {
    let address: SocketAddrV4 = value.parse()
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "Enter a private IPv4 address and port."))?;
    let ip: Ipv4Addr = *address.ip();
    if address.port() == 0 || !(ip.is_loopback() || ip.is_private()) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "Bind to a specific private IPv4 address and nonzero port."));
    }
    Ok(address)
}

fn controls_enabled(value: Option<&str>) -> bool { value == Some("1") }

fn mask_controls(value: &mut Value, enabled: bool) {
    if !enabled {
        value["control"] = json!(false);
        value["reason"] = json!("Power and fan controls are disabled.");
    }
}

fn validate_dispatch(uid: u32, euid: u32, args: &[String]) -> Result<(), io::Error> {
    if uid != euid && args.first().map(String::as_str) != Some("--control") {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Elevated invocation is restricted to control operations."));
    }
    Ok(())
}

extern "C" { fn getuid() -> u32; fn geteuid() -> u32; fn getgid() -> u32; fn getegid() -> u32; }

fn main() -> Result<(), Box<dyn Error + Send + Sync>> {
    let arguments: Vec<String> = std::env::args().collect();
    let (uid, euid) = unsafe { (getuid(), geteuid()) };
    validate_dispatch(uid, euid, &arguments[1..])?;
    validate_dispatch(unsafe { getgid() }, unsafe { getegid() }, &arguments[1..])?;
    if arguments.get(1).map(String::as_str) == Some("--version") {
        println!("vast-monitor-agent {}", env!("CARGO_PKG_VERSION"));
        return Ok(());
    }
    if arguments.get(1).map(String::as_str) == Some("--control") {
        if uid != euid && !controls::current_helper_safe() {
            return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Insecure control helper permissions.").into());
        }
        // Before creating threads or loading vendor libraries, discard caller-controlled
        // environment. The dynamic loader's secure-execution mode also applies to setuid.
        for (key, _) in env::vars_os() { env::remove_var(key); }
        env::set_var("PATH", "/usr/sbin:/usr/bin:/sbin:/bin");
        env::set_var("LC_ALL", "C");
        return controls::helper_main(&arguments[2..]);
    }
    #[cfg(target_os = "linux")]
    if arguments.get(1).map(String::as_str) == Some(nvidia_thermal::WORKER_FLAG) {
        nvidia_thermal::run_worker(&arguments[2..])?;
        return Ok(());
    }
    tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(run_server())
}

async fn run_server() -> Result<(), Box<dyn Error + Send + Sync>> {
    let address = local_address(&env::var("VAST_AGENT_BIND").unwrap_or_else(|_| "127.0.0.1:9455".into()))?;
    let config = match env::var_os("VAST_AGENT_CONFIG") {
        Some(path) => PathBuf::from(path),
        None => PathBuf::from(env::var("HOME")?).join(".config/vast-monitor-agent"),
    };
    let credential = fs::read_to_string(config.join("credential"))?;
    let invalid = || io::Error::new(io::ErrorKind::InvalidData, "Invalid agent credential file.");
    let (salt, token) = credential.trim().split_once('.').ok_or_else(invalid)?;
    let hex = |value: &str| {
        value.len() == 64 && value.bytes().all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    };
    if !hex(salt) || !hex(token) { return Err(invalid().into()); }

    rustls::crypto::ring::default_provider().install_default()
        .map_err(|_| io::Error::other("The Rustls provider is already configured."))?;
    let tls = RustlsConfig::from_pem_file(config.join("cert.pem"), config.join("key.pem")).await?;
    let name = fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_else(|_| "Linux host".into());
    let samples = SharedSamples::default();
    let agent = Agent {
        name: name.trim().chars().take(100).collect(),
        salt: salt.into(),
        token: token.into(),
        samples: Arc::clone(&samples),
        controls_enabled: controls_enabled(env::var("VAST_AGENT_CONTROLS").ok().as_deref()),
    };
    let app = Router::new()
        .route("/v1/auth", get(auth).post(pair))
        .route("/v1/latest", get(latest))
        .route("/v1/history", get(history))
        .route("/v1/power", get(power_get).post(power_post))
        .route("/v1/fans", get(fans_get).post(fans_post))
        .layer(DefaultBodyLimit::max(4096))
        .with_state(agent);

    let docker = matches!(env::var("VAST_AGENT_DOCKER").as_deref(), Ok("1"));
    thread::spawn(move || sample_forever(samples, docker));
    eprintln!("Vast Monitor Agent listening on https://{address}");
    axum_server::bind_rustls(SocketAddr::V4(address), tls)
        .serve(app.into_make_service_with_connect_info::<SocketAddr>()).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn docker_diagnostics_distinguish_empty_disabled_and_failed() {
        assert_eq!(docker_observation(false, None).1, "disabled");
        assert_eq!(docker_observation(true, None).1, "failed");
        let empty = docker_observation(true, Some((vec![], true)));
        assert_eq!(empty.1, "ok");
        assert_eq!(empty.2, Some("ok"));
        assert!(empty.0.unwrap().is_empty());
        let partial = docker_observation(true, Some((vec![], false)));
        assert_eq!(partial.1, "ok");
        assert_eq!(partial.2, Some("failed"));
    }
    use super::*;
    static PAIR_TEST_LOCK: Mutex<()> = Mutex::new(());

    #[tokio::test]
    async fn loopback_controls_fixture_checks_auth_writes_and_readback() {
        use std::io::{Read, Write};
        struct Cleanup;
        impl Drop for Cleanup { fn drop(&mut self) { controls::fixture::stop(); } }
        controls::fixture::start();
        let _cleanup = Cleanup;
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(), token: "aa".repeat(32).into(),
            samples: SharedSamples::default(), controls_enabled: controls_enabled(Some("1")),
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let app = Router::new().route("/v1/power", get(power_get).post(power_post))
            .route("/v1/fans", get(fans_get).post(fans_post)).with_state(agent);
        let server = tokio::spawn(async move {
            axum::serve(listener, app.into_make_service_with_connect_info::<SocketAddr>()).await.unwrap();
        });
        async fn request(addr: SocketAddr, method: &str, path: &str, body: &str, authorized: bool) -> (u16, Value) {
            let (method, path, body) = (method.to_owned(), path.to_owned(), body.to_owned());
            tokio::task::spawn_blocking(move || {
                let mut stream = std::net::TcpStream::connect(addr).unwrap();
                stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
                let auth = if authorized { format!("Authorization: Bearer {}\r\n", "aa".repeat(32)) } else { String::new() };
                write!(stream, "{method} {path} HTTP/1.1\r\nHost: localhost\r\n{auth}Content-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
                let mut response = String::new();
                stream.read_to_string(&mut response).unwrap();
                let (headers, body) = response.split_once("\r\n\r\n").unwrap();
                (headers.split_whitespace().nth(1).unwrap().parse().unwrap(), serde_json::from_str(body).unwrap())
            }).await.unwrap()
        }
        assert_eq!(request(addr, "GET", "/v1/power", "", false).await.0, 401);
        assert_eq!(request(addr, "POST", "/v1/fans", r#"{"gpu":0,"mode":"manual","percent":55}"#, false).await.0, 401);
        let (status, state) = request(addr, "GET", "/v1/power", "", true).await;
        assert_eq!(status, 200); assert_eq!(state["control"], true); assert_eq!(state["gpus"][0]["limit"], 250.0);
        let (status, state) = request(addr, "POST", "/v1/power", r#"{"index":0,"watts":300}"#, true).await;
        assert_eq!(status, 200); assert_eq!(state["gpus"][0]["limit"], 300.0);
        let (status, state) = request(addr, "GET", "/v1/fans", "", true).await;
        assert_eq!(status, 200); assert_eq!(state["fans"][0]["mode"], "auto");
        let (status, state) = request(addr, "POST", "/v1/fans", r#"{"gpu":0,"mode":"manual","percent":55}"#, true).await;
        assert_eq!(status, 200); assert_eq!(state["fans"][0]["target_percent"], 55);
        let (status, state) = request(addr, "POST", "/v1/fans", r#"{"gpu":0,"mode":"auto"}"#, true).await;
        assert_eq!(status, 200); assert_eq!(state["fans"][0]["mode"], "auto");
        controls::fixture::reject_readback();
        assert_eq!(request(addr, "POST", "/v1/power", r#"{"index":0,"watts":320}"#, true).await.0, 400);
        assert_eq!(request(addr, "POST", "/v1/fans", r#"{"gpu":0,"mode":"manual","percent":60}"#, true).await.0, 400);
        server.abort();
    }

    #[test]
    fn pairing_limits_are_per_peer_bounded_and_expire() {
        let mut limits = PairLimits::default();
        let now = Instant::now();
        let first: IpAddr = "192.0.2.1".parse().unwrap();
        let other: IpAddr = "192.0.2.2".parse().unwrap();
        for _ in 0..10 { limits.fail(first, now); }
        assert!(!limits.check(first, now));
        assert!(limits.check(other, now));
        assert!(limits.check(first, now + Duration::from_secs(60)));
        for i in 0..(MAX_PAIR_PEERS + 20) {
            let ip = IpAddr::V4(Ipv4Addr::from(i as u32));
            limits.fail(ip, now + Duration::from_secs(61));
        }
        assert_eq!(limits.peers.len(), MAX_PAIR_PEERS);
        assert!(limits.check(other, now + Duration::from_secs(61)));
    }

    #[tokio::test]
    async fn loopback_server_supplies_peer_connect_info() {
        use std::io::{Read, Write};
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(), token: "00".repeat(32).into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let app = Router::new().route("/v1/auth", get(auth).post(pair)).with_state(agent);
        let server = tokio::spawn(async move {
            axum::serve(listener, app.into_make_service_with_connect_info::<SocketAddr>()).await.unwrap();
        });
        let response = tokio::task::spawn_blocking(move || {
            let mut stream = std::net::TcpStream::connect(addr).unwrap();
            stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            stream.write_all(b"POST /v1/auth HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}").unwrap();
            let mut response = String::new();
            stream.read_to_string(&mut response).unwrap();
            response
        }).await.unwrap();
        server.abort();
        assert!(response.starts_with("HTTP/1.1 401"), "{response}");
    }

    #[test]
    fn elevated_dispatch_only_allows_control() {
        assert!(validate_dispatch(1000, 0, &[]).is_err());
        assert!(validate_dispatch(1000, 0, &["--other".into()]).is_err());
        assert!(validate_dispatch(1000, 0, &["--nvidia-thermal-worker".into()]).is_err());
        assert!(validate_dispatch(1000, 0, &["--control".into()]).is_ok());
        assert!(validate_dispatch(1000, 1000, &[]).is_ok());
        assert!(validate_dispatch(0, 0, &[]).is_ok());
    }

    #[test]
    fn controls_are_explicitly_opt_in() {
        assert!(!controls_enabled(None));
        assert!(!controls_enabled(Some("0")));
        assert!(!controls_enabled(Some("true")));
        assert!(controls_enabled(Some("1")));
        let mut state = json!({"control": true, "reason": "", "gpus": []});
        mask_controls(&mut state, false);
        assert_eq!(state["control"], false);
        assert_eq!(state["reason"], "Power and fan controls are disabled.");
    }

    #[test]
    fn failure_limit_blocks_after_ten_and_expires() {
        let now = Instant::now();
        let mut limit = FailureLimit { start: now, failures: 0 };
        for _ in 0..10 { assert!(limit.check(now)); limit.fail(); }
        assert!(!limit.check(now + Duration::from_secs(59)));
        assert!(limit.check(now + Duration::from_secs(60)));
    }

    #[test]
    fn rejects_unspecified_and_public_listeners() {
        assert!(local_address("0.0.0.0:9455").is_err());
        assert!(local_address("8.8.8.8:9455").is_err());
        assert!(local_address("192.168.0.2:9455").is_ok());
    }

    #[test]
    fn history_keeps_one_sample_per_minute_and_ignores_repeats() {
        let mut buffer = Samples::default();
        for created in [1, 3, 3, 60, 61, 3600] {
            buffer.record(Sample { created, stats: json!({ "cpu": 5 }), containers: None });
        }
        assert_eq!(buffer.history.iter().map(|point| point.created).collect::<Vec<_>>(), [61, 3600]);
    }

    #[tokio::test]
    async fn auth_rejects_missing_bearer_and_pairing_rejects_wrong_password() {
        let _test_lock = PAIR_TEST_LOCK.lock().unwrap();
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(), token: "00".repeat(32).into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        assert!(auth(State(agent.clone()), ConnectInfo("127.0.0.3:1234".parse().unwrap()), HeaderMap::new()).await.is_err());
        assert!(pair(State(agent), ConnectInfo("127.0.0.2:1234".parse().unwrap()), Json(json!({"password":"incorrect"}))).await.is_err());
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(),
            token: "964f8c1774d56c99559210bd65fd50e18a3cf82afe1cbcc8d9cc481a7d3435c5".into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        let (_, Json(response)) = pair(State(agent.clone()), ConnectInfo("127.0.0.1:1234".parse().unwrap()), Json(json!({"password":"correct horse battery staple"}))).await.unwrap();
        assert_eq!(response["salt"], "00".repeat(32));
        let mut headers = HeaderMap::new();
        headers.insert(header::AUTHORIZATION, format!("Bearer {}", agent.token).parse().unwrap());
        assert!(auth(State(agent), ConnectInfo("127.0.0.3:1234".parse().unwrap()), headers).await.is_ok());
    }

    #[tokio::test]
    async fn malformed_pairing_flood_does_not_lock_out_another_client() {
        let _test_lock = PAIR_TEST_LOCK.lock().unwrap();
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(),
            token: "964f8c1774d56c99559210bd65fd50e18a3cf82afe1cbcc8d9cc481a7d3435c5".into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        for _ in 0..12 {
            let _ = pair(State(agent.clone()), ConnectInfo("127.0.0.1:1234".parse().unwrap()), Json(json!({}))).await;
        }
        assert!(pair(State(agent), ConnectInfo("127.0.0.2:1234".parse().unwrap()), Json(json!({"password":"correct horse battery staple"}))).await.is_ok());
    }

    #[tokio::test]
    async fn disabled_controls_reject_both_posts() {
        let agent = Agent {
            name: "host".into(), salt: "00".repeat(32).into(), token: "aa".repeat(32).into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        let mut headers = HeaderMap::new();
        headers.insert(header::AUTHORIZATION, format!("Bearer {}", "aa".repeat(32)).parse().unwrap());
        assert_eq!(power_post(State(agent.clone()), ConnectInfo("127.0.0.3:1234".parse().unwrap()), headers.clone(), Json(json!({}))).await.unwrap_err().0, StatusCode::FORBIDDEN);
        assert_eq!(fans_post(State(agent), ConnectInfo("127.0.0.3:1234".parse().unwrap()), headers, Json(json!({}))).await.unwrap_err().0, StatusCode::FORBIDDEN);
    }

    #[test]
    fn rejects_requests_without_the_pairing_token() {
        let agent = Agent {
            name: "host".into(), salt: "b".repeat(64).into(), token: "c".repeat(64).into(),
            samples: SharedSamples::default(), controls_enabled: false,
        };
        let mut headers = HeaderMap::new();
        assert_eq!(agent.authorize(&headers, "127.0.0.4".parse().unwrap()), Err(StatusCode::UNAUTHORIZED));
        headers.insert(header::AUTHORIZATION, format!("Bearer {}", "c".repeat(64)).parse().unwrap());
        assert!(agent.authorize(&headers, "127.0.0.4".parse().unwrap()).is_ok());
    }

    #[test]
    fn bearer_throttling_does_not_block_valid_credentials() {
        let agent = Agent { name: "host".into(), salt: "b".repeat(64).into(), token: "c".repeat(64).into(), samples: SharedSamples::default(), controls_enabled: false };
        let ip = "192.0.2.250".parse().unwrap();
        for _ in 0..10 { assert_eq!(agent.authorize(&HeaderMap::new(), ip), Err(StatusCode::UNAUTHORIZED)); }
        assert_eq!(agent.authorize(&HeaderMap::new(), ip), Err(StatusCode::TOO_MANY_REQUESTS));
        let mut valid = HeaderMap::new();
        valid.insert(header::AUTHORIZATION, format!("Bearer {}", agent.token).parse().unwrap());
        assert!(agent.authorize(&valid, ip).is_ok());
        assert_eq!(agent.authorize(&HeaderMap::new(), "192.0.2.251".parse().unwrap()), Err(StatusCode::UNAUTHORIZED));
    }
}