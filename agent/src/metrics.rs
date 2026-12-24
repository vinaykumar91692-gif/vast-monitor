#[cfg(any(target_os = "linux", test))]
use crate::nvidia_thermal::Temperatures;
use serde::Serialize;
use serde_json::{json, Map, Value};
use std::{
    collections::BTreeMap,
    fs,
    path::Path,
    process::{Command, Stdio},
    time::Instant,
};

const MIB: f64 = 1_048_576.0;
const GIB: f64 = 1_073_741_824.0;

fn command(program: &str, args: &[&str]) -> Option<String> {
    let result = Command::new("timeout")
        .args(["--kill-after=1s", "3s", program])
        .args(args)
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output().ok()?;
    result.status.success().then(|| String::from_utf8_lossy(&result.stdout).into_owned())
}

fn read(path: impl AsRef<Path>) -> Option<String> {
    fs::read_to_string(path).ok()
}

fn decimal(value: &str) -> Option<f64> {
    let number: f64 = value.trim().parse().ok()?;
    number.is_finite().then_some(number)
}

fn pair(a: Option<f64>, b: Option<f64>) -> Option<[f64; 2]> {
    Some([a?, b?])
}

fn rate(current: f64, last: f64, elapsed: f64) -> f64 {
    if elapsed > 0.0 && current >= last { (current - last) / elapsed } else { 0.0 }
}

fn cpu_ticks() -> Option<[u64; 2]> {
    let contents = read("/proc/stat")?;
    let fields = contents.lines().next()?.split_whitespace();
    let times: Vec<u64> = fields.skip(1).take(8).map(str::parse).collect::<Result<_, _>>().ok()?;
    if times.len() < 4 { return None; }
    let idle = times[3] + times.get(4).copied().unwrap_or_default();
    Some([times.iter().sum(), idle])
}

fn cpu_rate(current: [u64; 2], last: [u64; 2]) -> Option<f64> {
    let elapsed = current[0].checked_sub(last[0])?;
    let idle = current[1].checked_sub(last[1])?;
    (elapsed > 0 && idle <= elapsed).then(|| 100.0 * (elapsed - idle) as f64 / elapsed as f64)
}

fn memory(metrics: &mut Map<String, Value>) {
    if let Some(text) = read("/proc/meminfo") { memory_from_text(&text, metrics); }
}

fn memory_from_text(text: &str, metrics: &mut Map<String, Value>) {
    let values: BTreeMap<_, _> = text.lines().filter_map(|line| {
        let (key, rest) = line.split_once(':')?;
        Some((key, decimal(rest.split_whitespace().next()?)? * 1024.0))
    }).collect();
    if let (Some(&total), Some(&free)) = (values.get("MemTotal"), values.get("MemAvailable")) {
        if total > 0.0 {
            let used = (total - free).clamp(0.0, total);
            metrics.insert("mem".into(), json!([total, used]));
            metrics.insert("mp".into(), json!(100.0 * used / total));
        }
    }
    // Same breakdown as `free`: buffers + page cache + reclaimable slab.
    let cached: f64 = ["Buffers", "Cached", "SReclaimable"].iter()
        .filter_map(|key| values.get(*key)).sum();
    if cached > 0.0 { metrics.insert("mc".into(), json!(cached)); }
    if let (Some(&total), Some(&free)) = (values.get("SwapTotal"), values.get("SwapFree")) {
        if total > 0.0 {
            metrics.insert("swap".into(), json!([total, (total - free).clamp(0.0, total)]));
        }
    }
}

fn disk_usage() -> Option<[f64; 3]> {
    let text = command("df", &["-Pk", "/"])?;
    let columns: Vec<&str> = text.lines().nth(1)?.split_whitespace().collect();
    let total = decimal(columns.get(1)?)?;
    let used = decimal(columns.get(2)?)?;
    let percent = decimal(columns.get(4)?.trim_end_matches('%'))?;
    Some([total * 1024.0 / GIB, used * 1024.0 / GIB, percent])
}

