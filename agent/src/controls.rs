//! GPU power limits and fan control for the Vast Monitor agent.
//!
//! Reads are unprivileged (nvidia-smi, NVML through dlopen). Changes run through
//! the setuid helper installed at `/usr/local/libexec/vast-monitor-agent-helper` (a copy of this
//! binary invoked with `--control`), or directly when the agent itself runs as root.
//! The service flag only gates HTTP requests: any local account allowed to execute
//! the helper can invoke `--control` itself. Use a dedicated restricted service
//! account and restrict helper execution to that account; this is not per-process auth.

use serde_json::{json, Value};
use std::{
    env,
    ffi::{c_char, c_int, c_uint, c_void, CString},
    fs,
    os::unix::{ffi::OsStrExt, fs::MetadataExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::Mutex,
};

pub const HELPER: &str = "/usr/local/libexec/vast-monitor-agent-helper";

extern "C" {
    fn geteuid() -> c_uint;
    fn faccessat(dirfd: c_int, path: *const c_char, mode: c_int, flags: c_int) -> c_int;
    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

fn euid() -> u32 {
    unsafe { geteuid() }
}

fn helper_ready() -> bool {
    fs::symlink_metadata(HELPER)
        .map(|m| m.is_file() && safe_helper_mode(m.uid(), m.mode()) && effective_execute(Path::new(HELPER)))
        .unwrap_or(false)
}

// faccessat with AT_EACCESS checks effective credentials, supplementary groups,
// search permission and ACLs. Root still needs an execute bit on a regular file.
fn effective_execute(path: &Path) -> bool {
    #[cfg(target_os = "linux")]
    const AT_FDCWD: c_int = -100;
    #[cfg(target_os = "linux")]
    const AT_EACCESS: c_int = 0x200;
    #[cfg(target_os = "macos")]
    const AT_FDCWD: c_int = -2;
    #[cfg(target_os = "macos")]
    const AT_EACCESS: c_int = 0x10;
    let Ok(path) = CString::new(path.as_os_str().as_bytes()) else { return false };
    unsafe { faccessat(AT_FDCWD, path.as_ptr(), 1, AT_EACCESS) == 0 }
}

fn safe_helper_mode(owner: u32, mode: u32) -> bool {
    owner == 0 && mode & 0o4000 != 0 && mode & 0o100 != 0 && mode & 0o027 == 0
}

pub fn current_helper_safe() -> bool {
    fs::metadata("/proc/self/exe").map(|m| m.is_file() && safe_helper_mode(m.uid(), m.mode())).unwrap_or(false)
}

/// Controls run in-process when the agent is root, otherwise through the setuid helper.
pub fn can_control() -> bool {
    #[cfg(test)]
    if fixture::enabled() { return true; }
    euid() == 0 || helper_ready()
}

pub fn control_reason() -> &'static str {
    "Power and fan controls need the agent control helper. Re-run the Vast Monitor agent install script on this host as an administrator."
}

fn root_trusted_executable(path: &Path) -> bool {
    let trusted_dirs = |path: &Path| path.ancestors().skip(1).all(|dir| {
        fs::metadata(dir).map(|m| m.is_dir() && m.uid() == 0 && m.mode() & 0o022 == 0).unwrap_or(false)
    });
    if !trusted_dirs(path) { return false; }
    let Ok(path) = fs::canonicalize(path) else { return false };
    let Ok(file) = fs::metadata(&path) else { return false };
    file.is_file() && file.uid() == 0 && file.mode() & 0o022 == 0 && trusted_dirs(&path)
}

fn nvidia_smi() -> Option<&'static str> {
    ["/usr/bin/nvidia-smi", "/usr/local/nvidia/bin/nvidia-smi", "/usr/local/bin/nvidia-smi"]
        .into_iter()
        .find(|path| Path::new(path).is_file() && (euid() != 0 || root_trusted_executable(Path::new(path))))
}

fn run_nvidia_smi(args: &[&str]) -> Result<String, String> {
    let program = nvidia_smi().ok_or_else(|| "nvidia-smi was not found on this host.".to_string())?;
    let output = Command::new(program)
        .args(args)
        .env_clear()
        .env("PATH", "/usr/sbin:/usr/bin:/sbin:/bin")
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .output()
        .map_err(|error| format!("Couldn’t run nvidia-smi: {error}"))?;
    if output.status.success() {
        return Ok(String::from_utf8_lossy(&output.stdout).into_owned());
    }
    let detail = String::from_utf8_lossy(&output.stderr).trim().lines().last().unwrap_or("").to_string();
    Err(if detail.is_empty() { "nvidia-smi did not accept the change.".to_string() } else { detail })
}

