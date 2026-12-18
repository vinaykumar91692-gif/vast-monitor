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
    let Some(text) = read("/proc/meminfo") else { return };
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

fn gpu(metrics: &mut Map<String, Value>) {
    let Some(text) = command("nvidia-smi", &[
        "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,power.draw,temperature.gpu",
        "--format=csv,noheader,nounits",
    ]) else { return };
    let mut cards = Map::new();
    let mut temperatures = metrics.get("t").and_then(Value::as_object).cloned().unwrap_or_default();
    for line in text.lines().take(32) {
        let cols: Vec<_> = line.split(',').map(str::trim).collect();
        if cols.len() != 7 || cols[0].parse::<u16>().is_err() { continue; }
        let name = format!("{} {}", cols[1], cols[0]);
        cards.insert(cols[0].into(), json!({
            "n": name, "u": decimal(cols[2]), "mu": decimal(cols[3]),
            "mt": decimal(cols[4]), "p": decimal(cols[5]), "temp": decimal(cols[6])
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
}

impl Sampler {
    pub fn sample(&mut self) -> Map<String, Value> {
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
        gpu(&mut metrics);
        metrics
    }
}

#[derive(Clone, Serialize)]
pub struct Container {
    n: String,
    c: Option<f64>,
    m: Option<f64>,
    b: Option<[f64; 2]>,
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

impl Docker {
    pub fn sample(&mut self) -> Option<Vec<Container>> {
        let text = command("docker", &["stats", "--no-stream", "--no-trunc", "--format",
            "{{.ID}}\t{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}"])?;
        let now = Instant::now();
        let mut counters = BTreeMap::new();
        let mut containers = Vec::new();
        let cores = docker_cpu_count();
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
            containers.push(Container { n: fields[1].chars().take(120).collect(), c: cpu, m: usage.map(|x| x / MIB), b: bandwidth });
        }
        self.previous = Some((now, counters));
        containers.sort_by(|a, b| a.n.cmp(&b.n));
        Some(containers)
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
    fn parses_docker_units_and_counter_resets() {
        assert_eq!(docker_bytes("1.5GiB"), Some(1.5 * GIB));
        assert_eq!(docker_bytes("80kB"), Some(80_000.0));
        assert_eq!(docker_bytes("not available"), None);
        assert_eq!(rate(300.0, 100.0, 2.0), 100.0);
        assert_eq!(rate(10.0, 100.0, 2.0), 0.0);
        assert_eq!(cpu_rate([200, 100], [100, 60]), Some(60.0));
    }
}
