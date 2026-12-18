'use strict';
const $ = q => document.querySelector(q);
const paths={
 overview:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
 machines:'M3 4h18v6H3zM3 14h18v6H3zM7 7h1m-1 10h1',
 vitals:'M2 12h5l3-9 4 18 3-9h5',
 earnings:'M3 21h18M6 17v-5m6 5V4m6 13V8',
 alerts:'M4 17h16l-2-3V9a6 6 0 0 0-12 0v5zM10 20q2 2 4 0',
 moon:'M21 14a9 9 0 1 1-11-11 8 8 0 0 0 11 11z',
 sun:'M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0M12 1v2M12 21v2M1 12h2M21 12h2M4 4l1.5 1.5M18.5 18.5L20 20M20 4l-1.5 1.5M5.5 18.5L4 20',
 key:'M13 11a5 5 0 1 0-1-4L3 16v5h5v-3h3v-3z M17 7h.2',
 calendar:'M4 5h16v16H4z M8 3v4 M16 3v4 M4 10h16',
 refresh:'M20 10A8 8 0 0 0 6 6L3 9m0-6v6h6 M4 14a8 8 0 0 0 14 4l3-3m0 6v-6h-6',
 export:'M12 3v12 M7 10l5 5 5-5 M4 15v5h16v-5',
 right:'M9 6l6 6-6 6',arrow:'M4 12h16m-6-6 6 6-6 6',warn:'M12 3L2 20h20zM12 9v4m0 3v.5'
};
const icon=k=>`<svg aria-hidden="true" width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="${paths[k]}"/></svg>`;
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const currency=$('#currency');
currency.value=document.cookie.split('; ').includes('vastUnit=USD')?'USD':'INR';
let quote={rate:92.09,date:'2026-12-17',fallback:true};
const inr=()=>currency.value==='INR';
const convert=v=>v==null?null:v*(inr()?quote.rate:1);
const displayMoney=(v,precision=2)=>v==null?'—':v.toLocaleString(inr()?'en-IN':'en-US',{style:'currency',currency:currency.value,minimumFractionDigits:precision,maximumFractionDigits:precision});
const money=(v,precision=2)=>displayMoney(convert(v),precision);
const hourly=v=>money(v,inr()?2:3);
function rateLabel(){
 return inr()?'₹'+quote.rate+' per USD · '+(quote.fallback?'Saved rate':'Reference rate')+' '+quote.date:'USD';
}
currency.onchange=()=>{
 document.cookie='vastUnit='+currency.value+'; Path=/; Max-Age=31536000; SameSite=Strict';
 render(true);
};
async function updateRate(){
 if(serverVersion!=='2.0')return;
 try{
  const r=await fetch('/api/rate',{credentials:'omit',signal:AbortSignal.timeout(9000)});
  const fx=await r.json();
  if(Number.isFinite(fx.rate)&&fx.rate>0&&/^\d{4}-\d{2}-\d{2}$/.test(fx.date)&&fx.date>=quote.date){
   if(!document.querySelector('dialog[open]')){
    quote=fx;
    if(inr())render();
   }
  }
 }catch{}
}
const total=a=>a?.reduce((s,v)=>s+v,0)??null;
const date=(day,full=false)=>new Date(day*86400000).toLocaleDateString('en-US',{month:'short',day:'numeric',year:full?'numeric':undefined,timeZone:'UTC'});
const pct=v=>v==null?'—':v.toFixed(2)+'%';
const labels=['GPU rental','Storage','Bandwidth'],colors=['rent','storage','bandwidth'];
const key=(text,c)=>`<span class="key"><i class="swatch" style="background:var(--${c})"></i>${text}</span>`;
const titles={overview:'Host overview',machines:'Machines',vitals:'Machine vitals',earnings:'Earnings',alerts:'Alerts'};
const empty=s=>`<div class="empty">${s}</div>`;
const amountLabel=v=>v==null?'—':'<span data-money="'+v+'">'+money(v)+'</span>';
const metric=(title,big,sub)=>`<div class="metric"><div class="metric-label">${title}</div><div class="big">${big}</div><small>${sub}</small></div>`;
function setTheme(theme){
 const dark=theme==='dark', button=$('#theme');
 document.documentElement.dataset.theme=theme;
 button.innerHTML=icon(dark?'sun':'moon');
 button.title=dark?'Switch to light mode':'Switch to dark mode';
 button.setAttribute('aria-label',button.title);
}
setTheme(document.cookie.split('; ').includes('vastMonitorTheme=light')?'light':'dark');
$('#theme').onclick=()=>{
 const theme=document.documentElement.dataset.theme==='dark'?'light':'dark';
 switchAppearance(theme);
 document.cookie='vastMonitorTheme='+theme+'; Path=/; Max-Age=31536000; SameSite=Strict';
};
const access=$('#access'),detail=$('#detail'),period=$('#period'),tip=$('#tip');
let data,page,rows,days,parts,issues,counts,busy=false,err='',query='',filter='All';
let serverVersion='';
const restartMessage='Restart Vast Monitor and reopen the v2.2.1 window.';
$('#calendar').innerHTML=icon('calendar');
$('#refresh').innerHTML=icon('refresh');
$('#export').innerHTML=icon('export')+'Export';
function state(m){
 if(m.online===false)return 'Offline';
 if(m.used>0)return m.used===m.n?'Rented':'Partial';
 if(m.used===0)return 'Idle';
 return m.online?'Online':'Unknown';
}
function prepare(){
 rows=data.fleet??[];
 let rep=data.report;
 days=Array.from({length:data.end-data.start+1},(_,i)=>({day:data.start+i,values:rep?.days?.[data.start+i]}));
 const reported=days.filter(d=>d.values);
 parts=rep?.summary??(reported.length?labels.map((_,j)=>total(reported.map(d=>d.values[j]))):null);
 issues=[];
 counts={Rented:0,Idle:0,Offline:0,Unknown:0};
 for(const m of rows){
   if(m.online===false){counts.Offline+=m.n??0;issues.push([m,'Machine offline','Check power, network connectivity and the Vast.ai host service.'])}
   else if(m.used==null)counts.Unknown+=m.n??0;
   else{counts.Rented+=m.used;counts.Idle+=m.n-m.used}
   if(m.temp>=85)issues.push([m,'GPU temperature at or above 85°C',m.temp+'°C reported. Check cooling and airflow.']);
   if(m.reports>0)issues.push([m,m.reports+' host report'+(m.reports===1?'':'s'),'Review the machine reports in the Vast.ai host console.']);
   if(m.reliability!=null&&m.reliability<98)issues.push([m,'Reliability below 98%',pct(m.reliability)+' reported reliability. Review recent downtime.']);
 }
}
function summary(){
 const t=total(parts);

 const items=labels.map((l,i)=>metric(l,amountLabel(parts?.[i]),t?((parts[i]/t)*100).toFixed(1)+'% of total':'Share unavailable')).join('');
 return `<section class="panel metrics">${metric('Total earnings',amountLabel(t),date(data.start)+' – '+date(data.end,true))}${items}</section>`;
}
function chart(){
 const values=days.map(d=>total(d.values));
 if(!values.some(v=>v!=null))return '<section class="panel chart"><h2>Daily earnings</h2>'+empty('No daily earnings reported for this period.')+'</section>';
 const max=Math.max(0.04,...values.map(convert));
 const unit=10**Math.floor(Math.log10(max/4)),step=Math.ceil(max/4/unit)*unit;
 const lines=Array.from({length:5},(_,i)=>`<div class="gridline" style="bottom:${i*25}%"><span>${displayMoney(i*step,step<1?2:0)}</span></div>`).join('');
 const tick=innerWidth<560?Math.ceil(days.length/4):days.length===90?15:days.length===30?5:days.length===14?3:1;
 const bars=days.map(({day,values:v},i)=>{
   const label=date(day,true)+' · '+(v?money(total(v)):'No data');
   return `<button class="bar" data-day="${i}" aria-label="${label}">${(v??[]).map((a,j)=>`<i style="height:${Math.max(0,convert(a))*25/step}%;background:var(--${colors[j]})"></i>`).join('')}${i%tick===0?`<span>${date(day)}</span>`:''}</button>`;
 }).join('');
 return `<section class="panel chart"><div class="row"><h2>Daily earnings</h2><div class="legend">${labels.map((l,i)=>key(l,colors[i])).join('')}</div></div><div class="plot">${lines}<div class="bars">${bars}</div></div></section>`;
}
function manageButton(m){
 return `<button class="manageBtn" data-manage="${esc(m.id)}" aria-label="Manage ${esc(m.name)}">Manage</button>`;
}
function overview(){
 const t=total(parts),today=total(days.at(-1)?.values);
 const n=rows.length&&rows.every(m=>m.n!=null)?total(Object.values(counts)):null;
 const balances=`<section class="metrics">
 ${metric('Period earnings',amountLabel(t),date(data.start)+' – '+date(data.end,true))}
 ${metric('Today',amountLabel(today),'Since 00:00 UTC')}
 ${metric('Account balance',amountLabel(data.balance),'Vast.ai balance')}
 ${metric('Rented GPUs',n?counts.Rented+' <span class="denom">/ '+n+'</span>':'—',n?(counts.Idle+' idle · '+counts.Offline+' offline'+(counts.Unknown?' · '+counts.Unknown+' unknown':'')):'Allocation unavailable')}
 </section>`;
 return balances+`<div class="overviewGrid">${chart()}${capacity()}</div><section id="miniVitals"></section><section id="payouts"></section>${rows.length===1?'':fleet()}`;
}
function capacity(){
 const n=total(Object.values(counts));
 const legend=Object.entries(counts).map(([s,v],i)=>i===3&&!v?'':key(v+' '+s.toLowerCase(),['rent','idle','offline','unknown'][i])).join('');
 const single=rows.length===1?rows[0]:null;
 const map=rows.map(m=>{
  const size=m.n??0;
  const stateClass=m.online===false?'offline':m.used==null?'unknown':'';
  const marks=Array.from({length:Math.min(size,64)},(_,i)=>'<i class="'+(stateClass||(i<m.used?'rent':'idle'))+'"></i>').join('');
  const count=stateClass==='offline'?'Off':(m.used??'–')+' / '+(m.n??'–');
  return `<button data-mid="${esc(m.id)}" class="rack" title="Inspect ${esc(m.name)}"><span>${esc(m.name)}</span><span class="blocks">${marks}</span><b>${count}</b></button>`;
 }).join('');
 if(single){
  const m=single;
  const rental=[['Listed per GPU / hr',hourly(m.rate)],['Minimum bid / hr',hourly(m.bid)],['Reliability',pct(m.reliability)],['Verification',esc(m.verify)||'—']];
  return `<section class="rental"><div class="row"><h2>GPU rental</h2>${manageButton(m)}</div>
  <div class="row machineTitle"><button class="machineLink" data-mid="${esc(m.id)}">${esc(m.name)} ${icon('right')}</button>${badge(m)}</div>
  <div class="row"><span>${m.n??'—'} × ${esc(m.model)}</span><span>${m.online===false?'Offline':(m.used??'—')+' of '+(m.n??'—')+' rented'}</span></div>
  <div class="map">${map}</div>
  <div class="rentalFacts">${rental.map(([l,v])=>`<div class="row"><small>${l}</small><b>${v}</b></div>`).join('')}</div>
  </section>`;
 }
 const known=n&&rows.every(m=>m.n!=null);
 return `<section class="panel occupancy"><div class="row"><h2>GPU occupancy</h2><small>${known?n+' GPUs':''}</small></div>${rows.length?`<div class="map">${map}</div><div class="legend">${known?legend:'GPU counts unavailable'}</div>`:empty('No GPU data available.')}</section>`;
}
function badge(m){
 const s=state(m);
 return `<span class="badge ${['Rented','Online'].includes(s)?'good':s==='Offline'?'bad':s==='Partial'?'':'neutral'}">${s}</span>`;
}
function slots(m){
 if(m.used==null||!m.n||m.online===false)return '—';
 return `<div class="slots">${m.n<=16?`<div class="segments">${Array.from({length:m.n},(_,i)=>'<i class="'+(i<m.used?'held':'')+'"></i>').join('')}</div>`:''}${m.used} / ${m.n}</div>`;
}
function filtered(){
 const q=query.trim().toLowerCase();
 return page!=='machines'?rows:rows.filter(m=>(filter==='All'||filter===state(m))&&[m.name,m.id,m.model,m.location].join(' ').toLowerCase().includes(q));
}
function body(){
 return filtered().map(m=>`<tr data-mid="${esc(m.id)}"><td><div class="name"><div><b>${esc(m.name)}</b><small>#${esc(m.id)}</small></div></div></td>
 <td>${m.n??'—'} × ${esc(m.model)}<small>${esc(m.verify)||'—'}${m.temp!=null?' · '+m.temp.toFixed(1)+'°C':''}</small></td><td>${badge(m)}</td><td>${slots(m)}</td><td>${pct(m.reliability)}</td><td>${hourly(m.rate)}</td><td class="right"><b>${money(total(data.report?.machines?.[m.id]))}</b></td>
 <td>${manageButton(m)}</td><td class="arrow"><button aria-label="Inspect ${esc(m.name)}">${icon('right')}</button></td></tr>`).join('')||`<tr><td colspan="9">${empty(!data.fleet?'Machine data unavailable.':rows.length?'No machines match these filters.':'No host machines found.')}</td></tr>`;
}
function fleet(){
 const controls=page!=='machines'?'<a class="viewall" href="#machines">Filter machines '+icon('arrow')+'</a>':
 `<div class="actions"><input id="search" aria-label="Search machines" type="search" placeholder="Search machines" value="${esc(query)}"><select id="filter" aria-label="Machine status">${['All','Rented','Partial','Idle','Offline','Online','Unknown'].map(s=>`<option ${filter===s?'selected':''} value="${s}">${s==='All'?'All statuses':s}</option>`).join('')}</select></div>`;
 return `<section class="panel tablebox fleet"><div class="row"><h2>Host machines <span class="counter">${data.fleet?rows.length:'—'}</span></h2>${controls}</div><div class="scroll"><table><thead><tr><th>Machine</th><th>GPU model</th><th>Status</th><th>Rented</th><th>Reliability</th><th>GPU / hr</th><th class="right">Earnings</th><th>Controls</th><th></th></tr></thead><tbody>${body()}</tbody></table></div></section>`;
}
function ledger(){
 return `<section class="panel tablebox"><div class="row"><h2>Daily breakdown</h2><small>${currency.value} · UTC</small></div><div class="scroll"><table><thead><tr><th>Date</th>${[...labels,'Total'].map(s=>'<th class="right">'+s+'</th>').join('')}</tr></thead><tbody>${[...days].reverse().map(d=>`<tr><td>${date(d.day,true)}</td>${[0,1,2].map(i=>'<td class="right">'+money(d.values?.[i])+'</td>').join('')}<td class="right"><b>${money(total(d.values))}</b></td></tr>`).join('')}</tbody></table></div></section>`;
}
function alerts(){
 return `<section class="panel tablebox"><div class="row"><h2>Machine alerts</h2><small>Offline, reports, reliability below 98% or GPU at 85°C and above</small></div>${issues.map(([m,title,msg])=>`<div class="item">${icon('warn')}<div><h3>${esc(m.name)} · ${title}</h3><p>${msg}</p></div><button data-mid="${esc(m.id)}">Inspect</button></div>`).join('')||empty(data.fleet?'No alerts in the available readings.':'Machine data unavailable.')}</section>`;
}
function inspect(id){
 const m=rows.find(r=>r.id===id);if(!m)return;
 const v=data.report?.machines?.[id];
 const facts=[['Status',state(m)],['Online',m.online==null?'Unknown':m.online?'Yes':'No'],['Rented GPUs',m.used??'—'],['Occupancy code',m.occ],['GPU temperature',m.temp!=null?m.temp.toFixed(1)+'°C':'—'],['Reliability',pct(m.reliability)],['Verification',m.verify],['Reports',m.reports],['GPU rate / hr',money(m.rate,4)],['Minimum bid',money(m.bid,4)],['Period earnings',money(total(v))],...labels.map((l,i)=>[l,money(v?.[i])]),['Location',m.location],['Disk (GB)',m.disk],['Upload (Mbps)',m.up],['Download (Mbps)',m.down],['Driver',m.driver]];
 detail.innerHTML=`<div class="title"><h2 id="detailTitle">${esc(m.name)}</h2><button class="close" aria-label="Close">×</button></div><p>#${esc(id)} · ${m.n??'—'} × ${esc(m.model)} · ${date(data.start)} – ${date(data.end)}</p>${facts.map(([a,b])=>`<div class="fact"><span>${a}</span><b>${b==null||b===''?'—':esc(b)}</b></div>`).join('')}`;
 detail.insertAdjacentHTML('beforeend','<a target="_blank" rel="noreferrer" href="https://cloud.vast.ai/host/machine-metrics/">Open Vast.ai machine metrics ↗</a>');
 detail.insertAdjacentHTML('beforeend',manageButton(m));detail.showModal();detail.scrollTop=0;
}

