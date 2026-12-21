mod controls;
mod amd_temperatures;
mod metrics;
mod nvidia_thermal;
mod nvidia_memory_type;

use axum::{
    extract::State,
    http::{header, HeaderMap, StatusCode},
    routing::get,
    Json, Router,
};
use axum_server::tls_rustls::RustlsConfig;
use metrics::{Container, Sampler};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    env, error::Error, fs, io,
    net::{Ipv4Addr, SocketAddr, SocketAddrV4},
    path::PathBuf,
    sync::{Arc, RwLock},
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
}

async fn auth(State(agent): State<Agent>) -> ([(header::HeaderName, &'static str); 1], Json<Value>) {
    ([(header::CACHE_CONTROL, "no-store")], Json(json!({ "version": 1, "salt": agent.salt.as_ref() })))
}

impl Agent {
    fn authorize(&self, headers: &HeaderMap) -> Result<(), StatusCode> {
        let token = headers.get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .unwrap_or_default();
        if bool::from(token.as_bytes().ct_eq(self.token.as_bytes())) {
            Ok(())
        } else {
            Err(StatusCode::UNAUTHORIZED)
        }
    }
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs()
}

fn sample_forever(samples: SharedSamples, docker: bool) {
    let containers = Arc::new(RwLock::new(None));
    if docker {
        let containers = Arc::clone(&containers);
        thread::spawn(move || {
            let mut docker = metrics::Docker::default();
            loop {
                *containers.write().unwrap() = docker.sample();
                thread::sleep(Duration::from_secs(5));
            }
        });
    }

    let mut sampler = Sampler::default();
    loop {
        let start = Instant::now();
        let stats = sampler.sample();
        let containers = containers.read().unwrap().clone();
        if !stats.is_empty() {
            samples.write().unwrap().record(Sample { created: now(), stats: Value::Object(stats), containers });
        }
        thread::sleep(Duration::from_secs(2).saturating_sub(start.elapsed()));
    }
}

async fn latest(State(agent): State<Agent>, headers: HeaderMap) -> Result<Json<Value>, StatusCode> {
    agent.authorize(&headers)?;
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

async fn power_get(State(agent): State<Agent>, headers: HeaderMap) -> ApiResult {
    agent.authorize(&headers).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(controls::power_state).await {
        Ok(value) => Ok(Json(value)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not read the GPU power limits.")),
    }
}

async fn power_post(State(agent): State<Agent>, headers: HeaderMap, Json(body): Json<Value>) -> ApiResult {
    agent.authorize(&headers).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(move || controls::set_power(&body)).await {
        Ok(Ok(value)) => Ok(Json(value)),
        Ok(Err(message)) => Err(failure(StatusCode::BAD_REQUEST, &message)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not change the GPU power limit.")),
    }
}

async fn fans_get(State(agent): State<Agent>, headers: HeaderMap) -> ApiResult {
    agent.authorize(&headers).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(controls::fans_state).await {
        Ok(value) => Ok(Json(value)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not read the host fans.")),
    }
}

async fn fans_post(State(agent): State<Agent>, headers: HeaderMap, Json(body): Json<Value>) -> ApiResult {
    agent.authorize(&headers).map_err(|code| failure(code, "The agent did not accept this token."))?;
    match tokio::task::spawn_blocking(move || controls::set_fan(&body)).await {
        Ok(Ok(value)) => Ok(Json(value)),
        Ok(Err(message)) => Err(failure(StatusCode::BAD_REQUEST, &message)),
        Err(_) => Err(failure(StatusCode::INTERNAL_SERVER_ERROR, "The agent could not change the fan speed.")),
    }
}

async fn history(State(agent): State<Agent>, headers: HeaderMap) -> Result<Json<Value>, StatusCode> {
    agent.authorize(&headers)?;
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

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error + Send + Sync>> {
    let arguments: Vec<String> = std::env::args().collect();
    if arguments.get(1).map(String::as_str) == Some("--control") {
        return controls::helper_main(&arguments[2..]);
    }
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
    };
    let app = Router::new()
        .route("/v1/auth", get(auth))
        .route("/v1/latest", get(latest))
        .route("/v1/history", get(history))
        .route("/v1/power", get(power_get).post(power_post))
        .route("/v1/fans", get(fans_get).post(fans_post))
        .with_state(agent);

    let docker = matches!(env::var("VAST_AGENT_DOCKER").as_deref(), Ok("1"));
    thread::spawn(move || sample_forever(samples, docker));
    eprintln!("Vast Monitor Agent listening on https://{address}");
    axum_server::bind_rustls(SocketAddr::V4(address), tls)
        .serve(app.into_make_service()).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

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

    #[test]
    fn rejects_requests_without_the_pairing_token() {
        let agent = Agent {
            name: "host".into(), salt: "b".repeat(64).into(), token: "c".repeat(64).into(),
            samples: SharedSamples::default(),
        };
        let mut headers = HeaderMap::new();
        assert_eq!(agent.authorize(&headers), Err(StatusCode::UNAUTHORIZED));
        headers.insert(header::AUTHORIZATION, format!("Bearer {}", "c".repeat(64)).parse().unwrap());
        assert!(agent.authorize(&headers).is_ok());
    }
}
