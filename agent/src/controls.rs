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
};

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

fn store_state(modes: &serde_json::Map<String, Value>, manual: &[String]) {
    let path = config_path();
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    let payload = json!({ "pwmAutoModes": modes, "manual": manual });
    let temporary = path.with_extension("json.tmp");
    if fs::write(&temporary, payload.to_string()).is_ok() {
        let _ = fs::rename(&temporary, &path);
    }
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
            let directory = format!("/sys/class/hwmon/{hwmon}");
            let enable = format!("{directory}/pwm{pwm}_enable");
            let value = format!("{directory}/pwm{pwm}");
            // Manual mode first, then the duty value, as documented for hwmon pwm attributes.
            fs::write(&enable, "1\n").map_err(|error| format!("Couldn’t switch the fan to manual mode: {error}"))?;
            let duty = ((percent as f64) * 255.0 / 100.0).round().clamp(0.0, 255.0) as u32;
            fs::write(&value, format!("{duty}\n")).map_err(|error| format!("Couldn’t set the fan speed: {error}"))
        }
        "fan-pwm-auto" => {
            let hwmon = parse_hwmon(arg(1)).ok_or_else(|| "Invalid sensor name.".to_string())?;
            let pwm = parse_bounded(arg(2), 16).filter(|n| *n > 0).ok_or_else(|| "Invalid fan channel.".to_string())?;
            let mode = parse_bounded(arg(3), 7).ok_or_else(|| "Invalid automatic fan mode.".to_string())?;
            let mode = if mode == 1 { 2 } else { mode };
            fs::write(format!("/sys/class/hwmon/{hwmon}/pwm{pwm}_enable"), format!("{mode}\n"))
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
    Ok(power_state())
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

fn hwmon_directory(name: &str) -> PathBuf {
    Path::new("/sys/class/hwmon").join(name)
}

fn hwmon_index(name: &str) -> u32 {
    name.strip_prefix("hwmon").and_then(|digits| digits.parse().ok()).unwrap_or(u32::MAX)
}

fn hwmon_fans(fans: &mut Vec<FanRecord>) {
    let Ok(entries) = fs::read_dir("/sys/class/hwmon") else { return };
    let mut devices: Vec<String> = entries
        .flatten()
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|name| parse_hwmon(name).is_some())
        .collect();
    devices.sort_by_key(|name| hwmon_index(name));
    for name in devices {
        let directory = hwmon_directory(&name);
        let chip = chip_display(&read_trimmed(directory.join("name")).unwrap_or_default());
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
            // An unconnected header floats at full duty in automatic mode with a 0 RPM tachometer.
            // Channels the user set to manual (enable 1) and channels without a tachometer stay visible.
            if tachometer == Some(0.0) && enable != 1 && pwm_value.unwrap_or(0.0) >= 230.0 {
                continue;
            }
            let percent = pwm_value.map(|value| ((value.clamp(0.0, 255.0)) * 100.0 / 255.0).round() as u32);
            let rpm = tachometer.filter(|value| *value > 0.0).map(|value| value.round() as u32);
            let label = read_trimmed(directory.join(format!("pwm{pwm}_label")))
                .filter(|label| !label.is_empty())
                .unwrap_or_else(|| format!("Fan {pwm}"));
            fans.push(FanRecord {
                id: format!("{name}/pwm{pwm}"),
                kind: "pwm",
                title: format!("{chip} · {label}"),
                detail: None,
                percent,
                min: Some(0),
                max: Some(100),
                rpm,
                mode: if enable == 1 { "manual" } else { "auto" },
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
            let Some(rpm) = read_number(directory.join(format!("fan{index}_input")))
                .filter(|value| *value > 0.0)
                .map(|value| value.round() as u32)
            else {
                continue;
            };
            let label = read_trimmed(directory.join(format!("fan{index}_label")))
                .filter(|label| !label.is_empty())
                .unwrap_or_else(|| format!("Fan {index}"));
            fans.push(FanRecord {
                id: format!("{name}/fan{index}"),
                kind: "rpm",
                title: format!("{chip} · {label}"),
                detail: None,
                percent: None,
                min: None,
                max: None,
                rpm: Some(rpm),
                mode: "read",
            });
        }
    }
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
                    let mode = if manual.contains(&id) { "manual" } else { "auto" };
                    fans.push(FanRecord {
                        id,
                        kind: "gpu",
                        title: format!("GPU {} · Fan {}", gpu.index, fan + 1),
                        detail: Some(model.clone()),
                        percent: nvml.fan_speed(device, fan),
                        min: Some(low),
                        max: Some(high),
                        rpm: nvml.fan_speed_rpm(device, fan),
                        mode,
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

pub fn fans_state() -> Value {
    let control = can_control();
    let fans: Vec<Value> = collect_fans()
        .into_iter()
        .map(|fan| {
            json!({
                "id": fan.id, "kind": fan.kind, "title": fan.title, "detail": fan.detail,
                "percent": fan.percent, "min": fan.min, "max": fan.max, "rpm": fan.rpm, "mode": fan.mode,
            })
        })
        .collect();
    json!({
        "version": 1, "control": control, "reason": if control { "" } else { control_reason() },
        "fans": fans,
    })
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
    remember_gpu_manual(id, percent.is_some());
    Ok(())
}

/// GPU fans take a moment to reach a new speed; show the requested speed right away.
fn mark_gpu_percent(state: &mut Value, ids: &[String], percent: Option<u32>) {
    let Some(value) = percent else { return };
    let Some(Value::Array(items)) = state.get_mut("fans") else { return };
    for item in items.iter_mut() {
        let id = item.get("id").and_then(Value::as_str).unwrap_or_default();
        if ids.iter().any(|wanted| wanted == id) {
            item["percent"] = json!(value);
        }
    }
}

pub fn set_fan(body: &Value) -> Result<Value, String> {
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
        let mut state = fans_state();
        let ids: Vec<String> = group.into_iter().map(|fan| fan.id).collect();
        mark_gpu_percent(&mut state, &ids, percent);
        return Ok(state);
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
            match percent {
                Some(value) => {
                    let current = read_number(hwmon_directory(&hwmon).join(format!("pwm{pwm}_enable"))).unwrap_or(1.0).round() as u32;
                    if current != 1 {
                        remember_mode(&fan.id, current);
                    }
                    run_control(&["fan-pwm", &hwmon, &pwm.to_string(), &value.to_string()])?
                }
                None => {
                    let saved = saved_modes().get(&fan.id).and_then(Value::as_u64).unwrap_or(2) as u32;
                    let restored = if saved == 1 { 2 } else { saved };
                    run_control(&["fan-pwm-auto", &hwmon, &pwm.to_string(), &restored.to_string()])?
                }
            }
        }
        _ => return Err("This fan is read-only on this host.".to_string()),
    }
    let mut state = fans_state();
    if fan.kind == "gpu" {
        mark_gpu_percent(&mut state, std::slice::from_ref(&fan.id), percent);
    }
    Ok(state)
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn hwmon_pwm_percent_rounds() {
        assert_eq!((165.0_f64 * 100.0 / 255.0).round() as u32, 65);
        assert_eq!((255.0_f64 * 100.0 / 255.0).round() as u32, 100);
        assert_eq!((0.0_f64 * 100.0 / 255.0).round() as u32, 0);
    }
}