fn config_path() -> PathBuf {
    let directory = match env::var_os("VAST_AGENT_CONFIG") {
        Some(path) => PathBuf::from(path),
        None => PathBuf::from(env::var("HOME").unwrap_or_default()).join(".config/vast-monitor-agent"),
    };
    directory.join("controls.json")
}

fn saved_manual() -> Vec<String> {
    let value = fs::read(config_path())
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .unwrap_or(Value::Null);
    value
        .get("manual")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(Value::as_str).map(str::to_string).collect())
        .unwrap_or_default()
}

fn write_manual(manual: &[String]) -> std::io::Result<()> {
    let path = config_path();
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let payload = json!({ "manual": manual });
    let temporary = path.with_extension("json.tmp");
    fs::write(&temporary, payload.to_string())?;
    fs::rename(&temporary, &path)
}

/// NVML does not report whether a GPU fan is on its automatic curve, so manual fans are remembered.
fn remember_gpu_manual(id: &str, manual_on: bool) {
    let mut manual = saved_manual();
    manual.retain(|item| item != id);
    if manual_on {
        manual.push(id.to_string());
    }
    let _ = write_manual(&manual);
}

// ---------------------------------------------------------------- NVML (GPU fans)

struct Nvml {
    lib: *mut c_void,
}

type NvmlHandle = *mut c_void;
unsafe impl Send for Nvml {}

const RTLD_NOW: c_int = 2;

impl Nvml {
    fn load() -> Option<Nvml> {
        let name = CString::new("libnvidia-ml.so.1").ok()?;
        let lib = unsafe { dlopen(name.as_ptr(), RTLD_NOW) };
        if lib.is_null() {
            return None;
        }
        let nvml = Nvml { lib };
        let init: extern "C" fn() -> c_int = unsafe { nvml.symbol("nvmlInit_v2") }?;
        (init() == 0).then_some(nvml)
    }

    unsafe fn symbol<T: Copy>(&self, name: &str) -> Option<T> {
        let symbol = CString::new(name).ok()?;
        let pointer = dlsym(self.lib, symbol.as_ptr());
        if pointer.is_null() {
            return None;
        }
        Some(std::mem::transmute_copy::<*mut c_void, T>(&pointer))
    }

    fn device(&self, index: u32) -> Option<NvmlHandle> {
        type GetHandle = extern "C" fn(c_uint, *mut NvmlHandle) -> c_int;
        let get: GetHandle = unsafe { self.symbol("nvmlDeviceGetHandleByIndex_v2") }?;
        let mut device: NvmlHandle = std::ptr::null_mut();
        (get(index, &mut device) == 0 && !device.is_null()).then_some(device)
    }

    fn fan_count(&self, device: NvmlHandle) -> u32 {
        type GetCount = extern "C" fn(NvmlHandle, *mut c_uint) -> c_int;
        let Some(get): Option<GetCount> = (unsafe { self.symbol("nvmlDeviceGetNumFans") }) else { return 0 };
        let mut count: c_uint = 0;
        if get(device, &mut count) == 0 {
            count.min(16)
        } else {
            0
        }
    }

    fn fan_speed(&self, device: NvmlHandle, fan: u32) -> Option<u32> {
        type GetSpeed = extern "C" fn(NvmlHandle, c_uint, *mut c_uint) -> c_int;
        let get: GetSpeed = unsafe { self.symbol("nvmlDeviceGetFanSpeed_v2") }?;
        let mut speed: c_uint = 0;
        (get(device, fan, &mut speed) == 0).then_some(speed)
    }

    fn fan_target(&self, device: NvmlHandle, fan: u32) -> Option<u32> {
        type GetTarget = extern "C" fn(NvmlHandle, c_uint, *mut c_uint) -> c_int;
        let get: GetTarget = unsafe { self.symbol("nvmlDeviceGetTargetFanSpeed") }?;
        let mut speed = 0;
        (get(device, fan, &mut speed) == 0).then_some(speed)
    }

    fn fan_manual(&self, device: NvmlHandle, fan: u32) -> Option<bool> {
        type GetPolicy = extern "C" fn(NvmlHandle, c_uint, *mut c_uint) -> c_int;
        let get: GetPolicy = unsafe { self.symbol("nvmlDeviceGetFanControlPolicy_v2") }?;
        let mut policy = 0;
        if get(device, fan, &mut policy) != 0 { return None; }
        match policy {
            0 => Some(false), // NVML_FAN_POLICY_TEMPERATURE_CONTINOUS_SW
            1 => Some(true),  // NVML_FAN_POLICY_MANUAL
            _ => None,
        }
    }