fn disk_counters() -> Option<[f64; 2]> {
    let mounts = read("/proc/self/mountinfo")?;
    let device = mounts.lines().find_map(|line| {
        let fields: Vec<_> = line.split_whitespace().take(5).collect();
        (fields.get(4) == Some(&"/")).then(|| fields[2])
    })?;
    let (major, minor) = device.split_once(':')?;
    let disks = read("/proc/diskstats")?;
    disks.lines().find_map(|line| {
        let cols: Vec<_> = line.split_whitespace().collect();
        if cols.first() != Some(&major) || cols.get(1) != Some(&minor) { return None; }
        pair(decimal(cols.get(5)?).map(|x| x * 512.0), decimal(cols.get(9)?).map(|x| x * 512.0))
    })
}

fn network_counters() -> Option<BTreeMap<String, [f64; 2]>> {
    let text = read("/proc/net/dev")?;
    Some(text.lines().skip(2).filter_map(|line| {
        let (name, counts) = line.split_once(':')?;
        let name = name.trim();
        if name == "lo" || ["docker", "veth", "br-"].iter().any(|prefix| name.starts_with(prefix)) {
            return None;
        }
        let fields: Vec<_> = counts.split_whitespace().collect();
        Some((name.to_owned(), [decimal(fields.get(8)?)?, decimal(fields.first()?)?]))
    }).collect())
}

fn sensors(metrics: &mut Map<String, Value>) {
    let Ok(devices) = fs::read_dir("/sys/class/hwmon") else { return };
    let mut devices: Vec<_> = devices.flatten().take(32).collect();
    devices.sort_by_key(|entry| entry.file_name());
    for (prefix, key, divisor) in [("temp", "t", 1000.0), ("fan", "f", 1.0)] {
        let mut readings = BTreeMap::new();
        for entry in &devices {
            let path = entry.path();
            let device = read(path.join("name")).unwrap_or_default();
            let Ok(inputs) = fs::read_dir(&path) else { continue };
            for file in inputs.flatten().take(512) {
                let name = file.file_name();
                let name = name.to_string_lossy();
                let Some(index) = name.strip_prefix(prefix).and_then(|part| part.strip_suffix("_input")) else { continue };
                if index.is_empty() || !index.bytes().all(|byte| byte.is_ascii_digit()) { continue; }
                let Some(value) = read(file.path()).and_then(|value| decimal(&value)) else { continue };
                let label = read(path.join(format!("{prefix}{index}_label")));
                let label = label.as_deref().map(str::trim).filter(|label| !label.is_empty());
                let base = label.unwrap_or(&name);
                let mut label = format!("{} {base}", device.trim());
                if readings.contains_key(&label) {
                    label = format!("{label} {} {index}", entry.file_name().to_string_lossy());
                }
                readings.insert(label, value / divisor);
            }
        }
        if !readings.is_empty() { metrics.insert(key.into(), json!(readings)); }
    }
}

fn merge_gpu_cards(metrics: &mut Map<String, Value>, extra: Map<String, Value>) {
    if extra.is_empty() { return; }
    let cards = metrics.entry("g".to_owned()).or_insert_with(|| json!({}));
    if let Some(cards) = cards.as_object_mut() { cards.extend(extra); }
}

fn gpu(metrics: &mut Map<String, Value>, #[cfg(target_os = "linux")] probe: &mut crate::nvidia_thermal::Probe) {
    let Some(text) = command("nvidia-smi", &[
        "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,power.draw,temperature.gpu,pci.bus_id",
        "--format=csv,noheader,nounits",
    ]) else { return };
    gpu_from_text(metrics, &text);
    let pci = text.lines().filter_map(|line| {
        let cols: Vec<_> = line.split(',').map(str::trim).collect();
        (cols.len() == 8).then(|| format!("{},{}", cols[0], cols[7]))
    }).collect::<Vec<_>>().join("\n");
    gpu_hwmon(metrics, &pci, Path::new("/sys/bus/pci/devices"));
    #[cfg(target_os = "linux")]
    gpu_nvidia_thermal(metrics, &pci, |addresses| probe.read(addresses));
}

