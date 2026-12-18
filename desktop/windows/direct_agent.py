"""Client for the Linux agent's version 1 HTTPS API."""
import hashlib
import hmac
import http.client
import json
import re
import ssl
import time
import unicodedata

import beszel


def digest(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)


def request(target, path, *, fingerprint=None, token=None):
    if token is not None and (not digest(fingerprint) or not digest(token)):
        raise beszel.HubError("The saved agent credentials or certificate are invalid.")
    # The user verifies the certificate fingerprint. Check it before sending a secret.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(*target, timeout=8, context=context)
    try:
        connection.connect()
        observed = hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
        if fingerprint and not hmac.compare_digest(observed, fingerprint):
            raise beszel.HubError("The agent certificate changed. Edit the connection and verify the new fingerprint.")
        headers = {"Accept": "application/json"}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        connection.request("GET", "/v1/" + path, headers=headers)
        with connection.getresponse() as response:
            if response.status == 401:
                raise beszel.AccessDenied("The agent rejected the saved credentials. Check the password.")
            if response.status == 503:
                raise beszel.HubError("The agent is waiting for its first reading. Try again shortly.")
            if response.status != 200:
                raise beszel.HubError(f"The agent returned HTTP {response.status}.")
            data = json.loads(response.read(8_000_001))
        if not isinstance(data, dict) or data.get("version") != 1:
            raise beszel.HubError("The host returned an unsupported agent response.")
        return data, observed
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise beszel.HubError("Couldn’t read the agent. Check the host, port and network connection.") from error
    finally:
        connection.close()


def discover(target):
    auth, fingerprint = request(target, "auth")
    if not digest(auth.get("salt")):
        raise beszel.HubError("The host did not provide valid agent authentication information.")
    return fingerprint, auth["salt"]


def identification_code(fingerprint):
    return "-".join(fingerprint[i:i + 4].upper() for i in range(0, 20, 4))


def token_for_host(target, password, fingerprint):
    secret = unicodedata.normalize("NFC", password).encode()
    if not 1 <= len(secret) <= 1024:
        raise beszel.HubError("Enter the agent password.")
    observed, salt = discover(target)
    if not digest(fingerprint) or not hmac.compare_digest(observed, fingerprint):
        raise beszel.HubError("The host certificate changed. Confirm the host ID again.")
    return hashlib.pbkdf2_hmac("sha256", secret, bytes.fromhex(salt), 600_000).hex()


def reading(data, record, *, live=False):
    if not isinstance(record, dict) or not isinstance(record.get("stats"), dict):
        return None
    timestamp = beszel.val(record.get("created"))
    if timestamp is None or not (-60 <= time.time() - timestamp <= (60 if live else 3660)):
        return None
    stats = record["stats"]
    name = str(data.get("name") or "Linux host")[:100]
    result = dict(name=name, status="up", updated=timestamp, uptime=None, gpus=[], temps={}, fans={},
                  warning="", point=beszel.chart_point(stats, timestamp, record.get("container")))
    return beszel.fill_stats(result, stats, record.get("container"))


def latest(target, fingerprint, token):
    data, _ = request(target, "latest", fingerprint=fingerprint, token=token)
    sample = reading(data, data.get("sample"), live=True)
    if sample is None:
        raise beszel.HubError("The agent reading is missing or its clock differs from this PC.")
    return sample


def history(target, fingerprint, token):
    current = latest(target, fingerprint, token)
    data, _ = request(target, "history", fingerprint=fingerprint, token=token)
    records = data.get("samples")
    if not isinstance(records, list) or len(records) > 61:
        raise beszel.HubError("Unexpected agent history response.")
    points = {}
    for record in records:
        sample = reading(data, record)
        if sample is not None:
            points[sample["updated"]] = sample["point"]
    return dict(current, history=[points[timestamp] for timestamp in sorted(points)])


def live_samples(target, fingerprint, token):
    last = None
    while True:
        sample = latest(target, fingerprint, token)
        if sample["updated"] != last:
            yield sample
            last = sample["updated"]
        time.sleep(2)
