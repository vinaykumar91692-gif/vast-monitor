//! Read-only, opportunistic NVIDIA thermal telemetry via the Linux NVAPI library.
//!
//! Adapted from LACT `lact-daemon/src/server/gpu_controller/nvidia/nvapi.rs`:
//! https://github.com/ilya-zlobintsev/LACT (MIT License)
//!
//! Copyright (c) 2023 Ilya Zlobintsev
//!
//! Permission is hereby granted, free of charge, to any person obtaining a copy
//! of this software and associated documentation files (the "Software"), to deal
//! in the Software without restriction, including without limitation the rights
//! to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//! copies of the Software, and to permit persons to whom the Software is
//! furnished to do so, subject to the following conditions:
//!
//! The above copyright notice and this permission notice shall be included in all
//! copies or substantial portions of the Software.
//!
//! THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//! IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//! FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//! AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//! LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//! OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//! SOFTWARE.
//!
//! `read` validates the full PCI identity against sysfs, and matches the bus only
//! when unique among both sysfs NVIDIA display devices and NVAPI physical GPUs.
//! Ambiguity, driver failures, missing
//! permissions, unknown memory type and invalid readings produce `None`.
//! This does not request privileges or modify hardware settings. Register reads
//! are undocumented and may be denied by the driver; never change security policy
//! to make them work.

#[cfg(any(target_os = "linux", test))]
use std::collections::BTreeMap;

#[derive(Debug, Default, Clone, Copy, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Temperatures {
    pub hotspot: Option<f64>,
    pub memory: Option<f64>,
}

/// Only use Blackwell register fallback when architecture was positively identified.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Architecture { Blackwell, OtherOrUnknown }
/// Register fallback is only defined for these positively identified VRAM types.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemoryType { Gddr6x, Gddr7, OtherOrUnknown }

fn architecture_from_nvml(value: Option<u32>) -> Architecture {
    if value == Some(10) { Architecture::Blackwell } else { Architecture::OtherOrUnknown }
}

const fn version<T>(v: u32) -> u32 { (std::mem::size_of::<T>() as u32) | (v << 16) }

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Channel {
    class: u32, channel_type: u32, rel_loc: u32, target_gpu: u32,
    scaling: i32, offset_sw: i32, min_temp: i32, max_temp: i32,
    is_temp_sim_supported: u8, flags: u8, offset_hw: i32,
    reserved: [u8; 28], data: [u8; 16],
}
#[repr(C)]
struct ChannelInfo { version: u32, mask: u32, reserved: [u8; 32], channels: [Channel; 32], primary: [u8; 5] }
impl Default for ChannelInfo {
    fn default() -> Self { Self { version: version::<Self>(2), mask: 0, reserved: [0; 32], channels: [Channel::default(); 32], primary: [u8::MAX; 5] } }
}
#[repr(C)]
struct ChannelStatus { version: u32, mask: u32, reserved: [u8; 32], temps: [i32; 32] }
impl ChannelStatus {
    fn new(mask: u32) -> Self { Self { version: version::<Self>(2), mask, reserved: [0; 32], temps: [0; 32] } }
}
fn decode_channels(info: &ChannelInfo, status: &ChannelStatus) -> Temperatures {
    let value = |kind: usize| {
        let n = usize::from(info.primary[kind]);
        if n >= 32 || info.mask & status.mask & (1u32 << n) == 0 { return None; }
        let raw = status.temps[n];
        (raw >= 256 && raw < 255 * 256).then_some(raw as f64 / 256.0)
    };
    Temperatures { hotspot: value(1), memory: value(3) }
}