#[cfg(any(target_os = "linux", test))]
fn gpu_nvidia_thermal(metrics: &mut Map<String, Value>, pci: &str,
                      read_sensors: impl FnOnce(&[&str]) -> BTreeMap<String, Temperatures>) {
    let rows: Vec<_> = pci.lines().take(32).filter_map(|line| {
        let (index, address) = line.split_once(',')?;
        let index = index.trim().parse::<u16>().ok()?.to_string();
        let address = crate::nvidia_thermal::pci_address(address.trim())?.0;
        Some((index, address))
    }).collect();
    let Some(cards) = metrics.get_mut("g").and_then(Value::as_object_mut) else { return };
    let pending: Vec<_> = rows.iter().filter(|(index, address)| {
        rows.iter().filter(|(i, _)| i == index).count() == 1 &&
            rows.iter().filter(|(_, a)| a == address).count() == 1 &&
            cards.get(index).and_then(Value::as_object).is_some_and(|card|
                ["hotspot_temp", "memory_temp"].iter().any(|key| card.get(*key).is_some_and(Value::is_null)))
    }).collect();
    if pending.is_empty() { return; }
    let addresses: Vec<_> = pending.iter().map(|(_, address)| address.as_str()).collect();
    let readings = read_sensors(&addresses);
    for (index, address) in pending {
        let Some(value) = readings.get(address) else { continue };
        let Some(card) = cards.get_mut(index).and_then(Value::as_object_mut) else { continue };
        for (field, value) in [("hotspot_temp", value.hotspot), ("memory_temp", value.memory)] {
            if card.get(field).is_some_and(Value::is_null) {
                if let Some(value) = value.filter(|v| v.is_finite() && *v >= 1.0 && *v < 255.0) { card.insert(field.into(), json!(value)); }
            }
        }
    }
}

fn gpu_hwmon(metrics: &mut Map<String, Value>, pci: &str, root: &Path) {
    let Some(cards) = metrics.get_mut("g").and_then(Value::as_object_mut) else { return };
    for line in pci.lines().take(32) {
        let Some((index, address)) = line.split_once(',') else { continue };
        let Ok(index) = index.trim().parse::<u16>() else { continue };
        let parts: Vec<_> = address.trim().split([':', '.']).collect();
        if parts.len() != 4 || parts.iter().any(|s| s.is_empty() || !s.bytes().all(|b| b.is_ascii_hexdigit())) { continue; }
        let Some(domain) = u16::from_str_radix(parts[0], 16).ok() else { continue };
        let Some(bus) = u8::from_str_radix(parts[1], 16).ok() else { continue };
        let Some(device) = u8::from_str_radix(parts[2], 16).ok().filter(|x| *x < 32) else { continue };
        let Some(function) = u8::from_str_radix(parts[3], 16).ok().filter(|x| *x < 8) else { continue };
        let Some(card) = cards.get_mut(&index.to_string()).and_then(Value::as_object_mut) else { continue };
        let path = root.join(format!("{domain:04x}:{bus:02x}:{device:02x}.{function:x}/hwmon"));
        let Ok(monitors) = fs::read_dir(path) else { continue };
        let mut candidates: BTreeMap<&str, Vec<f64>> = BTreeMap::new();
        for monitor in monitors.flatten().take(32) {
            for n in 1..=64 {
                let path = monitor.path();
                let Some(label) = read(path.join(format!("temp{n}_label"))) else { continue };
                let field = match label.trim().to_ascii_lowercase().as_str() {
                    "hotspot" | "hot spot" | "junction" => "hotspot_temp",
                    "memory" | "vram" => "memory_temp",
                    _ => continue,
                };
                if let Some(value) = read(path.join(format!("temp{n}_input"))).and_then(|v| decimal(&v)) {
                    candidates.entry(field).or_default().push(value / 1000.0);
                }
            }
        }
        for (field, values) in candidates {
            if values.len() == 1 && card.get(field).is_some_and(Value::is_null) {
                card.insert(field.into(), json!(values[0]));
            }
        }
    }
}

