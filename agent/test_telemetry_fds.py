#!/usr/bin/env python3
"""Run the real Linux agent with a low FD limit and a deliberately leaky driver."""
import collections
import json
import os
from pathlib import Path
import resource
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

LEAKY_NVML = r"""
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/eventfd.h>
#include <unistd.h>
int nvmlInit_v2(void) {
    const char *stall_file = getenv("VM_FIXTURE_STALL");
    int stall = stall_file && access(stall_file, F_OK) == 0;
    int marker = open(getenv("VM_FIXTURE_CALLS"), O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (marker >= 0) {
        dprintf(marker, "%c %ld\n", stall ? 'S' : '1', (long)getpid());
        close(marker);
    }
    for (int i = 0; i < 12; ++i) {
        if (eventfd(0, EFD_CLOEXEC) < 0) return 1;
    }
    if (stall) sleep(30);
    return 0;
}
int nvmlShutdown(void) { return 0; }
int nvmlDeviceGetHandleByPciBusId_v2(const char *pci, void **gpu) {
    static int valid;
    *gpu = &valid;
    return 0;
}
int nvmlDeviceGetArchitecture(void *gpu, unsigned int *architecture) {
    *architecture = 8;
    return 0;
}
"""


def limit_agent_fds():
    resource.setrlimit(resource.RLIMIT_NOFILE, (64, 64))


def exercise(binary, root):
    (root / "nvml.c").write_text(LEAKY_NVML)
    subprocess.run(["cc", "-shared", "-fPIC", str(root / "nvml.c"),
                    "-o", str(root / "libnvidia-ml.so.1")], check=True)
    fake_smi = root / "nvidia-smi"
    fake_smi.write_text("#!/bin/sh\n"
                        "echo '0, Fixture GPU, 10, 512, 2048, 60, 42, 00000000:f0:00.0'\n")
    fake_smi.chmod(0o755)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                    "-noenc", "-subj", "/CN=Vast Monitor Fixture",
                    "-addext", "subjectAltName=IP:127.0.0.1", "-addext", "extendedKeyUsage=serverAuth",
                    "-keyout", str(root / "key.pem"), "-out", str(root / "cert.pem")],
                   check=True, capture_output=True)
    token = "ab" * 32
    (root / "credential").write_text("cd" * 32 + "." + token)
    with socket.socket() as reserved:
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
    endpoint = f"127.0.0.1:{port}"
    calls = root / "calls"
    stall = root / "stall"
    env = dict(os.environ, PATH=str(root) + os.pathsep + os.defpath, LD_LIBRARY_PATH=str(root),
               VM_FIXTURE_CALLS=str(calls), VM_FIXTURE_STALL=str(stall), VAST_AGENT_BIND=endpoint,
               VAST_AGENT_CONFIG=str(root), VAST_AGENT_DOCKER="0", VAST_AGENT_CONTROLS="0",
               TOKIO_WORKER_THREADS="2")
    with (root / "agent.log").open("w+") as log:
        agent = subprocess.Popen([binary], cwd=root, env=env, stdin=subprocess.DEVNULL,
                                 stdout=log, stderr=log, preexec_fn=limit_agent_fds,
                                 start_new_session=True)
        try:
            context = ssl.create_default_context(cafile=str(root / "cert.pem"))
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                                 urllib.request.HTTPSHandler(context=context))
            req = urllib.request.Request(f"https://{endpoint}/v1/latest",
                                         headers={"Authorization": f"Bearer {token}"})
            deadline = time.monotonic() + 30
            stamps = set()
            while time.monotonic() < deadline and len(stamps) < 10:
                time.sleep(0.2)
                assert agent.poll() is None, f"early agent exit: {agent.returncode}"
                fds = collections.Counter()
                for fd in Path(f"/proc/{agent.pid}/fd").iterdir():
                    try:
                        fds[os.readlink(fd)] += 1
                    except FileNotFoundError:
                        pass  # A transient socket or pipe closed between listing and reading.
                leaked = fds["anon_inode:[eventfd]"]
                assert leaked <= 4, f"NVIDIA driver left {leaked} eventfds in the agent (limit 64)"
                try:
                    with opener.open(req, timeout=1) as response:
                        sample = json.load(response)["sample"]
                except (urllib.error.URLError, TimeoutError):
                    continue  # Bind/first reading can take a moment.
                stamps.add(sample["created"])
                stats = sample["stats"]
                assert stats["g"]["0"]["temp"] == 42, "base GPU reading disappeared"
                assert stats["d"] > 0, "root disk reading disappeared"
                if len(stamps) == 7 and not stall.exists():
                    stall.touch()
            assert len(stamps) == 10, f"only collected {len(stamps)} live samples"
            events = [line.split() for line in calls.read_text().splitlines() if line] if calls.exists() else []
            finished = [pid for phase, pid in events if phase == "1"]
            stalled = [pid for phase, pid in events if phase == "S"]
            assert len(finished) >= 7 and len(stalled) >= 2, events
            assert str(agent.pid) not in finished + stalled, "driver ran inside agent"
            # The newest worker may still be executing; every older timed-out child
            # must have been reaped before the next worker could start.
            assert not any(Path(f"/proc/{pid}").exists() for pid in stalled[:-1]), "stalled worker not reaped"
            print(f"Telemetry FD regression passed: {len(stamps)} live samples, {len(events)} driver calls, stalled workers reaped, GPU/disk intact.")
        except Exception:
            log.seek(0)
            print(log.read(), file=sys.stderr)
            raise
        finally:
            os.killpg(agent.pid, signal.SIGKILL)
            agent.wait(timeout=5)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="vast-telemetry-fds-") as tmp:
        exercise(Path(sys.argv[1]).resolve(strict=True), Path(tmp))