function render(animate=false){
 const previous=page;
 if(!data)return;
 tip.hidden=true;
 page=location.hash.slice(1);
 if(!Object.hasOwn(titles,page))page='overview';
 $('h1').textContent=titles[page];
 document.title=titles[page]+' · Vast Monitor';
 navigation(Boolean(previous&&page!==previous));
 $('#mode').innerHTML=`<span class="tag ${data.demo?'':err||data.errors.length?'bad':'good'}">${data.demo?'Sample data':err?'Stale':data.errors.length?'Partial':'Live'}</span>`;
 $('#connect').innerHTML=icon('key')+(data.demo?'Connect Vast.ai':'Account #'+esc(data.uid));
 $('#notice').innerHTML=[!(serverVersion==='2.2.1')?restartMessage:'',err,...data.errors].filter(Boolean).map(e=>'<div>'+esc(e)+'</div>').join('');
 $('#time').textContent=(data.demo?'Preview ':'Updated ')+new Date(data.timestamp*1000).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit',second:'2-digit'});
 document.body.classList.toggle('vitals',page==='vitals');
 $('#page').innerHTML=page==='vitals'?'<section id="vitals"></section>':page==='overview'?overview():
 page==='earnings'?summary()+chart()+'<section id="payouts"></section>'+ledger()+fleet():page==='machines'?fleet():alerts();
 if($('#search')){
  $('#search').oninput=e=>{query=e.target.value;$('tbody').innerHTML=body()};
  $('#filter').onchange=e=>{filter=e.target.value;$('tbody').innerHTML=body()};
 }
 $('#foot').textContent=(data.demo?'Sample data · Connect to see your fleet.':'Refreshes every minute while open.')+' '+rateLabel()+' · UTC days · Today may be incomplete.';
 if(typeof drawVitals==='function')drawVitals();
 if(animate||previous!==page)revealPage(previous!==page,Boolean(previous));
 drawPayouts();
 $('#export').title='Export '+(page==='alerts'?'alerts':page==='earnings'?'daily earnings':'machines')+' as CSV';
}
async function request(action='view',animate=false){
 if(busy)return;
 busy=true;
 const isForm=action!=='view';
 const payload={span:+period.value};
 if(action==='connect'){payload.key=$('#secret').value.trim();$('#secret').value=''}
 $('#problem').textContent='';
 const controls=[period,$('#refresh'),$('#connect'),$('form button'),$('#disconnect'),$('#export')].filter(Boolean);
 controls.forEach(b=>b.disabled=true);
 $('#time').textContent='Refreshing…';
 if(isForm)$('form button').textContent='Please wait…';
 try{
  const res=await fetch('/api/'+action,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(payload),signal:AbortSignal.timeout(50000)});
  serverVersion=res.headers.get('X-Vast-Monitor-Version')||'';
  $('#build').textContent=(serverVersion==='2.2.1')?'v'+serverVersion:'Restart needed';
  const result=await res.json();
  if(!res.ok)throw new Error(result.error||'Connection failed. Reopen the dashboard.');
  data=result;err=result.connectionError||'';prepare();
  loadPayouts();
  if(isForm){access.close();query='';filter='All';$('#result').textContent=''}
 }catch(e){
  const message=e instanceof TypeError?'Local server unreachable. Open Vast Monitor again.':e.message;
  if(data)period.value=data.end-data.start+1;
  if(isForm)$('#problem').textContent=message;
  else err=message+(data?' Showing the last successful snapshot.':'');
  if(!data){$('#page').textContent=message;$('#time').textContent='Unavailable'}
 }finally{
  busy=false;
  controls.forEach(b=>b.disabled=false);

  $('form button').textContent='Connect account';
  render(animate||isForm);
 }
}
$('#connect').onclick=()=>{
 $('#problem').textContent=(serverVersion==='2.2.1')?'':restartMessage;
 $('form button').disabled=!(serverVersion==='2.2.1');
 const account=data&&!data.demo?'Account #'+esc(data.uid):'Saved Vast.ai account';
 $('#current').innerHTML=data&&(!data.demo||data.saved)?`<div class="row">${account}<button type="button" id="disconnect">${data.demo?'Forget connection':'Disconnect'}</button></div>`:'';

 if($('#disconnect'))$('#disconnect').onclick=()=>request('disconnect');
 access.showModal();
};
access.onclose=()=>$('#secret').value='';
access.oncancel=e=>{if(busy)e.preventDefault()};
$('form').onsubmit=e=>{e.preventDefault();request('connect')};
$('#refresh').onclick=()=>{
 if(page!=='vitals')request();
 if(page==='vitals'||page==='overview')hubRequest();
};
period.onchange=()=>request('view',true);
const narrowChart=matchMedia('(max-width:559px)');
narrowChart.onchange=()=>{if($('.chart'))render()};
window.onhashchange=()=>{window.scrollTo(0,0);query='';filter='All';render()};
document.addEventListener('click',e=>{
 const close=e.target.closest('.close');
 if(close&&(!busy||!access.open)&&!$('#beszelForm button').disabled)close.closest('dialog').close();
 const manage=e.target.closest('[data-manage]');
 if(manage){detail.close();openManager(manage.dataset.manage);return}
 const row=e.target.closest('[data-mid]');
 if(row)inspect(row.dataset.mid);
});
function showTip(e){
 const bar=e.target.closest?.('.bar');
 if(!bar){tip.hidden=true;return}
 const d=days[+bar.dataset.day],r=bar.getBoundingClientRect();
 tip.innerHTML='<b>'+date(d.day,true)+'</b>'+(d.values?[...labels,'Total'].map((l,i)=>'<div>'+l+'<b>'+money(i===3?total(d.values):d.values[i])+'</b></div>').join(''):'<br>No data reported');
 tip.hidden=false;
 tip.style.left=Math.max(4,Math.min(innerWidth-tip.offsetWidth-5,r.left+20))+'px';
 tip.style.top=Math.max(4,r.top-68)+'px';
}
$('#page').addEventListener('pointerover',showTip);
$('#page').addEventListener('focusin',showTip);
$('#page').addEventListener('focusout',()=>tip.hidden=true);
$('#page').addEventListener('pointerleave',()=>tip.hidden=true);
window.onscroll=()=>tip.hidden=true;
$('#export').onclick=()=>{
 if(!data)return;
 const table=page==='earnings'?[['Date UTC',...labels.map(l=>l+' '+currency.value),'Total '+currency.value],...days.map(d=>[new Date(d.day*86400000).toISOString().slice(0,10),...(d.values??[null,null,null]).map(convert),convert(total(d.values))])]:
 page==='alerts'?[['ID','Machine','Alert','Detail'],...issues.map(([m,t,s])=>[m.id,m.name,t,s])]:
 [['ID','Machine','GPU','Count','Rented','Online','Status','Verification','GPU temp C','Reliability %','Rate '+currency.value+'/hr',...labels.map(l=>l+' '+currency.value),'Earnings '+currency.value],...filtered().map(m=>{const v=data.report?.machines?.[m.id];return [m.id,m.name,m.model,m.n,m.used,m.online,state(m),m.verify,m.temp,m.reliability,convert(m.rate),...(v??[null,null,null]).map(convert),convert(total(v))]})];
 const quote=v=>{
  let s=typeof v==='number'?String(+v.toFixed(6)):String(v??'');
  if(typeof v==='string'&&/^\s*[=+@-]/.test(s))s="'"+s;
  return '"'+s.replaceAll('"','""')+'"';
 };
 const blob=new Blob(['\uFEFF',table.map(r=>r.map(quote).join(',')).join('\r\n')],{type:'text/csv;charset=utf-8'});
 const a=document.createElement('a');a.href=URL.createObjectURL(blob);
 a.download='vast-'+(data.demo?'sample-':'')+page+'-'+currency.value+'-'+period.value+'d-'+new Date(data.end*86400000).toISOString().slice(0,10)+'.csv';
 a.click();setTimeout(()=>URL.revokeObjectURL(a.href),5000);
};