fn gpu_from_text(metrics: &mut Map<String, Value>, text: &str) {
    let mut cards = Map::new();
    let mut temperatures = metrics.get("t").and_then(Value::as_object).cloned().unwrap_or_default();
    for line in text.lines().take(32) {
        let cols: Vec<_> = line.split(',').map(str::trim).collect();
        if cols.len() != 8 || cols[0].parse::<u16>().is_err() { continue; }
        let name = format!("{} {}", cols[1], cols[0]);
        cards.insert(cols[0].into(), json!({
            "n": name, "u": decimal(cols[2]), "mu": decimal(cols[3]),
            "mt": decimal(cols[4]), "p": decimal(cols[5]), "temp": decimal(cols[6]),
            "hotspot_temp": Value::Null, "memory_temp": Value::Null
        }));
        if let Some(value) = decimal(cols[6]) { temperatures.insert(name, json!(value)); }
    }
    if !cards.is_empty() { metrics.insert("g".into(), Value::Object(cards)); }
    if !temperatures.is_empty() { metrics.insert("t".into(), Value::Object(temperatures)); }
}

#[derive(Default)]
pub struct Sampler {
    last_cpu: Option<[u64; 2]>,
    last_net: Option<(Instant, BTreeMap<String, [f64; 2]>)>,
    last_disk: Option<(Instant, [f64; 2])>,
    disk_usage: Option<(Instant, [f64; 3])>,
    #[cfg(target_os = "linux")]
    nvidia_probe: crate::nvidia_thermal::Probe,
}

