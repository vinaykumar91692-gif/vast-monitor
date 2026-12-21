//! Read AMD DRM telemetry directly from sysfs. `collect` returns the GPU map,
//! not the enclosing metrics object; callers can merge it into `g`.
use serde_json::{json, Map, Value};
use std::{collections::{BTreeMap, BTreeSet}, fs, path::{Path, PathBuf}};

fn text(path: impl AsRef<Path>) -> Option<String> {
    let s = fs::read_to_string(path).ok()?;
    let s = s.trim();
    (!s.is_empty()).then(|| s.to_owned())
}

fn unsigned(path: impl AsRef<Path>) -> Option<f64> {
    text(path)?.parse::<u64>().ok().map(|n| n as f64)
}

fn pci_slot(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 12 && b[4] == b':' && b[7] == b':' && b[10] == b'.'
        && b.iter().enumerate().all(|(i, c)| matches!(i, 4 | 7 | 10) || c.is_ascii_hexdigit())
        && u8::from_str_radix(&s[8..10], 16).is_ok_and(|v| v < 32)
        && u8::from_str_radix(&s[11..12], 16).is_ok_and(|v| v < 8)
}

fn entries(path: &Path) -> Vec<PathBuf> {
    let mut result: Vec<_> = fs::read_dir(path).into_iter().flatten().flatten().map(|e| e.path()).collect();
    result.sort();
    result
}

