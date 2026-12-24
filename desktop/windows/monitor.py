"""Local Vast.ai host monitor. Python 3.10+, standard library only."""
import host_data
import direct_agent
from credentials import CredentialError
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import host_actions
import datetime as dt
import hashlib
import http.client
import http.server
import json
import math
import random
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import tarfile
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BASE = "https://console.vast.ai/api/v0/"
VERSION = "0.2.35"
PENDING = {}
RATE = {}
RATE_LOCK = threading.Lock()
DAY = 86400
SESSIONS = {}
HUB_SESSIONS = {}
FLEET_CACHE = {}
FLEET_LAST = {}
LOCK = threading.Lock()


class Issue(Exception):
    pass


@dataclass(frozen=True)
class HostConnection:
    source: str
    target: tuple
    name: str
    token: str
    fingerprint: str = ""

    def readings(self):
        return direct_agent.history(self.target, self.fingerprint, self.token)

    def samples(self):
        yield from direct_agent.live_samples(self.target, self.fingerprint, self.token)

    def control(self, action, body):
        if action == "power":
            if "index" in body:
                payload = {"index": body.get("index")}
                if body.get("default") is True:
                    payload["default"] = True
                else:
                    payload["watts"] = body.get("watts")
                return direct_agent.set_power(self.target, self.fingerprint, self.token, payload)
            return direct_agent.power(self.target, self.fingerprint, self.token)
        if action == "fans":
            if "id" in body or "gpu" in body:
                payload = {"mode": body.get("mode")}
                if "gpu" in body:
                    payload["gpu"] = body.get("gpu")
                else:
                    payload["id"] = body.get("id")
                if "percent" in body:
                    payload["percent"] = body.get("percent")
                return direct_agent.set_fan(self.target, self.fingerprint, self.token, payload)
            return direct_agent.fans(self.target, self.fingerprint, self.token)
        raise host_data.HubError("Unknown control action.")

    @classmethod
    def connect(cls, body):
        if body.get("source", "agent") != "agent":
            raise host_data.HubError("Only Direct agent connections are supported.")
        target = host_data.endpoint(body)
        fingerprint = body.get("fingerprint", "")
        token = direct_agent.token_for_host(target, body.get("password", ""), fingerprint)
        record = dict(source="agent", ip=target[0], port=target[1], name="", fingerprint=fingerprint, token=token)
        return cls("agent", target, "", token, fingerprint), record

    @classmethod
    def restore(cls, record):
        if record.get("source") != "agent":
            raise host_data.HubError("Only Direct agent connections are supported.")
        target = host_data.endpoint(record)
        return cls("agent", target, "", record["token"], record["fingerprint"])


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def read_api(key, path, **params):
    # Vast.ai v0 redirects slashless paths. Request the canonical URL directly
    # so the bearer token is never forwarded through a redirect.
    url = ("https://console.vast.ai/api/v1/invoices/" if path=="invoices"
           else BASE + path.rstrip("/") + "/")
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + key,
                                               "Accept": "application/json"})
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=12) as res:
            data = json.loads(res.read(12_000_000))
        if not isinstance(data, dict) or data.get("success") is False:
            raise Issue("Vast.ai did not return the requested data. Check key permissions.")
        return data
    except urllib.error.HTTPError as e:
        if 300 <= e.code < 400:
            raise Issue(f"Unexpected Vast.ai redirect (HTTP {e.code}) for {path}. "
                        "The dashboard did not follow it. Check the API address or network.") from None
        raise Issue({401: "Vast.ai rejected the key. Check or replace it.",
                     403: "Access denied. Check the key’s read permissions.",
                     429: "Rate limit reached. Wait a minute before refreshing."
                     }.get(e.code, f"Vast.ai returned HTTP {e.code}. Try again later.")) from None
    except (OSError, ValueError, http.client.HTTPException):
        raise Issue("Could not read Vast.ai. Check your internet connection and retry.") from None


def number(value):
    try:
        x = float(value)
        return x if math.isfinite(x) else None
    except (ValueError, TypeError, OverflowError):
        return None


def first(row, *keys):
    return next((row[k] for k in keys if row.get(k) is not None), None)


def flag(value):
    v = str(value).lower()
    if v in ("true", "1", "online", "connected", "active"):
        return True
    if v in ("false", "0", "offline", "disconnected", "inactive"):
        return False
    return None