fn poison(raw: u32) -> bool { raw == 0 || raw == u32::MAX || raw & 0xffff0000 == 0xbadf0000 }
fn blackwell_hotspot(raw: u32) -> Option<f64> {
    if poison(raw) { return None; }
    let raw = raw & 0xffff;
    (raw >= 256 && raw < 255 * 256).then_some(raw as f64 / 256.0)
}
/// A readable zero status has no active slots. An unreadable or poisoned
/// partition is ambiguous, so no maximum is reported; neither are partial sensor
/// readings, since they could understate the true maximum.
fn vram_max(mut read: impl FnMut(u32) -> Option<u32>) -> Option<f64> {
    let config = read(0x900200)?;
    if config == u32::MAX || config & 0xffff0000 == 0xbadf0000 { return None; }
    let clamshell = (config >> 22) & 1 != 0;
    let mut max: Option<f64> = None;
    for partition in 0..=8 {
        let status = read(0x9024d0 + partition * 0x4000)?;
        if status == 0 { continue; }
        if poison(status) { return None; }
        for pair in [[(0, 24), (8, 26)], [(4, 25), (12, 27)]] {
            for (slot, bit) in pair {
                if status & (1 << bit) == 0 { continue; }
                let data = read(0x9024c0 + partition * 0x4000 + slot)?;
                if poison(data) { return None; }
                let front = (data >> 16) & 255;
                let back = (data >> 24) & 255;
                if !(20..255).contains(&front) || (clamshell && !(20..255).contains(&back)) { return None; }
                for raw in [Some(front), if clamshell { Some(back) } else { None }].into_iter().flatten() {
                    let temp = (2 * raw.min(0x50) - 40) as f64;
                    max = Some(max.map_or(temp, |previous| previous.max(temp)));
                }
            }
        }
    }
    max
}

pub(crate) fn pci_address(value: &str) -> Option<(String, u32)> {
    let (domain, rest) = value.split_once(':')?;
    let (bus, rest) = rest.split_once(':')?;
    let (device, function) = rest.split_once('.')?;
    if !matches!(domain.len(), 4 | 8) || bus.len() != 2 || device.len() != 2 || function.len() != 1
        || !value.bytes().all(|v| v.is_ascii_hexdigit() || v == b':' || v == b'.') { return None; }
    let domain = u32::from_str_radix(domain, 16).ok()?;
    let bus = u32::from_str_radix(bus, 16).ok()?;
    let device = u32::from_str_radix(device, 16).ok()?;
    let function = u32::from_str_radix(function, 16).ok()?;
    if domain > 0xffff || device > 31 || function > 7 { return None; }
    Some((format!("{domain:04x}:{bus:02x}:{device:02x}.{function:x}"), bus))
}

