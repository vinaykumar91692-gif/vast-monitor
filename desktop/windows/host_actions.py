"""Build narrowly scoped Vast.ai requests for review, then send exactly once."""
import json
import time
import urllib.error
import urllib.request
import http.client
from decimal import Decimal, InvalidOperation
import datetime as dt


class ActionError(Exception):
    pass


def make_change(machine, values):
    mid=int(machine['id'])
    prefix=f'machines/{mid}/'
    action=values.get('action')
    price_fields={'price_gpu':'On-demand / GPU / hour','price_disk':'Disk / GB / month',
                  'price_inetu':'Upload / GB','price_inetd':'Download / GB',
                  'price_min_bid':'Minimum bid / GPU / hour'}
    def price(field, required=False):
        try:
            value=Decimal(str(values.get(field)))
            if not value.is_finite() or value<0 or (required and not value) or value>1_000_000 or value.as_tuple().exponent < -8:
                raise ValueError()
            return float(value)
        except (InvalidOperation,ValueError):
            raise ActionError('Check the USD amount. Use up to eight decimal places.') from None
    def future(field):
        value=values.get(field)
        if type(value) is not int or not time.time()<value<4102444800:
            raise ActionError('Choose a future date and time before 2100.')
        return value
    def when(seconds):
        return dt.datetime.fromtimestamp(seconds,dt.timezone.utc).strftime('%d %b %Y, %H:%M UTC')
    def usd(value):
        return '$'+format(value,'.8f').rstrip('0').rstrip('.')+' USD'
    method='PUT'
    details=[]
    if action in ('listing','price'):
        title='Publish listing' if action=='listing' else 'Update on-demand price'
        path='machines/create_asks/'
        payload={'machine':mid,'price_gpu':price('price_gpu',True)}
        if action=='listing':
            for field in ('price_disk','price_inetu','price_inetd','price_min_bid'):
                payload[field]=price(field)
            count=values.get('min_chunk')
            if type(count) is not int or count<1 or not machine['n'] or count>machine['n'] or machine['n']%count:
                raise ActionError('Select a GPU group size that divides the GPU count evenly.')
            payload['min_chunk']=count
            payload['end_date']=future('end_date')
            details.extend([['Minimum GPUs',str(count)],['Available until',when(payload['end_date'])]])
            if payload['price_min_bid']>payload['price_gpu']:
                raise ActionError('Minimum bid must be at or below the on-demand rate.')
        elif machine.get('rate') is None:
            raise ActionError('No current rate found. Use Publish listing to set the rental terms.')
        if machine.get('rate') is not None:
            details.append(['Current rate / GPU / hour',usd(machine['rate'])])
        for field,label in price_fields.items():
            if field in payload:
                details.append([label,usd(payload[field])])
        effect='Creates or updates rental offers. An extended end date can extend existing contracts.' if action=='listing' else 'Vast.ai uses its listing endpoint for price changes. This can publish an offer if the machine is unlisted. Only the GPU price is submitted.'
    elif action=='bid':
        title='Change minimum bid'
        path=prefix+'minbid/'
        payload={'client_id':'me','price':price('price_min_bid')}
        if machine.get('bid') is not None:
            details.append(['Current minimum',usd(machine['bid'])])
        details.append(['New minimum / GPU / hour',usd(payload['price'])])
        effect='Changes the price floor for interruptible rentals.'
    elif action=='unlist':
        title='Unlist machine'
        path=prefix+'asks/'
        method='DELETE'
        payload=None
        effect='Removes all rental offers for this machine. This does not send a command to stop running jobs.'
    elif action=='schedule':
        title='Schedule maintenance'
        path=prefix+'dnotify/'
        start=future('sdate')
        category=values.get('category')
        hours=values.get('duration')
        if type(hours) not in (int,float) or not 0<hours<=8760 or category not in ('gpu','power','internet','disk','software','other'):
            raise ActionError('Choose a category and a positive duration of up to one year.')
        payload={'client_id':'me','sdate':start,'duration':hours,'maintenance_category':category}
        details=[['Start',when(start)],['End',when(start+hours*3600)],['Hours',str(hours)],['Category',category]]
        effect='Vast.ai will notify affected renters. You still need to perform the maintenance yourself.'
    elif action=='cancel':
        title='Cancel maintenance'
        path=prefix+'cancel_maint/'
        payload={'client_id':'me','machine_id':mid}
        effect='Cancels all scheduled maintenance windows for this machine.'
    else:
        raise ActionError('Choose a supported host action.')
    return {'method':method,'path':path,'payload':payload,'review':dict(
        machine=machine['name'],id=str(mid),title=title,effect=effect,details=details)}


def send_change(key,change,base,opener):
    body=change['payload']
    if body and any(body.get(k,time.time()+3600)<=time.time() for k in ('sdate','end_date')):
        raise ActionError('The chosen time has passed. Review a new date.')
    req=urllib.request.Request(base+change['path'],method=change['method'],
        data=json.dumps(body).encode() if body is not None else None,
        headers={'Authorization':'Bearer '+key,'Content-Type':'application/json','Accept':'application/json'})
    uncertain='Vast.ai did not confirm the change. Check the host console before trying again.'
    try:
        with opener.open(req,timeout=18) as response:
            result=json.loads(response.read(100000))
    except urllib.error.HTTPError as e:
        if e.code in (401,403):
            raise ActionError('Access denied. Check that your key has machine_write permission.') from None
        raise ActionError(f'Vast.ai returned HTTP {e.code}. Check the host console before retrying.') from None
    except (OSError, ValueError, http.client.HTTPException):
        raise ActionError(uncertain) from None
    if not isinstance(result,dict) or result.get('success') is not True:
        raise ActionError(uncertain)
    return {'success':True,'title':change['review']['title'],'id':change['review']['id']}
