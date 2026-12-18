#!/usr/bin/env python3
import getpass
import hashlib
import ipaddress
import json
from pathlib import Path
import secrets
import subprocess
import sys
import unicodedata
import warnings


PRIVATE_NETWORKS = tuple(ipaddress.IPv4Network(block) for block in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8",
))


def valid_ip(value):
    try:
        address = ipaddress.IPv4Address(value)
    except ipaddress.AddressValueError:
        return False
    return any(address in network for network in PRIVATE_NETWORKS)


def addresses():
    try:
        result = subprocess.run(
            ["ip", "-j", "-4", "address", "show", "up", "scope", "global"],
            check=True, capture_output=True, text=True, timeout=3,
        )
        interfaces = json.loads(result.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}

    candidates = {}
    for interface in interfaces:
        name = interface["ifname"]
        if name.startswith(("docker", "br-", "veth")):
            continue
        for info in interface.get("addr_info", []):
            address = info.get("local", "")
            if valid_ip(address):
                candidates[address] = name
    return candidates


def prompt(message):
    print(message, end="", file=sys.stderr, flush=True)
    response = sys.stdin.readline()
    if not response:
        raise EOFError
    return response.strip()


def endpoint():
    candidates = list(addresses().items())
    print("\nVast Monitor Agent setup", file=sys.stderr)
    for index, (address, interface) in enumerate(candidates, start=1):
        print(f"  {index}. {address} ({interface})", file=sys.stderr)
    while True:
        if candidates:
            suffix = " [1]" if len(candidates) == 1 else ""
            value = prompt(f"Select an address or enter a private IPv4 address{suffix}: ")
            if value.isascii() and value.isdecimal() and len(value) <= len(str(len(candidates))):
                choice = int(value)
                if 1 <= choice <= len(candidates):
                    value = candidates[choice - 1][0]
            elif not value and len(candidates) == 1:
                value = candidates[0][0]
        else:
            value = prompt("Host private IPv4 address: ")
        if valid_ip(value):
            break
        print("Enter a private IPv4 address your desktop can reach.", file=sys.stderr)
    while True:
        port = prompt("Listen port [9455]: ") or "9455"
        if port.isascii() and port.isdecimal() and len(port) <= 5 and 1 <= int(port) <= 65535:
            break
        print("Enter a port from 1 to 65535.", file=sys.stderr)
    print(value, int(port))


def configure_password(directory):
    warnings.simplefilter("error", getpass.GetPassWarning)
    while True:
        password = unicodedata.normalize("NFC", getpass.getpass("Agent password (at least 12 characters): "))
        secret = password.encode("utf-8")
        if len(password) < 12 or len(secret) > 1024 or not password.strip():
            print("Use at least 12 characters and no more than 1,024 UTF-8 bytes.", file=sys.stderr)
            continue
        confirmation = unicodedata.normalize("NFC", getpass.getpass("Confirm agent password: "))
        if password == confirmation:
            break
        print("The passwords did not match.", file=sys.stderr)
    salt = secrets.token_bytes(32)
    token = hashlib.pbkdf2_hmac("sha256", secret, salt, 600_000)
    (directory / "credential").write_text(f"{salt.hex()}.{token.hex()}\n", encoding="ascii")


if __name__ == "__main__":
    try:
        if not sys.stdin.isatty():
            raise SystemExit("Open an interactive terminal to configure the agent.")
        if sys.argv[1:] == ["endpoint"]:
            endpoint()
        elif len(sys.argv) == 3 and sys.argv[1] == "password":
            configure_password(Path(sys.argv[2]))
        else:
            raise SystemExit("Unknown setup operation.")
    except (EOFError, KeyboardInterrupt, getpass.GetPassWarning):
        raise SystemExit("Agent setup cancelled.")