impl Sampler {
    pub fn sample(&mut self) -> Map<String, Value> {
        #[cfg(target_os = "linux")]
        self.nvidia_probe.reap();
        let mut metrics = Map::new();
        let now = Instant::now();
        if let Some(current) = cpu_ticks() {
            if let Some(value) = self.last_cpu.and_then(|last| cpu_rate(current, last)) {
                metrics.insert("cpu".into(), json!(value));
            }
            self.last_cpu = Some(current);
        }
        memory(&mut metrics);
        if let Some(text) = read("/proc/loadavg") {
            let values: Vec<_> = text.split_whitespace().take(3).filter_map(decimal).collect();
            if values.len() == 3 { metrics.insert("la".into(), json!(values)); }
        }
        if let Some(current) = network_counters() {
            if let Some((then, last)) = &self.last_net {
                let elapsed = now.duration_since(*then).as_secs_f64();
                let mut sums = [0.0; 2];
                for (name, counters) in &current {
                    if let Some(before) = last.get(name) {
                        for i in 0..2 { sums[i] += rate(counters[i], before[i], elapsed); }
                    }
                }
                metrics.insert("b".into(), json!(sums));
            }
            self.last_net = Some((now, current));
        }
        if let Some(current) = disk_counters() {
            if let Some((then, last)) = self.last_disk {
                let elapsed = now.duration_since(then).as_secs_f64();
                metrics.insert("dio".into(), json!([rate(current[0], last[0], elapsed), rate(current[1], last[1], elapsed)]));
            }
            self.last_disk = Some((now, current));
        }
        if self.disk_usage.is_none_or(|(then, _)| now.duration_since(then).as_secs() >= 12) {
            self.disk_usage = disk_usage().map(|values| (now, values));
        }
        if let Some((_, [total, used, percent])) = self.disk_usage {
            metrics.insert("d".into(), json!(total));
            metrics.insert("du".into(), json!(used));
            metrics.insert("dp".into(), json!(percent));
        }
        sensors(&mut metrics);
        gpu(&mut metrics, #[cfg(target_os = "linux")] &mut self.nvidia_probe);
        merge_gpu_cards(&mut metrics, crate::amd_temperatures::collect(Path::new("/sys")));
        metrics
    }
}

#[derive(Clone, Serialize)]
pub struct Container {
    n: String,
    c: Option<f64>,
    m: Option<f64>,
    b: Option<[f64; 2]>,
    #[serde(skip_serializing_if = "Option::is_none")]
    i: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    s: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    h: Option<String>,
}

#[derive(Clone)]
struct ContainerMeta {
    image: String,
    status: String,
    health: Option<String>,
}

fn docker_status(raw: &str) -> (String, Option<String>) {
    let text = raw.trim();
    if let Some(open) = text.rfind('(') {
        if text.ends_with(')') {
            let inside = text[open + 1..text.len() - 1].trim().to_ascii_lowercase();
            let health = match inside.as_str() {
                "healthy" => Some("healthy"),
                "unhealthy" => Some("unhealthy"),
                "health: starting" | "starting" => Some("starting"),
                _ => None,
            };
            if let Some(health) = health {
                return (text[..open].trim().to_owned(), Some(health.to_owned()));
            }
        }
    }
    (text.to_owned(), None)
}

fn docker_ps(text: Option<String>) -> Option<BTreeMap<String, ContainerMeta>> {
    let mut map = BTreeMap::new();
    let text = text?;
    for line in text.lines().take(96) {
        let fields: Vec<_> = line.split('\t').collect();
        if fields.len() != 3 || fields[0].is_empty() { return None; }
        let (status, health) = docker_status(fields[2]);
        let meta = ContainerMeta {
            image: fields[1].chars().take(160).collect(),
            status: status.chars().take(120).collect(),
            health,
        };
        map.insert(fields[0].to_owned(), meta.clone());
        if fields[0].len() > 12 { map.entry(fields[0][..12].to_owned()).or_insert(meta); }
    }
    Some(map)
}

#[derive(Default)]
pub struct Docker {
    previous: Option<(Instant, BTreeMap<String, [f64; 2]>)>,
}

fn docker_bytes(value: &str) -> Option<f64> {
    let value = value.trim();
    let split = value.find(|c: char| c.is_ascii_alphabetic())?;
    let (number, unit) = value.split_at(split);
    let multiplier = match unit {
        "B" => 1.0,
        "kB" | "KB" => 1e3,
        "MB" => 1e6,
        "GB" => 1e9,
        "TB" => 1e12,
        "KiB" => 1024.0,
        "MiB" => MIB,
        "GiB" => GIB,
        "TiB" => GIB * 1024.0,
        _ => return None,
    };
    decimal(number).map(|value| value * multiplier)
}

fn docker_stats_valid(text: &str) -> bool {
    text.lines().take(96).all(|line| {
        let fields: Vec<_> = line.split('\t').collect();
        fields.len() == 5 && !fields[0].is_empty() && !fields[1].is_empty()
    })
}

impl Docker {
    pub fn sample(&mut self) -> Option<(Vec<Container>, bool)> {
        self.sample_with(command)
    }