    /// Intended fan speed in RPM (nvmlDeviceGetFanSpeedRPM, Maxwell and newer; None if the driver lacks it).
    fn fan_speed_rpm(&self, device: NvmlHandle, fan: u32) -> Option<u32> {
        #[repr(C)]
        struct FanSpeedInfo {
            version: u32,
            fan: u32,
            speed: u32,
        }
        type GetRpm = extern "C" fn(NvmlHandle, *mut FanSpeedInfo) -> c_int;
        let get: GetRpm = unsafe { self.symbol("nvmlDeviceGetFanSpeedRPM") }?;
        // nvmlFanSpeedInfo_v1 = sizeof(struct) | (1 << 24)
        let mut info = FanSpeedInfo { version: 12 | (1 << 24), fan, speed: 0 };
        (get(device, &mut info) == 0 && info.speed > 0).then_some(info.speed)
    }

    fn fan_range(&self, device: NvmlHandle) -> (u32, u32) {
        type GetRange = extern "C" fn(NvmlHandle, *mut c_uint, *mut c_uint) -> c_int;
        let Some(get): Option<GetRange> = (unsafe { self.symbol("nvmlDeviceGetMinMaxFanSpeed") }) else { return (0, 100) };
        let (mut low, mut high): (c_uint, c_uint) = (0, 100);
        if get(device, &mut low, &mut high) == 0 && high <= 100 && high >= low {
            (low, high)
        } else {
            (0, 100)
        }
    }

    fn set_fan(&self, device: NvmlHandle, fan: u32, percent: u32) -> Result<(), String> {
        type SetSpeed = extern "C" fn(NvmlHandle, c_uint, c_uint) -> c_int;
        let set: SetSpeed = unsafe { self.symbol("nvmlDeviceSetFanSpeed_v2") }
            .ok_or_else(|| "This NVIDIA driver does not let the agent control GPU fans.".to_string())?;
        match set(device, fan, percent) {
            0 => Ok(()),
            4 => Err("The host did not allow the GPU fan change. Check the control helper and NVIDIA driver.".to_string()),
            _ => Err("The NVIDIA driver rejected the GPU fan speed.".to_string()),
        }
    }

    fn reset_fan(&self, device: NvmlHandle, fan: u32) -> Result<(), String> {
        type ResetSpeed = extern "C" fn(NvmlHandle, c_uint) -> c_int;
        let reset: ResetSpeed = unsafe { self.symbol("nvmlDeviceSetDefaultFanSpeed_v2") }
            .ok_or_else(|| "This NVIDIA driver does not let the agent control GPU fans.".to_string())?;
        match reset(device, fan) {
            0 => Ok(()),
            4 => Err("The host did not allow the GPU fan change. Check the control helper and NVIDIA driver.".to_string()),
            _ => Err("The NVIDIA driver rejected the automatic fan setting.".to_string()),
        }
    }
}

// ---------------------------------------------------------------- validation

fn parse_number(value: &str) -> Option<f64> {
    let trimmed = value.trim();
    let number: f64 = trimmed.parse().ok()?;
    number.is_finite().then_some(number)
}

fn parse_bounded(value: &str, max: u32) -> Option<u32> {
    if value.is_empty() || value.len() > 3 || !value.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    value.parse::<u32>().ok().filter(|number| *number <= max)
}

fn parse_percent(value: &str) -> Option<u32> {
    parse_bounded(value, 100)
}

/// Applies one validated control operation. Shared by the helper (as root) and the agent (when root).
pub fn apply_control(args: &[String]) -> Result<(), String> {
    let arg = |index: usize| args.get(index).map(String::as_str).unwrap_or_default();
    let expected = match arg(0) { "power" => 3, "fan-gpu" => 4, "fan-gpu-auto" => 3, _ => 0 };
    if expected != 0 && args.len() != expected { return Err("Invalid control arguments.".to_string()); }
    match arg(0) {
        "power" => {
            let gpu = parse_bounded(arg(1), 63).ok_or_else(|| "Invalid GPU index.".to_string())?;
            let watts = parse_number(arg(2)).filter(|w| (10.0..=2000.0).contains(w))
                .ok_or_else(|| "Enter a watt limit between 10 W and 2000 W.".to_string())?;
            let watts = watts.round() as u32;
            run_nvidia_smi(&["-i", &gpu.to_string(), "-pl", &watts.to_string()]).map(|_| ())
        }
        "fan-gpu" => {
            let gpu = parse_bounded(arg(1), 63).ok_or_else(|| "Invalid GPU index.".to_string())?;
            let fan = parse_bounded(arg(2), 15).ok_or_else(|| "Invalid GPU fan.".to_string())?;
            let percent = parse_percent(arg(3)).ok_or_else(|| "Enter a fan speed between 0 % and 100 %.".to_string())?;
            let nvml = Nvml::load().ok_or_else(|| "The NVIDIA management library is not available.".to_string())?;
            let device = nvml.device(gpu).ok_or_else(|| "GPU not found.".to_string())?;
            nvml.set_fan(device, fan, percent)
        }
        "fan-gpu-auto" => {
            let gpu = parse_bounded(arg(1), 63).ok_or_else(|| "Invalid GPU index.".to_string())?;
            let fan = parse_bounded(arg(2), 15).ok_or_else(|| "Invalid GPU fan.".to_string())?;
            let nvml = Nvml::load().ok_or_else(|| "The NVIDIA management library is not available.".to_string())?;
            let device = nvml.device(gpu).ok_or_else(|| "GPU not found.".to_string())?;
            nvml.reset_fan(device, fan)
        }
        _ => Err("Unknown control operation.".to_string()),
    }
}