/// Discover AMD DRM cards under a sysfs root (normally `/sys`). Keys are
/// `amd-<domain:bus:device.function>`, disjoint from NVIDIA numeric indices.
/// Unsupported, unreadable, ambiguous or unlabelled readings remain JSON null.
pub fn collect(sysfs_root: &Path) -> Map<String, Value> {
    let mut cards = Map::new();
    for card in entries(&sysfs_root.join("class/drm")) {
        let Some(name) = card.file_name().and_then(|n| n.to_str()) else { continue };
        let Some(number) = name.strip_prefix("card") else { continue };
        if number.is_empty() || !number.bytes().all(|c| c.is_ascii_digit()) { continue; }
        let Ok(device) = fs::canonicalize(card.join("device")) else { continue };
        let Some(slot) = device.file_name().and_then(|n| n.to_str()) else { continue };
        if !pci_slot(slot) || !text(device.join("vendor")).is_some_and(|v| v.eq_ignore_ascii_case("0x1002")) { continue; }
        let slot = slot.to_ascii_lowercase();
        let key = format!("amd-{slot}");
        if cards.contains_key(&key) { continue; }
        let mut readings: BTreeMap<&str, Vec<Option<f64>>> = BTreeMap::new();
        let mut seen = BTreeSet::new();
        for monitor in entries(&device.join("hwmon")) {
            let Ok(monitor) = fs::canonicalize(monitor) else { continue };
            // hwmon aliases must belong to this PCI device, not a different GPU.
            if !monitor.starts_with(&device) || !seen.insert(monitor.clone()) { continue; }
            if text(monitor.join("name")).as_deref() != Some("amdgpu") { continue; }
            for input in entries(&monitor) {
                let Some(name) = input.file_name().and_then(|n| n.to_str()) else { continue };
                let Some(index) = name.strip_prefix("temp").and_then(|s| s.strip_suffix("_input")) else { continue };
                if index.is_empty() || !index.bytes().all(|c| c.is_ascii_digit()) { continue; }
                let Some(label) = text(monitor.join(format!("temp{index}_label"))) else { continue };
                let field = match label.to_ascii_lowercase().as_str() {
                    "edge" | "gpu" => "temp",
                    "junction" | "hotspot" | "hot spot" => "hotspot_temp",
                    "mem" | "memory" | "vram" => "memory_temp",
                    _ => continue,
                };
                // Temperatures are signed millidegrees Celsius.
                let value = text(input).and_then(|s| s.parse::<i64>().ok()).map(|v| v as f64 / 1000.0);
                readings.entry(field).or_default().push(value);
            }
            // hwmon power is in microwatts; use input if average is unavailable.
            if let Some(v) = unsigned(monitor.join("power1_average")).or_else(|| unsigned(monitor.join("power1_input"))) {
                readings.entry("p").or_default().push(Some(v / 1_000_000.0));
            }
        }
        let unique = |field: &str| readings.get(field).filter(|v| v.len() == 1).and_then(|v| v[0]);
        let utilization = unsigned(device.join("gpu_busy_percent")).filter(|v| *v <= 100.0);
        let name = text(device.join("product_name")).unwrap_or_else(|| format!("AMD GPU {slot}"));
        cards.insert(key, json!({
            "n": name, "u": utilization,
            "mu": unsigned(device.join("mem_info_vram_used")).map(|v| v / 1_048_576.0),
            "mt": unsigned(device.join("mem_info_vram_total")).map(|v| v / 1_048_576.0),
            "p": unique("p"), "temp": unique("temp"),
            "hotspot_temp": unique("hotspot_temp"), "memory_temp": unique("memory_temp")
        }));
    }
    cards
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::{fs, path::PathBuf, sync::atomic::{AtomicUsize, Ordering}};

    static NEXT: AtomicUsize = AtomicUsize::new(0);
    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("vm-amd-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
        fn write(&self, path: &str, value: &str) {
            let path = self.0.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, value).unwrap();
        }
        fn card(&self, card: &str, slot: &str, vendor: &str) {
            let device = self.0.join(format!("devices/pci0000:00/{slot}"));
            fs::create_dir_all(&device).unwrap();
            fs::write(device.join("vendor"), vendor).unwrap();
            let drm = self.0.join(format!("class/drm/{card}"));
            fs::create_dir_all(&drm).unwrap();
            std::os::unix::fs::symlink(device, drm.join("device")).unwrap();
        }
    }
    impl Drop for Fixture { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

    #[test]
    fn rejects_other_hwmon_drivers_belonging_to_same_pci_device() {
        let f = Fixture::new();
        f.card("card0", "0000:03:00.0", "0x1002");
        let base = "devices/pci0000:00/0000:03:00.0/hwmon/hwmon0";
        f.write(&format!("{base}/name"), "unrelated");
        f.write(&format!("{base}/temp1_label"), "junction");
        f.write(&format!("{base}/temp1_input"), "79000");
        f.write(&format!("{base}/power1_input"), "42000000");
        let unnamed = "devices/pci0000:00/0000:03:00.0/hwmon/hwmon1";
        f.write(&format!("{unnamed}/temp1_label"), "mem");
        f.write(&format!("{unnamed}/temp1_input"), "80000");
        let cards = collect(&f.0);
        assert!(cards["amd-0000:03:00.0"]["hotspot_temp"].is_null());
        assert!(cards["amd-0000:03:00.0"]["memory_temp"].is_null());
        assert!(cards["amd-0000:03:00.0"]["p"].is_null());
    }

    #[test]
    fn hwmon_aliases_do_not_duplicate_or_cross_assign_gpu_readings() {
        let f = Fixture::new();
        f.card("card0", "0000:03:00.0", "0x1002");
        f.card("card1", "0000:04:00.0", "0x1002");
        let one = "devices/pci0000:00/0000:03:00.0/hwmon/hwmon0";
        f.write(&format!("{one}/name"), "amdgpu\n");
        f.write(&format!("{one}/temp1_label"), "junction");
        f.write(&format!("{one}/temp1_input"), "79000");
        let alias = f.0.join("devices/pci0000:00/0000:03:00.0/hwmon/hwmon9");
        std::os::unix::fs::symlink(f.0.join(one), alias).unwrap();
        let foreign_dir = f.0.join("devices/pci0000:00/0000:04:00.0/hwmon");
        fs::create_dir_all(&foreign_dir).unwrap();
        std::os::unix::fs::symlink(f.0.join(one), foreign_dir.join("hwmon0")).unwrap();
        let cards = collect(&f.0);
        assert_eq!(cards["amd-0000:03:00.0"]["hotspot_temp"], json!(79.0));
        assert!(cards["amd-0000:04:00.0"]["hotspot_temp"].is_null());
    }

    #[test]
    fn duplicate_label_with_unreadable_sensor_is_ambiguous() {
        let f = Fixture::new();
        f.card("card0", "0000:05:00.0", "0x1002");
        let base = "devices/pci0000:00/0000:05:00.0/hwmon/hwmon0";
        for (name, value) in [("name", "amdgpu"), ("temp1_label", "junction"),
            ("temp1_input", "70000"), ("temp2_label", "hotspot"), ("temp2_input", "invalid")] {
            f.write(&format!("{base}/{name}"), value);
        }
        assert!(collect(&f.0)["amd-0000:05:00.0"]["hotspot_temp"].is_null());
    }

    #[test]
    fn missing_and_duplicate_labels_are_not_guessed() {
        let f = Fixture::new();
        f.card("card0", "0000:05:00.0", "0x1002");
        let base = "devices/pci0000:00/0000:05:00.0/hwmon/hwmon0";
        f.write(&format!("{base}/name"), "amdgpu\n");
        for (name, value) in [("temp1_input", "41000"), ("temp2_label", "junction"), ("temp2_input", "70000"), ("temp3_label", "hotspot"), ("temp3_input", "71000"), ("power1_input", "42000000")] {
            f.write(&format!("{base}/{name}"), value);
        }
        f.write("devices/pci0000:00/0000:05:00.0/gpu_busy_percent", "101");
        let cards = collect(&f.0);
        let gpu = &cards["amd-0000:05:00.0"];
        assert!(gpu["temp"].is_null());
        assert!(gpu["hotspot_temp"].is_null());
        assert!(gpu["memory_temp"].is_null());
        assert!(gpu["u"].is_null());
        assert_eq!(gpu["p"], json!(42.0));
    }

    #[test]
    fn mixed_cards_are_matched_by_pci_and_scaled() {
        let f = Fixture::new();
        f.card("card0", "0000:01:00.0", "0x10de\n");
        f.card("card1", "0000:02:00.0", "0x1002\n");
        f.card("card2", "0001:02:00.0", "0x1002\n");
        let base = "devices/pci0000:00/0000:02:00.0";
        f.write(&format!("{base}/product_name"), "Radeon RX fixture\n");
        f.write(&format!("{base}/hwmon/hwmon1/name"), "amdgpu\n");
        for (name, value) in [("gpu_busy_percent", "31"), ("mem_info_vram_used", "2097152"), ("mem_info_vram_total", "8388608"), ("hwmon/hwmon1/temp1_label", "edge"), ("hwmon/hwmon1/temp1_input", "43500"), ("hwmon/hwmon1/temp2_label", "junction"), ("hwmon/hwmon1/temp2_input", "78500"), ("hwmon/hwmon1/temp3_label", "mem"), ("hwmon/hwmon1/temp3_input", "81000"), ("hwmon/hwmon1/power1_average", "125500000")] {
            f.write(&format!("{base}/{name}"), value);
        }
        let cards = collect(&f.0);
        assert_eq!(cards.len(), 2);
        let a = &cards["amd-0000:02:00.0"];
        assert_eq!(a["n"], json!("Radeon RX fixture"));
        assert_eq!(a["u"], json!(31.0));
        assert_eq!(a["mu"], json!(2.0));
        assert_eq!(a["mt"], json!(8.0));
        assert_eq!(a["p"], json!(125.5));
        assert_eq!(a["temp"], json!(43.5));
        assert_eq!(a["hotspot_temp"], json!(78.5));
        assert_eq!(a["memory_temp"], json!(81.0));
        let b = &cards["amd-0001:02:00.0"];
        assert_eq!(b["n"], json!("AMD GPU 0001:02:00.0"));
        assert!(b["temp"].is_null());
        assert!(b["mu"].is_null());
    }
}
