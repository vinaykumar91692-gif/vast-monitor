//! GPU power limits and fan control for the Vast Monitor agent.
//!
//! Reads are unprivileged (nvidia-smi, NVML through dlopen, hwmon sysfs). Changes run through
//! the setuid helper installed at `/usr/local/libexec/vast-monitor-agent-helper` (a copy of this
//! binary invoked with `--control`), or directly when the agent itself runs as root.

use serde_json::{json, Value};
use std::{
    env,
    ffi::{c_char, c_int, c_uint, c_void, CString},
    fs,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::Mutex,
};
use std::collections::HashMap;

pub const HELPER: &str = "/usr/local/libexec/vast-monitor-agent-helper";

extern "C" {
    fn geteuid() -> c_uint;
    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

fn euid() -> u32 {
    unsafe { geteuid() }
}

fn helper_ready() -> bool {
    fs::metadata(HELPER)
        .map(|m| m.uid() == 0 && (m.mode() & 0o4000) != 0 && (m.mode() & 0o111) != 0)
        .unwrap_or(false)
}

/// Controls run in-process when the agent is root, otherwise through the setuid helper.
pub fn can_control() -> bool {
    euid() == 0 || helper_ready()
}

pub fn control_reason() -> &'static str {
    "Power and fan controls need the agent control helper. Re-run the Vast Monitor agent install script on this host as an administrator."
}

fn nvidia_smi() -> Option<&'static str> {
    ["/usr/bin/nvidia-smi", "/usr/local/nvidia/bin/nvidia-smi", "/usr/local/bin/nvidia-smi"]
        .into_iter()
        .find(|path| Path::new(path).is_file())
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

fn saved_state() -> (serde_json::Map<String, Value>, Vec<String>) {
    let value = fs::read(config_path())
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .unwrap_or(Value::Null);
    let modes = value.get("pwmAutoModes").and_then(Value::as_object).cloned().unwrap_or_default();
    let manual = value
        .get("manual")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(Value::as_str).map(str::to_string).collect())
        .unwrap_or_default();
    (modes, manual)
}

fn saved_modes() -> serde_json::Map<String, Value> {
    saved_state().0
}

fn write_controls(modes: &serde_json::Map<String, Value>, manual: &[String], roles: &serde_json::Map<String, Value>) -> std::io::Result<()> {
    let path = config_path();
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let payload = json!({ "pwmAutoModes": modes, "manual": manual, "fanRoles": roles });
    let temporary = path.with_extension("json.tmp");
    fs::write(&temporary, payload.to_string())?;
    fs::rename(&temporary, &path)
}

fn store_state(modes: &serde_json::Map<String, Value>, manual: &[String]) {
    let _ = write_controls(modes, manual, &saved_roles());
}

/// Fan roles the user picked on the Controls page ("hwmon6/pwm1" → "cpu", …).
fn saved_roles() -> serde_json::Map<String, Value> {
    fs::read(config_path())
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .and_then(|value| value.get("fanRoles").and_then(Value::as_object).cloned())
        .unwrap_or_default()
}

fn remember_role(id: &str, role: &str, superseded: &[String]) -> Result<(), String> {
    let (modes, manual) = saved_state();
    let mut roles = saved_roles();
    for previous in superseded {
        roles.remove(previous);
    }
    if role.is_empty() {
        roles.remove(id);
    } else {
        // The role was confirmed unclaimed by any other current controller. Don't leave an
        // offline controller's old override around to reclaim it when that device returns.
        roles.retain(|_, value| value.as_str() != Some(role));
        roles.insert(id.to_string(), json!(role));
    }
    write_controls(&modes, &manual, &roles).map_err(|_| "Could not save the fan type on this host.".to_string())
}

fn remember_mode(id: &str, mode: u32) {
    let (mut modes, manual) = saved_state();
    modes.insert(id.to_string(), json!(mode));
    store_state(&modes, &manual);
}

