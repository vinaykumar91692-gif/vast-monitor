//! NVIDIA RM memory-type query. `read` returns None on ambiguity or failure.
//!
//! Adapted from LACT's NVIDIA driver implementation:
//! https://github.com/ilya-zlobintsev/LACT/blob/master/lact-daemon/src/server/gpu_controller/nvidia/driver.rs
//! Copyright (c) 2023 Ilya Zlobintsev. MIT License:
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
//! RM's GET_PCI_INFO lacks a PCI function. We require the requested BDF to be
//! the only GPU-class function at its domain/bus/device in sysfs, identify the
//! NVIDIA device minor via NVML's full-BDF lookup, and independently match RM's
//! domain/bus/device. Non-GPU sibling functions (e.g. HDMI audio) are allowed.
//! A device may disappear during discovery; sysfs is checked again afterward.
//! This requires existing device permissions, and never changes security policy.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MemoryType { Gddr6x, Gddr7 }
fn decode(value: u32) -> Option<MemoryType> {
    match value { 0x12 => Some(MemoryType::Gddr6x), 0x15 => Some(MemoryType::Gddr7), _ => None }
}

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
struct Pci { domain: u16, bus: u8, device: u8, function: u8 }
impl Pci {
    fn parse(s: &str) -> Option<Self> {
        let (domain, rest) = s.split_once(':')?;
        let (bus, rest) = rest.split_once(':')?;
        let (device, function) = rest.split_once('.')?;
        if !matches!(domain.len(), 4 | 8) || bus.len() != 2 || device.len() != 2 || function.len() != 1 ||
           ![domain, bus, device, function].iter().all(|s| s.bytes().all(|b| b.is_ascii_hexdigit())) { return None; }
        let domain = u32::from_str_radix(domain, 16).ok()?;
        let bus = u8::from_str_radix(bus, 16).ok()?;
        let device = u8::from_str_radix(device, 16).ok()?;
        let function = u8::from_str_radix(function, 16).ok()?;
        if domain > 0xffff || device > 31 || function > 7 { return None; }
        Some(Self { domain: domain as u16, bus, device, function })
    }
    fn canonical(self) -> String { format!("{:04x}:{:02x}:{:02x}.{:x}", self.domain, self.bus, self.device, self.function) }
    fn same_slot(self, other: Self) -> bool { (self.domain, self.bus, self.device) == (other.domain, other.bus, other.device) }
}

// Inventory contains every PCI function at the slot; an unreadable function
// must not silently disappear from this check. Audio/USB functions are not GPUs.
fn unique_slot(requested: Pci, entries: &[(Pci, u32, u32)]) -> bool {
    let mut found = false;
    for &(slot, vendor, class) in entries {
        if !slot.same_slot(requested) { continue; }
        let gpu = matches!(class >> 16, 0x03 | 0x12);
        if slot == requested {
            if found || vendor != 0x10de || !gpu { return false; }
            found = true;
        } else if gpu { return false; }
    }
    found
}

#[cfg(any(target_os = "linux", test))]
fn inventory(root: &std::path::Path, requested: Pci) -> Option<Vec<(Pci, u32, u32)>> {
    let mut entries = Vec::new();
    for entry in std::fs::read_dir(root).ok()? {
        let entry = entry.ok()?;
        let name = entry.file_name();
        let pci = Pci::parse(name.to_str()?)?;
        if !pci.same_slot(requested) { continue; }
        let read_hex = |name| -> Option<u32> {
            let s = std::fs::read_to_string(entry.path().join(name)).ok()?;
            u32::from_str_radix(s.trim().strip_prefix("0x")?, 16).ok()
        };
        entries.push((pci, read_hex("vendor")?, read_hex("class")?));
    }
    Some(entries)
}

/// Query the installed NVIDIA Linux driver for a GPU identified by full PCI BDF.
/// Returns only positively identified GDDR6X/GDDR7; unsupported and errors are None.
#[cfg(target_os = "linux")]
pub fn read(bdf: &str) -> Option<MemoryType> { linux::read(bdf) }
#[cfg(not(target_os = "linux"))]
pub fn read(_bdf: &str) -> Option<MemoryType> { None }