    fn sample_with(&mut self, run: impl Fn(&str, &[&str]) -> Option<String>) -> Option<(Vec<Container>, bool)> {
        let text = run("docker", &["stats", "--no-stream", "--no-trunc", "--format",
            "{{.ID}}\t{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}"])?;
        if !docker_stats_valid(&text) { return None; }
        let now = Instant::now();
        let mut counters = BTreeMap::new();
        let mut containers = Vec::new();
        let cores = docker_cpu_count();
        let meta = docker_ps(run("docker", &["ps", "--no-trunc", "--format", "{{.ID}}\t{{.Image}}\t{{.Status}}"]));
        let metadata_ok = meta.is_some();
        let meta = meta.unwrap_or_default();
        for line in text.lines().take(96) {
            let fields: Vec<_> = line.split('\t').collect();
            if fields.len() != 5 || fields[0].is_empty() || fields[1].is_empty() { continue; }
            let usage = fields[3].split_once('/').and_then(|(used, _)| docker_bytes(used));
            let network = fields[4].split_once('/').and_then(|(received, sent)| pair(docker_bytes(sent), docker_bytes(received)));
            let bandwidth = network.and_then(|current| {
                counters.insert(fields[0].to_owned(), current);
                let (then, previous) = self.previous.as_ref()?;
                let last = previous.get(fields[0])?;
                let elapsed = now.duration_since(*then).as_secs_f64();
                Some([rate(current[0], last[0], elapsed), rate(current[1], last[1], elapsed)])
            });
            // Docker CLI reports a percentage per logical CPU. Match the host-wide scale.
            let cpu = decimal(fields[2].trim_end_matches('%')).map(|value| value / cores);
            let info = meta.get(fields[0])
                .or_else(|| (fields[0].len() > 12).then(|| meta.get(&fields[0][..12])).flatten());
            containers.push(Container {
                n: fields[1].chars().take(120).collect(), c: cpu, m: usage.map(|x| x / MIB), b: bandwidth,
                i: info.map(|x| x.image.clone()),
                s: info.map(|x| x.status.clone()),
                h: info.and_then(|x| x.health.clone()),
            });
        }
        self.previous = Some((now, counters));
        containers.sort_by(|a, b| a.n.cmp(&b.n));
        Some((containers, metadata_ok))
    }
}

fn docker_cpu_count() -> f64 {
    read("/proc/stat").map(|stats| {
        stats.lines().filter(|line| line.strip_prefix("cpu").is_some_and(|rest| rest.starts_with(|c: char| c.is_ascii_digit()))).count().max(1) as f64
    }).unwrap_or(1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn docker_metadata_failure_preserves_stats_and_reports_partial_sample() {
        let mut docker = Docker::default();
        let sample = docker.sample_with(|_, args| if args[0] == "stats" {
            Some("abc\tworker\t12%\t1MiB / 2MiB\t1B / 2B\n".to_owned())
        } else { None }).unwrap();
        assert_eq!(sample.0.len(), 1);
        assert_eq!(sample.0[0].n, "worker");
        assert!(!sample.1);
        let json = serde_json::to_value(&sample.0[0]).unwrap();
        assert!(json.get("i").is_none());
    }

    #[test]
    fn docker_metadata_success_empty_and_malformed_are_distinguished() {
        assert!(docker_ps(Some(String::new())).is_some());
        assert!(docker_ps(None).is_none());
        assert!(docker_ps(Some("bad output\n".into())).is_none());
        let mut docker = Docker::default();
        let sample = docker.sample_with(|_, args| if args[0] == "stats" {
            Some("abc\tworker\t12%\t1MiB / 2MiB\t1B / 2B\n".to_owned())
        } else { Some("abc\timage:v1\tUp 1 hour (healthy)\n".to_owned()) }).unwrap();
        assert!(sample.1);
        assert_eq!(sample.0[0].i.as_deref(), Some("image:v1"));
        assert_eq!(sample.0[0].h.as_deref(), Some("healthy"));
        assert!(docker.sample_with(|_, _| None).is_none());
    }

    #[test]
    fn docker_stats_rejects_malformed_nonempty_output() {
        assert!(docker_stats_valid(""));
        assert!(docker_stats_valid("id\tname\t1%\t1MiB / 2MiB\t1B / 2B\n"));
        assert!(!docker_stats_valid("unexpected output\n"));
        assert!(!docker_stats_valid("id\tname\t1%\t1MiB / 2MiB\t1B / 2B\nbroken\n"));
    }

    #[test]
    fn nvidia_thermal_joins_pci_and_preserves_existing_fields() {
        let mut metrics = Map::new();
        gpu_from_text(&mut metrics, "1, GPU, 0, 0, 1, 1, 40, 0000:02:00.0\n0, GPU, 0, 0, 1, 1, 40, 0000:01:00.0\n");
        metrics.get_mut("g").unwrap()["1"]["hotspot_temp"] = json!(70);
        gpu_nvidia_thermal(&mut metrics, "1,0000:02:00.0\n0,0000:01:00.0", |addresses| {
            assert_eq!(addresses, ["0000:02:00.0", "0000:01:00.0"]);
            BTreeMap::from([
                ("0000:01:00.0".into(), Temperatures { hotspot: Some(81.5), memory: None }),
                ("0000:02:00.0".into(), Temperatures { hotspot: Some(90.0), memory: Some(95.0) }),
            ])
        });
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], json!(81.5));
        assert_eq!(metrics["g"]["0"]["memory_temp"], Value::Null);
        assert_eq!(metrics["g"]["1"]["hotspot_temp"], json!(70));
        assert_eq!(metrics["g"]["1"]["memory_temp"], json!(95.0));
    }