/// NVML does not report whether a GPU fan is on its automatic curve, so manual fans are remembered.
fn remember_gpu_manual(id: &str, manual_on: bool) {
    let (modes, mut manual) = saved_state();
    manual.retain(|item| item != id);
    if manual_on {
        manual.push(id.to_string());
    }
    store_state(&modes, &manual);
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

fn parse_hwmon(value: &str) -> Option<String> {
    let digits = value.strip_prefix("hwmon")?;
    (!digits.is_empty() && digits.len() <= 2 && digits.bytes().all(|b| b.is_ascii_digit()))
        .then(|| value.to_string())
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

fn read_trimmed(path: impl AsRef<Path>) -> Option<String> {
    fs::read_to_string(path).ok().map(|text| text.trim().to_string())
}

fn read_number(path: impl AsRef<Path>) -> Option<f64> {
    read_trimmed(path).and_then(|text| parse_number(&text))
}

/// Applies one validated control operation. Shared by the helper (as root) and the agent (when root).
pub fn apply_control(args: &[String]) -> Result<(), String> {
    apply_control_at(Path::new("/sys/class/hwmon"), args)
}

fn apply_control_at(root: &Path, args: &[String]) -> Result<(), String> {
    let arg = |index: usize| args.get(index).map(String::as_str).unwrap_or_default();
    match arg(0) {
        "power" => {
            let gpu = parse_bounded(arg(1), 63).ok_or_else(|| "Invalid GPU index.".to_string())?;
            let watts = parse_number(arg(2)).filter(|w| (10.0..=2000.0).contains(w))
                .ok_or_else(|| "Enter a watt limit between 10 W and 2000 W.".to_string())?;
            let watts = watts.round() as u32;
            run_nvidia_smi(&["-i", &gpu.to_string(), "-pl", &watts.to_string()]).map(|_| ())
        }
        "fan-pwm" => {
            let hwmon = parse_hwmon(arg(1)).ok_or_else(|| "Invalid sensor name.".to_string())?;
            let pwm = parse_bounded(arg(2), 16).filter(|n| *n > 0).ok_or_else(|| "Invalid fan channel.".to_string())?;
            let percent = parse_percent(arg(3)).ok_or_else(|| "Enter a fan speed between 0 % and 100 %.".to_string())?;
            let directory = root.join(&hwmon);
            let enable = directory.join(format!("pwm{pwm}_enable"));
            let value = directory.join(format!("pwm{pwm}"));
            // Manual mode first, then the duty value, as documented for hwmon pwm attributes.
            fs::write(&enable, "1\n").map_err(|error| format!("Couldn’t switch the fan to manual mode: {error}"))?;
            let duty = ((percent as f64) * 255.0 / 100.0).round().clamp(0.0, 255.0) as u32;
            fs::write(&value, format!("{duty}\n")).map_err(|error| format!("Couldn’t set the fan speed: {error}"))
        }
        "fan-pwm-auto" => {
            let hwmon = parse_hwmon(arg(1)).ok_or_else(|| "Invalid sensor name.".to_string())?;
            let pwm = parse_bounded(arg(2), 16).filter(|n| *n > 0).ok_or_else(|| "Invalid fan channel.".to_string())?;
            let mode = parse_bounded(arg(3), 7).ok_or_else(|| "Invalid automatic fan mode.".to_string())?;
            // 0 is full speed and 1 is manual — neither is automatic control.
            let mode = match mode {
                1 => 2,
                2..=5 => mode,
                _ => return Err("Invalid automatic fan mode.".to_string()),
            };
            fs::write(root.join(&hwmon).join(format!("pwm{pwm}_enable")), format!("{mode}\n"))
                .map_err(|error| format!("Couldn’t restore automatic fan control: {error}"))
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

/// Entry point for the setuid helper: prints one JSON line and exits non-zero on failure.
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
    kind: &'static str,
    title: String,
    detail: Option<String>,
    percent: Option<u32>,
    min: Option<u32>,
    max: Option<u32>,
    rpm: Option<u32>,
    mode: &'static str,
    role: Option<String>,
    role_saved: Option<String>,
    role_auto: Option<String>,
    target_percent: Option<u32>,
    /// NVIDIA-reported control policy (true = manual, false = automatic). None when the driver
    /// does not expose it — never falls back to the locally remembered list for verification.
    nvml_manual: Option<bool>,
}

/// Fan roles: what a header or pump is, from a kernel label, an lm-sensors label or the user's pick.
const ROLE_CODES: [&str; 14] = [
    "cpu", "cpu_opt", "chassis", "chassis1", "chassis2", "chassis3", "chassis4",
    "aio", "water", "gpu", "chipset", "m2", "vrm", "psu",
];

fn role_label(role: &str) -> Option<&'static str> {
    match role {
        "cpu" => Some("CPU fan"),
        "cpu_opt" => Some("CPU optional fan"),
        "chassis" => Some("Chassis fan"),
        "chassis1" => Some("Chassis fan 1"),
        "chassis2" => Some("Chassis fan 2"),
        "chassis3" => Some("Chassis fan 3"),
        "chassis4" => Some("Chassis fan 4"),
        "aio" => Some("AIO pump"),
        "water" => Some("Water pump"),
        "gpu" => Some("GPU fan"),
        "chipset" => Some("Chipset fan"),
        "m2" => Some("M.2 fan"),
        "vrm" => Some("VRM fan"),
        "psu" => Some("PSU fan"),
        _ => None,
    }
}

/// Turn a hwmon or lm-sensors label ("CPU Fan", "CHA_FAN1", "AIO_PUMP", "PCH FAN", …) into a role code.
fn classify_label(label: &str) -> Option<String> {
    let clean: String = label.to_lowercase().chars().filter(|c| c.is_ascii_alphanumeric()).collect();
    if clean.is_empty() {
        return None;
    }
    if clean.contains("cpu") {
        return Some(if clean.contains("opt") { "cpu_opt" } else { "cpu" }.to_string());
    }
    if clean.contains("aio") {
        return Some("aio".to_string());
    }
    if clean.contains("pump") || clean.contains("water") {
        return Some("water".to_string());
    }
    if clean.contains("chassis") || clean.starts_with("cha") || clean.contains("case") || clean.contains("sys") {
        let digits: String = clean.chars().rev().take_while(|c| c.is_ascii_digit()).collect::<String>().chars().rev().collect();
        if let Ok(number) = digits.parse::<u32>() {
            if (1..=4).contains(&number) {
                return Some(format!("chassis{number}"));
            }
        }
        return Some("chassis".to_string());
    }
    if clean.contains("gpu") || clean.contains("vga") {
        return Some("gpu".to_string());
    }
    if clean.contains("chipset") || clean.contains("pch") {
        return Some("chipset".to_string());
    }
    if clean.contains("m2") || clean.contains("nvme") {
        return Some("m2".to_string());
    }
    if clean.contains("vrm") || clean.contains("mos") {
        return Some("vrm".to_string());
    }
    if clean.contains("psu") {
        return Some("psu".to_string());
    }
    None
}

fn resolve_role(
    id: &str,
    kernel_label: Option<&str>,
    config_label: Option<&str>,
    saved: &serde_json::Map<String, Value>,
) -> (Option<String>, Option<String>) {
    let stored = saved
        .get(id)
        .and_then(Value::as_str)
        .filter(|role| role_label(role).is_some())
        .map(str::to_string);
    if stored.is_some() {
        return (stored.clone(), stored);
    }
    (detect_role(kernel_label, config_label), None)
}

fn detect_role(kernel_label: Option<&str>, config_label: Option<&str>) -> Option<String> {
    kernel_label.and_then(classify_label).or_else(|| config_label.and_then(classify_label))
}

fn fan_title(role: &Option<String>, label: Option<&str>, fallback: String) -> String {
    if let Some(name) = role.as_deref().and_then(role_label) {
        return name.to_string();
    }
    match label.map(str::trim).filter(|text| !text.is_empty()) {
        Some(text) => text.to_string(),
        None => fallback,
    }
}

fn glob_matches(pattern: &str, name: &str) -> bool {
    fn go(p: &[u8], n: &[u8]) -> bool {
        if p.is_empty() {
            return n.is_empty();
        }
        if p[0] == b'*' {
            return go(&p[1..], n) || (!n.is_empty() && go(p, &n[1..]));
        }
        !n.is_empty() && p[0].eq_ignore_ascii_case(&n[0]) && go(&p[1..], &n[1..])
    }
    go(pattern.as_bytes(), name.as_bytes())
}

/// lm-sensors chip blocks use names like "nct6798-*" (chip-bus-address), while hwmon reports "nct6798".
fn chip_pattern_matches(pattern: &str, chip: &str) -> bool {
    // Only use driver-wide selectors when we have no bus/address identity.
    glob_matches(pattern, chip) || pattern.strip_suffix("-*").is_some_and(|driver| glob_matches(driver, chip))
}

/// Read `label fanN "…"` / `label pwmN "…"` from one lm-sensors config text for a matching chip block.
fn parse_sensors_config(text: &str, chip: &str, labels: &mut HashMap<u32, String>) {
    let mut active = false;
    for raw in text.lines() {
        let line = raw.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("chip") {
            if rest.starts_with(char::is_whitespace) {
                active = false;
                let mut cursor = rest.trim();
                while let Some(start) = cursor.find('"') {
                    let Some(end) = cursor[start + 1..].find('"') else { break };
                    if chip_pattern_matches(&cursor[start + 1..start + 1 + end], chip) {
                        active = true;
                    }
                    cursor = &cursor[start + 1 + end + 1..];
                }
                continue;
            }
        }
        if !active {
            continue;
        }
        let mut parts = line.splitn(2, char::is_whitespace);
        if parts.next() != Some("label") {
            continue;
        }
        let rest = parts.next().unwrap_or("").trim();
        let mut tokens = rest.splitn(2, char::is_whitespace);
        let attr = tokens.next().unwrap_or("");
        let value = tokens.next().unwrap_or("").trim().trim_matches('"');
        let channel = attr
            .strip_prefix("pwm")
            .or_else(|| attr.strip_prefix("fan"))
            .and_then(|digits| digits.parse::<u32>().ok());
        if let Some(channel) = channel {
            if (1..=16).contains(&channel) && !value.is_empty() {
                labels.insert(channel, value.to_string());
            }
        }
    }
}

/// Labels from the standard lm-sensors configuration (`/etc/sensors3.conf`, then `/etc/sensors.d/*.conf`).
fn sensors_labels(chip: &str) -> HashMap<u32, String> {
    let mut labels = HashMap::new();
    let mut files = vec![PathBuf::from("/etc/sensors3.conf")];
    if let Ok(entries) = fs::read_dir("/etc/sensors.d") {
        let mut extra: Vec<PathBuf> = entries
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.extension().map(|ext| ext == "conf").unwrap_or(false))
            .collect();
        extra.sort();
        files.extend(extra);
    }
    for path in files {
        if let Ok(text) = fs::read_to_string(&path) {
            parse_sensors_config(&text, chip, &mut labels);
        }
    }
    labels
}

fn chip_display(name: &str) -> String {
    let name = name.trim();
    if name.is_empty() {
        return "Sensors".to_string();
    }
    if let Some(rest) = name.strip_prefix("nct") {
        return format!("Nuvoton NCT{rest}");
    }
    match name {
        "asusec" => "ASUS EC".to_string(),
        "asus" => "ASUS".to_string(),
        "k10temp" => "AMD k10temp".to_string(),
        "coretemp" => "Intel CPU".to_string(),
        "amdgpu" => "AMD GPU".to_string(),
        _ => {
            let mut chars = name.chars();
            match chars.next() {
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                None => name.to_string(),
            }
        }
    }
}

fn hwmon_index(name: &str) -> u32 {
    name.strip_prefix("hwmon").and_then(|digits| digits.parse().ok()).unwrap_or(u32::MAX)
}

fn hwmon_fans(fans: &mut Vec<FanRecord>) -> Vec<String> {
    hwmon_fans_at(fans, Path::new("/sys/class/hwmon"), &saved_roles())
}

fn hwmon_fans_at(fans: &mut Vec<FanRecord>, root: &Path, saved: &serde_json::Map<String, Value>) -> Vec<String> {
    let Ok(entries) = fs::read_dir(root) else { return Vec::new() };
    let start = fans.len();
    let mut devices: Vec<String> = entries
        .flatten()
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|name| parse_hwmon(name).is_some())
        .collect();
    devices.sort_by_key(|name| hwmon_index(name));
    for name in devices {
        let directory = root.join(&name);
        let driver = read_trimmed(directory.join("name")).unwrap_or_default();
        let chip = chip_display(&driver);
        let config_labels = sensors_labels(&driver);
        let Ok(files) = fs::read_dir(&directory) else { continue };
        let mut pwm_channels: Vec<u32> = Vec::new();
        for file in files.flatten() {
            let file_name = file.file_name();
            let file_name = file_name.to_string_lossy();
            let Some(index) = file_name.strip_prefix("pwm").and_then(|rest| rest.parse::<u32>().ok()) else { continue };
            if (1..=16).contains(&index) && !pwm_channels.contains(&index) {
                pwm_channels.push(index);
            }
        }
        pwm_channels.sort_unstable();
        for pwm in &pwm_channels {
            let pwm = *pwm;
            let pwm_value = read_number(directory.join(format!("pwm{pwm}")));
            let enable = read_number(directory.join(format!("pwm{pwm}_enable"))).unwrap_or(1.0).round() as u32;
            let tachometer = read_number(directory.join(format!("fan{pwm}_input")));
            let percent = pwm_value.map(|value| ((value.clamp(0.0, 255.0)) * 100.0 / 255.0).round() as u32);
            let rpm = tachometer.filter(|value| *value > 0.0).map(|value| value.round() as u32);
            let kernel_label = read_trimmed(directory.join(format!("pwm{pwm}_label")))
                .filter(|label| !label.is_empty())
                .or_else(|| read_trimmed(directory.join(format!("fan{pwm}_label"))).filter(|label| !label.is_empty()));
            let config_label = config_labels.get(&pwm);
            let id = format!("{name}/pwm{pwm}");
            let role_auto = detect_role(kernel_label.as_deref(), config_label.map(String::as_str));
            let (role, role_saved) = resolve_role(&id, kernel_label.as_deref(), config_label.map(String::as_str), saved);
            // A known role remains visible and reserved even if its tachometer stops.
            if role.is_none() && tachometer == Some(0.0) && enable != 1 && pwm_value.unwrap_or(0.0) >= 230.0 {
                continue;
            }
            let title = fan_title(&role, kernel_label.as_deref().or(config_label.map(String::as_str)), format!("Fan {pwm}"));
            fans.push(FanRecord {
                id,
                kind: "pwm",
                title,
                detail: Some(format!("{chip} · PWM {pwm}")),
                percent,
                min: Some(0),
                max: Some(100),
                rpm,
                mode: if enable == 1 { "manual" } else { "auto" },
                role,
                role_saved,
                role_auto,
                target_percent: None,
                nvml_manual: None,
            });
        }
        // Fan tachometers without a PWM channel are shown read-only.
        let mut tachometers: Vec<u32> = Vec::new();
        if let Ok(files) = fs::read_dir(&directory) {
            for file in files.flatten() {
                let file_name = file.file_name();
                let file_name = file_name.to_string_lossy();
                let Some(index) = file_name
                    .strip_prefix("fan")
                    .and_then(|rest| rest.strip_suffix("_input"))
                    .and_then(|digits| digits.parse::<u32>().ok())
                else {
                    continue;
                };
                if (1..=16).contains(&index) && !tachometers.contains(&index) {
                    tachometers.push(index);
                }
            }
        }
        tachometers.sort_unstable();
        for index in tachometers {
            if pwm_channels.contains(&index) {
                continue;
            }
            let rpm = read_number(directory.join(format!("fan{index}_input")))
                .filter(|value| *value > 0.0)
                .map(|value| value.round() as u32);
            let kernel_label = read_trimmed(directory.join(format!("fan{index}_label"))).filter(|label| !label.is_empty());
            let config_label = config_labels.get(&index);
            let id = format!("{name}/fan{index}");
            let role_auto = detect_role(kernel_label.as_deref(), config_label.map(String::as_str));
            let (role, role_saved) = resolve_role(&id, kernel_label.as_deref(), config_label.map(String::as_str), saved);
            if role.is_none() && rpm.is_none() {
                continue;
            }
            let title = fan_title(&role, kernel_label.as_deref().or(config_label.map(String::as_str)), format!("Fan {index}"));
            fans.push(FanRecord {
                id,
                kind: "rpm",
                title,
                detail: Some(format!("{chip} · Fan {index}")),
                percent: None,
                min: None,
                max: None,
                rpm,
                mode: "read",
                role,
                role_saved,
                role_auto,
                target_percent: None,
                nvml_manual: None,
            });
        }
    }
    normalize_fan_roles(&mut fans[start..])
}

// Prefer explicit picks, then stable hwmon order for competing detections or legacy picks.
// Keep the underlying automatic role for the picker, but don't present two owners.
fn normalize_fan_roles(fans: &mut [FanRecord]) -> Vec<String> {
    let mut owners = HashMap::new();
    for (i, fan) in fans.iter().enumerate().filter(|(_, fan)| fan.role_saved.is_some())
        .chain(fans.iter().enumerate().filter(|(_, fan)| fan.role_saved.is_none()))
    {
        if let Some(role) = &fan.role {
            owners.entry(role.clone()).or_insert(i);
        }
    }
    let mut superseded = Vec::new();
    for (i, fan) in fans.iter_mut().enumerate() {
        if fan.role.as_ref().is_some_and(|role| owners.get(role) != Some(&i)) {
            if fan.role_saved.take().is_some() {
                superseded.push(fan.id.clone());
            }
            fan.role = None;
            let channel = fan.id.split('/').next_back().unwrap_or_default();
            let number = channel.trim_start_matches("pwm").trim_start_matches("fan");
            fan.title = format!("Fan {number}");
        }
    }
    superseded
}

fn gpu_fans(fans: &mut Vec<FanRecord>) {
    let rows = gpu_rows();
    if rows.is_empty() {
        return;
    }
    let nvml = Nvml::load();
    let manual = saved_state().1;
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
                        kind: "gpu",
                        title: format!("GPU {} · Fan {}", gpu.index, fan + 1),
                        detail: Some(model.clone()),
                        percent: target_percent.or_else(|| nvml.fan_speed(device, fan)),
                        min: Some(low),
                        max: Some(high),
                        rpm: nvml.fan_speed_rpm(device, fan),
                        mode: if is_manual { "manual" } else { "auto" },
                        role: None,
                        role_saved: None,
                        role_auto: None,
                        target_percent,
                        nvml_manual,
                    });
                }
            }
        }
    }
}