pub fn helper_main(args: &[String]) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    if euid() != 0 {
        println!("{}", json!({ "ok": false, "error": "The Vast Monitor control helper needs root privileges." }));
        std::process::exit(1);
    }
    match apply_control(args) {
        Ok(()) => {
            println!("{}", json!({ "ok": true }));
            Ok(())
        }
        Err(error) => {
            println!("{}", json!({ "ok": false, "error": error }));
            std::process::exit(1);
        }
    }
}

fn run_control(args: &[&str]) -> Result<(), String> {
    #[cfg(test)]
    if let Some(result) = fixture::write(args) { return result; }
    if euid() == 0 {
        let owned: Vec<String> = args.iter().map(|value| value.to_string()).collect();
        return apply_control(&owned);
    }
    if !helper_ready() {
        return Err(control_reason().to_string());
    }
    let output = Command::new(HELPER)
        .arg("--control")
        .args(args)
        .env_clear()
        .env("PATH", "/usr/sbin:/usr/bin:/sbin:/bin")
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .output()
        .map_err(|_| control_reason().to_string())?;
    let text = String::from_utf8_lossy(&output.stdout);
    let reply: Value = serde_json::from_str(text.trim()).unwrap_or(Value::Null);
    if output.status.success() && reply.get("ok").and_then(Value::as_bool) == Some(true) {
        return Ok(());
    }
    let message = reply.get("error").and_then(Value::as_str).unwrap_or("").to_string();
    Err(if message.is_empty() { "The control helper did not apply the change.".to_string() } else { message })
}

// ---------------------------------------------------------------- power limits

struct GpuRow {
    index: u32,
    name: String,
    limit: Option<f64>,
    default: Option<f64>,
    min: Option<f64>,
    max: Option<f64>,
    draw: Option<f64>,
}

fn gpu_rows() -> Vec<GpuRow> {
    #[cfg(test)]
    if let Some(rows) = fixture::rows() { return rows; }
    let Ok(text) = run_nvidia_smi(&[
        "--query-gpu=index,name,power.limit,power.default_limit,power.min_limit,power.max_limit,power.draw",
        "--format=csv,noheader,nounits",
    ]) else {
        return Vec::new();
    };
    text.lines()
        .take(32)
        .filter_map(|line| {
            let columns: Vec<&str> = line.split(',').map(str::trim).collect();
            if columns.len() != 7 {
                return None;
            }
            let index = parse_bounded(columns[0], 63)?;
            Some(GpuRow {
                index,
                name: columns[1].chars().take(80).collect(),
                limit: parse_number(columns[2]),
                default: parse_number(columns[3]),
                min: parse_number(columns[4]),
                max: parse_number(columns[5]),
                draw: parse_number(columns[6]),
            })
        })
        .collect()
}

pub fn power_state() -> Value {
    let control = can_control();
    let gpus: Vec<Value> = gpu_rows()
        .into_iter()
        // A GPU without a reported limit range cannot be shown or edited; never emit nulls.
        .filter(|gpu| gpu.limit.is_some() && gpu.default.is_some() && gpu.min.is_some() && gpu.max.is_some())
        .map(|gpu| {
            json!({
                "index": gpu.index, "name": gpu.name,
                "limit": gpu.limit, "default": gpu.default, "min": gpu.min, "max": gpu.max, "draw": gpu.draw,
            })
        })
        .collect();
    json!({
        "version": 1, "control": control, "reason": if control { "" } else { control_reason() },
        "gpus": gpus,
    })
}

fn reported_power_limit(state: &Value, index: u32) -> Option<f64> {
    state.get("gpus")?.as_array()?.iter()
        .find(|gpu| gpu.get("index").and_then(Value::as_u64) == Some(u64::from(index)))?
        .get("limit")?.as_f64()
}

