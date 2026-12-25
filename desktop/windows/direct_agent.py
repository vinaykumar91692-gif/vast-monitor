"""Client for the Linux agent's version 1 HTTPS API."""
import hashlib
import hmac
import http.client
import json
import math
import re
import ssl
import time
import unicodedata

import host_data


def digest(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)


def request(target, path, *, fingerprint=None, token=None, method="GET", body=None):
    if not digest(fingerprint) or (token is not None and not digest(token)):
        raise host_data.HubError("The saved agent credentials or certificate are invalid.")
    if token is None and not (path == "auth" and method == "POST"):
        raise host_data.HubError("Agent credentials are required.")
    # The user verifies the certificate fingerprint. Check it before sending a secret.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(*target, timeout=8, context=context)
    try:
        connection.connect()
        observed = hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
        if not hmac.compare_digest(observed, fingerprint):
            raise host_data.HubError("The agent certificate changed. Edit the connection and verify the new fingerprint.")
        headers = {"Accept": "application/json"}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        payload = None
        if body is not None:
            payload = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        connection.request(method, "/v1/" + path, body=payload, headers=headers)
        with connection.getresponse() as response:
            if response.status == 401:
                raise host_data.AccessDenied("The agent rejected the saved credentials. Check the password.")
            raw = response.read(8_000_001)
            if response.status != 200:
                message = ""
                try:
                    error = json.loads(raw)
                    if isinstance(error, dict) and isinstance(error.get("error"), str):
                        message = error["error"]
                except ValueError:
                    pass
                if response.status == 404 and path in ("power", "fans"):
                    raise host_data.HubError("Update the agent on this host to control power and fans.")
                if response.status == 503 and not message:
                    raise host_data.HubError("The agent is waiting for its first reading. Try again shortly.")
                raise host_data.HubError(message or f"The agent returned HTTP {response.status}.")
            data = json.loads(raw)
        if not isinstance(data, dict) or type(data.get("version")) is not int or data["version"] != 1:
            raise host_data.HubError("The host returned an unsupported agent response.")
        return data, observed
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise host_data.HubError("Couldn’t read the agent. Check the host, port and network connection.") from error
    finally:
        connection.close()


def discover(target):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(*target, timeout=8, context=context)
    try:
        connection.connect()
        return hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise host_data.HubError("Couldn’t read the agent. Check the host, port and network connection.") from error
    finally:
        connection.close()


def identification_code(fingerprint):
    return "-".join(fingerprint[i:i + 4].upper() for i in range(0, 20, 4))


def token_for_host(target, password, fingerprint):
    if not isinstance(password, str):
        raise host_data.HubError("Enter the agent password.")
    secret = unicodedata.normalize("NFC", password).encode()
    if not 1 <= len(secret) <= 1024:
        raise host_data.HubError("Enter the agent password.")
    auth, _ = request(target, "auth", fingerprint=fingerprint, method="POST",
                      body={"password": secret.decode("utf-8")})
    salt = auth.get("salt")
    if not digest(salt):
        raise host_data.HubError("The host did not provide valid agent authentication information.")
    return hashlib.pbkdf2_hmac("sha256", secret, bytes.fromhex(salt), 600_000).hex()


def reading(data, record, *, live=False):
    if not isinstance(record, dict) or not isinstance(record.get("stats"), dict):
        return None
    timestamp = host_data.val(record.get("created"))
    if timestamp is None or not (-60 <= time.time() - timestamp <= (60 if live else 3660)):
        return None
    stats = record["stats"]
    name = str(data.get("name") or "Linux host")[:100]
    result = dict(name=name, status="up", updated=timestamp, uptime=None, gpus=[], temps={}, fans={},
                  warning="", point=host_data.chart_point(stats, timestamp, record.get("container")))
    status = stats.get("docker_status")
    result["dockerStatus"] = status if status in ("ok", "failed", "disabled", "starting") else None
    metadata_status = stats.get("docker_metadata_status")
    result["dockerMetadataStatus"] = metadata_status if metadata_status in ("ok", "failed") else None
    return host_data.fill_stats(result, stats, record.get("container"))


def latest(target, fingerprint, token):
    data, _ = request(target, "latest", fingerprint=fingerprint, token=token)
    sample = reading(data, data.get("sample"), live=True)
    if sample is None:
        raise host_data.HubError("The agent reading is missing or its clock differs from this PC.")
    return sample


def history(target, fingerprint, token):
    current = latest(target, fingerprint, token)
    data, _ = request(target, "history", fingerprint=fingerprint, token=token)
    records = data.get("samples")
    if not isinstance(records, list) or len(records) > 61:
        raise host_data.HubError("Unexpected agent history response.")
    points = {}
    for record in records:
        sample = reading(data, record)
        if sample is not None:
            points[sample["updated"]] = sample["point"]
    return dict(current, history=[points[timestamp] for timestamp in sorted(points)])


def _finite_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def control_state(data, key):
    items = data.get(key)
    if not isinstance(items, list) or len(items) > 64:
        raise host_data.HubError("The host returned an unexpected control response.")
    for item in items:
        if not isinstance(item, dict):
            raise host_data.HubError("The host returned an unexpected control response.")
        if key == "gpus":
            if (type(item.get("index")) is not int
                    or not all(_finite_number(item.get(k)) for k in ("limit", "default", "min", "max"))):
                raise host_data.HubError("The host returned an unexpected control response.")
        elif not isinstance(item.get("id"), str) or not item["id"]:
            raise host_data.HubError("The host returned an unexpected control response.")
    return data


def power(target, fingerprint, token):
    data, _ = request(target, "power", fingerprint=fingerprint, token=token)
    return control_state(data, "gpus")


def set_power(target, fingerprint, token, body):
    data, _ = request(target, "power", fingerprint=fingerprint, token=token, method="POST", body=body)
    return control_state(data, "gpus")


def fans(target, fingerprint, token):
    data, _ = request(target, "fans", fingerprint=fingerprint, token=token)
    return control_state(data, "fans")


def set_fan(target, fingerprint, token, body):
    data, _ = request(target, "fans", fingerprint=fingerprint, token=token, method="POST", body=body)
    return control_state(data, "fans")


def live_samples(target, fingerprint, token):
    last = None
    while True:
        sample = latest(target, fingerprint, token)
        if sample["updated"] != last:
            yield sample
            last = sample["updated"]
        time.sleep(2)