// The NVAPI bus-only identifier is safe to join only if the complete sysfs
// inventory has exactly one NVIDIA display device on that bus across all PCI
// domains/functions. Fail closed on unreadable attributes or malformed entries.
fn unique_pci_bus(root: &std::path::Path, requested: &str) -> Option<u32> {
    let (requested, bus) = pci_address(requested)?;
    let mut found = false;
    for entry in std::fs::read_dir(root).ok()? {
        let entry = entry.ok()?;
        let name = entry.file_name();
        let (address, candidate) = pci_address(name.to_str()?)?;
        if candidate != bus { continue; }
        let vendor = std::fs::read_to_string(entry.path().join("vendor")).ok()?;
        let class = std::fs::read_to_string(entry.path().join("class")).ok()?;
        let vendor = u32::from_str_radix(vendor.trim().strip_prefix("0x")?, 16).ok()?;
        let class = u32::from_str_radix(class.trim().strip_prefix("0x")?, 16).ok()?;
        if vendor == 0x10de && matches!(class >> 16, 0x03 | 0x12) {
            if found || address != requested { return None; }
            found = true;
        } else if address == requested { return None; }
    }
    found.then_some(bus)
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::{ffi::{c_char, c_int, c_void}, ptr, sync::Mutex};
    #[link(name = "dl")]
    unsafe extern "C" {
        fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
        fn dlclose(handle: *mut c_void) -> c_int;
    }
    static LOCK: Mutex<()> = Mutex::new(());
    type Gpu = *mut c_void;
    type Query = unsafe extern "C" fn(u32) -> *mut c_void;
    type Get<T> = unsafe extern "C" fn(Gpu, *mut T) -> i32;
    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    struct RegisterOp { flags: u16, status: u16, offset: u32, write_mask: u64, value: u64 }
    #[repr(C)]
    struct RegisterData { version: u32, count: u32, ops: [RegisterOp; 256] }
    struct Library(*mut c_void);
    impl Drop for Library { fn drop(&mut self) { unsafe { dlclose(self.0); } } }
    struct Api { _lib: Library, query: Query, unload: unsafe extern "C" fn() -> i32 }
    impl Drop for Api { fn drop(&mut self) { unsafe { (self.unload)(); } } }
    impl Api {
        unsafe fn open() -> Option<Self> {
            let lib = Library(dlopen(c"libnvidia-api.so.1".as_ptr(), 2));
            if lib.0.is_null() { std::mem::forget(lib); return None; }
            let q = dlsym(lib.0, c"nvapi_QueryInterface".as_ptr());
            if q.is_null() { return None; }
            let query: Query = std::mem::transmute(q);
            let init = query(0x0150e828);
            let unload = query(0xd22bdd7e);
            if init.is_null() || unload.is_null() { return None; }
            let init: unsafe extern "C" fn() -> i32 = std::mem::transmute(init);
            let unload = std::mem::transmute(unload);
            if init() != 0 { return None; }
            Some(Self { _lib: lib, query, unload })
        }
        unsafe fn query(&self, id: u32) -> *mut c_void { (self.query)(id) }
        unsafe fn gpu(&self, bus: u32) -> Option<Gpu> {
            let enumerate = self.query(0xe5ac921f);
            let get_bus = self.query(0x1be0b8e5);
            if enumerate.is_null() || get_bus.is_null() { return None; }
            let enumerate: unsafe extern "C" fn(*mut Gpu, *mut u32) -> i32 = std::mem::transmute(enumerate);
            let get_bus: Get<u32> = std::mem::transmute(get_bus);
            let mut handles = [ptr::null_mut(); 64];
            let mut count = 0;
            if enumerate(handles.as_mut_ptr(), &mut count) != 0 || count > 64 { return None; }
            let mut found = None;
            for handle in handles.into_iter().take(count as usize) {
                if handle.is_null() { return None; }
                let mut candidate = 0;
                // A failed lookup makes uniqueness impossible to establish.
                if get_bus(handle, &mut candidate) != 0 { return None; }
                if candidate == bus {
                    if found.is_some() { return None; }
                    found = Some(handle);
                }
            }
            found
        }
        unsafe fn channels(&self, gpu: Gpu) -> Temperatures {
            let info_fn = self.query(0x0bc8163d);
            let status_fn = self.query(0x65fe3aad);
            if info_fn.is_null() || status_fn.is_null() { return Temperatures::default(); }
            let info_fn: Get<ChannelInfo> = std::mem::transmute(info_fn);
            let status_fn: Get<ChannelStatus> = std::mem::transmute(status_fn);
            let mut info = ChannelInfo::default();
            if info_fn(gpu, &mut info) != 0 { return Temperatures::default(); }
            let mut status = ChannelStatus::new(info.mask);
            if status_fn(gpu, &mut status) != 0 { return Temperatures::default(); }
            decode_channels(&info, &status)
        }
        unsafe fn register(&self, gpu: Gpu, offset: u32) -> Option<u32> {
            let f = self.query(0x2eb3c140);
            if f.is_null() { return None; }
            let f: Get<RegisterData> = std::mem::transmute(f);
            let mut data = RegisterData { version: version::<RegisterData>(1), count: 1, ops: [RegisterOp::default(); 256] };
            // READ | 32BIT | GLOBAL; no write operations are exposed.
            data.ops[0].flags = 1 | 4 | 16;
            data.ops[0].offset = offset;
            if f(gpu, &mut data) != 0 || data.ops[0].status != 0 || data.ops[0].value > u32::MAX as u64 { return None; }
            Some(data.ops[0].value as u32)
        }
    }
    pub fn architecture(pci: &str) -> Architecture {
        unsafe fn query(pci: &str) -> Option<u32> {
            let address = std::ffi::CString::new(pci).ok()?;
            let lib = Library(dlopen(c"libnvidia-ml.so.1".as_ptr(), 2));
            if lib.0.is_null() { std::mem::forget(lib); return None; }
            let init = dlsym(lib.0, c"nvmlInit_v2".as_ptr());
            let shutdown = dlsym(lib.0, c"nvmlShutdown".as_ptr());
            let get = dlsym(lib.0, c"nvmlDeviceGetHandleByPciBusId_v2".as_ptr());
            let arch = dlsym(lib.0, c"nvmlDeviceGetArchitecture".as_ptr());
            if [init, shutdown, get, arch].iter().any(|p| p.is_null()) { return None; }
            let init: unsafe extern "C" fn() -> i32 = std::mem::transmute(init);
            let shutdown: unsafe extern "C" fn() -> i32 = std::mem::transmute(shutdown);
            let get: unsafe extern "C" fn(*const c_char, *mut Gpu) -> i32 = std::mem::transmute(get);
            let arch: Get<u32> = std::mem::transmute(arch);
            if init() != 0 { return None; }
            let mut gpu = ptr::null_mut();
            let mut value = 0;
            let ok = get(address.as_ptr(), &mut gpu) == 0 && !gpu.is_null() && arch(gpu, &mut value) == 0;
            shutdown();
            ok.then_some(value)
        }
        // The handle is resolved by full PCI identity, not index or bus alone.
        architecture_from_nvml(unsafe { query(pci) })
    }
    pub fn read(bus: u32, architecture: Architecture, memory_type: MemoryType) -> Temperatures {
        let Ok(_guard) = LOCK.lock() else { return Temperatures::default() };
        unsafe {
            let Some(api) = Api::open() else { return Temperatures::default() };
            let Some(gpu) = api.gpu(bus) else { return Temperatures::default() };
            let mut result = api.channels(gpu);
            // LACT uses the aggregate register rather than the channel on Blackwell.
            if architecture == Architecture::Blackwell {
                result.hotspot = api.register(gpu, 0xad0aa0).and_then(blackwell_hotspot);
            }
            if result.memory.is_none() && matches!(memory_type, MemoryType::Gddr6x | MemoryType::Gddr7) {
                result.memory = vram_max(|offset| api.register(gpu, offset));
            }
            result
        }
    }
}