#[cfg(any(all(target_os = "linux", target_pointer_width = "64", any(target_arch = "x86_64", target_arch = "aarch64")), all(test, target_pointer_width = "64", any(target_arch = "x86_64", target_arch = "aarch64"))))]
mod linux {
    use super::*;
    use std::{ffi::{c_char, c_int, c_ulong, c_void, CString}, fs::{File, OpenOptions}, mem, os::{fd::AsRawFd, unix::fs::{FileTypeExt, MetadataExt}}, path::Path, ptr};
    #[link(name = "dl")]
    unsafe extern "C" {
        fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
        fn dlclose(handle: *mut c_void) -> c_int;
        fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    }
    struct Library(*mut c_void);
    impl Drop for Library { fn drop(&mut self) { unsafe { dlclose(self.0); } } }
    struct Nvml { lib: Library, shutdown: unsafe extern "C" fn() -> i32 }
    impl Drop for Nvml { fn drop(&mut self) { unsafe { (self.shutdown)(); } } }
    impl Nvml {
        unsafe fn open() -> Option<Self> {
            let ptr = dlopen(b"libnvidia-ml.so.1\0".as_ptr().cast(), 2);
            if ptr.is_null() { return None; }
            let lib = Library(ptr);
            let init = dlsym(lib.0, b"nvmlInit_v2\0".as_ptr().cast());
            let shutdown = dlsym(lib.0, b"nvmlShutdown\0".as_ptr().cast());
            if init.is_null() || shutdown.is_null() { return None; }
            let init: unsafe extern "C" fn() -> i32 = mem::transmute(init);
            let shutdown = mem::transmute(shutdown);
            if init() != 0 { return None; }
            Some(Self { lib, shutdown })
        }
        unsafe fn minor(&self, pci: Pci) -> Option<u32> {
            let get = dlsym(self.lib.0, b"nvmlDeviceGetHandleByPciBusId_v2\0".as_ptr().cast());
            let minor = dlsym(self.lib.0, b"nvmlDeviceGetMinorNumber\0".as_ptr().cast());
            if get.is_null() || minor.is_null() { return None; }
            let get: unsafe extern "C" fn(*const c_char, *mut *mut c_void) -> i32 = mem::transmute(get);
            let minor: unsafe extern "C" fn(*mut c_void, *mut u32) -> i32 = mem::transmute(minor);
            let name = CString::new(pci.canonical()).ok()?;
            let mut device = ptr::null_mut();
            if get(name.as_ptr(), &mut device) != 0 || device.is_null() { return None; }
            let mut n = u32::MAX;
            if minor(device, &mut n) != 0 || n >= 255 { return None; }
            Some(n)
        }
    }
    // nvtypes.h uses 8-byte aligned NvP64, even on 32-bit. This module is
    // intentionally limited to the 64-bit Linux ABIs supported by the agent.
    #[repr(C)] #[derive(Default)]
    struct Alloc21 { root: u32, parent: u32, object: u32, class: u32, params: u64, size: u32, status: u32 }
    #[repr(C)] #[derive(Default)]
    struct Alloc64 { root: u32, parent: u32, object: u32, class: u32, params: u64, rights: u64, size: u32, flags: u32, status: u32 }
    #[repr(C)] #[derive(Default)]
    struct Control { client: u32, object: u32, cmd: u32, flags: u32, params: u64, size: u32, status: u32 }
    #[repr(C)] #[derive(Default)]
    struct DeviceAlloc { device_id: u32, share: u32, target_client: u32, target_device: u32, flags: u32, va_size: u64, va_start: u64, va_limit: u64, va_mode: u32 }
    #[repr(C)] #[derive(Default)]
    struct SubdeviceAlloc { subdevice_id: u32 }
    #[repr(C)] #[derive(Default)]
    struct PciInfo { gpu_id: u32, domain: u32, bus: u16, slot: u16 }
    #[repr(C)] #[derive(Default)]
    struct IdInfo { gpu_id: u32, gpu_flags: u32, device_instance: u32, subdevice_instance: u32, sli_status: u32, board_id: u32, gpu_instance: u32, numa_id: i32 }
    #[repr(C)] #[derive(Default)]
    struct FbInfo { index: u32, data: u32 }
    #[repr(C)] #[derive(Default)]
    struct FbParams { count: u32, list: u64 }
    // Linux _IOWR('F', number, sizeof(T)) on x86-64 and aarch64.
    fn request<T>(n: u32) -> c_ulong { ((3u64 << 30) | ((mem::size_of::<T>() as u64) << 16) | (u64::from(b'F') << 8) | u64::from(n)) as c_ulong }
    trait Transport {
        fn call<T>(&mut self, gpu: bool, n: u32, arg: &mut T) -> Option<()>;
        fn ctl_fd(&self) -> i32;
    }
    struct Devices<'a> { ctl: &'a File, dev: &'a File }
    impl Transport for Devices<'_> {
        fn call<T>(&mut self, gpu: bool, n: u32, arg: &mut T) -> Option<()> {
            let fd = if gpu { self.dev } else { self.ctl };
            (unsafe { ioctl(fd.as_raw_fd(), request::<T>(n), arg as *mut T) } == 0).then_some(())
        }
        fn ctl_fd(&self) -> i32 { self.ctl.as_raw_fd() }
    }
    fn control<T>(io: &mut impl Transport, client: u32, object: u32, cmd: u32, value: &mut T) -> Option<()> {
        let mut p = Control { client, object, cmd, params: value as *mut T as u64, size: u32::try_from(mem::size_of::<T>()).ok()?, ..Default::default() };
        io.call(false, 0x2a, &mut p)?;
        (p.status == 0).then_some(())
    }
    fn alloc<T>(io: &mut impl Transport, root: u32, parent: u32, class: u32, value: &mut T) -> Option<u32> {
        let mut p = Alloc64 { root, parent, class, params: value as *mut T as u64, ..Default::default() };
        io.call(false, 0x2b, &mut p)?;
        (p.status == 0 && p.object != 0).then_some(p.object)
    }
    fn open_device(path: &str) -> Option<File> { OpenOptions::new().read(true).write(true).open(path).ok() }
    fn major(dev: u64) -> u64 { ((dev >> 8) & 0xfff) | ((dev >> 32) & 0xfffff000) }
    fn minor(dev: u64) -> u64 { (dev & 0xff) | ((dev >> 12) & 0xffffff00) }
    fn checked_devices(minor_number: u32) -> Option<(File, File)> {
        let ctl = open_device("/dev/nvidiactl")?;
        let dev = open_device(&format!("/dev/nvidia{minor_number}"))?;
        let a = ctl.metadata().ok()?;
        let b = dev.metadata().ok()?;
        if !a.file_type().is_char_device() || !b.file_type().is_char_device() ||
            major(a.rdev()) != major(b.rdev()) || minor(a.rdev()) != 255 || minor(b.rdev()) != u64::from(minor_number) { return None; }
        Some((ctl, dev))
    }
    fn query(io: &mut impl Transport, pci: Pci) -> Option<MemoryType> {
        let mut client = Alloc21::default();
        io.call(false, 0x2b, &mut client)?;
        if client.status != 0 || client.object == 0 { return None; }
        let client = client.object;
        let mut ids = [u32::MAX; 32];
        control(io, client, client, 0x201, &mut ids)?;
        let mut matching_id = None;
        for id in ids.into_iter().filter(|&id| id != u32::MAX) {
            let mut info = PciInfo { gpu_id: id, ..Default::default() };
            // An unreadable entry could be the requested GPU, so do not skip it.
            control(io, client, client, 0x21b, &mut info)?;
            if info.domain == u32::from(pci.domain) && info.bus == u16::from(pci.bus) && info.slot == u16::from(pci.device) {
                if matching_id.replace(id).is_some() { return None; }
            }
        }
        let mut id = IdInfo { gpu_id: matching_id?, ..Default::default() };
        control(io, client, client, 0x205, &mut id)?;
        if id.subdevice_instance != 0 { return None; }
        let mut ctl_fd = io.ctl_fd();
        io.call(true, 201, &mut ctl_fd)?;
        let mut p = DeviceAlloc { device_id: id.device_instance, ..Default::default() };
        let device = alloc(io, client, client, 0x80, &mut p)?;
        let mut p = SubdeviceAlloc::default();
        let subdevice = alloc(io, client, device, 0x2080, &mut p)?;
        let mut info = FbInfo { index: 0x0d, data: 0 };
        let mut p = FbParams { count: 1, list: (&mut info as *mut FbInfo) as u64 };
        control(io, client, subdevice, 0x20801301, &mut p)?;
        decode(info.data)
    }
    pub(super) fn read(bdf: &str) -> Option<MemoryType> {
        let pci = Pci::parse(bdf)?;
        let root = Path::new("/sys/bus/pci/devices");
        if !unique_slot(pci, &inventory(root, pci)?) { return None; }
        let nvml = unsafe { Nvml::open()? };
        let minor = unsafe { nvml.minor(pci)? };
        let (ctl, dev) = checked_devices(minor)?;
        let result = query(&mut Devices { ctl: &ctl, dev: &dev }, pci)?;
        if !unique_slot(pci, &inventory(root, pci)?) || unsafe { nvml.minor(pci)? } != minor { return None; }
        Some(result)
    }
    #[cfg(test)] mod layout_tests {
        use super::*;
        // In-memory driver: never opens a device or calls an ioctl.
        struct Mock { ram: u32, duplicate: bool, fail_cmd: u32, status_cmd: u32, seen: Vec<u32> }
        impl Mock { fn new(ram: u32) -> Self { Self { ram, duplicate: false, fail_cmd: 0, status_cmd: 0, seen: Vec::new() } } }
        impl Transport for Mock {
            fn ctl_fd(&self) -> i32 { 42 }
            fn call<T>(&mut self, gpu: bool, n: u32, arg: &mut T) -> Option<()> {
                unsafe {
                    if n == 0x2b && mem::size_of::<T>() == mem::size_of::<Alloc21>() {
                        assert!(!gpu);
                        let p = &mut *(arg as *mut T as *mut Alloc21); p.object = 10;
                    } else if n == 0x2b && mem::size_of::<T>() == mem::size_of::<Alloc64>() {
                        assert!(!gpu);
                        let p = &mut *(arg as *mut T as *mut Alloc64);
                        assert_eq!((p.root, p.size, p.flags), (10, 0, 0));
                        match p.class {
                            0x80 => { assert_eq!(p.parent, 10); assert_eq!((*(p.params as *const DeviceAlloc)).device_id, 7); p.object = 20; },
                            0x2080 => { assert_eq!(p.parent, 20); assert_eq!((*(p.params as *const SubdeviceAlloc)).subdevice_id, 0); p.object = 30; },
                            _ => panic!("unexpected allocation"),
                        }
                    } else if n == 201 {
                        assert!(gpu); assert_eq!(*(arg as *mut T as *mut i32), 42);
                    } else if n == 0x2a {
                        assert!(!gpu);
                        let p = &mut *(arg as *mut T as *mut Control);
                        self.seen.push(p.cmd);
                        if self.fail_cmd == p.cmd { return None; }
                        if self.status_cmd == p.cmd { p.status = 1; return Some(()); }
                        assert_eq!(p.client, 10);
                        match p.cmd {
                            0x201 => { assert_eq!(p.object, 10); assert_eq!(p.size, 128); let ids = &mut *(p.params as *mut [u32; 32]); ids[0] = 123; if self.duplicate { ids[1] = 124; } },
                            0x21b => { assert_eq!(p.size, 12); let i = &mut *(p.params as *mut PciInfo); assert!(i.gpu_id == 123 || i.gpu_id == 124); i.domain = 0; i.bus = 1; i.slot = 0; },
                            0x205 => { assert_eq!(p.size, 32); let i = &mut *(p.params as *mut IdInfo); assert_eq!(i.gpu_id, 123); i.device_instance = 7; },
                            0x20801301 => { assert_eq!((p.object, p.size), (30, 16)); let f = &mut *(p.params as *mut FbParams); assert_eq!(f.count, 1); let i = &mut *(f.list as *mut FbInfo); assert_eq!(i.index, 13); i.data = self.ram; },
                            _ => panic!("unexpected RM command"),
                        }
                    } else { panic!("unexpected ioctl {n}"); }
                }
                Some(())
            }
        }
        #[test] fn mock_query_reads_the_correct_object_and_rejects_failures() {
            let p = Pci::parse("0000:01:00.0").unwrap();
            let mut mock = Mock::new(0x12);
            assert_eq!(query(&mut mock, p), Some(MemoryType::Gddr6x));
            assert_eq!(mock.seen, [0x201, 0x21b, 0x205, 0x20801301]);
            assert_eq!(query(&mut Mock::new(0x15), p), Some(MemoryType::Gddr7));
            assert_eq!(query(&mut Mock::new(0x11), p), None);
            let mut duplicate = Mock::new(0x12); duplicate.duplicate = true;
            assert_eq!(query(&mut duplicate, p), None);
            let other = Pci::parse("0000:02:00.0").unwrap();
            assert_eq!(query(&mut Mock::new(0x12), other), None);
            for command in [0x201, 0x21b, 0x205, 0x20801301] {
                let mut bad = Mock::new(0x12); bad.fail_cmd = command;
                assert_eq!(query(&mut bad, p), None);
                let mut bad = Mock::new(0x12); bad.status_cmd = command;
                assert_eq!(query(&mut bad, p), None);
            }
        }
        #[test] fn abi_layouts_and_ioctl_numbers() {
            assert_eq!((mem::size_of::<Alloc21>(), mem::size_of::<Alloc64>(), mem::size_of::<Control>()), (32, 48, 32));
            assert_eq!((mem::size_of::<DeviceAlloc>(), mem::size_of::<PciInfo>(), mem::size_of::<IdInfo>(), mem::size_of::<FbParams>()), (56, 12, 32, 16));
            assert_eq!((mem::offset_of!(DeviceAlloc, va_size), mem::offset_of!(DeviceAlloc, va_mode)), (24, 48));
            assert_eq!((mem::offset_of!(Control, params), mem::offset_of!(Control, status), mem::offset_of!(FbParams, list)), (16, 28, 8));
            assert_eq!(request::<Alloc21>(0x2b), 0xc020462b);
            assert_eq!(request::<Alloc64>(0x2b), 0xc030462b);
            assert_eq!(request::<Control>(0x2a), 0xc020462a);
            assert_eq!(request::<i32>(201), 0xc00446c9);
        }
    }
}
#[cfg(all(target_os = "linux", not(all(target_pointer_width = "64", any(target_arch = "x86_64", target_arch = "aarch64")))))]
mod linux { pub(super) fn read(_: &str) -> Option<super::MemoryType> { None } }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn memory_type_decodes_only_supported_values() {
        assert_eq!(decode(0x12), Some(MemoryType::Gddr6x));
        assert_eq!(decode(0x15), Some(MemoryType::Gddr7));
        assert_eq!(decode(0x11), None);
        assert_eq!(decode(0xffffffff), None);
    }
    #[test]
    fn bdf_parsing_is_strict() {
        assert_eq!(Pci::parse("00000000:01:00.0").unwrap().canonical(), "0000:01:00.0");
        for bad in ["01:00.0", "0001:01:20.0", "0000:01:00.8", "00000:01:00.0", "0000:01:00.0/", "00010000:01:00.0"] { assert_eq!(Pci::parse(bad), None, "{bad}"); }
    }
    #[test]
    fn identity_allows_audio_but_rejects_other_gpu_functions() {
        let p = Pci::parse("0000:01:00.0").unwrap();
        let audio = Pci::parse("0000:01:00.1").unwrap();
        assert!(unique_slot(p, &[(p, 0x10de, 0x030000), (audio, 0x10de, 0x040300)]));
        assert!(!unique_slot(p, &[(p, 0x10de, 0x030000), (audio, 0x10de, 0x030200)]));
        assert!(!unique_slot(p, &[(p, 0x1002, 0x030000)]));
        assert!(!unique_slot(p, &[(p, 0x10de, 0x040300)]));
        assert!(!unique_slot(p, &[(audio, 0x10de, 0x030000)]));
        assert!(!unique_slot(p, &[(p, 0x10de, 0x030000), (p, 0x10de, 0x030000)]));
    }
    #[test]
    fn fixture_inventory_fails_closed_on_missing_attributes() {
        let base = std::env::temp_dir().join(format!("vm-nvidia-memory-{}", std::process::id()));
        let gpu = base.join("0000:01:00.0");
        let audio = base.join("0000:01:00.1");
        std::fs::create_dir_all(&gpu).unwrap(); std::fs::create_dir_all(&audio).unwrap();
        std::fs::write(gpu.join("vendor"), "0x10de\n").unwrap();
        std::fs::write(gpu.join("class"), "0x030000\n").unwrap();
        std::fs::write(audio.join("vendor"), "0x10de\n").unwrap();
        let p = Pci::parse("0000:01:00.0").unwrap();
        assert!(inventory(&base, p).is_none());
        std::fs::write(audio.join("class"), "0x040300\n").unwrap();
        assert!(unique_slot(p, &inventory(&base, p).unwrap()));
        std::fs::write(audio.join("class"), "0x030000\n").unwrap();
        assert!(!unique_slot(p, &inventory(&base, p).unwrap()));
        std::fs::remove_dir_all(base).unwrap();
    }
}