    #[test]
    fn nvidia_thermal_rejects_ambiguous_pci_joins_and_invalid_temperatures() {
        let text = "0, GPU, 0, 0, 1, 1, 40, 0000:01:00.0\n1, GPU, 0, 0, 1, 1, 40, 0000:02:00.0\n";
        let mut metrics = Map::new();
        gpu_from_text(&mut metrics, text);
        gpu_nvidia_thermal(&mut metrics, "0,0000:01:00.0\n1,00000000:01:00.0", |_| panic!("ambiguous identity"));
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], Value::Null);
        gpu_nvidia_thermal(&mut metrics, "0,0000:01:00.0\n1,0000:02:00.0", |_| BTreeMap::from([
            ("0000:01:00.0".into(), Temperatures { hotspot: Some(f64::NAN), memory: Some(255.0) }),
        ]));
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], Value::Null);
        assert_eq!(metrics["g"]["0"]["memory_temp"], Value::Null);
        assert_eq!(metrics["g"]["1"]["memory_temp"], Value::Null);
    }

    #[test]
    fn unavailable_thermal_worker_preserves_base_gpu_readings() {
        let mut metrics = Map::new();
        gpu_from_text(&mut metrics, "0, GPU, 10, 50, 200, 80, 45, 0000:01:00.0\n");
        gpu_nvidia_thermal(&mut metrics, "0,0000:01:00.0", |_| BTreeMap::new());
        assert_eq!(metrics["g"]["0"]["temp"], json!(45.0));
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], Value::Null);
        assert_eq!(metrics["g"]["0"]["memory_temp"], Value::Null);
    }

    #[test]
    fn amd_cards_merge_without_removing_nvidia_and_work_without_nvidia() {
        let mut metrics = Map::new();
        let amd = Map::from_iter([("amd-0000:02:00.0".to_owned(), json!({"temp": 45}))]);
        merge_gpu_cards(&mut metrics, amd.clone());
        assert_eq!(metrics["g"]["amd-0000:02:00.0"]["temp"], json!(45));
        gpu_from_text(&mut metrics, "0, Example GPU, 10, 50, 200, 80, 45, 0000:01:00.0\n");
        merge_gpu_cards(&mut metrics, amd);
        assert_eq!(metrics["g"].as_object().unwrap().len(), 2);
    }

    #[test]
    fn gpu_temperature_fields_are_present_when_unavailable() {
        let mut metrics = Map::new();
        gpu_from_text(&mut metrics,
            "1, Example GPU, 20, 100, 200, 90, 55, 0000:01:00.0\n0, Example GPU, 10, 50, 200, 80, 45, 0000:02:00.0\n");
        assert_eq!(metrics["g"]["0"]["memory_temp"], Value::Null);
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], Value::Null);
        assert_eq!(metrics["g"]["1"]["memory_temp"], Value::Null);
        assert_eq!(metrics["g"]["1"]["hotspot_temp"], Value::Null);
    }

    #[test]
    fn per_gpu_labeled_hwmon_is_mapped_by_full_pci_address() {
        let root = std::env::temp_dir().join(format!("vm-gpu-fixture-{}", std::process::id()));
        let path = root.join("0000:02:00.0/hwmon/hwmon0");
        fs::create_dir_all(&path).unwrap();
        fs::write(path.join("temp1_label"), "hotspot\n").unwrap();
        fs::write(path.join("temp1_input"), "78000\n").unwrap();
        fs::write(path.join("temp2_label"), "memory\n").unwrap();
        fs::write(path.join("temp2_input"), "86000\n").unwrap();
        let mut metrics = Map::new();
        gpu_from_text(&mut metrics, "0, Example GPU, 10, 50, 200, 80, 45, 0000:02:00.0\n1, Other GPU, 2, 1, 2, 3, 4, 0001:02:00.0\n");
        gpu_hwmon(&mut metrics, "0, 00000000:02:00.0\n1, 00000001:02:00.0\n", &root);
        assert_eq!(metrics["g"]["0"]["hotspot_temp"], json!(78.0));
        assert_eq!(metrics["g"]["0"]["memory_temp"], json!(86.0));
        assert_eq!(metrics["g"]["1"]["hotspot_temp"], Value::Null);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn memory_reports_cache_buffers_and_swap() {
        let text = "MemTotal:       59273784 kB\nMemFree:        12345678 kB\nMemAvailable:   30000000 kB\nBuffers:          500000 kB\nCached:         44000000 kB\nSReclaimable:    1000000 kB\nSwapTotal:       8388608 kB\nSwapFree:        8000000 kB\n";
        let mut metrics = Map::new();
        memory_from_text(text, &mut metrics);
        let mem = metrics["mem"].as_array().unwrap();
        assert_eq!(mem[0], json!(59273784.0 * 1024.0));
        assert_eq!(mem[1], json!((59273784.0 - 30000000.0) * 1024.0));
        assert_eq!(metrics["mp"], json!(100.0 * (59273784.0 - 30000000.0) / 59273784.0));
        assert_eq!(metrics["mc"], json!((500000.0 + 44000000.0 + 1000000.0) * 1024.0));
        assert_eq!(metrics["swap"], json!([8388608.0 * 1024.0, 388608.0 * 1024.0]));
    }

    #[test]
    fn parses_container_status_and_health() {
        assert_eq!(docker_status("Up 41 minutes"), ("Up 41 minutes".to_owned(), None));
        assert_eq!(docker_status("Up 2 hours (healthy)"), ("Up 2 hours".to_owned(), Some("healthy".to_owned())));
        assert_eq!(docker_status("Up 1 second (health: starting)"), ("Up 1 second".to_owned(), Some("starting".to_owned())));
        assert_eq!(docker_status("Up 3 minutes (unhealthy)"), ("Up 3 minutes".to_owned(), Some("unhealthy".to_owned())));
        assert_eq!(docker_status("Exited (0) 5 minutes ago"), ("Exited (0) 5 minutes ago".to_owned(), None));
    }

    #[test]
    fn parses_docker_units_and_counter_resets() {
        assert_eq!(docker_bytes("1.5GiB"), Some(1.5 * GIB));
        assert_eq!(docker_bytes("80kB"), Some(80_000.0));
        assert_eq!(docker_bytes("not available"), None);
        assert_eq!(rate(300.0, 100.0, 2.0), 100.0);
        assert_eq!(rate(10.0, 100.0, 2.0), 0.0);
        assert_eq!(cpu_rate([200, 100], [100, 60]), Some(60.0));
    }
}