fn power_limit_confirmed(state: &Value, index: u32, watts: f64) -> bool {
    reported_power_limit(state, index).is_some_and(|limit| (limit - watts).abs() < 0.5)
}

pub fn set_power(body: &Value) -> Result<Value, String> {
    let index = body.get("index").and_then(Value::as_u64).filter(|i| *i <= 63)
        .ok_or_else(|| "Choose a GPU.".to_string())? as u32;
    let gpu = gpu_rows().into_iter().find(|gpu| gpu.index == index)
        .ok_or_else(|| "That GPU was not found on this host.".to_string())?;
    let reset = body.get("default").and_then(Value::as_bool) == Some(true);
    let (low, high) = (gpu.min.unwrap_or(10.0), gpu.max.unwrap_or(2000.0));
    let watts = if reset {
        gpu.default.ok_or_else(|| "This GPU does not report a default power limit.".to_string())?
    } else {
        let requested = match body.get("watts") {
            Some(Value::Number(number)) => number.as_f64(),
            Some(Value::String(text)) => parse_number(text),
            _ => None,
        }
        .ok_or_else(|| "Enter a power limit in watts.".to_string())?;
        if requested < low - 0.5 || requested > high + 0.5 {
            return Err(format!("Set a power limit between {:.0} W and {:.0} W.", low, high));
        }
        requested
    };
    if !can_control() {
        return Err(control_reason().to_string());
    }
    let watts = watts.round().clamp(1.0, 2000.0);
    run_control(&["power", &index.to_string(), &format!("{:.0}", watts)])?;
    // Some drivers do not expose the new limit in the first read after a write. Check
    // the same GPU again, but never retry the hardware write or claim an unconfirmed value.
    let mut state = power_state();
    for _ in 0..2 {
        if power_limit_confirmed(&state, index, watts) { return Ok(state); }
        std::thread::sleep(std::time::Duration::from_millis(250));
        state = power_state();
    }
    if power_limit_confirmed(&state, index, watts) { return Ok(state); }
    Err(match reported_power_limit(&state, index) {
        Some(limit) => format!("GPU {index} still reports {limit:.0} W after requesting {watts:.0} W."),
        None => format!("Could not confirm the {watts:.0} W limit on GPU {index}."),
    })
}

// ---------------------------------------------------------------- fans

struct FanRecord {
    id: String,
    title: String,
    detail: String,
    percent: Option<u32>,
    min: u32,
    max: u32,
    rpm: Option<u32>,
    mode: &'static str,
    target_percent: Option<u32>,
    /// NVIDIA-reported control policy (true = manual, false = automatic). None when the driver
    /// does not expose it — never falls back to the locally remembered list for verification.
    nvml_manual: Option<bool>,
}

fn gpu_fans() -> Vec<FanRecord> {
    #[cfg(test)]
    if let Some(fans) = fixture::fans() { return fans; }
    let mut fans = Vec::new();
    let rows = gpu_rows();
    if rows.is_empty() {
        return fans;
    }
    let nvml = Nvml::load();
    let manual = saved_manual();
    for gpu in rows {
        let model = gpu.name.clone();
        if let Some(nvml) = nvml.as_ref() {
            if let Some(device) = nvml.device(gpu.index) {
                let (low, high) = nvml.fan_range(device);
                for fan in 0..nvml.fan_count(device) {
                    let id = format!("gpu{}/fan{}", gpu.index, fan);
                    let nvml_manual = nvml.fan_manual(device, fan);
                    let is_manual = nvml_manual.unwrap_or_else(|| manual.contains(&id));
                    let target_percent = if is_manual { nvml.fan_target(device, fan) } else { None };
                    fans.push(FanRecord {
                        id,
                        title: format!("GPU {} · Fan {}", gpu.index, fan + 1),
                        detail: model.clone(),
                        percent: target_percent.or_else(|| nvml.fan_speed(device, fan)),
                        min: low,
                        max: high,
                        rpm: nvml.fan_speed_rpm(device, fan),
                        mode: if is_manual { "manual" } else { "auto" },
                        target_percent,
                        nvml_manual,
                    });
                }
            }
        }
    }
    fans
}

fn fans_json(fans: Vec<FanRecord>) -> Value {
    let control = can_control();
    let fans: Vec<Value> = fans
        .into_iter()
        .map(|fan| {
            json!({
                "id": fan.id, "kind": "gpu", "title": fan.title, "detail": fan.detail,
                "percent": fan.percent, "min": fan.min, "max": fan.max, "rpm": fan.rpm, "mode": fan.mode,
                "target_percent": fan.target_percent,
            })
        })
        .collect();
    json!({
        "version": 1, "control": control,
        "reason": if control { "" } else { control_reason() }, "fans": fans,
    })
}

