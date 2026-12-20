namespace VastMonitor;

/// <summary>Generic sample data for previews (`VastMonitor.exe --demo`) — no real account or host.</summary>
public static class Demo
{
    public const string HostName = "sample-host";

    static double Epoch(DateTime d) => new DateTimeOffset(d.ToUniversalTime()).ToUnixTimeSeconds();

    public static Snapshot Snapshot(DateTime now)
    {
        var last = (int)(now.ToUniversalTime() - new DateTime(1970, 1, 1)).TotalDays;
        var s = new Snapshot { Account = "100001", Span = 30, First = last - 29, Last = last, Balance = 128.45, UpdatedAt = now, PayoutsChecked = true };
        var end = now.AddDays(18);
        s.Machines.Add(new Machine
        {
            Id = "100001", Name = "sample-host", Model = "RTX 4090", Status = "Rented", Verify = "Verified", Location = "Frankfurt, DE",
            Driver = "580.65.06", Ip = "203.0.113.10", Cpu = "AMD EPYC 7443 24-Core Processor", Motherboard = "Sample X12 Mainboard",
            DiskModel = "Samsung SSD 980 PRO 2TB", Occupancy = "DD",
            N = 2, Ports = 64, Lanes = 16, Cores = 24, Threads = 48, Used = 2, Temp = 68, Reliability = 99.4, Rate = 0.39, Bid = 0.27,
            Disk = 980, Up = 920, Down = 940, Cuda = 12.4, Flops = 330.6, Vram = 24.56, VramBandwidth = 1008, Memory = 131, DiskTotal = 1907.7,
            DiskSpeed = 1280, PciGen = 4, PciBandwidth = 31.5, MinGpus = 1, VolumeSize = 0, AvgHour = 0.78, AvgDay = 18.72,
            ClientEnd = Epoch(end), Expiry = Epoch(end), Online = true, Listed = true, Vms = true, Reports = 0
        });
        var end2 = now.AddDays(9);
        s.Machines.Add(new Machine
        {
            Id = "100002", Name = "sample-rig-2", Model = "RTX 3090", Status = "Partial", Verify = "Verified", Location = "Amsterdam, NL",
            Driver = "580.65.06", Ip = "198.51.100.24", Cpu = "AMD Ryzen 9 5950X 16-Core Processor", Motherboard = "Sample B550 Mainboard",
            DiskModel = "Crucial MX500 2TB", Occupancy = "DDII",
            N = 4, Ports = 101, Lanes = 8, Cores = 16, Threads = 32, Used = 2, Temp = 71, Reliability = 99.1, Rate = 0.13, Bid = 0.09,
            Disk = 640, Up = 480, Down = 500, Cuda = 12.8, Flops = 142.6, Vram = 24.0, VramBandwidth = 936, Memory = 64, DiskTotal = 1907.7,
            DiskSpeed = 540, PciGen = 4, PciBandwidth = 12.8, MinGpus = 1, VolumeSize = 0, AvgHour = 0.21, AvgDay = 5.9,
            ClientEnd = Epoch(end2), Expiry = Epoch(end2), Online = true, Listed = true, Vms = false, Reports = 0
        });
        for (var d = last - 29; d <= last; d++)
        {
            var baseUsd = 13.2 + 2.4 * Math.Sin(d * 1.3) + 1.8 * Math.Sin(d * 0.37);
            var gpu = Math.Round(Math.Max(0, baseUsd), 2);
            s.Days[d] = new[] { gpu, Math.Round(gpu * 0.095, 2), Math.Round(gpu * 0.031, 2), Math.Round(gpu * 0.022, 2) };
        }
        s.Summary = new double[4];
        foreach (var v in s.Days.Values) for (var k = 0; k < 4; k++) s.Summary[k] += v[k];
        s.Hosts[s.Machines[0].Id] = s.Days[last];
        s.NextPayout = new Payout { Id = "", Date = now.AddDays(2), Method = "Wise", Amount = 96.80 };
        s.Payouts.Add(new Payout { Id = "INV-2041", Date = now.AddDays(-12), Paid = now.AddDays(-11), Method = "Wise", Amount = 96.80 });
        s.Payouts.Add(new Payout { Id = "INV-1988", Date = now.AddDays(-26), Paid = now.AddDays(-25), Method = "Wise", Amount = 101.15 });
        s.Payouts.Add(new Payout { Id = "INV-1934", Date = now.AddDays(-40), Paid = now.AddDays(-39), Method = "Wise", Amount = 88.40 });
        return s;
    }

