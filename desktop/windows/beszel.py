"""Read one Beszel system over the local network."""
import contextlib
import contextvars
import ipaddress
import datetime as dt
import http.client
import json
import math
import re
import time
import urllib.parse

HOST = '127.0.0.1'
PORT = 30333
SYSTEM = ''


class HubError(Exception):
    pass


class AccessDenied(HubError):
    pass


_target = contextvars.ContextVar("hub_endpoint", default=None)
_system = contextvars.ContextVar("hub_system", default=SYSTEM)
_networks = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8")))


def endpoint(body):
    try:
        ip = ipaddress.IPv4Address(str(body.get("ip", HOST)).strip())
    except ValueError:
        raise HubError("Enter an IPv4 address without the protocol or port.") from None
    if not any(ip in net for net in _networks):
        raise HubError("Use a private LAN or loopback address for the Beszel Hub.")
    port = body.get("port", PORT)
    if type(port) is not int or not 1 <= port <= 65535:
        raise HubError("Enter a port from 1 to 65535.")
    return str(ip), port


@contextlib.contextmanager
def at(target, name=SYSTEM):
    # Bind only this request, including the lifetime of a streaming response.
    previous = _target.set(target)
    system = _system.set(name)
    try:
        yield
    finally:
        _target.reset(previous)
        _system.reset(system)


def connection(timeout=8):
    return http.client.HTTPConnection(*(_target.get() or (HOST, PORT)), timeout=timeout)


def api(path, token=None, credentials=None, **params):
    url = '/api/collections/' + path
    if params:
        url += '?' + urllib.parse.urlencode(params)
    headers = {'Accept': 'application/json', 'Content-Type': 'application/json'}
    if token:
        headers['Authorization'] = token
    # Explicit LAN destination. No proxies or automatic redirects.
    conn = connection()
    try:
        conn.request('POST' if credentials else 'GET', url,
                     json.dumps(credentials) if credentials else None, headers)
        response = conn.getresponse()
        if response.status in (400, 401, 403):
            if credentials:
                raise AccessDenied('Beszel rejected sign-in. Check the email and password or use a user token.')
            raise AccessDenied('Beszel denied this request. Check access to the selected system or reconnect.')
        if response.status != 200:
            raise HubError(f'Beszel returned HTTP {response.status}. Check your Hub and try again.')
        data = json.loads(response.read(8_000_000))
        if not isinstance(data,dict):
            raise ValueError()
        return data
    except (http.client.HTTPException, OSError, ValueError):
        raise HubError('Could not read Beszel at the selected address. Check the LAN connection and Hub.') from None
    finally:
        conn.close()


def authenticate(body):
    token = body.get('token','').strip()
    if not token:
        email, password = body.get('email','').strip(), body.get('password','')
        if not email or not password:
            raise HubError('Enter your Beszel email and password or a user token.')
        result = api('users/auth-with-password',credentials={'identity':email,'password':password})
        token = result.get('token','')
    if not re.fullmatch(r'[!-~]{8,4096}', token):
        raise HubError('Beszel requires a valid user token.')
    return token


def val(x):
    try:
        v = float(x)
        return v if math.isfinite(v) else None
    except (TypeError, ValueError, OverflowError):
        return None


def stamp(x):
    try:
        return int(dt.datetime.fromisoformat(str(x).replace('Z','+00:00')).timestamp())
    except (ValueError, OverflowError, OSError):
        return None


def pairs(source, keys):
    return {k:val(source.get(k)) for k in keys}


def find_system(token):
    name = _system.get()
    if not 1 <= len(name) <= 100:
        raise HubError("Enter the system name shown in Beszel.")
    systems = api('systems/records', token, filter='name=' + json.dumps(name, ensure_ascii=False), perPage=2,
                  fields='id,name,status,updated,info').get('items', [])
    if len(systems) != 1 or systems[0].get('name') != name:
        raise HubError('Beszel must show exactly one matching system. Check its name and your account access.')
    system = systems[0]
    sid = system['id']
    if not re.fullmatch(r'[\w-]{1,64}',sid):
        raise HubError('Beszel returned an invalid system ID.')
    return system