pub fn fans_state() -> Value {
    fans_json(gpu_fans())
}

fn requested_percent(body: &Value, low: u32, high: u32) -> Result<Option<u32>, String> {
    let value = match body.get("percent") {
        Some(Value::Number(number)) => number.as_f64(),
        Some(Value::String(text)) => parse_number(text),
        _ => None,
    }
    .ok_or_else(|| "Enter a fan speed between 0 % and 100 %.".to_string())?;
    if value < low as f64 - 0.5 || value > high as f64 + 0.5 {
        return Err(format!("Set a fan speed between {low} % and {high} %."));
    }
    Ok(Some(value.round().clamp(0.0, 100.0) as u32))
}

fn gpu_index_of(id: &str) -> Option<u32> {
    id.split('/').next()?.strip_prefix("gpu")?.parse::<u32>().ok()
}

fn apply_gpu_fan(id: &str, percent: Option<u32>) -> Result<(), String> {
    let parts: Vec<&str> = id.split('/').collect();
    let gpu = parts.first().and_then(|part| part.strip_prefix("gpu")).and_then(|digits| digits.parse::<u32>().ok())
        .ok_or_else(|| "Invalid GPU fan.".to_string())?;
    let index = parts.get(1).and_then(|part| part.strip_prefix("fan")).and_then(|digits| digits.parse::<u32>().ok())
        .ok_or_else(|| "Invalid GPU fan.".to_string())?;
    match percent {
        Some(value) => run_control(&["fan-gpu", &gpu.to_string(), &index.to_string(), &value.to_string()])?,
        None => run_control(&["fan-gpu-auto", &gpu.to_string(), &index.to_string()])?,
    }
    #[cfg(test)]
    if fixture::enabled() { return Ok(()); }
    remember_gpu_manual(id, percent.is_some());
    Ok(())
}

/// A GPU fan write is confirmed only by NVIDIA's own readback: the reported policy must match
/// the requested mode, and a manual write needs a matching NVIDIA-reported target speed.
fn gpu_fans_confirmed(fans: &[FanRecord], ids: &[String], percent: Option<u32>) -> bool {
    let manual = percent.is_some();
    ids.iter().all(|id| fans.iter().any(|fan| {
        fan.id == *id && fan.nvml_manual == Some(manual) &&
            (!manual || fan.target_percent == percent)
    }))
}

fn read_gpu_fan_change(ids: &[String], percent: Option<u32>) -> Result<Value, String> {
    let fans = gpu_fans();
    if gpu_fans_confirmed(&fans, ids, percent) { return Ok(fans_json(fans)); }
    std::thread::sleep(std::time::Duration::from_millis(250));
    let fans = gpu_fans();
    if gpu_fans_confirmed(&fans, ids, percent) { return Ok(fans_json(fans)); }
    let readback_unavailable = ids.iter().any(|id| fans.iter().find(|fan| fan.id == *id)
        .is_none_or(|fan| fan.nvml_manual.is_none() || (percent.is_some() && fan.target_percent.is_none())));
    Err(if readback_unavailable {
        "The NVIDIA driver does not report the fan setting, so the change could not be verified.".to_string()
    } else {
        "The NVIDIA driver did not confirm the requested fan setting.".to_string()
    })
}

// Keep GPU fan writes behind one lock so concurrent config saves do not lose a manual id.
static FAN_CHANGE: Mutex<()> = Mutex::new(());

pub fn set_fan(body: &Value) -> Result<Value, String> {
    let _change = FAN_CHANGE.lock().map_err(|_| "Fan controls are temporarily unavailable.")?;
    let mode = body.get("mode").and_then(Value::as_str).unwrap_or("manual").to_string();
    if mode != "manual" && mode != "auto" {
        return Err("Choose automatic or manual fan control.".to_string());
    }
    let fans = gpu_fans();
    // One slider per GPU: {"gpu": 0, "mode": …} drives every fan of that GPU together.
    if let Some(index) = body.get("gpu") {
        let index = index.as_u64().filter(|value| *value <= 63)
            .ok_or_else(|| "Choose a GPU.".to_string())? as u32;
        let group: Vec<FanRecord> = fans.into_iter().filter(|fan| gpu_index_of(&fan.id) == Some(index)).collect();
        if group.is_empty() {
            return Err(format!("No GPU fans were found for GPU {index}."));
        }
        if !can_control() {
            return Err(control_reason().to_string());
        }
        let low = group.iter().map(|fan| fan.min).max().unwrap_or(0);
        let high = group.iter().map(|fan| fan.max).min().unwrap_or(100).min(100);
        let percent = if mode == "manual" { requested_percent(body, low, high)? } else { None };
        for fan in &group {
            apply_gpu_fan(&fan.id, percent)?;
        }
        let ids: Vec<String> = group.into_iter().map(|fan| fan.id).collect();
        return read_gpu_fan_change(&ids, percent);
    }
    if body.get("group").is_some() {
        return Err("Unknown fan group.".to_string());
    }
    let id = body.get("id").and_then(Value::as_str).unwrap_or_default().to_string();
    let fan = fans.into_iter().find(|fan| fan.id == id)
        .ok_or_else(|| "That fan is no longer available on this host.".to_string())?;
    if !can_control() {
        return Err(control_reason().to_string());
    }
    let percent = if mode == "manual" { requested_percent(body, fan.min, fan.max)? } else { None };
    apply_gpu_fan(&fan.id, percent)?;
    read_gpu_fan_change(std::slice::from_ref(&fan.id), percent)
}