    public static Reading Reading(DateTime time, double phase)
    {
        var cpu = 26.0 + 5.0 * Math.Sin(phase);
        var g0 = Math.Min(100, 92.0 + 6.0 * Math.Sin(phase * 1.3));
        var g1 = Math.Min(100, 84.0 + 9.0 * Math.Sin(phase * 0.9 + 1.0));
        var t0 = 66.0 + 3.0 * Math.Sin(phase);
        var t1 = 62.0 + 2.0 * Math.Sin(phase * 0.7);
        var r = new Reading
        {
            Name = HostName, Time = time, Cpu = cpu, RamPct = 38.4, RamUsed = 24.6, RamTotal = 64.0,
            DiskPct = 41, DiskUsed = 205, DiskTotal = 500, NetTx = 0.18, NetRx = 2.4, Load1 = 0.62, Load5 = 0.55, Load15 = 0.48
        };
        r.Gpus.Add(new GpuReading { Id = "0", Name = "RTX 4090", U = g0, Temp = t0, P = 310, Mu = 14336, Mt = 24576 });
        r.Gpus.Add(new GpuReading { Id = "1", Name = "RTX 4090", U = g1, Temp = t1, P = 295, Mu = 10240, Mt = 24576 });
        r.GpuTemp = Math.Max(t0, t1);
        r.GpuPeak = Math.Max(g0, g1);
        r.Power = 605;
        r.Containers.Add(new ContainerInfo { Name = "jupyter", Cpu = 12.4, Memory = 1_638_400 * 1024 });
        r.Containers.Add(new ContainerInfo { Name = "nginx", Cpu = 0.6, Memory = 65_536 * 1024 });
        return r;
    }

    public static PowerInfo Power() => new()
    {
        Control = true,
        Gpus =
        {
            new PowerGpu { Index = 0, Name = "RTX 4090", Limit = 310, DefaultLimit = 450, Min = 150, Max = 450, Draw = 310 },
            new PowerGpu { Index = 1, Name = "RTX 4090", Limit = 285, DefaultLimit = 450, Min = 150, Max = 450, Draw = 295 },
        }
    };

    public static (string? Role, string Title) FanAuto(string id) => id switch
    {
        "hwmon6/pwm1" => ("cpu", "CPU fan"),
        "hwmon6/pwm2" => ("chassis1", "Chassis fan 1"),
        "hwmon6/pwm3" => ("chassis2", "Chassis fan 2"),
        "hwmon3/fan1" => ("chipset", "Chipset fan"),
        _ => (null, "Fan"),
    };

    public static FansInfo Fans() => new()
    {
        Control = true,
        ExclusiveFanRoles = true,
        Fans =
        {
            new FanInfo { Id = "gpu0/fan0", Kind = "gpu", Title = "GPU 0 · Fan 1", Detail = "RTX 4090", Percent = 58, Min = 30, Max = 100, Rpm = 1450, Mode = "auto" },
            new FanInfo { Id = "gpu0/fan1", Kind = "gpu", Title = "GPU 0 · Fan 2", Detail = "RTX 4090", Percent = 58, Min = 30, Max = 100, Rpm = 1430, Mode = "auto" },
            new FanInfo { Id = "gpu1/fan0", Kind = "gpu", Title = "GPU 1 · Fan 1", Detail = "RTX 4090", Percent = 54, Min = 30, Max = 100, Rpm = 1180, Mode = "auto" },
            new FanInfo { Id = "hwmon6/pwm1", Kind = "pwm", Title = "CPU fan", Detail = "Nuvoton NCT6798 · PWM 1", Percent = 55, Min = 0, Max = 100, Rpm = 1120, Mode = "auto", Role = "cpu", RoleAuto = "cpu" },
            new FanInfo { Id = "hwmon6/pwm2", Kind = "pwm", Title = "Chassis fan 1", Detail = "Nuvoton NCT6798 · PWM 2", Percent = 50, Min = 0, Max = 100, Rpm = 980, Mode = "auto", Role = "chassis1", RoleAuto = "chassis1" },
            new FanInfo { Id = "hwmon6/pwm3", Kind = "pwm", Title = "Chassis fan 2", Detail = "Nuvoton NCT6798 · PWM 3", Percent = 55, Min = 0, Max = 100, Rpm = 1040, Mode = "auto", Role = "chassis2", RoleAuto = "chassis2" },
            new FanInfo { Id = "hwmon3/fan1", Kind = "rpm", Title = "Chipset fan", Detail = "ASUS EC · Fan 1", Percent = null, Rpm = 2210, Mode = "read", Role = "chipset", RoleAuto = "chipset" },
        }
    };

    public static List<Reading> History(DateTime now, int count = 30)
        => Enumerable.Range(0, count).Select(i => Reading(now.AddSeconds((i - count + 1) * 60), i * 0.35)).ToList();
}