def get_stats(token):
    system=find_system(token)
    sid=system['id']
    info = system.get('info') or {}
    result = dict(name=system['name'],status=str(system.get('status','unknown')),uptime=val(info.get('u')),
                  updated=stamp(system.get('updated')),history=[],gpus=[],temps={},fans={},
                  stats=pairs(info,('cpu','mp','dp')),warning='')
    try:
        readings = api('system_stats/records',token,filter=f'system="{sid}" && type="1m"',
                       sort='-created',perPage=61,fields='stats,created').get('items',[])
    except AccessDenied:
        raise
    except HubError as exc:
        result['warning']=str(exc)
        return result
    now=time.time()
    latest=None
    for row in readings:
        stats=row.get('stats')
        when=stamp(row.get('created'))
        if not when or not isinstance(stats,dict):
            continue
        if latest is None:
            latest=stats
            result['updated']=when
        if when < now-3600:
            continue
        result['history'].append(chart_point(stats,when))
    result['history'].reverse()
    if latest is None:
        result['warning']='No one-minute samples returned. Showing system summary only.'
        return result
    try:
        containers = api('container_stats/records', token, filter=f'system="{sid}" && type="1m"',
                         sort='-created', perPage=61, fields='stats,created').get('items', [])
    except HubError:
        containers = []
    result['containerHistory'] = [
        dict(time=stamp(row.get('created')), containers=container_values(row.get('stats')))
        for row in reversed(containers) if stamp(row.get('created')) and isinstance(row.get('stats'), list)
    ]
    return fill_stats(result, latest, containers[0].get('stats') if containers else None)


def element(source, key, index):
    values = source.get(key)
    return val(values[index]) if isinstance(values, list) and index < len(values) else None


def container_values(payload):
    if not isinstance(payload, list):
        return None
    return [dict(name=str(row['n'])[:100], cpu=val(row.get('c')), memory=val(row.get('m')),
                 sent=element(row, 'b', 0), received=element(row, 'b', 1))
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


def events(response):
    # An SSE event can contain several data lines. Bound the entire event size.
    lines=[]
    size=0
    while True:
        line=response.readline(2_000_001)
        if not line:
            return
        size+=len(line)
        if size>2_000_000:
            raise HubError('Oversized Beszel event.')
        line=line.rstrip(b'\r\n')
        if not line:
            if lines:
                data=json.loads(b'\n'.join(lines))
                if isinstance(data,dict):
                    yield data
            lines=[]
            size=0
        elif line.startswith(b'data:'):
            lines.append(line[5:].lstrip())


def subscribe(token,client,sid):
    options=json.dumps({'query':{'system':sid}},separators=(',',':'))
    topic='rt_metrics?options='+urllib.parse.quote(options,safe='')
    body=json.dumps({'clientId':client,'subscriptions':[topic]})
    conn=connection()
    try:
        conn.request('POST','/api/realtime',body,
                     {'Content-Type':'application/json','Authorization':token})
        with conn.getresponse() as response:
            if response.status not in (200,204):
                raise HubError('Beszel did not allow the live subscription.')
    finally:
        conn.close()


def live_samples(token):
    system = find_system(token)
    sid = system['id']
    stream=connection(14)
    try:
        stream.request('GET','/api/realtime',headers={'Accept':'text/event-stream'})
        with stream.getresponse() as response:
            if response.status!=200:
                raise HubError('Beszel realtime unavailable.')
            messages=events(response)
            client=next(messages,{}).get('clientId')
            if not client or not isinstance(client,str):
                raise HubError('Beszel session unavailable.')
            subscribe(token,client,sid)
            for message in messages:
                stats=message.get('stats')
                if not isinstance(stats,dict) or not stats:
                    continue
                info=message.get('info') or {}
                now=time.time()
                reading=dict(name=system['name'],status='up',updated=now,uptime=val(info.get('u')),
                             gpus=[],temps={},fans={},warning='',point=chart_point(stats, now, message.get("container")))
                yield fill_stats(reading, stats, message.get("container"))
    finally:
        stream.close()
