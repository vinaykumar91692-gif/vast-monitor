'use strict';
const reducedMotion=matchMedia('(prefers-reduced-motion: reduce)');
const easing='cubic-bezier(.22,.78,.18,1)';
function switchAppearance(theme){
 if(reducedMotion.matches||!document.startViewTransition){setTheme(theme);return}
 const r=$('#theme').getBoundingClientRect(),x=r.x+r.width/2,y=r.y+r.height/2;
 const radius=Math.hypot(Math.max(x,innerWidth-x),Math.max(y,innerHeight-y));
 const transition=document.startViewTransition(()=>setTheme(theme));
 transition.ready.then(()=>{
  document.documentElement.animate([0,radius].map(v=>({clipPath:'circle('+v+'px at '+x+'px '+y+'px)'})),
   {duration:590,easing:'cubic-bezier(.45,.04,.15,1)',pseudoElement:'::view-transition-new(root)'});
 }).catch(()=>{});
}
function positionTab(slide=false){
 const pill=$('#cursor'),tab=$('nav .active');
 if(!pill||!tab)return;
 const rect=pill.getBoundingClientRect(),left=rect.left-pill.parentElement.getBoundingClientRect().left;
 const width=tab.offsetWidth,x=tab.offsetLeft;
 pill.getAnimations().forEach(a=>a.cancel());
 Object.assign(pill.style,{left:x+'px',width:width+'px'});
 if(!slide||!rect.width||reducedMotion.matches)return;
 const stretch=Math.min(left,x),end=Math.max(left+rect.width,x+width);
 pill.animate([{left:left+'px',width:rect.width+'px'},
   {left:stretch+'px',width:(end-stretch)+'px',offset:.42},
   {left:x+'px',width:width+'px'}],{duration:470,easing:'cubic-bezier(.36,.05,.15,1)'});
}
function navigation(slide){
 const nav=$('nav');
 if(!$('#cursor')){
  nav.innerHTML='<i id="cursor" aria-hidden="true"></i>'+Object.keys(titles).map(k=>
   '<a href="#'+k+'">'+icon(k)+'<span>'+k[0].toUpperCase()+k.slice(1)+'</span></a>').join('');
  new ResizeObserver(()=>positionTab()).observe(nav);
 }
 for(const link of nav.querySelectorAll('a')){
  const current=link.hash==='#'+page;
  link.classList.toggle('active',current);
  if(current)link.setAttribute('aria-current','page');else link.removeAttribute('aria-current');
 }
 updateAlertBadge();
 positionTab(slide);
}
function updateAlertBadge(){
 const alerts=$('nav a[href="#alerts"]');
 if(!alerts)return;
 alerts.querySelector('b')?.remove();
 const count=issues.length+thermalAlerts().length+(typeof fleetAlerts==="function"?fleetAlerts().length:0);
 if(count)alerts.insertAdjacentHTML('beforeend','<b class="alarm">'+count+'</b>');
}
function revealPlot(){
 if(reducedMotion.matches)return;
 const plot=$('.history .plot svg');
 plot?.animate([{clipPath:'inset(0 100% 0 0)'},{clipPath:'inset(0 -2% 0 0)'}],{duration:770,easing});
}
function revealPage(changed,hasPrevious){
 if(reducedMotion.matches)return;
 if(changed){
  if(hasPrevious)$('h1').animate([{transform:'translateY(105%)'},{transform:'none'}],{duration:490,easing});
  const sections=document.querySelectorAll('#page > :not(.summary,.overviewGrid,.figures),.overviewGrid>section,.summary>.sm,.figures>.figure');
  sections.forEach((el,i)=>el.animate([{opacity:0,transform:'translateY(15px)'},{opacity:1,transform:'none'}],
    {duration:525,delay:Math.min(i,7)*42,fill:'backwards',easing}));
 }
 const bars=document.querySelectorAll('.bar');
 bars.forEach((el,i)=>el.animate([{transform:'scaleY(0)'},{transform:'scaleY(1)'}],
  {duration:570,delay:70+260*i/bars.length,fill:'backwards',easing:'cubic-bezier(.2,.86,.24,1.08)'}));
 const targets=[...document.querySelectorAll('[data-money]')];
 const start=performance.now();
 function count(now){
  const fraction=Math.min(1,Math.max(0,(now-start)/700));
  targets.forEach(el=>el.textContent=money(+el.dataset.money*(1-(1-fraction)**4)));
  if(fraction<1&&targets.some(el=>el.isConnected))requestAnimationFrame(count);
 }
 if(targets.length)requestAnimationFrame(count);
 if(changed)revealPlot();
}

if(location.search==='?desktop=1'){
 const signalWindow=open=>fetch('/api/window',{method:'POST',headers:{'Content-Type':'application/json'},
  body:JSON.stringify(open),keepalive:true}).catch(()=>{});
 addEventListener('pageshow',()=>signalWindow(true));
 addEventListener('pagehide',()=>signalWindow(false));
}