// In-memory device and helper substitute, compiled only into tests. It never
// calls the real helper, NVIDIA tools, driver, or persistent control config.
#[cfg(test)]
pub(crate) mod fixture {
    use super::*;
    struct Device { watts: f64, fan: Option<u32>, confirm: bool }
    static DEVICE: Mutex<Option<Device>> = Mutex::new(None);
    pub fn start() { *DEVICE.lock().unwrap() = Some(Device { watts: 250.0, fan: None, confirm: true }); }
    pub fn stop() { *DEVICE.lock().unwrap() = None; }
    pub fn reject_readback() { DEVICE.lock().unwrap().as_mut().unwrap().confirm = false; }
    pub fn enabled() -> bool { DEVICE.lock().unwrap().is_some() }
    pub(super) fn rows() -> Option<Vec<GpuRow>> {
        let device = DEVICE.lock().unwrap();
        let device = device.as_ref()?;
        Some(vec![GpuRow { index: 0, name: "fixture GPU".into(), limit: Some(device.watts), default: Some(250.0), min: Some(100.0), max: Some(400.0), draw: Some(150.0) }])
    }
    pub(super) fn fans() -> Option<Vec<FanRecord>> {
        let device = DEVICE.lock().unwrap();
        let device = device.as_ref()?;
        Some(vec![FanRecord { id: "gpu0/fan0".into(), title: "fixture fan".into(), detail: "fixture GPU".into(), percent: Some(device.fan.unwrap_or(40)), min: 20, max: 100, rpm: Some(1000), mode: if device.fan.is_some() { "manual" } else { "auto" }, target_percent: device.fan, nvml_manual: Some(device.fan.is_some()) }])
    }
    pub(super) fn write(args: &[&str]) -> Option<Result<(), String>> {
        let mut device = DEVICE.lock().unwrap();
        let device = device.as_mut()?;
        match args {
            ["power", "0", watts] => if device.confirm { device.watts = watts.parse().unwrap(); },
            ["fan-gpu", "0", "0", percent] => if device.confirm { device.fan = Some(percent.parse().unwrap()); },
            ["fan-gpu-auto", "0", "0"] => if device.confirm { device.fan = None; },
            _ => return Some(Err("Unexpected fixture operation".into())),
        }
        Some(Ok(()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn execute_access_checks_actual_effective_permissions() {
        use std::os::unix::fs::PermissionsExt;
        let path = std::env::temp_dir().join(format!("vast-execute-{}", std::process::id()));
        fs::write(&path, b"fixture").unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        assert!(!effective_execute(&path));
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
        assert!(effective_execute(&path));
        fs::remove_file(&path).unwrap();
        assert!(!effective_execute(&path));
    }

    #[test]
    fn helper_must_be_root_owned_and_not_world_accessible_or_group_writable() {
        assert!(safe_helper_mode(0, 0o4750));
        assert!(!safe_helper_mode(0, 0o4755));
        assert!(!safe_helper_mode(0, 0o4770));
        assert!(!safe_helper_mode(1000, 0o4750));
        assert!(!safe_helper_mode(0, 0o0750));
        assert!(apply_control(&["fan-gpu-auto".into(), "0".into(), "0".into(), "extra".into()]).is_err());
    }

    fn gpu_fan(id: &str, policy: Option<bool>, target: Option<u32>) -> FanRecord {
        FanRecord {
            id: id.to_string(), title: String::new(), detail: String::new(), percent: None,
            min: 0, max: 100, rpm: None, mode: "auto", target_percent: target, nvml_manual: policy,
        }
    }

    #[test]
    fn gpu_fan_write_requires_nvidia_reported_policy_and_target() {
        let ids = ["gpu1/fan0".to_string(), "gpu1/fan1".to_string()];
        let fans = vec![
            gpu_fan("gpu0/fan0", Some(false), None),
            gpu_fan("gpu1/fan0", Some(true), Some(70)),
            gpu_fan("gpu1/fan1", Some(true), Some(50)),
        ];
        assert!(!gpu_fans_confirmed(&fans, &ids, Some(70)));
        let mut fans = fans;
        fans[2].target_percent = Some(70);
        assert!(gpu_fans_confirmed(&fans, &ids, Some(70)));
        fans[2].target_percent = None;
        assert!(!gpu_fans_confirmed(&fans, &ids, Some(70))); // Target readback unavailable → unverified.
        fans[2].target_percent = Some(70);
        fans[2].nvml_manual = None; // Remembered manual flag is not NVIDIA readback.
        assert!(!gpu_fans_confirmed(&fans, &ids, Some(70)));
        fans[2].nvml_manual = Some(false);
        assert!(!gpu_fans_confirmed(&fans, &ids, Some(70)));
        let auto_fans = vec![gpu_fan("gpu1/fan0", Some(false), None), gpu_fan("gpu1/fan1", Some(false), None)];
        assert!(gpu_fans_confirmed(&auto_fans, &ids, None));
        assert!(!gpu_fans_confirmed(&auto_fans, &ids, Some(50)));
        let unread = vec![gpu_fan("gpu1/fan0", None, None), gpu_fan("gpu1/fan1", None, None)];
        assert!(!gpu_fans_confirmed(&unread, &ids, None));
        assert!(!gpu_fans_confirmed(&fans, &ids, None));
    }

    #[test]
    fn power_write_succeeds_only_when_target_gpu_reports_requested_limit() {
        let stale = json!({"gpus": [{"index":0,"limit":310.0}, {"index":1,"limit":280.0}]});
        let current = json!({"gpus": [{"index":0,"limit":310.0}, {"index":1,"limit":310.0}]});
        assert!(!power_limit_confirmed(&stale, 1, 310.0));
        assert!(power_limit_confirmed(&current, 1, 310.0));
        assert!(!power_limit_confirmed(&current, 2, 310.0));
        assert!(!power_limit_confirmed(&json!({"gpus":[{"index":1,"limit":null}]}), 1, 310.0));
    }

    #[test]
    fn validates_control_arguments() {
        assert_eq!(parse_percent("100"), Some(100));
        assert_eq!(parse_percent("0"), Some(0));
        assert_eq!(parse_percent("101"), None);
        assert_eq!(parse_percent("-1"), None);
        assert_eq!(parse_percent("55.5"), None);
        assert_eq!(parse_bounded("0", 63), Some(0));
        assert_eq!(parse_bounded("64", 63), None);
    }

    #[test]
    fn rejects_unknown_operations_without_touching_hardware() {
        let args = vec!["format-disk".to_string()];
        assert_eq!(apply_control(&args), Err("Unknown control operation.".to_string()));
        let args = vec!["fan-pwm".to_string(), "hwmon6".to_string(), "1".to_string(), "50".to_string()];
        assert_eq!(apply_control(&args), Err("Unknown control operation.".to_string()));
    }

    #[test]
    fn nvml_fan_speed_info_version_matches_the_v1_struct() {
        assert_eq!(12 | (1 << 24), 0x0100_000C);
    }

    #[test]
    #[allow(deprecated)]
    fn config_keeps_only_gpu_manual_ids() {
        let directory = std::env::temp_dir().join(format!("vast-controls-test-{}", std::process::id()));
        fs::create_dir_all(&directory).unwrap();
        std::env::set_var("VAST_AGENT_CONFIG", &directory);
        fs::write(directory.join("controls.json"),
            r#"{"fanRoles":{"hwmon6/pwm1":"cpu"},"pwmAutoModes":{"hwmon6/pwm1":5},"manual":["gpu0/fan0"]}"#).unwrap();
        assert_eq!(saved_manual(), vec!["gpu0/fan0".to_string()]);
        remember_gpu_manual("gpu0/fan0", false);
        remember_gpu_manual("gpu1/fan1", true);
        assert_eq!(saved_manual(), vec!["gpu1/fan1".to_string()]);
        let stored: Value = serde_json::from_slice(&fs::read(directory.join("controls.json")).unwrap()).unwrap();
        assert_eq!(stored, json!({ "manual": ["gpu1/fan1"] }));
        std::env::remove_var("VAST_AGENT_CONFIG");
        fs::remove_dir_all(&directory).unwrap();
    }
}