fn collect_fans() -> Vec<FanRecord> {
    let mut fans = Vec::new();
    gpu_fans(&mut fans);
    hwmon_fans(&mut fans);
    fans
}

fn fans_json(fans: Vec<FanRecord>) -> Value {
    let control = can_control();
    let fans: Vec<Value> = fans
        .into_iter()
        .map(|fan| {
            json!({
                "id": fan.id, "kind": fan.kind, "title": fan.title, "detail": fan.detail,
                "percent": fan.percent, "min": fan.min, "max": fan.max, "rpm": fan.rpm, "mode": fan.mode,
                "role": fan.role, "role_saved": fan.role_saved, "role_auto": fan.role_auto,
                "target_percent": fan.target_percent,
            })
        })
        .collect();
    json!({
        "version": 1, "control": control, "exclusive_fan_roles": true,
        "reason": if control { "" } else { control_reason() }, "fans": fans,
    })
}

pub fn fans_state() -> Value {
    fans_json(collect_fans())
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

/// Automatic pwm control modes are 2–5 (0 = full speed, 1 = manual). Never restore 0 or 1 as
/// "Auto": a saved 0 (left by older builds or a channel in full-speed mode) makes the fan run
/// at 100 %. Prefer a valid saved mode, else the automatic mode other channels of the same
/// controller use (e.g. Smart Fan IV = 5), else 2 (thermal cruise).
fn automatic_pwm_mode(saved: Option<u64>, peers: &[u32]) -> u32 {
    if let Some(mode) = saved.filter(|mode| (2..=5).contains(mode)) {
        return mode as u32;
    }
    let mut best = 2;
    let mut best_count = 0;
    for mode in (2..=5u32).rev() {
        let count = peers.iter().filter(|peer| **peer == mode).count();
        if count > best_count {
            best = mode;
            best_count = count;
        }
    }
    best
}

fn hwmon_auto_modes_at(root: &Path, hwmon: &str, pwm: u32) -> Vec<u32> {
    let directory = root.join(hwmon);
    (1..=16u32)
        .filter(|channel| *channel != pwm)
        .filter_map(|channel| read_number(directory.join(format!("pwm{channel}_enable"))))
        .map(|value| value.round() as u32)
        .filter(|mode| (2..=5).contains(mode))
        .collect()
}

fn pwm_mode_at(root: &Path, hwmon: &str, pwm: u32) -> Option<u32> {
    read_number(root.join(hwmon).join(format!("pwm{pwm}_enable"))).map(|value| value.round() as u32)
}

/// The duty a manual write should produce, and whether the read-back matches the request
/// (rounding through the 0–255 duty register allows ±1 %).
fn pwm_manual_confirmed(mode: Option<u32>, duty: Option<f64>, percent: u32) -> bool {
    let observed = duty.map(|value| (value.clamp(0.0, 255.0) * 100.0 / 255.0).round() as u32);
    mode == Some(1) && observed.is_some_and(|value| value.abs_diff(percent) <= 1)
}

/// 0 is full speed and 1 is manual — only 2–5 are automatic modes (nct6775 ABI).
fn pwm_auto_confirmed(mode: Option<u32>) -> bool {
    mode.is_some_and(|mode| (2..=5).contains(&mode))
}

fn confirm_pwm_manual(root: &Path, hwmon: &str, pwm: u32, percent: u32) -> Result<(), String> {
    let directory = root.join(hwmon);
    for attempt in 0..2 {
        let mode = pwm_mode_at(root, hwmon, pwm);
        let duty = read_number(directory.join(format!("pwm{pwm}")));
        if pwm_manual_confirmed(mode, duty, percent) {
            return Ok(());
        }
        if attempt == 0 {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }
    Err(format!("The fan did not confirm the {percent} % manual setting."))
}

fn confirm_pwm_auto(root: &Path, hwmon: &str, pwm: u32) -> Result<(), String> {
    for attempt in 0..2 {
        if pwm_auto_confirmed(pwm_mode_at(root, hwmon, pwm)) {
            return Ok(());
        }
        if attempt == 0 {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }
    Err("The fan did not confirm automatic control.".to_string())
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
    remember_gpu_manual(id, percent.is_some());
    Ok(())
}

/// A GPU fan write is confirmed only by NVIDIA's own readback: the reported policy must match
/// the requested mode, and a manual write needs a matching NVIDIA-reported target speed.
fn gpu_fans_confirmed(fans: &[FanRecord], ids: &[String], percent: Option<u32>) -> bool {
    let manual = percent.is_some();
    ids.iter().all(|id| fans.iter().any(|fan| {
        fan.kind == "gpu" && fan.id == *id && fan.nvml_manual == Some(manual) &&
            (!manual || fan.target_percent == percent)
    }))
}

fn read_gpu_fan_change(ids: &[String], percent: Option<u32>) -> Result<Value, String> {
    let fans = collect_fans();
    if gpu_fans_confirmed(&fans, ids, percent) { return Ok(fans_json(fans)); }
    std::thread::sleep(std::time::Duration::from_millis(250));
    let fans = collect_fans();
    if gpu_fans_confirmed(&fans, ids, percent) { return Ok(fans_json(fans)); }
    let readback_unavailable = ids.iter().any(|id| fans.iter().find(|fan| fan.id == *id)
        .is_none_or(|fan| fan.nvml_manual.is_none() || (percent.is_some() && fan.target_percent.is_none())));
    Err(if readback_unavailable {
        "The NVIDIA driver does not report the fan setting, so the change could not be verified.".to_string()
    } else {
        "The NVIDIA driver did not confirm the requested fan setting.".to_string()
    })
}

fn validate_fan_role<'a>(
    id: &str,
    role: &str,
    fans: impl IntoIterator<Item = (&'a str, Option<&'a str>)>,
    automatic: Option<&str>,
) -> Result<(), String> {
    let desired = if role.is_empty() { automatic } else { Some(role) };
    if let Some(desired) = desired {
        if fans.into_iter().any(|(other, role)| other != id && role == Some(desired)) {
            return Err(format!("{} is already assigned to another controller.", role_label(desired).unwrap_or("This fan type")));
        }
    }
    Ok(())
}

// Keep the role check and write atomic against other requests to this agent. Speed/mode
// changes share the same controls.json and must not overwrite a concurrent role save.
static FAN_CHANGE: Mutex<()> = Mutex::new(());

pub fn set_fan(body: &Value) -> Result<Value, String> {
    let _change = FAN_CHANGE.lock().map_err(|_| "Fan controls are temporarily unavailable.")?;
    // {"id": "hwmon6/pwm1", "role": "cpu" | ""} names a motherboard fan; no root needed.
    if let Some(role) = body.get("role") {
        let role = role.as_str().ok_or("Choose a fan type from the list.")?.trim();
        if !role.is_empty() && !ROLE_CODES.contains(&role) {
            return Err("Choose a fan type from the list.".to_string());
        }
        let id = body.get("id").and_then(Value::as_str).unwrap_or_default();
        if !id.starts_with("hwmon") {
            return Err("Fan names can only be set for motherboard fans.".to_string());
        }
        let mut fans = Vec::new();
        let superseded = hwmon_fans(&mut fans);
        let target = fans.iter().find(|fan| fan.id == id)
            .ok_or_else(|| "That fan is no longer available on this host.".to_string())?;
        validate_fan_role(
            id, role, fans.iter().map(|fan| (fan.id.as_str(), fan.role.as_deref())),
            target.role_auto.as_deref(),
        )?;
        remember_role(id, role, &superseded)?;
        return Ok(fans_state());
    }
    let mode = body.get("mode").and_then(Value::as_str).unwrap_or("manual").to_string();
    if mode != "manual" && mode != "auto" {
        return Err("Choose automatic or manual fan control.".to_string());
    }
    let fans = collect_fans();
    // One slider per GPU: {"gpu": 0, "mode": …} drives every fan of that GPU together.
    if let Some(index) = body.get("gpu") {
        let index = index.as_u64().filter(|value| *value <= 63)
            .ok_or_else(|| "Choose a GPU.".to_string())? as u32;
        let group: Vec<FanRecord> = fans.into_iter()
            .filter(|fan| fan.kind == "gpu" && gpu_index_of(&fan.id) == Some(index))
            .collect();
        if group.is_empty() {
            return Err(format!("No GPU fans were found for GPU {index}."));
        }
        if !can_control() {
            return Err(control_reason().to_string());
        }
        let low = group.iter().filter_map(|fan| fan.min).max().unwrap_or(0).max(0);
        let high = group.iter().filter_map(|fan| fan.max).min().unwrap_or(100).min(100);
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
    if fan.kind == "rpm" {
        return Err("This fan is read-only on this host.".to_string());
    }
    if !can_control() {
        return Err(control_reason().to_string());
    }
    let percent = if mode == "manual" {
        requested_percent(body, fan.min.unwrap_or(0), fan.max.unwrap_or(100))?
    } else {
        None
    };
    let parts: Vec<&str> = fan.id.split('/').collect();
    match fan.kind {
        "gpu" => apply_gpu_fan(&fan.id, percent)?,
        "pwm" => {
            let hwmon = parse_hwmon(parts.first().copied().unwrap_or_default()).ok_or_else(|| "Invalid fan sensor.".to_string())?;
            let pwm = parts.get(1).and_then(|part| part.strip_prefix("pwm")).and_then(|digits| digits.parse::<u32>().ok())
                .ok_or_else(|| "Invalid fan channel.".to_string())?;
            let root = Path::new("/sys/class/hwmon");
            match percent {
                Some(value) => {
                    let current = pwm_mode_at(root, &hwmon, pwm).unwrap_or(1);
                    if (2..=5).contains(&current) {
                        remember_mode(&fan.id, current);
                    }
                    run_control(&["fan-pwm", &hwmon, &pwm.to_string(), &value.to_string()])?;
                    confirm_pwm_manual(root, &hwmon, pwm, value)?;
                }
                None => {
                    let saved = saved_modes().get(&fan.id).and_then(Value::as_u64);
                    let restored = automatic_pwm_mode(saved, &hwmon_auto_modes_at(root, &hwmon, pwm));
                    run_control(&["fan-pwm-auto", &hwmon, &pwm.to_string(), &restored.to_string()])?;
                    confirm_pwm_auto(root, &hwmon, pwm)?;
                }
            }
        }
        _ => return Err("This fan is read-only on this host.".to_string()),
    }
    if fan.kind == "gpu" {
        return read_gpu_fan_change(std::slice::from_ref(&fan.id), percent);
    }
    Ok(fans_state())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gpu_fan(id: &str, policy: Option<bool>, target: Option<u32>) -> FanRecord {
        FanRecord {
            id: id.to_string(), kind: "gpu", title: String::new(), detail: None, percent: None,
            min: Some(0), max: Some(100), rpm: None, mode: "auto", role: None, role_saved: None,
            role_auto: None, target_percent: target, nvml_manual: policy,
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
    fn validates_hwmon_and_fan_arguments() {
        assert_eq!(parse_hwmon("hwmon6").as_deref(), Some("hwmon6"));
        assert_eq!(parse_hwmon("hwmon12").as_deref(), Some("hwmon12"));
        assert_eq!(parse_hwmon("hwmon"), None);
        assert_eq!(parse_hwmon("../etc"), None);
        assert_eq!(parse_hwmon("hwmon6/../pwm1"), None);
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
        let args = vec!["fan-pwm".to_string(), "../x".to_string(), "1".to_string(), "50".to_string()];
        assert_eq!(apply_control(&args), Err("Invalid sensor name.".to_string()));
        let args = vec!["fan-pwm".to_string(), "hwmon6".to_string(), "0".to_string(), "50".to_string()];
        assert_eq!(apply_control(&args), Err("Invalid fan channel.".to_string()));
        let args = vec!["fan-pwm".to_string(), "hwmon6".to_string(), "1".to_string(), "150".to_string()];
        assert_eq!(apply_control(&args), Err("Enter a fan speed between 0 % and 100 %.".to_string()));
        let args = vec!["fan-pwm-auto".to_string(), "hwmon6".to_string(), "1".to_string(), "0".to_string()];
        assert_eq!(apply_control(&args), Err("Invalid automatic fan mode.".to_string()));
    }

    #[test]
    fn pwm_readback_matches_manual_duty_and_auto_modes() {
        assert!(pwm_manual_confirmed(Some(1), Some(153.0), 60));
        assert!(pwm_manual_confirmed(Some(1), Some(255.0), 100));
        assert!(pwm_manual_confirmed(Some(1), Some(0.0), 0));
        assert!(!pwm_manual_confirmed(Some(1), Some(140.0), 60));
        assert!(!pwm_manual_confirmed(Some(2), Some(153.0), 60));
        assert!(!pwm_manual_confirmed(Some(1), None, 60));
        assert!(pwm_auto_confirmed(Some(2)));
        assert!(pwm_auto_confirmed(Some(5)));
        assert!(!pwm_auto_confirmed(Some(0)));
        assert!(!pwm_auto_confirmed(Some(1)));
        assert!(!pwm_auto_confirmed(None));
    }

    #[test]
    fn pwm_control_writes_duty_and_auto_mode() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("target").join(format!("pwm-fixture-{}", std::process::id()));
        let dir = root.join("hwmon6");
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("pwm1"), "0\n").unwrap();
        fs::write(dir.join("pwm1_enable"), "5\n").unwrap();
        let args = |items: &[&str]| items.iter().map(|value| value.to_string()).collect::<Vec<_>>();
        assert_eq!(apply_control_at(&root, &args(&["fan-pwm", "hwmon6", "1", "60"])), Ok(()));
        assert_eq!(read_trimmed(dir.join("pwm1_enable")).as_deref(), Some("1"));
        assert_eq!(read_trimmed(dir.join("pwm1")).as_deref(), Some("153"));
        assert_eq!(apply_control_at(&root, &args(&["fan-pwm-auto", "hwmon6", "1", "5"])), Ok(()));
        assert_eq!(read_trimmed(dir.join("pwm1_enable")).as_deref(), Some("5"));
        assert_eq!(apply_control_at(&root, &args(&["fan-pwm-auto", "hwmon6", "1", "0"])),
                   Err("Invalid automatic fan mode.".to_string()));
        assert_eq!(read_trimmed(dir.join("pwm1_enable")).as_deref(), Some("5"));
        assert_eq!(apply_control_at(&root, &args(&["fan-pwm-auto", "hwmon6", "1", "1"])), Ok(()));
        assert_eq!(read_trimmed(dir.join("pwm1_enable")).as_deref(), Some("2"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn hwmon_fans_show_controller_channel_and_auto_mode() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("target").join(format!("hwmon-fixture-{}", std::process::id()));
        let dir = root.join("hwmon6");
        fs::create_dir_all(&dir).unwrap();
        for (file, value) in [("name", "vast-pwm-fixture"), ("pwm1", "153"), ("pwm1_enable", "1"), ("fan1_input", "1200"),
            ("pwm2", "160"), ("pwm2_enable", "5"), ("fan2_input", "1440"),
            ("pwm3", "255"), ("pwm3_enable", "0"), ("fan3_input", "0"), ("fan4_input", "0")] {
            fs::write(dir.join(file), value).unwrap();
        }
        let mut fans = Vec::new();
        hwmon_fans_at(&mut fans, &root, &serde_json::Map::new());
        assert_eq!(hwmon_auto_modes_at(&root, "hwmon6", 1), vec![5]);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(fans.len(), 2);
        assert_eq!(fans[0].id, "hwmon6/pwm1");
        assert_eq!(fans[0].title, "Fan 1");
        assert_eq!(fans[0].detail.as_deref(), Some("Vast-pwm-fixture · PWM 1"));
        assert_eq!(fans[0].mode, "manual");
        assert_eq!(fans[0].percent, Some(60));
        assert_eq!(fans[1].id, "hwmon6/pwm2");
        assert_eq!(fans[1].detail.as_deref(), Some("Vast-pwm-fixture · PWM 2"));
        assert_eq!(fans[1].mode, "auto");
        assert_eq!(fans[1].percent, Some(63));
    }

    #[test]
    fn auto_restore_never_writes_full_speed_or_manual() {
        // A valid saved automatic mode is restored as-is.
        assert_eq!(automatic_pwm_mode(Some(5), &[]), 5);
        assert_eq!(automatic_pwm_mode(Some(2), &[3, 3, 5]), 2);
        // 0 (full speed) and 1 (manual) are never written back as Auto.
        assert_eq!(automatic_pwm_mode(Some(0), &[5, 5, 5]), 5);
        assert_eq!(automatic_pwm_mode(Some(1), &[5, 4, 5]), 5);
        // No usable saved mode: use the automatic mode this controller already uses.
        assert_eq!(automatic_pwm_mode(None, &[2, 3, 3]), 3);
        assert_eq!(automatic_pwm_mode(None, &[2, 2, 5, 5]), 5);
        assert_eq!(automatic_pwm_mode(None, &[]), 2);
    }

    #[test]
    fn displays_chip_names() {
        assert_eq!(chip_display("nct6798"), "Nuvoton NCT6798");
        assert_eq!(chip_display("asusec"), "ASUS EC");
        assert_eq!(chip_display(""), "Sensors");
        assert_eq!(chip_display("it87"), "It87");
    }

    #[test]
    fn nvml_fan_speed_info_version_matches_the_v1_struct() {
        assert_eq!(12 | (1 << 24), 0x0100_000C);
    }

    #[test]
    fn labels_classify_into_fan_roles() {
        assert_eq!(classify_label("CPU Fan").as_deref(), Some("cpu"));
        assert_eq!(classify_label("cpu_fan").as_deref(), Some("cpu"));
        assert_eq!(classify_label("CPU_OPT").as_deref(), Some("cpu_opt"));
        assert_eq!(classify_label("CPU Optional Fan").as_deref(), Some("cpu_opt"));
        assert_eq!(classify_label("CHA_FAN1").as_deref(), Some("chassis1"));
        assert_eq!(classify_label("Chassis Fan 2").as_deref(), Some("chassis2"));
        assert_eq!(classify_label("System Fan #3").as_deref(), Some("chassis3"));
        assert_eq!(classify_label("Sys Fan").as_deref(), Some("chassis"));
        assert_eq!(classify_label("AIO_PUMP").as_deref(), Some("aio"));
        assert_eq!(classify_label("W_PUMP+").as_deref(), Some("water"));
        assert_eq!(classify_label("PCH_FAN").as_deref(), Some("chipset"));
        assert_eq!(classify_label("M.2_FAN").as_deref(), Some("m2"));
        assert_eq!(classify_label("VRM Fan").as_deref(), Some("vrm"));
        assert_eq!(classify_label("GPU Fan").as_deref(), Some("gpu"));
        assert_eq!(classify_label("PSU fan").as_deref(), Some("psu"));
        assert_eq!(classify_label("Chipset").as_deref(), Some("chipset"));
        assert_eq!(classify_label("Fan 1"), None);
    }

    #[test]
    fn role_labels_cover_every_code() {
        for code in ROLE_CODES {
            assert!(role_label(code).is_some(), "missing label for {code}");
        }
        assert_eq!(role_label("chassis1"), Some("Chassis fan 1"));
        assert!(role_label("nope").is_none());
    }

    #[test]
    fn glob_matches_chip_patterns() {
        assert!(chip_pattern_matches("nct6798-*", "nct6798"));
        assert!(chip_pattern_matches("nct6798*", "nct6798"));
        assert!(chip_pattern_matches("nct6798", "nct6798"));
        assert!(glob_matches("*6798", "nct6798"));
        assert!(glob_matches("nct6798", "nct6798"));
        assert!(!glob_matches("nct6775-*", "nct6798"));
        assert!(!glob_matches("it87*", "nct6798"));
    }

    #[test]
    fn sensors_config_labels_apply_to_matching_chip_only() {
        let text = r#"
chip "nct6775-*" "nct6798-*"
    label fan1 "CPU Fan"
    label pwm2 "CHA_FAN1"
    label temp1 "System"
    ignore fan3

chip "it8728-*"
    label fan1 "SYSFAN"
"#;
        let mut labels = HashMap::new();
        parse_sensors_config(text, "nct6798", &mut labels);
        assert_eq!(labels.get(&1).map(String::as_str), Some("CPU Fan"));
        assert_eq!(labels.get(&2).map(String::as_str), Some("CHA_FAN1"));
        assert_eq!(labels.get(&3), None);
        let mut other = HashMap::new();
        parse_sensors_config(text, "it8728", &mut other);
        assert_eq!(other.get(&1).map(String::as_str), Some("SYSFAN"));
        let mut none = HashMap::new();
        parse_sensors_config(text, "k10temp", &mut none);
        assert!(none.is_empty());
    }

    #[test]
    fn saved_role_overrides_labels() {
        let mut saved = serde_json::Map::new();
        saved.insert("hwmon6/pwm1".to_string(), json!("cpu"));
        let (role, stored) = resolve_role("hwmon6/pwm1", Some("CHA_FAN1"), None, &saved);
        assert_eq!(role.as_deref(), Some("cpu"));
        assert_eq!(stored.as_deref(), Some("cpu"));
        let (role, stored) = resolve_role("hwmon6/pwm2", None, Some("CPU Fan"), &saved);
        assert_eq!(role.as_deref(), Some("cpu"));
        assert_eq!(stored, None);
    }

    #[test]
    fn each_system_role_is_exclusive_even_via_automatic() {
        for role in ROLE_CODES {
            let roles = [("hwmon0/pwm1", Some(role)), ("hwmon0/pwm2", None)];
            assert!(validate_fan_role("hwmon0/pwm2", role, roles, None).is_err(), "{role}");
            assert!(validate_fan_role("hwmon0/pwm1", role, roles, None).is_ok(), "{role}");
            assert!(validate_fan_role("hwmon0/pwm2", "", roles, Some(role)).is_err(), "{role}");
            assert!(validate_fan_role("hwmon0/pwm1", "", roles, Some(role)).is_ok(), "{role}");
            assert!(validate_fan_role("hwmon0/pwm2", "", roles, None).is_ok(), "{role}");
            assert!(validate_fan_role("hwmon0/pwm2", role, [("hwmon0/pwm1", None)], None).is_ok(), "{role}");
        }
    }

    #[test]
    fn stopped_fans_keep_their_detected_or_saved_roles() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("target").join(format!("role-fixture-{}", std::process::id()));
        let dir = root.join("hwmon0");
        fs::create_dir_all(&dir).unwrap();
        for (file, value) in [("name", "vast-role-fixture"), ("pwm1", "255"), ("pwm1_enable", "2"),
            ("fan1_input", "0"), ("fan2_input", "0"), ("fan3_input", "0"), ("fan2_label", "CHA_FAN2")] {
            fs::write(dir.join(file), value).unwrap();
        }
        let mut saved = serde_json::Map::new();
        saved.insert("hwmon0/pwm1".into(), json!("cpu"));
        let mut fans = Vec::new();
        hwmon_fans_at(&mut fans, &root, &saved);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(fans.len(), 2);
        assert_eq!(fans[0].role.as_deref(), Some("cpu"));
        assert_eq!(fans[1].role.as_deref(), Some("chassis2"));
        assert!(fans.iter().all(|fan| fan.rpm.is_none()));
    }

    #[test]
    fn competing_labels_and_legacy_overrides_have_one_owner() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("target").join(format!("role-duplicate-fixture-{}", std::process::id()));
        let dir = root.join("hwmon0");
        fs::create_dir_all(&dir).unwrap();
        for (file, value) in [("name", "vast-role-fixture"), ("fan1_input", "1200"),
            ("fan2_input", "1100"), ("fan3_input", "1000"), ("fan1_label", "CPU_FAN"),
            ("fan2_label", "CPU Fan")] {
            fs::write(dir.join(file), value).unwrap();
        }
        let mut saved = serde_json::Map::new();
        let mut detected = Vec::new();
        hwmon_fans_at(&mut detected, &root, &saved);
        saved.insert("hwmon0/fan2".into(), json!("cpu"));
        saved.insert("hwmon0/fan3".into(), json!("cpu"));
        let mut overridden = Vec::new();
        let superseded = hwmon_fans_at(&mut overridden, &root, &saved);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(superseded, vec!["hwmon0/fan3"]);
        assert_eq!(detected.iter().map(|f| f.role.as_deref()).collect::<Vec<_>>(), vec![Some("cpu"), None, None]);
        assert_eq!(detected[1].title, "Fan 2");
        assert_eq!(detected[1].role_auto.as_deref(), Some("cpu"));
        assert_eq!(overridden.iter().map(|f| f.role.as_deref()).collect::<Vec<_>>(), vec![None, Some("cpu"), None]);
        assert!(overridden[2].role_saved.is_none());
    }

    #[test]
    fn fan_title_prefers_role_then_label_then_number() {
        assert_eq!(fan_title(&Some("chassis1".to_string()), Some("CHA_FAN1"), "Fan 1".into()), "Chassis fan 1");
        assert_eq!(fan_title(&None, Some("Header 4"), "Fan 4".into()), "Header 4");
        assert_eq!(fan_title(&None, None, "Fan 4".into()), "Fan 4");
    }

    #[test]
    fn unnamed_fans_do_not_inherit_a_guessed_role_or_chip_address() {
        let saved = serde_json::Map::new();
        assert_eq!(resolve_role("hwmon6/pwm1", None, None, &saved), (None, None));
        assert!(!chip_pattern_matches("nct6798-isa-0290", "nct6798"));
        assert!(chip_pattern_matches("nct6798-*", "nct6798"));
    }

    #[test]
    fn hwmon_pwm_percent_rounds() {
        assert_eq!((165.0_f64 * 100.0 / 255.0).round() as u32, 65);
        assert_eq!((255.0_f64 * 100.0 / 255.0).round() as u32, 100);
        assert_eq!((0.0_f64 * 100.0 / 255.0).round() as u32, 0);
    }
}
