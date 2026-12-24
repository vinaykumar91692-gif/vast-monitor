"""Shared direct-agent endpoint validation and telemetry normalization."""
import ipaddress
import math

class HubError(Exception):
    pass

class AccessDenied(HubError):
    pass

_networks = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8")))

def endpoint(body):
    try:
        ip = ipaddress.IPv4Address(str(body.get("ip", "127.0.0.1")).strip())
    except ValueError:
        raise HubError("Enter an IPv4 address without the protocol or port.") from None
    if not any(ip in net for net in _networks):
        raise HubError("Use a private LAN or loopback address for the agent.")
    port = body.get("port", 9455)
    if type(port) is not int or not 1 <= port <= 65535:
        raise HubError("Enter a port from 1 to 65535.")
    return str(ip), port

def val(x):
    try:
        v = float(x)
        return v if math.isfinite(v) else None
    except (TypeError, ValueError, OverflowError):
        return None


def pairs(source, keys):
    return {k:val(source.get(k)) for k in keys}


def element(source, key, index):
    values = source.get(key)
    return val(values[index]) if isinstance(values, list) and index < len(values) else None


def container_values(payload):
    if not isinstance(payload, list):
        return None
    return [dict(name=str(row['n'])[:100], cpu=val(row.get('c')), memory=val(row.get('m')),
                 sent=element(row, 'b', 0), received=element(row, 'b', 1),
                 image=str(row.get('i') or '')[:160] or None,
                 status=str(row.get('s') or '')[:120] or None,
                 health=str(row.get('h') or '')[:20] or None)
            for row in payload if isinstance(row, dict) and row.get('n')]


def chart_point(stats, when, containers=None):
    normalized = fill_stats(dict(gpus=[], temps={}, fans={}), stats, containers)
    loads = {g['id']: g['u'] for g in normalized['gpus']}
    uses = [value for value in loads.values() if value is not None]
    return dict(time=when, **normalized['stats'], loads=loads, gpus=normalized['gpus'],
                temps=normalized['temps'], fans=normalized['fans'], containers=normalized['containers'],
                gpu=sum(uses) / len(uses) if uses else None)


def fill_stats(result, latest, containers=None):
    metrics = pairs(latest, ('cpu', 'mp', 'dp', 'd', 'du', 'm', 'mu', 'ns', 'nr', 's', 'su'))
    for index, key in enumerate(('m', 'mu')):
        value = element(latest, 'mem', index)
        if value is not None:
            metrics[key] = value / 2**30
    for index, key in enumerate(('ns', 'nr')):
        value = element(latest, 'b', index)
        if value is not None:
            metrics[key] = value / 1e6
    for index, key in enumerate(('s', 'su')):
        value = element(latest, 'swap', index)
        if value is not None:
            metrics[key] = value / 2**30
    cached = val(latest.get('mc'))
    if cached is not None:
        metrics['mc'] = cached / 2**30
    for index, key in enumerate(('read', 'write')):
        value = element(latest, 'dio', index)
        legacy = val(latest.get('dr' if index == 0 else 'dw'))
        metrics[key] = value / 1e6 if value is not None else legacy
    metrics['load'] = [element(latest, 'la', index) for index in range(3)]
    result['stats'] = metrics
    result['containers'] = container_values(containers)
    for field, key in [('temps', 't'), ('fans', 'f')]:
        values = latest.get(key)
        if isinstance(values, dict):
            result[field] = {str(k)[:100]: val(v) for k, v in values.items() if val(v) is not None}
    devices = latest.get('g')
    if isinstance(devices, dict):
        for index, device in sorted(devices.items()):
            if not isinstance(device, dict):
                continue
            name = str(device.get('n') or 'GPU')[:100]
            temperature = val(device.get('temp'))
            if temperature is None:
                temperature = result['temps'].get('GPU ' + str(index))
            if temperature is None and sum(isinstance(g, dict) and g.get('n') == name for g in devices.values()) == 1:
                temperature = result['temps'].get(name)
            result['gpus'].append(dict(id=str(index)[:48], name=name, temp=temperature,
                                       **pairs(device, ('mu', 'mt', 'u', 'p', 'hotspot_temp', 'memory_temp'))))
    return result