#[cfg(target_os = "linux")]
fn read(pci: &str, architecture: Architecture, memory_type: MemoryType) -> Temperatures {
    let Some(bus) = unique_pci_bus(std::path::Path::new("/sys/bus/pci/devices"), pci) else {
        return Temperatures::default();
    };
    linux::read(bus, architecture, memory_type)
}

#[cfg(any(target_os = "linux", test))]
fn memory_type_for_registers(detected: Option<crate::nvidia_memory_type::MemoryType>) -> MemoryType {
    use crate::nvidia_memory_type::MemoryType as Detected;
    match detected {
        Some(Detected::Gddr6x) => MemoryType::Gddr6x,
        Some(Detected::Gddr7) => MemoryType::Gddr7,
        None => MemoryType::OtherOrUnknown,
    }
}

#[cfg(target_os = "linux")]
pub const WORKER_FLAG: &str = "--nvidia-thermal-worker";

#[cfg(target_os = "linux")]
#[derive(Default)]
pub struct Probe {
    retiring: Option<std::process::Child>,
}

#[cfg(target_os = "linux")]
impl Probe {
    pub fn reap(&mut self) {
        if self.retiring.as_mut().is_some_and(|child| matches!(child.try_wait(), Ok(Some(_)))) {
            self.retiring = None;
        }
    }

    pub fn read(&mut self, addresses: &[&str]) -> BTreeMap<String, Temperatures> {
        if self.retiring.is_some() { return BTreeMap::new(); }
        self.run(addresses).unwrap_or_default()
    }

    fn run(&mut self, addresses: &[&str]) -> std::io::Result<BTreeMap<String, Temperatures>> {
        use std::{os::{fd::OwnedFd, unix::net::UnixStream}, process::{Command, Stdio},
                  thread, time::{Duration, Instant}};
        // Terminating one short-lived process releases the driver resources, even
        // when the NVIDIA libraries retain eventfds after their own shutdown.
        let (mut response, output) = UnixStream::pair()?;
        response.set_nonblocking(true)?;
        let mut child = Command::new(std::env::current_exe()?)
            .arg(WORKER_FLAG)
            .args(addresses)
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .stdout(Stdio::from(OwnedFd::from(output)))
            .spawn()?;
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            match child.try_wait() {
                Ok(Some(status)) if status.success() => return read_response(&mut response),
                Ok(Some(_)) => return Ok(BTreeMap::new()),
                Ok(None) => {
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    if remaining.is_zero() { break; }
                    thread::sleep(remaining.min(Duration::from_millis(10)));
                }
                Err(_) => break,
            }
        }
        // Keep ownership until try_wait reaps the worker. A stuck driver ioctl
        // might defer SIGKILL; skip new probes, but never wait on it to sample the host.
        let _ = child.kill();
        self.retiring = Some(child);
        Ok(BTreeMap::new())
    }
}

#[cfg(any(target_os = "linux", test))]
fn read_response(response: &mut std::os::unix::net::UnixStream) -> std::io::Result<BTreeMap<String, Temperatures>> {
    use std::io::{ErrorKind, Read};
    const MAX_BYTES: u64 = 8192;
    let mut json = Vec::new();
    // Even after the worker exits, do not wait for EOF on a descriptor the
    // driver might have passed to another process.
    match response.take(MAX_BYTES + 1).read_to_end(&mut json) {
        Ok(_) => (),
        Err(error) if error.kind() == ErrorKind::WouldBlock => (),
        Err(error) => return Err(error),
    }
    if json.len() as u64 > MAX_BYTES { return Ok(BTreeMap::new()); }
    Ok(serde_json::from_slice(&json).unwrap_or_default())
}