def machine_date(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        stamp = float(value)
        if stamp > 0:
            return int(stamp / 1000 if stamp > 100_000_000_000 else stamp)
    if isinstance(value, str) and value:
        try:
            return int(dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp())
        except ValueError:
            return None
    return None


def machine(row):
    gid = str(first(row, "id", "machine_id") or "?")
    n = number(row.get("num_gpus"))
    n = int(n) if n is not None and 0 <= n <= 1024 else None
    used = number(first(row, "num_gpus_rented", "rented_gpus", "gpu_rented_count"))
    occ = str(row.get("gpu_occupancy") or "").strip()
    slots = re.sub(r"[\s,|]", "", occ.upper())
    if n and used is None:
        if len(slots) == n and re.fullmatch(r"[DIR_.-]+", slots):
            used = sum(s in "DIR" for s in slots)
        elif re.fullmatch(r"\d+/" + str(n), slots):
            used = int(slots.split("/")[0])
        elif number(row.get("num_gpus_available")) is not None:
            used = n - number(row["num_gpus_available"])
    if used is not None and (n is None or not float(used).is_integer() or not 0 <= used <= n):
        used = None
    used = int(used) if used is not None else None
    rel = number(first(row, "reliability2", "reliability"))
    if rel is not None and 0 <= rel <= 1:
        rel *= 100
    online = flag(first(row, "online", "is_online", "connected", "status"))
    if online is None and flag(row.get("offline")) is not None:
        online = not flag(row.get("offline"))
    temps = first(row, "gpu_max_cur_temp", "gpu_temp", "gpu_temps", "gpu_temperature", "gpu_temp_max")
    if not isinstance(temps, list):
        temps = str(temps).replace(",", " ").split()
    temp = max((t for x in temps if (t := number(x)) is not None and 0 < t < 160), default=None)
    location = str(row.get("geolocation") or "")
    price = number(row.get("listed_gpu_cost"))
    bid = number(row.get("min_bid_price"))
    listed = flag(first(row, "is_listed", "listed"))
    if listed is None and price is not None:
        listed = price > 0
    if online is False:
        status = "Offline"
    elif used is None:
        status = "Online" if online else "Unknown"
    elif used == 0:
        status = "Idle"
    elif used == n:
        status = "Rented"
    else:
        status = "Partial"

    def integer(value):
        v = number(value)
        return int(v) if v is not None and v.is_integer() else None

    def per_thousand(value):
        v = number(value)
        return v / 1000 if v is not None else None

    def per_tb(value):
        v = number(value)
        return v * 1024 if v is not None else None

    return dict(
        id=gid, name=str(first(row, "hostname", "name", "label") or "Machine " + gid),
        model=str(row.get("gpu_name") or "Unknown GPU"), n=n, used=used, occ=occ,
        online=online, temp=temp, reliability=rel, location=location,
        rate=price, bid=bid, reports=number(row.get("num_reports")),
        verify=str(row.get("verification") or ""), disk=number(row.get("disk_space")),
        driver=str(row.get("driver_version") or ""), up=number(row.get("inet_up")),
        down=number(row.get("inet_down")), status=status, listed=listed,
        hw=dict(
            cpu=str(row.get("cpu_name") or ""),
            cores=integer(first(row, "cpu_cores_effective", "cpu_cores_physical")),
            threads=integer(row.get("cpu_cores")),
            cuda=number(row.get("cuda_max_good")), flops=number(row.get("total_flops")),
            vram=per_thousand(row.get("gpu_ram")), vramBandwidth=number(row.get("gpu_mem_bw")),
            memory=per_thousand(row.get("cpu_ram")), diskModel=str(row.get("disk_name") or ""),
            diskTotal=number(first(row, "disk_total", "disk_total_space", "disk_space_total")),
            diskSpeed=number(row.get("disk_bw")), pciGen=number(row.get("pci_gen")),
            lanes=integer(row.get("gpu_lanes")), pciBandwidth=number(row.get("pcie_bw")),
            vms=flag(first(row, "vms_enabled", "vm_enabled")), ip=str(row.get("public_ipaddr") or ""),
            ports=integer(row.get("direct_port_count")), motherboard=str(row.get("mobo_name") or ""),
        ),
        listing=dict(
            listed=listed, minGpus=number(first(row, "listed_min_gpu_count", "min_chunk")),
            volumeSize=number(first(row, "listed_vol_size", "listed_volume_size", "vol_size", "avail_vol_size")),
            volumePrice=number(first(row, "listed_vol_price", "listed_volume_cost", "vol_price")),
            expiry=machine_date(first(row, "listed_end_date", "ask_end_date", "end_date")),
            duration=number(first(row, "listed_duration", "ask_duration")),
            uploadPerTB=per_tb(row.get("listed_inet_up_cost")),
            downloadPerTB=per_tb(row.get("listed_inet_down_cost")),
            storage=number(first(row, "listed_storage_cost", "listed_disk_cost", "storage_cost")),
            discount=number(row.get("credit_discount_max")),
        ),
        clientEnd=machine_date(first(row, "client_end_date", "contract_end_date", "max_client_end_date")),
        avgHour=number(first(row, "avg_earn_hour", "avg_earnings_hour", "earn_hour")),
        avgDay=number(first(row, "avg_earn_day", "avg_earnings_day", "earn_day")),
    )

def epoch_day(value):
    day = number(value)
    if day is None:
        try:
            return (dt.date.fromisoformat(str(value)[:10]) - dt.date(1970, 1, 1)).days
        except ValueError:
            return None
    if day > 1e11:
        day /= 1000
    return int(day / DAY if day > 1e8 else day)


def components(row):
    values = [number(row.get(k)) for k in ("gpu_earn", "sto_earn", "bwu_earn", "bwd_earn")]
    if all(v is None for v in values):
        return None
    g, s, u, d = (v or 0 for v in values)
    return [g, s, u + d]


def earnings(raw, start, end):
    result = {"days": {}, "machines": {}, "split": {}}
    for field, target in [("per_day", "days"), ("per_machine", "machines")]:
        rows = raw.get(field)
        if not isinstance(rows, list):
            result[target] = None
            continue
        for r in rows:
            key = epoch_day(r.get("day")) if field == "per_day" else r.get("machine_id")
            values = components(r)
            if key is None or values is None:
                raise Issue("Unexpected earnings format. Check the Vast.ai host console.")
            if field == "per_day" and not start <= key <= end:
                continue
            old = result[target].get(str(key), [0, 0, 0])
            result[target][str(key)] = [a + b for a, b in zip(old, values)]
            if field == "per_day":
                upload = number(r.get("bwu_earn")) or 0
                download = number(r.get("bwd_earn")) or 0
                split = result["split"].get(str(key), [0, 0])
                result["split"][str(key)] = [split[0] + upload, split[1] + download]
    summary = raw.get("summary") or {}
    result["summary"] = components(dict(gpu_earn=summary.get("total_gpu"),
        sto_earn=summary.get("total_stor"), bwu_earn=summary.get("total_bwu"),
        bwd_earn=summary.get("total_bwd")))
    if all(x is None for x in result.values()):
        raise Issue("No readable earnings data returned.")
    return result


def sample(start, end):
    fleet, daily, totals = [], [], []
    specs = [
        dict(id=100001, name="sample-host", model="RTX 4090", count=2, rented=2, rate=.39, reliability=.9940,
             temp=68.0, loc="Frankfurt, DE", cpu="AMD EPYC 7443 24-Core Processor", cores=24, threads=48,
             cuda=12.4, flops=330.60, vram=24.0, vram_bw=1008.0, memory=128.0,
             disk_model="Samsung SSD 980 PRO 2TB", disk_total=1907.7, disk_speed=1280, pci_gen=4, lanes=16,
             pci_bw=31.5, vms=True, ports=64, ip="203.0.113.10", mobo="Sample X12 Mainboard", disk=980.0,
             up=920, down=940, expiry=end + 44, avg_hour=.78, avg_day=18.72, min_gpus=1, vol_size=0,
             driver="580.65.06"),
        dict(id=100002, name="sample-rig-2", model="RTX 3090", count=4, rented=2, rate=.13, reliability=.9910,
             temp=71.0, loc="Amsterdam, NL", cpu="AMD Ryzen 9 5950X 16-Core Processor", cores=16, threads=32,
             cuda=12.8, flops=142.60, vram=24.0, vram_bw=936.0, memory=64.0,
             disk_model="Crucial MX500 2TB", disk_total=1907.7, disk_speed=540, pci_gen=4, lanes=8,
             pci_bw=12.8, vms=False, ports=101, ip="198.51.100.24", mobo="Sample B550 Mainboard", disk=640.0,
             up=480, down=500, expiry=end + 18, avg_hour=.21, avg_day=5.9, min_gpus=1, vol_size=0,
             driver="580.65.06"),
    ]
    for i, spec in enumerate(specs):
        stamp = spec["expiry"] * DAY
        row = dict(id=spec["id"], hostname=spec["name"], gpu_name=spec["model"],
                   num_gpus=spec["count"], gpu_occupancy="D" * spec["rented"] + "I" * (spec["count"] - spec["rented"]),
                   online=True, gpu_max_cur_temp=spec["temp"], reliability2=spec["reliability"],
                   listed_gpu_cost=spec["rate"], min_bid_price=round(spec["rate"] * .68, 2),
                   num_reports=0, verification="verified", driver_version=spec["driver"],
                   disk_space=spec["disk"], geolocation=spec["loc"], inet_up=spec["up"], inet_down=spec["down"],
                   cpu_name=spec["cpu"], cpu_cores_effective=spec["cores"], cpu_cores=spec["threads"],
                   cuda_max_good=spec["cuda"], total_flops=spec["flops"], gpu_ram=spec["vram"] * 1000,
                   gpu_mem_bw=spec["vram_bw"], cpu_ram=spec["memory"] * 1000, disk_name=spec["disk_model"],
                   disk_total=spec["disk_total"], disk_bw=spec["disk_speed"], pci_gen=spec["pci_gen"],
                   gpu_lanes=spec["lanes"], pcie_bw=spec["pci_bw"], vms_enabled=spec["vms"],
                   direct_port_count=spec["ports"], public_ipaddr=spec["ip"], mobo_name=spec["mobo"],
                   is_listed=True, listed_min_gpu_count=spec["min_gpus"], listed_vol_size=spec["vol_size"],
                   listed_end_date=stamp, client_end_date=stamp, avg_earn_hour=spec["avg_hour"],
                   avg_earn_day=spec["avg_day"])
        fleet.append(machine(row))
        parts = [0, 0, 0]
        for day in range(start, end + 1):
            rng = random.Random(day * 100 + i)
            load = .67 + .15 * math.sin(day * 1.3) + .28 * (rng.random() - .5) + .1 * math.sin(day * .35)
            g = round(max(0, load) * spec["count"] * spec["rate"] * 24, 2)
            if i == 1 and day == end:
                g = round(g * .45, 2)
            vals = [g, round(g * .095, 2), round(g * .053, 2)]
            daily.append(dict(day=day, gpu_earn=g, sto_earn=vals[1], bwu_earn=vals[2]))
            parts = [a + b for a, b in zip(parts, vals)]
        totals.append(dict(machine_id=spec["id"], gpu_earn=parts[0], sto_earn=parts[1], bwu_earn=parts[2]))
    report = earnings(dict(per_day=daily, per_machine=totals), start, end)
    return dict(fleet=fleet, balance=824.63, report=report, summary=report["summary"],
                nextPayout=dict(date=(end - 3) * DAY, amount=120.40, method="Wise"), payoutChecked=True,
                payouts=[dict(id="4182537", date=(end - 3) * DAY, paid=None, method="Wise", amount=120.40),
                         dict(id="4117555", date=(end - 10) * DAY, paid=int((end - 3) * DAY), method="Wise", amount=94.26),
                         dict(id="4052214", date=(end - 17) * DAY, paid=int((end - 10) * DAY), method="PayPal", amount=120.00)])


def payout_history(key, span, now):
    start = max(0, int(now) - span * DAY)
    params = dict(select_filters=json.dumps({"when": {"gte": start, "lte": int(now)}}, separators=(",", ":")),
                  latest_first="true", limit=100)
    tokens, records, best = set(), [], None
    for _ in range(30):
        page = read_api(key, "invoices", **params)
        rows = page.get("results")
        if not isinstance(rows, list):
            raise Issue("Check billing_read access.")
        for row in rows:
            if str(row.get("type", "")).lower() != "payout":
                continue
            created, amount = number(row.get("start")), number(row.get("amount"))
            if created is None or created <= 0 or amount is None:
                continue
            meta = row.get("metadata") or {}
            source = str(meta.get("service") or row.get("source") or "").split("_")[0].lower()
            method = "PayPal" if source == "paypal" else (source.capitalize() if source else "Vast.ai")
            paid = number(row.get("end"))
            records.append(dict(id=str(meta.get("invoice_id") or row.get("id") or ""), date=int(created),
                                paid=int(paid) if paid and paid > 0 else None, method=method, amount=amount))
            if row.get("end") in (None, ""):
                candidate = dict(date=int(created), amount=amount, method=method)
                if best is None or candidate["date"] < best["date"]:
                    best = candidate
        cursor = page.get("next_token")
        if not cursor:
            break
        if not isinstance(cursor, str) or cursor in tokens:
            break
        tokens.add(cursor)
        params["after_token"] = cursor
    else:
        raise Issue("Vast.ai returned an incomplete invoice list.")
    records.sort(key=lambda r: r["date"], reverse=True)
    return dict(next=best, records=records)


def snapshot(key, span):
    end = int(time.time() // DAY)
    start = end - span + 1
    out = dict(demo=not key, start=start, end=end, span=span, errors=[], timestamp=int(time.time()))
    if not key:
        return out | sample(start, end)
    user = read_api(key, "users/current")
    uid = str(user.get("id", ""))
    if not uid.isdigit():
        raise Issue("Account ID unavailable. Allow read access to the account.")
    out.update(uid=uid, balance=number(user.get("balance")), fleet=None, report=None,
               summary=None, nextPayout=None, payouts=[], payoutChecked=False)
    try:
        rows = read_api(key, "machines", owner="me", user_id=uid).get("machines")
        if not isinstance(rows, list):
            raise Issue("Unexpected machine list format.")
        out["fleet"] = [machine(row) for row in rows]
    except Issue as e:
        out["errors"].append("Machines — " + str(e))
    try:
        raw = read_api(key, f"users/{uid}/machine-earnings", owner="me", sday=start, eday=end)
        out["report"] = earnings(raw, start, end)
        out["summary"] = out["report"].get("summary")
    except Issue as e:
        out["errors"].append("Earnings — " + str(e))
    if out["fleet"] is None and out["report"] is None:
        raise Issue(" ".join(out["errors"]))
    try:
        history = payout_history(key, span, int(time.time()))
        out["payouts"] = history["records"]
        out["nextPayout"] = history["next"]
        out["payoutChecked"] = True
    except Issue as e:
        out["errors"].append("Payouts — " + str(e))
    return out


def get_payouts(key,span):
    now=int(time.time())
    start=(now//DAY-span+1)*DAY
    params=dict(select_filters=json.dumps({"when":{"gte":start,"lte":now}},separators=(",",":")),
                latest_first="true",limit=100)
    records=[]
    seen=set()
    for _ in range(8):
        invoices=read_api(key,"invoices",**params)
        items=invoices.get("results")
        if not isinstance(items,list):
            raise Issue("Unexpected invoice response. Check the Vast.ai earnings page.")
        for row in items:
            if str(row.get("type")).lower()!="payout":
                continue
            amount=number(row.get("amount"))
            created=number(row.get("start"))
            paid=number(row.get("end"))
            if amount is None or created is None or not start<=created<=now:
                raise Issue("Unexpected payout amount or date. Check Vast.ai earnings.")
            if row.get("end") is not None and (not paid or paid<0):
                raise Issue("Unrecognized payment date. Check Vast.ai earnings.")
            meta=row.get("metadata") or {}
            service=str(meta.get("service") or row.get("source") or "").lower()
            method={"paypal_manual":"PayPal","wise_manual":"Wise","wise":"Wise","paypal":"PayPal",
                    "stripe":"Stripe","stripe_payments":"Stripe"}.get(service,"Vast.ai")
            invoice=str(meta.get("invoice_id") or "")
            if invoice and invoice in seen:
                continue
            if invoice:
                seen.add(invoice)
            records.append(dict(created=int(created),paid=int(paid) if paid else None,
                                method=method,amount=amount,invoice=invoice if invoice.isdigit() else ""))
        cursor=invoices.get("next_token")
        if not cursor:
            break
        if not isinstance(cursor,str) or params.get("after_token")==cursor:
            raise Issue("Incomplete payout report. Try a shorter date range.")
        params["after_token"]=cursor
    else:
        raise Issue("Too many invoices. Try a shorter date range.")
    return dict(records=sorted(records,key=lambda r:r["created"],reverse=True))


def contracts(key, mid):
    raw = read_api(key, f"machines/{mid}/contracts")
    items = raw.get("contracts")
    if not isinstance(items, list):
        raise Issue("Contract list unavailable.")
    rows = []
    for c in items:
        if not isinstance(c, dict):
            continue
        rental = str(c.get("rental_type") or "")
        kind = "On-demand" if rental == "ondemand" else rental.replace("_", " ").capitalize()
        rows.append(dict(id=str(c.get("contract_id") or ""), type=kind,
                         state=str(c.get("state") or "").replace("_", " ").capitalize(),
                         gpus=number(c.get("num_gpus")), end=machine_date(c.get("end_date")),
                         price=number(c.get("gpu_price_dph")), disk=number(c.get("disk_size_gb")),
                         day=number(c.get("earn_day"))))
    partial = bool(flag(raw.get("truncated")) or flag(raw.get("billing_degraded")) or
                   flag(raw.get("aggregation_degraded")) or (number(raw.get("omitted_count")) or 0) > 0)
    return dict(contracts=rows, partial=partial)


def exchange_rate():
    # Public request with no account headers or identifiers.
    with RATE_LOCK:
        if time.monotonic() >= RATE.get("retry",0):
            RATE["retry"]=time.monotonic()+300
            try:
                opener=urllib.request.build_opener(NoRedirect)
                with opener.open("https://api.frankfurter.dev/v2/rate/usd/inr",timeout=5) as response:
                    data=json.loads(response.read(8192))
                value=number(data["rate"])
                day=dt.date.fromisoformat(data["date"])
                if data["base"]=="USD" and data["quote"]=="INR" and value and value>0:
                    RATE.update(rate=value, date=day.isoformat(), retry=time.monotonic()+21600)
            except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
                pass
        return {k:RATE[k] for k in ("rate","date") if k in RATE}


UPDATE = {}
UPDATE_ARCHIVE = "Vast-Monitor-Linux-x64.tar.gz"
UPDATE_MANIFEST = "Vast-Monitor-release-manifest.json"
UPDATE_SIGNATURE = "Vast-Monitor-release-manifest.sig"
UPDATE_PUBLIC_KEY = b"""-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENzn4/jFuNcdkh9xke3F9dUw8sUwu
3KG5aGTEIJbRuRD3ahBPfb02wQZvmwZ0xKIXbVdoTrl0Jj0m4Ew8wU+Pow==
-----END PUBLIC KEY-----
"""


def latest_release():
    """Latest published GitHub release, cached for 30 minutes (public request, no credentials)."""
    with RATE_LOCK:
        now = time.monotonic()
        if now >= UPDATE.get("retry", 0):
            try:
                request = urllib.request.Request(
                    "https://api.github.com/repos/vinaykumar91692-gif/vast-monitor/releases/latest",
                    headers={"Accept": "application/vnd.github+json", "User-Agent": "VastMonitor/" + VERSION})
                with urllib.request.urlopen(request, timeout=8) as response:
                    data = json.loads(response.read(65536))
                tag = str(data.get("tag_name") or "").strip()
                if tag.startswith(("v", "V")):
                    tag = tag[1:]
                assets = {a.get("name"): a.get("browser_download_url") for a in data.get("assets") or [] if isinstance(a, dict)}
                UPDATE.update(latest=tag, page=data.get("html_url"), asset=assets.get(UPDATE_ARCHIVE),
                              manifest=assets.get(UPDATE_MANIFEST), signature=assets.get(UPDATE_SIGNATURE),
                              error=None, retry=now + 1800)
            except (OSError, ValueError, TypeError, AttributeError, http.client.HTTPException):
                UPDATE.update(retry=now + 120, error="Could not reach GitHub.")
        out = {"current": VERSION, "installable": linux_packaged() and bool(shutil.which("openssl")) and all(UPDATE.get(k) for k in ("asset", "manifest", "signature"))}
        for key in ("latest", "page", "asset", "error"):
            if UPDATE.get(key):
                out[key] = UPDATE[key]
        return out


def linux_packaged():
    """True only for an installed Linux tarball build (prefix/app beside the vast-monitor launcher)."""
    return sys.platform.startswith("linux") and ROOT.name == "app" and (ROOT.parent / "vast-monitor").is_file()


def version_newer(latest, current):
    a = [int(x) if x.isdigit() else 0 for x in str(latest or "").split(".")]
    b = [int(x) if x.isdigit() else 0 for x in str(current or "").split(".")]
    for i in range(max(len(a), len(b))):
        x, y = (a + [0] * len(b))[i], (b + [0] * len(a))[i]
        if x != y:
            return x > y
    return False


def verify_update_manifest(work, manifest, signature, version):
    """Authenticate raw release metadata before reading any of its fields."""
    key_path, manifest_path, signature_path = (work / n for n in ("public.pem", "manifest.json", "manifest.sig"))
    key_path.write_bytes(UPDATE_PUBLIC_KEY)
    manifest_path.write_bytes(manifest)
    signature_path.write_bytes(signature)
    subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(key_path), "-signature", str(signature_path), str(manifest_path)],
                   check=True, timeout=15, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("duplicate manifest key")
            result[key] = value
        return result

    data = json.loads(manifest, object_pairs_hook=unique)
    if not isinstance(data, dict) or data.get("version") != version:
        raise ValueError("release version mismatch")
    assets = data.get("assets")
    entry = assets.get(UPDATE_ARCHIVE) if isinstance(assets, dict) else None
    if not isinstance(entry, dict) or type(entry.get("size")) is not int or entry["size"] < 0 or not isinstance(entry.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", entry["sha256"]):
        raise ValueError("invalid package metadata")
    return entry


def extract_update_archive(archive, stage):
    """Extract only regular files and directories below the fresh staging root."""
    with tarfile.open(archive, "r:gz") as package:
        members = package.getmembers()
        names = set()
        for member in members:
            path = member.name
            if path.startswith("/") or "\\" in path or any(part == ".." for part in path.split("/")):
                raise ValueError("unsafe archive path")
            parts = [part for part in path.split("/") if part not in ("", ".")]
            normalized = "/".join(parts)
            if not normalized:
                if not member.isdir():
                    raise ValueError("invalid archive root")
                continue
            if normalized in names or not (member.isdir() or member.isfile()):
                raise ValueError("unsafe archive entry")
            names.add(normalized)
        for member in members:
            parts = [part for part in member.name.split("/") if part not in ("", ".")]
            if not parts:
                continue
            destination = stage.joinpath(*parts)
            if member.isdir():
                destination.mkdir(parents=True, exist_ok=True)
            else:
                destination.parent.mkdir(parents=True, exist_ok=True)
                with package.extractfile(member) as source, destination.open("xb") as output:
                    shutil.copyfileobj(source, output)
                destination.chmod(member.mode & 0o777)


def install_update():
    """Authenticate and install the latest Linux package, then relaunch."""
    if not linux_packaged():
        return {"error": "In-app install is available in the installed Linux build. Use Download instead."}
    rel = latest_release()
    tag = rel.get("latest") or ""
    if not tag or not version_newer(tag, VERSION):
        return {"error": "Vast Monitor is already up to date."}
    with RATE_LOCK:
        if UPDATE.get("latest") != tag:
            return {"error": "The release changed. Check for updates again."}
        asset, manifest_url, signature_url = (UPDATE.get(k) for k in ("asset", "manifest", "signature"))
    if not all((asset, manifest_url, signature_url)) or not shutil.which("openssl"):
        return {"error": "This release has no verifiable Linux package yet. Use Download instead."}
    work = Path(tempfile.mkdtemp(prefix="vast-update-"))
    try:
        def read_small(url, limit):
            request = urllib.request.Request(url, headers={"User-Agent": "VastMonitor/" + VERSION})
            with urllib.request.urlopen(request, timeout=30) as response:
                data = response.read(limit + 1)
            if len(data) > limit:
                raise ValueError("release metadata too large")
            return data

        metadata = verify_update_manifest(work, read_small(manifest_url, 1024 * 1024), read_small(signature_url, 1024), tag)
        archive = work / UPDATE_ARCHIVE
        request = urllib.request.Request(asset, headers={"User-Agent": "VastMonitor/" + VERSION})
        digest = hashlib.sha256()
        size = 0
        with urllib.request.urlopen(request, timeout=120) as response, open(archive, "wb") as output:
            for chunk in iter(lambda: response.read(1024 * 1024), b""):
                size += len(chunk)
                if size > metadata["size"]:
                    raise ValueError("package too large")
                output.write(chunk)
                digest.update(chunk)
        if size != metadata["size"] or digest.hexdigest() != metadata["sha256"]:
            raise ValueError("integrity")
        stage = work / "stage"
        stage.mkdir()
        extract_update_archive(archive, stage)
        if not (stage / "app" / "monitor.py").is_file() or not (stage / "app" / "app.js").is_file():
            raise ValueError("package")
        prefix = ROOT.parent
        script = work / "install-update.sh"
        script.write_text(f"""#!/bin/sh
set -u
pid="$1"; stage="$2"; prefix="$3"
i=0
while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 120 ]; do sleep 0.5; i=$((i + 1)); done
rm -rf "$prefix/app.old"
if mv "$prefix/app" "$prefix/app.old" 2>/dev/null; then
    if cp -R "$stage/app" "$prefix/app" 2>/dev/null; then
        cp "$stage/vast-monitor" "$prefix/vast-monitor" 2>/dev/null || true
        chmod +x "$prefix/vast-monitor" 2>/dev/null || true
        rm -rf "$prefix/app.old" "$stage"
        nohup "$prefix/vast-monitor" >/dev/null 2>&1 &
        exit 0
    fi
    rm -rf "$prefix/app" 2>/dev/null || true
    mv "$prefix/app.old" "$prefix/app" 2>/dev/null || true
fi
exit 1
""")
        script.chmod(0o700)
        subprocess.Popen(["/bin/sh", str(script), str(os.getpid()), str(stage), str(prefix)],
                         start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return {"restarting": True, "version": tag}
    except Exception:
        shutil.rmtree(work, ignore_errors=True)
        return {"error": "Couldn't install the update. Download it from GitHub Releases instead."}


class Handler(http.server.BaseHTTPRequestHandler):
    def action(self,sid,key,body):
        if not key:
            return self.reply({"error":"Connect a Vast.ai account before managing machines."},401)
        if self.path == "/api/review":
            uid=str(read_api(key,"users/current").get("id",""))
            if not uid.isdigit() or uid!=str(body.get("account")):
                raise Issue("Your account changed. Refresh the dashboard.")
            fleet=read_api(key,"machines",owner="me",user_id=uid).get("machines") or []
            match=next((machine(r) for r in fleet if str(r.get("id"))==str(body.get("id"))),None)
            if not match or not match["id"].isdigit():
                raise Issue("This machine is unavailable on the connected account.")
            change=host_actions.make_change(match,body)
            token=secrets.token_urlsafe(32)
            with LOCK:
                if sid not in SESSIONS:
                    raise Issue("Session expired. Reconnect.")
                PENDING[sid]=(token,time.monotonic()+120,change)
            return self.reply(dict(change["review"],token=token))
        with LOCK:
            pending=PENDING.get(sid)
            if not pending or pending[1]<=time.monotonic() or not secrets.compare_digest(pending[0],str(body.get("token",""))) or body.get("confirmed") is not True:
                raise Issue("Review expired or invalid. Review the change again.")
            del PENDING[sid]
        result=host_actions.send_change(key,pending[2],BASE,urllib.request.build_opener(NoRedirect))
        return self.reply(result)


    def log_message(self, *args):
        pass

    def reply(self, body, status=200, mime="application/json", cookie=None):
        if not isinstance(body, bytes):
            body = json.dumps(body, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Vast-Monitor-Version", VERSION)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        if cookie is not None:
            self.send_header("Set-Cookie", f"{self.cookie_name()}{self.server.server_port}={cookie}; HttpOnly; SameSite=Strict; Path=/api/")
        self.end_headers()
        self.wfile.write(body)

    def cookie_name(self):
        return 'vmHub' if self.path.startswith('/api/hub/') else 'vmSession'

    def hub(self, body):
        action = self.path.rsplit("/", 1)[-1]
        if action == "discover":
            fingerprint = direct_agent.discover(host_data.endpoint(body))
            return self.reply({"fingerprint": fingerprint, "hostID": direct_agent.identification_code(fingerprint)})

        sid = self.session_cookie("vmHub")
        vault = getattr(self.server, "vault", None)
        with LOCK:
            expire()
            session = HUB_SESSIONS.get(sid, (None, 0))[0]

        empty = dict(hosts={}, selected=None)
        try:
            profiles = (vault.read("vitals") or empty) if vault else empty
        except CredentialError as error:
            if action != "disconnect":
                return self.reply(dict(connected=False, saved=True, warning=str(error)))
            profiles = empty

        hosts = profiles["hosts"]
        selected = profiles["selected"]
        # Remove obsolete host credentials without disturbing saved agent hosts.
        obsolete = [key for key, info in hosts.items() if info.get("source") != "agent"]
        for key in obsolete:
            del hosts[key]
        if selected not in hosts:
            profiles["selected"] = selected = next(iter(hosts), None)
        if obsolete and vault:
            if hosts:
                vault.write("vitals", profiles)
            else:
                vault.remove("vitals")

        def save():
            if vault:
                if hosts:
                    vault.write("vitals", profiles)
                else:
                    vault.remove("vitals")

        def status():
            return dict(saved=bool(hosts), selected=profiles["selected"], hosts=[
                dict(id=key, **{k: info[k] for k in ("source", "name", "ip", "port")})
                for key, info in hosts.items()
            ])

        if action in ("disconnect", "select"):
            if action == "disconnect":
                hosts.pop(selected, None)
                profiles["selected"] = next(iter(hosts), None)
            else:
                if body.get("id") not in hosts:
                    raise host_data.HubError("Choose a saved host.")
                profiles["selected"] = body["id"]
            save()
            with LOCK:
                HUB_SESSIONS.pop(sid, None)
                FLEET_CACHE.clear()
            session = None

        record = None
        new = None
        if action == "connect":
            session, record = HostConnection.connect(body)
            new = secrets.token_urlsafe(32)
        elif not session:
            saved = hosts.get(profiles["selected"])
            if not saved:
                return self.reply(dict(connected=False, expired=bool(sid) and not vault and action == "view",
                                       **status()), cookie="" if sid else None)
            try:
                session = HostConnection.restore(saved)
                new = secrets.token_urlsafe(32)
            except (host_data.HubError, CredentialError) as error:
                return self.reply(dict(connected=False, warning=str(error), **status()), cookie="")

        try:
            result = session.readings()
        except host_data.AccessDenied:
            if record or not vault:
                raise
            try:
                saved = hosts.get(profiles["selected"])
                if not saved:
                    raise host_data.HubError("Reconnect the host.")
                session = HostConnection.restore(saved)
                result = session.readings()
                new = secrets.token_urlsafe(32)
            except (host_data.HubError, CredentialError) as error:
                with LOCK:
                    HUB_SESSIONS.pop(sid, None)
                return self.reply(dict(connected=False, warning=str(error), **status()), cookie="")
        except host_data.HubError as error:
            if not record and new and vault:
                return self.reply(dict(connected=False, warning=str(error), **status()), cookie="")
            raise

        if record and vault:
            record["name"] = result["name"]
            key = f"agent|{session.target[0]}:{session.target[1]}|"
            hosts[key] = record
            profiles["selected"] = key
            save()
        with LOCK:
            if new:
                HUB_SESSIONS.pop(sid, None)
                sid = new
            HUB_SESSIONS[sid] = (session, time.monotonic())
        self.reply(dict(connected=True, ip=session.target[0], port=session.target[1],
                        source=session.source, **result, **status()), cookie=new)

    def hub_fleet(self):
        origin = self.headers.get("Origin")
        if (origin and origin != "http://" + self.headers["Host"]) or self.headers.get("Sec-Fetch-Site", "same-origin") != "same-origin":
            return self.reply({}, 403)
        vault = getattr(self.server, "vault", None)
        empty = dict(hosts={}, selected=None)
        try:
            profiles = (vault.read("vitals") or empty) if vault else empty
        except CredentialError as error:
            return self.reply(dict(hosts=[], error=str(error)))
        selected = profiles.get("selected")
        targets = [(key, info) for key, info in (profiles.get("hosts") or {}).items()
                   if isinstance(info, dict) and info.get("source") == "agent" and key != selected]
        if not targets:
            return self.reply(dict(hosts=[]))
        cache_key = (selected, tuple(sorted((k, info.get("fingerprint", "")) for k, info in targets)))
        now = time.monotonic()
        with LOCK:
            cached = FLEET_CACHE.get(cache_key)
            if cached and now - cached[0] < 10:
                return self.reply(cached[1])
            previous = dict(FLEET_LAST)

        def poll_one(item):
            key, info = item
            ip = info.get("ip", "")
            port = info.get("port", 9455)
            fallback_name = info.get("name") or f"{ip}:{port}"
            try:
                target = host_data.endpoint({"ip": ip, "port": port})
                sample = direct_agent.latest(target, info.get("fingerprint", ""), info.get("token", ""))
                return key, dict(id=key, name=sample.get("name") or fallback_name, ip=target[0], port=target[1],
                                 reading=sample, error="")
            except (host_data.HubError, host_data.AccessDenied, KeyError, TypeError, ValueError) as error:
                prev = previous.get((key, info.get("fingerprint", "")))
                return key, dict(id=key, name=(prev or {}).get("name") or fallback_name, ip=ip, port=port,
                                 reading=(prev or {}).get("reading"), error=str(error))

        with ThreadPoolExecutor(max_workers=min(8, len(targets))) as pool:
            results = list(pool.map(poll_one, targets))

        rows = [row for _, row in results]
        payload = dict(hosts=rows)
        with LOCK:
            for (key, info), (_, row) in zip(targets, results):
                if row.get("reading") is not None:
                    FLEET_LAST[(key, info.get("fingerprint", ""))] = dict(name=row["name"], reading=row["reading"])
            FLEET_CACHE.clear()
            FLEET_CACHE[cache_key] = (time.monotonic(), payload)
        return self.reply(payload)

    def hub_control(self, action, body):
        sid = self.session_cookie("vmHub")
        with LOCK:
            expire()
            session = HUB_SESSIONS.get(sid, (None, 0))[0]
        if not session:
            return self.reply({"error": "Host session expired. Reconnect the host."}, 401)
        expected = body.pop("expected_host", None)
        if expected is not None and expected != {"source": session.source, "ip": session.target[0], "port": session.target[1]}:
            return self.reply({"error": "The selected host changed. Refresh Controls and try again."}, 409)
        result = session.control(action, body)
        with LOCK:
            if sid in HUB_SESSIONS:
                HUB_SESSIONS[sid] = (session, time.monotonic())
        return self.reply(result)

    def session_cookie(self, name):
        match = re.search(rf"(?:^|; *){name}{self.server.server_port}=([\w-]+)", self.headers.get("Cookie", ""))
        return match[1] if match else ""

    def valid_host(self):
        return self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}"

    def stream_vitals(self):
        origin=self.headers.get("Origin")
        if (origin and origin!="http://"+self.headers["Host"]) or self.headers.get("Sec-Fetch-Site","same-origin")!="same-origin":
            return self.reply({},403)
        sid = self.session_cookie("vmHub")
        with LOCK:
            expire()
            session = HUB_SESSIONS.get(sid, (None, 0))[0]
        if not session:
            return self.reply({},401)
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.send_header("Cache-Control","no-store")
        self.send_header("Connection","close")
        self.end_headers()
        self.close_connection=True
        self.send_samples(sid, session)

    def send_samples(self, sid, session):
        samples = session.samples()
        try:
            for sample in samples:
                with LOCK:
                    if HUB_SESSIONS.get(sid, (None, 0))[0] is not session:
                        return
                event=json.dumps(sample,separators=(",",":"),allow_nan=False)
                self.wfile.write(("data: "+event+"\n\n").encode())
                self.wfile.flush()
        except (OSError,http.client.HTTPException,host_data.HubError,ValueError,AttributeError,TypeError,KeyError):
            # EventSource reconnects. The client retains the one-minute fallback.
            pass
        finally:
            samples.close()

    def do_GET(self):
        if self.valid_host() and self.path == "/themes.json":
            for base in (ROOT, ROOT.parent):
                path = base / "themes.json"
                if path.is_file():
                    return self.reply(path.read_bytes(), mime="application/json")
            return self.reply([], mime="application/json")
        if self.valid_host() and self.path.startswith("/theme-art/"):
            name = self.path[len("/theme-art/"):]
            if re.fullmatch(r"[a-z0-9-]+\.png", name):
                for base in (ROOT / "theme-art", ROOT.parent / "theme-art" / "art"):
                    path = base / name
                    if path.is_file():
                        return self.reply(path.read_bytes(), mime="image/png")
            elif re.fullmatch(r"bg/[a-z0-9-]+-(dark|light)\.jpg", name):
                for base in (ROOT / "theme-art", ROOT.parent / "theme-art"):
                    path = base / name
                    if path.is_file():
                        return self.reply(path.read_bytes(), mime="image/jpeg")
            return self.reply({}, 404)
        paths = {"/": ("index.html", "text/html"), "/?desktop=1": ("index.html","text/html"), "/app.js": ("app.js","text/javascript"),
                 "/motion.js": ("motion.js","text/javascript"),
                 "/vitals.js": ("vitals.js","text/javascript"),
                 "/style.css": ("style.css","text/css"), "/icon.svg": ("icon.svg","image/svg+xml")}
        if self.valid_host() and self.path == "/api/hub/live":
            return self.stream_vitals()
        if self.valid_host() and self.path == "/api/hub/fleet":
            return self.hub_fleet()
        if self.valid_host() and self.path == "/api/rate":
            return self.reply(exchange_rate())
        if self.valid_host() and self.path == "/api/updates":
            return self.reply(latest_release())
        if not self.valid_host() or self.path not in paths:
            return self.reply({}, 404)
        file, mime = paths[self.path]
        self.reply((ROOT/file).read_bytes(), mime=mime)

    def do_POST(self):
        try:
            size = int(self.headers.get("Content-Length", 0))
            if not 0 < size <= 8192:
                return self.reply({}, 400)
            self.connection.settimeout(8)
            raw = self.rfile.read(size)
            if not (self.valid_host() and self.headers.get("Origin") == "http://" + self.headers["Host"]
                    and self.headers.get("Content-Type") == "application/json"
                    and self.path in ("/api/connect", "/api/view", "/api/disconnect",
                                          "/api/hub/connect", "/api/hub/view", "/api/hub/disconnect", "/api/hub/discover", "/api/hub/select",
                                          "/api/hub/power", "/api/hub/fans",
                                          "/api/review", "/api/confirm", "/api/payouts", "/api/contracts", "/api/update/install")):
                return self.reply({}, 403)
            body = json.loads(raw)
            if self.path == "/api/update/install":
                result = install_update()
                self.reply(result)
                if result.get("restarting"):
                    threading.Timer(1.2, lambda: os._exit(0)).start()
                return
            if self.path in ("/api/hub/power", "/api/hub/fans"):
                return self.hub_control(self.path.rsplit("/", 1)[-1], body)
            if self.path.startswith("/api/hub/"):
                return self.hub(body)
            span = body.get("span")
            if type(span) is not int or span not in (7, 14, 30, 90):
                return self.reply({}, 400)
            sid = self.session_cookie("vmSession")
            vault = getattr(self.server, "vault", None)
            if self.path == "/api/disconnect" and vault:
                vault.remove("vast")
            with LOCK:
                expire()
                key = SESSIONS.get(sid, ("",0))[0]
                if self.path == "/api/disconnect":
                    SESSIONS.pop(sid, None)
                    PENDING.pop(sid, None)
                    return self.reply(snapshot("", span), cookie="")
            if self.path == "/api/payouts":
                if not key:
                    return self.reply({"error":"Reconnect Vast.ai to load payouts."},401)
                return self.reply(get_payouts(key,span))
            if self.path == "/api/contracts":
                if not key:
                    return self.reply({"error": "Connect a Vast.ai account to read contracts."}, 401)
                mid = str(body.get("id", ""))
                if not mid.isdigit():
                    return self.reply({"error": "Choose a machine."}, 400)
                return self.reply(contracts(key, mid))
            if self.path in ("/api/review","/api/confirm"):
                return self.action(sid,key,body)
            saved = None
            restored = False
            if self.path == "/api/connect":
                key = body.get("key", "").strip()
                if not re.fullmatch(r"[!-~]{8,1024}", key):
                    raise Issue("Enter the API key only, without spaces or a Bearer prefix.")
            elif not key and vault:
                try:
                    saved = vault.read("vast")
                    if saved:
                        key = saved["key"]
                        restored = True
                except CredentialError as error:
                    return self.reply(dict(snapshot("", span), saved=True, connectionError=str(error)))
            elif sid and not key:
                return self.reply({"error":"Session expired. Reconnect with your API key."},401)
            try:
                data = snapshot(key, span)
            except Issue as error:
                if restored:
                    return self.reply(dict(snapshot("", span), saved=True,
                                           connectionError="Couldn’t reconnect to Vast.ai. " + str(error)))
                raise
            if self.path == "/api/connect" and vault:
                vault.write("vast", {"key": key})
            token = None
            with LOCK:
                if self.path == "/api/connect" or restored:
                    SESSIONS.pop(sid, None)
                    PENDING.pop(sid, None)
                    token = sid = secrets.token_urlsafe(32)
                if key and (token or sid in SESSIONS):
                    SESSIONS[sid] = (key, time.monotonic())
            self.reply(data, cookie=token)
        except (Issue, host_data.HubError, host_actions.ActionError, CredentialError) as e:
            self.reply({"error": str(e)}, 502)
        except (ValueError, AttributeError, KeyError, TypeError, OverflowError):
            self.reply({"error": "Unexpected data format. Check the host console and retry."}, 400)


def expire():
    for sessions in (SESSIONS, HUB_SESSIONS):
        for sid, (_, last) in list(sessions.items()):
            if time.monotonic() - last > 1800:
                del sessions[sid]


    for sid,(_,deadline,_) in list(PENDING.items()):
        if sid not in SESSIONS or time.monotonic()>=deadline:
            del PENDING[sid]


class Server(http.server.ThreadingHTTPServer):
    def service_actions(self):
        with LOCK:
            expire()


if __name__ == "__main__":
    with Server(("127.0.0.1", 0), Handler) as server:
        url = f"http://127.0.0.1:{server.server_port}/"
        print(f"Vast Monitor v{VERSION} is running at", url, "\nKeep this window open. Close it to stop.", flush=True)
        if "--no-browser" not in sys.argv:
            webbrowser.open(url)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