let payoutData=null,payoutGeneration=0,payoutExpanded=false;
function payoutDate(t){
 return new Date(t*1000).toLocaleDateString('en-IN',{timeZone:'UTC',day:'numeric',month:'short',year:'numeric'});
}
async function loadPayouts(){
 const gen=++payoutGeneration;
 const span=data.end-data.start+1;
 payoutData=null;
 if(data.demo){
  payoutData={records:[{created:(data.end-1)*86400,method:'Wise',amount:120,paid:null},
   {created:(data.end-5)*86400,method:'Wise',amount:210,paid:(data.end-3)*86400}]};
  return;
 }
 if(serverVersion!=='2.0'){
  payoutData={error:'Open Vast Monitor.cmd and connect in the v2.2.1 tab to load payouts.'};
  return;
 }
 try{
  const res=await fetch('/api/payouts',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({span}),signal:AbortSignal.timeout(35000)});
  const info=await res.json();
  if(!res.ok||!Array.isArray(info.records))throw new Error(info.error||'Payout records unavailable.');
  if(gen===payoutGeneration)payoutData=info;
 }catch(e){
  if(gen===payoutGeneration)payoutData={error:'Could not load payouts. Check billing_read access and refresh. '+e.message};
 }
 if(gen===payoutGeneration)drawPayouts();
}
function drawPayouts(){
 const box=$('#payouts');
 if(!box)return;
 const list=payoutData?.records;
 const subset=(list||[]).slice(0,page==='earnings'||payoutExpanded?undefined:3);
 const paid=list?.filter(r=>r.paid!=null)??[];
 const pending=list?.filter(r=>r.paid==null)??[];
 const sum=records=>money(total(records.map(r=>r.amount)));
 const title=`<div class="row"><h2>Payouts</h2><small>${data.demo?'Sample · ':''}Invoices created ${date(data.start)} – ${date(data.end,true)} UTC</small></div>`;
 if(!list||!list.length){
  box.innerHTML=title+'<p class="hint">'+esc(payoutData?.error||(list?'No payout invoices for this period. Try a longer range.':'Loading payout records…'))+'</p>';
  return;
 }
 const tr=subset.map(r=>`<tr><td>${payoutDate(r.created)}</td><td>${esc(r.method)}</td>
  <td><span class="badge ${r.paid?'good':''}">${r.paid?'Paid':'Pending'}</span></td>
  <td class="${r.paid?'':'pending'}">${r.paid?payoutDate(r.paid):'—'}</td>
  <td class="right"><b>${money(r.amount)}</b>${inr()?'<small>'+r.amount.toFixed(2)+' USD</small>':''}</td></tr>`).join('');
 box.innerHTML=title+`<div class="paidTotals"><span>Paid <b>${sum(paid)}</b></span><span>Pending <b>${sum(pending)}</b></span></div>
 <div class="scroll"><table><thead><tr><th>Created</th><th>Method</th><th>Status</th><th>Paid on</th><th class="right">Amount</th></tr></thead><tbody>${tr}</tbody></table></div>
 ${list.length>3&&page!=='earnings'?'<button id="morePaid">'+(payoutExpanded?'Show less':'Show all '+list.length+' payouts')+'</button>':''}`;
 if($('#morePaid'))$('#morePaid').onclick=()=>{payoutExpanded=!payoutExpanded;drawPayouts()};
}
request().then(updateRate);
setInterval(updateRate,21600000);
setInterval(()=>{if(data&&(!data.demo||data.saved)&&!document.hidden&&!access.open&&!detail.open&&!$('#manage').open&&!$('#search:focus'))request()},60000);