#[cfg(target_os = "linux")]
pub fn run_worker(addresses: &[String]) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let invalid = || std::io::Error::new(std::io::ErrorKind::InvalidInput, "Invalid NVIDIA thermal probe addresses.");
    if !(1..=32).contains(&addresses.len()) { return Err(invalid().into()); }
    let identities = addresses.iter().map(|address| pci_address(address).map(|(identity, _)| identity))
        .collect::<Option<Vec<_>>>().ok_or_else(invalid)?;
    let readings: BTreeMap<_, _> = identities.into_iter().map(|identity| {
        let arch = linux::architecture(&identity);
        let memory_type = memory_type_for_registers(crate::nvidia_memory_type::read(&identity));
        let reading = read(&identity, arch, memory_type);
        (identity, reading)
    }).collect();
    serde_json::to_writer(std::io::stdout().lock(), &readings)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn thermal_reply_does_not_wait_for_an_inherited_writer_to_close() {
        use std::{io::Write, os::unix::net::UnixStream};
        let (mut reader, mut writer) = UnixStream::pair().unwrap();
        reader.set_nonblocking(true).unwrap();
        writer.write_all(br#"{"0000:01:00.0":{"hotspot":82.5,"memory":94.0}}"#).unwrap();
        let readings = read_response(&mut reader).unwrap();
        assert_eq!(readings.get("0000:01:00.0"), Some(&Temperatures { hotspot: Some(82.5), memory: Some(94.0) }));
        drop(writer);
    }

    #[test]
    fn nvidia_memory_types_enable_only_matching_register_fallbacks() {
        use crate::nvidia_memory_type::MemoryType as Detected;
        assert_eq!(memory_type_for_registers(Some(Detected::Gddr6x)), MemoryType::Gddr6x);
        assert_eq!(memory_type_for_registers(Some(Detected::Gddr7)), MemoryType::Gddr7);
        assert_eq!(memory_type_for_registers(None), MemoryType::OtherOrUnknown);
    }
    #[test]
    fn nvml_architecture_only_identifies_blackwell_from_official_value() {
        assert_eq!(architecture_from_nvml(Some(10)), Architecture::Blackwell);
        assert_eq!(architecture_from_nvml(Some(9)), Architecture::OtherOrUnknown);
        assert_eq!(architecture_from_nvml(None), Architecture::OtherOrUnknown);
    }
    #[test]
    fn pci_identity_rejects_cross_domain_and_function_ambiguity() {
        use std::{fs, sync::atomic::{AtomicUsize, Ordering}};
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!("vm-nvapi-pci-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
        fs::create_dir_all(&root).unwrap();
        let device = |name: &str, vendor: &str, class: &str| {
            let path = root.join(name);
            fs::create_dir_all(&path).unwrap();
            fs::write(path.join("vendor"), vendor).unwrap();
            fs::write(path.join("class"), class).unwrap();
        };
        device("0000:01:00.0", "0x10de", "0x030000");
        device("0000:01:00.1", "0x10de", "0x040300");
        assert_eq!(unique_pci_bus(&root, "00000000:01:00.0"), Some(1));
        assert_eq!(unique_pci_bus(&root, "0000:01:00.1"), None);
        device("0001:01:00.0", "0x10de", "0x120000");
        assert_eq!(unique_pci_bus(&root, "0000:01:00.0"), None);
        fs::remove_dir_all(root.join("0001:01:00.0")).unwrap();
        device("0000:01:00.2", "0x10de", "0x030200");
        assert_eq!(unique_pci_bus(&root, "0000:01:00.0"), None);
        fs::remove_file(root.join("0000:01:00.2/class")).unwrap();
        assert_eq!(unique_pci_bus(&root, "0000:01:00.0"), None);
        fs::remove_dir_all(root).unwrap();
        for invalid in ["01:00.0", "0000:01:20.0", "0000:01:00.8", "00010000:01:00.0", "0000:01:00.0/extra"] {
            assert_eq!(pci_address(invalid), None);
        }
    }
    #[test]
    fn primary_channels_require_mask_and_decode_fixed_point() {
        let mut info = ChannelInfo::default();
        info.mask = (1u32 << 31) | 4;
        info.primary[1] = 31;
        info.primary[3] = 2;
        let mut status = ChannelStatus::new(info.mask);
        status.temps[31] = 80 * 256 + 128;
        status.temps[2] = 95 * 256;
        assert_eq!(decode_channels(&info, &status), Temperatures { hotspot: Some(80.5), memory: Some(95.0) });
        info.mask = 4;
        assert_eq!(decode_channels(&info, &status).hotspot, None);
    }
    #[test]
    fn invalid_channels_and_temperatures_are_absent() {
        let mut info = ChannelInfo::default();
        info.primary[1] = 32;
        info.primary[3] = 0;
        info.mask = 1;
        let mut status = ChannelStatus::new(0);
        status.temps[0] = 10 * 256;
        assert_eq!(decode_channels(&info, &status), Temperatures::default());
        status.mask = 1;
        for raw in [-1, 0, 255, 255 * 256, i32::MAX] {
            status.temps[0] = raw;
            assert_eq!(decode_channels(&info, &status).memory, None);
        }
    }
    #[test]
    fn layout_and_versions_match_driver_abi() {
        assert_eq!(std::mem::size_of::<Channel>(), 84);
        assert_eq!(std::mem::size_of::<ChannelInfo>(), 2736);
        assert_eq!(std::mem::size_of::<ChannelStatus>(), 168);
        assert_eq!(ChannelInfo::default().version, 0x20ab0);
        assert_eq!(ChannelStatus::new(0).version, 0x200a8);
    }
    #[test]
    fn blackwell_register_rejects_poison_and_preserves_fraction() {
        assert_eq!(blackwell_hotspot(0xbadf5000), None);
        assert_eq!(blackwell_hotspot(u32::MAX), None);
        assert_eq!(blackwell_hotspot(0), None);
        assert_eq!(blackwell_hotspot(0x5080), Some(80.5));
        assert_eq!(blackwell_hotspot(0xff00), None);
    }
    #[test]
    fn gddr_fails_closed_on_poisoned_or_incomplete_reads() {
        let fixture = |bad| move |offset| match offset {
            0x900200 if bad == 0 => Some(0xbadf0000),
            0x900200 => Some(1 << 22),
            0x9024d0 => Some(1 << 24),
            0x9024c0 if bad == 1 => Some(0xbadf0000),
            0x9024c0 if bad == 2 => Some(60 << 16),
            0x9024c0 => Some((60 << 16) | (70 << 24)),
            _ if bad == 3 => None,
            _ => Some(0),
        };
        for bad in 0..4 { assert_eq!(vram_max(fixture(bad)), None, "case {bad}"); }
    }

    #[test]
    fn gddr_reads_every_active_slot_and_rejects_poisoned_partition() {
        let read = |offset| match offset {
            0x900200 => Some(0),
            0x9024d0 => Some((1 << 24) | (1 << 26)),
            0x9024c0 => Some(45 << 16),
            0x9024c8 => Some(70 << 16),
            _ => Some(0),
        };
        assert_eq!(vram_max(read), Some(100.0));
        assert_eq!(vram_max(|offset| if offset == 0x9064d0 { Some(0xbadf0000) } else { read(offset) }), None);
    }

    #[test]
    fn gddr_registers_select_active_pairs_and_maximum_including_back() {
        let read = |offset| match offset {
            0x900200 => Some(1 << 22),
            0x9024d0 => Some((1 << 24) | (1 << 25)),
            0x9024c0 => Some((60 << 16) | (70 << 24)),
            0x9024c4 => Some((50 << 16) | (55 << 24)),
            _ => Some(0),
        };
        assert_eq!(vram_max(read), Some(100.0));
    }
    #[test]
    fn gddr_does_not_invent_values_on_failures_or_poison() {
        assert_eq!(vram_max(|_| None), None);
        assert_eq!(vram_max(|offset| match offset { 0x900200 => Some(0), 0x9024d0 => Some(1 << 24), _ => None }), None);
        assert_eq!(vram_max(|offset| match offset { 0x900200 => Some(0), 0x9024d0 => Some(1 << 24), 0x9024c0 => Some(0xbadf0000), _ => None }), None);
        assert_eq!(vram_max(|offset| match offset { 0x900200 => Some(0), 0x9024d0 => Some(1 << 24), 0x9024c0 => Some(10 << 16), _ => None }), None);
    }
}
