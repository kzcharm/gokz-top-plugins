(()=>{
'use strict';
const maps=JSON.parse(document.getElementById('catalog').textContent);
const $=id=>document.getElementById(id);
const icon=id=>'<svg aria-hidden="true" class="icon"><use href="#i-'+id+'"/></svg>';
document.querySelectorAll('[data-icon]').forEach(node=>node.insertAdjacentHTML('afterbegin',icon(node.dataset.icon)));
const types={
 'gate':['Forward gate','gate','#ffd362'],
 'landing':['Landing','surface','#47f5ff'],
 'teleport arrival':['Teleporter arrival','entry','#ff86ec'],
 'teleport entry':['Teleporter entry','entry','#ff86ec']
};
const two=n=>String(n).padStart(2,'0');
const clock=t=>{const cs=Math.round(t*100);return Math.floor(cs/6000)+':'+two(Math.floor(cs/100)%60)+'.'+two(cs%100)};
const key=(m,n)=>m.map+'/'+(n+1);
const flagsKey='gokz.atlas.flags.1';
for(const tier of [...new Set(maps.map(m=>m.tier))].sort((a,b)=>a-b)){
 $('tierFilter').add(new Option('Tier '+tier,tier));
}
let requested;
let flagged=new Set(),noticeTimer;
try{flagged=new Set(JSON.parse(localStorage.getItem(flagsKey)||'[]'))}catch{}
const orderedFlags=()=>maps.flatMap(m=>m.marks.flatMap((s,n)=>flagged.has(key(m,n))?[[m,n]]:[]));
flagged=new Set(orderedFlags().map(([m,n])=>key(m,n)));
let map,index=0,camera=0,marker=true,trail=true,showFlags=false,media,focus=false;
const press=(id,on)=>$(id).setAttribute('aria-pressed',String(on));
function notice(message){
 clearTimeout(noticeTimer);$('notice').hidden=false;$('notice').textContent=message;
 noticeTimer=setTimeout(()=>$('notice').hidden=true,1850);
}
function src(n,k){
 return 'data:image/webp;base64,'+media[2*n+k];
}
function renderLibrary(reveal=false){
 const lib=$('library'),scroll=lib.scrollTop;
 const query=$('search').value.toLowerCase().trim();
 const items=showFlags?orderedFlags():maps.map(m=>[m,null]);
 const tier=$('tierFilter')?.value,filter=$('reviewFilter')?.value;
 const rows=items.filter(([m])=>m.map.toLowerCase().includes(query)&&(showFlags||
   ((!tier||String(m.tier)===tier)&&(!filter||({
    featured:m.map==='kz_beginnerblock_go'||m.map==='bkz_goldbhop_csgo',curated:m.isCurated,draft:!m.isCurated,check:m.needsCheck,
    free:m.unordered,short:m.splits.length<2,long:m.splits.length>=10,compare:!!m.otherLabel,
    single:m.inputs===1,allhit:m.isShared
   })[filter]))));
 lib.replaceChildren();
 const button=(m,n)=>{
  const b=document.createElement('button');b.className='map';
  b.dataset.id=m.id;b.dataset.mark=n===null?'':n;
  const name=document.createElement('span'),count=document.createElement('small');
  name.textContent=m.map;
  if(n===null&&m.marks.some((_,k)=>flagged.has(key(m,k))))name.insertAdjacentHTML('afterbegin','<i class="dot"></i>');
  count.textContent=n===null?m.splits.length+1:'#'+two(n+1);
  b.append(name,count);
  b.title=n===null?m.map+' · '+(m.splits.length+1)+' timed · '+m.marks.length+' checkpoints':m.map+' · Checkpoint '+(n+1);
  b.onclick=()=>{
   if($('search').value){$('search').value='';renderLibrary()}
   select(m,n??((m.splits[0]||1)-1));browse(false);
  };
  lib.append(b);
 };
 let group;
 for(const [m,n] of rows){
  const label=showFlags?'Flagged checkpoints':'Tier '+m.tier;
  if(group!==label){
   group=label;const h=document.createElement('h3');h.className='group upper';h.textContent=label;lib.append(h);
  }
  button(m,n);
 }
 if(!rows.length){
  const p=document.createElement('p');p.className='empty';
  p.textContent=query||!showFlags?'No matching maps.':"Flag a checkpoint with F or the flag button to keep it here for review.";
  lib.append(p);
 }
 const quantity=rows.reduce((s,[m])=>s+(showFlags?1:m.splits.length+1),0);
 const mapCount=new Set(rows.map(([m])=>m.id)).size;
 $('totals').innerHTML='<span>'+mapCount+' map'+(mapCount===1?'':'s')+'</span><span>'+quantity+(showFlags?' checkpoint':' timed split')+(quantity===1?'':'s')+'</span>';
 $('listBtn').querySelector('span').textContent=showFlags?'All maps':'Flagged checkpoints';
 $('totalFlags').textContent=showFlags?maps.length:flagged.size;
 $('copyFlags').hidden=!showFlags||!flagged.size;
 $('filters').hidden=showFlags;
 press('listBtn',showFlags);
 lib.scrollTop=scroll;
 highlight(reveal);
}
function highlight(reveal){
 if(!map)return;
 for(const b of $('library').querySelectorAll('button.chosen, button[data-id="'+map.id+'"]')){
  const on=Number(b.dataset.id)===map.id&&(b.dataset.mark===''||Number(b.dataset.mark)===index);
  b.classList.toggle('chosen',on);
  if(on){b.setAttribute('aria-current','true');if(reveal)b.scrollIntoView({block:'nearest'})}
  else b.removeAttribute('aria-current');
 }
}
function draw(){
 const m=map.marks[index],type=types[m.kind];
 const [shape,line]=m.views[camera===1?1:0],color=type[2];
 $('scene').style.setProperty('--type',color);
 $('symbol').innerHTML=icon(type[1]);
 $('type').innerHTML=icon(type[1])+type[0];
 $('photo').alt=map.map+' checkpoint '+(index+1)+', '+type[0]+(camera?' from a second angle':' seen from above');
 $('cut').hidden=camera!==0||!m.cut;
 const outside=!line.some(([x,y])=>x>0&&x<1200&&y>0&&y<696);
 $('trail').dataset.outside=outside?'yes':'no';
 $('trail').innerHTML=icon('path')+(outside?'Path in overview':line.length===1?'Replay contact':'Replay path');
 $('trail').title=outside?'Path outside this view. Click to see it in Overview.':'Toggle replay trace (R)';
 press('marker',marker);
 if(outside)$('trail').removeAttribute('aria-pressed');else press('trail',trail);
 let svg='';
 if(marker){
  const poly='<polygon points="'+shape.map(p=>p.join(',')).join(' ')+'" ';
  svg+='<g stroke-linejoin="round">'+poly+'fill="'+color+'" fill-opacity=".29" stroke="#071018" stroke-opacity=".85" stroke-width="10"/>'+poly+'fill="none" stroke="'+color+'" stroke-width="6.5"/>'+poly+'fill="none" stroke="#fff" stroke-opacity=".75" stroke-width="1.25"/></g>';
 }
 if(trail&&!outside){
  const [x,y]=line[line.length-1];
  let i=line.length-1;
  while(i>0&&Math.hypot(line[i][0]-x,line[i][1]-y)<28)i--;
  let feature='<circle cx="'+x+'" cy="'+y+'" r="7"/>';
  if(Math.hypot(line[i][0]-x,line[i][1]-y)>12){
   const angle=Math.atan2(y-line[i][1],x-line[i][0])*180/Math.PI;
   feature='<path transform="translate('+x+' '+y+') rotate('+angle+')" d="M3 0L-21 -10L-16 0L-21 10Z"/>';
  }
  const route='<polyline points="'+line.map(p=>p.join(',')).join(' ')+'" fill="none" ';
  svg+='<g stroke-linecap="round" stroke-linejoin="round">'+route+'stroke="#081017" stroke-opacity=".8" stroke-width="8"/>'+route+'stroke="white" stroke-width="4"/><g fill="white" stroke="#0a1119" stroke-width="2.7" paint-order="stroke">'+feature+'</g></g>';
 }
 $('marking').innerHTML=svg;
}
function buildStrip(){
 const strip=$('strip'),jump=$('jump');
 strip.replaceChildren();jump.replaceChildren();
 map.marks.forEach((s,n)=>{
  const b=document.createElement('button');b.className='thumb';
  const label='Checkpoint '+(n+1)+' · '+(s.name||types[s.kind][0])+' · '+clock(s.time);
  b.title=label;b.setAttribute('aria-label',label);
  const pts=s.views[0][0].map(p=>p.join(',')).join(' '),color=types[s.kind][2];
  b.innerHTML='<img loading="'+(n<10?'eager':'lazy')+'" alt=""><svg viewBox="0 0 1200 696" aria-hidden="true"><polygon points="'+pts+'" fill="'+color+'" fill-opacity=".44" stroke="'+color+'" stroke-width="14" stroke-linejoin="round"/></svg><span>'+two(n+1)+'<small>'+clock(s.time)+'</small></span><i class="dot" hidden></i>';
  b.firstChild.src=src(n,0);b.querySelector('i').hidden=!flagged.has(key(map,n));
  if(map.splits.includes(n+1))b.insertAdjacentHTML('beforeend','<em>S'+two(map.splits.indexOf(n+1)+1)+'</em>');
  b.onclick=()=>select(map,n);
  strip.append(b);jump.add(new Option(label,n));
 });
 strip.scrollLeft=0;
}
function centerThumb(){
 const b=$('strip').children[index],strip=$('strip');
 if(!b||focus)return;
 const rect=b.getBoundingClientRect(),area=strip.getBoundingClientRect();
 if(rect.right>area.right-2||rect.left<area.left-2)strip.scrollLeft+=rect.left-area.left+(rect.width-area.width)/2;
}
window.receiveSplit=(id,chunk)=>{
 if(requested?.m.id!==id)return;
 const {m,n,updateHash,finish}=requested;
 select(m,n,updateHash,finish,chunk);
};
function select(newMap,n,updateHash=true,finish=false,chunk=null){
 if(!newMap)return;
 const changed=newMap!==map;
 if(changed&&!chunk){
  const task=requested={m:newMap,n,updateHash,finish};
  const tag=document.createElement('script');
  document.querySelector('main').inert=true;
  tag.src='maps/'+newMap.id+'.js';
  tag.onload=tag.onerror=()=>{
   tag.remove();
   if(requested===task){
    requested=null;document.querySelector('main').inert=false;
    notice('Could not open '+newMap.map+'. Keep index.html beside the maps folder.');
   }
  };
  document.head.append(tag);
  return;
 }
 requested=null;
 document.querySelector('main').inert=false;
 if(changed&&map)map.marks.forEach(s=>delete s.views);
 map=newMap;index=Math.max(0,Math.min(map.marks.length-1,n));
 if(changed){
  media=chunk.images;
  paths=chunk.tracks;
  map.marks.forEach((s,j)=>Object.assign(s,chunk.views[j]));
  $('course').textContent='Tier '+map.tier+' · '+(map.isCurated?'Curated':'Draft');
  $('course').title='Main course · '+(map.needsCheck?'Review the route and marker coverage':'See the split notes for replay coverage');
  $('name').textContent=map.map;$('mode').textContent=map.mode;
  $('reference').textContent=map.inputs>1?'Unranked composite':'Unranked · single source';
  buildStrip();
  buildCourse();
 }
 const m=map.marks[index],last=map.marks.length;
 document.title=map.map+' #'+(index+1)+' · GOKZ';
 $('jump').value=index;
 $('current').textContent='Checkpoint '+two(index+1);
 $('count').textContent='/ '+two(last);
 $('landmark').textContent=m.name||'Checkpoint '+two(index+1);
 $('elapsed').textContent=clock(m.time);$('finish').textContent=clock(map.duration);
 $('elapsed').parentElement.firstElementChild.textContent=m.kind==='teleport arrival'?'At entry':'Elapsed';
 $('photo').src=src(index,camera===1?1:0);
 press('overview',!camera);press('player',camera===1);press('route',camera===2);
 draw();
 updateCourse(finish);
 press('flag',flagged.has(key(map,index)));
 for(const b of $('strip').children)b.removeAttribute('aria-current');
 $('strip').children[index].setAttribute('aria-current','true');
 for(const id of ['next','prev','nextZoom','backZoom'])$(id).disabled=last===1;
 highlight(changed);centerThumb();
 if(updateHash){
  const h='#'+key(map,index)+(camera===2?(finish?'/finish':'/route'):camera===1?'/player':'');
  if(location.hash!==h)history.replaceState(null,'',h);
 }
}
function restore(){
 const [name,n,angle]=location.hash.substring(1).split('/');
 const m=maps.find(m=>m.map===name)||maps.find(m=>m.map==='kz_beginnerblock_go')||maps[0];
 camera=angle==='player'?1:['route','finish'].includes(angle)?2:0;
 const initial=!name&&m.map==='kz_beginnerblock_go'?1:(m.splits[0]||1)-1;
 select(m,Number.isInteger(Number(n))&&Number(n)>0?Number(n)-1:initial,false,angle==='finish');
}
function step(d){select(map,(index+d+map.marks.length)%map.marks.length)}
function stepMap(d){
 const choices=[...$('library').querySelectorAll('button')];
 if(!choices.length)return;
 let pos=choices.findIndex(b=>b.hasAttribute('aria-current'));
 if(pos<0)pos=d>0?-1:0;
 choices[(pos+d+choices.length)%choices.length].click();
}
function setView(k){camera=k;select(map,index)}
function toggleFlag(){
 const id=key(map,index);
 if(flagged.has(id))flagged.delete(id);else flagged.add(id);
 let saved=true;
 try{localStorage.setItem(flagsKey,JSON.stringify([...flagged]))}catch{saved=false}
 $('strip').children[index].querySelector('i').hidden=!flagged.has(id);
 press('flag',flagged.has(id));renderLibrary();
 notice((flagged.has(id)?'Flagged ':'Unflagged ')+map.map+' #'+(index+1)+(saved?'':' · Current tab only'));
}
function browse(show){
 document.body.classList.toggle('browse',show);
 if(show){highlight(true);$('search').focus()}
 else $('search').blur();
}
function enlarge(){
 focus=!focus;document.body.classList.toggle('focus',focus);
 $('zoom').innerHTML=icon(focus?'close':'zoom');
 $('zoom').title=focus?'Exit expanded view (Esc)':'Expand view (Z)';
 $('zoom').setAttribute('aria-label',$('zoom').title);centerThumb();repaint();
}
async function copy(text){
 try{await navigator.clipboard.writeText(text);notice('Copied to clipboard')}
 catch{
  const area=document.createElement('textarea');area.value=text;document.body.append(area);
  area.select();let ok=false;
  try{ok=document.execCommand('copy')}catch{}
  area.remove();
  if(ok)notice('Copied to clipboard');else window.prompt('Copy selection',text);
 }
}
$('search').oninput=()=>{renderLibrary();$('library').scrollTop=0};
for(const id of ['tierFilter','reviewFilter'])$(id).onchange=()=>{
 renderLibrary();$('library').scrollTop=0;
};
$('search').onkeydown=e=>{if(e.key==='Enter')$('library').querySelector('button')?.click()};
$('listBtn').onclick=()=>{showFlags=!showFlags;$('search').value='';$('library').scrollTop=0;renderLibrary(true)};
$('copyFlags').onclick=()=>copy(orderedFlags().map(([m,n])=>m.map+' #'+(n+1)+' · '+(m.marks[n].name||types[m.marks[n].kind][0])+' · '+clock(m.marks[n].time)).join('\n'));
$('flag').onclick=toggleFlag;
$('why').onclick=()=>{
 const show=$('whyText').hidden;
 $('whyText').hidden=!show;
 $('why').setAttribute('aria-expanded',String(show));
 $('why').textContent=show?'Hide explanation':'Why these splits?';
};
$('jump').onchange=()=>{select(map,Number($('jump').value));$('jump').blur()};
$('next').onclick=$('nextZoom').onclick=()=>step(1);
$('prev').onclick=$('backZoom').onclick=()=>step(-1);
$('overview').onclick=()=>setView(0);$('player').onclick=()=>setView(1);
$('marker').onclick=()=>{marker=!marker;draw()};
$('trail').onclick=()=>{
 if($('trail').dataset.outside==='yes'){trail=true;setView(0)}
 else{trail=!trail;draw()}
};
$('openMaps').onclick=()=>browse(true);
$('closeMaps').onclick=$('shade').onclick=()=>browse(false);
$('zoom').onclick=enlarge;
$('frame').ondblclick=enlarge;
$('strip').onwheel=e=>{if(Math.abs(e.deltaY)>Math.abs(e.deltaX)&&$('strip').scrollWidth>$('strip').clientWidth){
 e.preventDefault();$('strip').scrollLeft+=Math.sign(e.deltaY)*$('strip').children[0].offsetWidth;
}};
window.addEventListener('keydown',e=>{
 if(e.ctrlKey||e.altKey||e.metaKey||e.isComposing)return;
 if(e.key==='Escape'){
  if(focus)enlarge();
  else if($('search').value){$('search').value='';renderLibrary(true)}
  else browse(false);
  return;
 }
 if(!map||requested||e.target.matches('input,select'))return;
 const actions={arrowleft:()=>step(-1),arrowright:()=>step(1),home:()=>select(map,0),end:()=>select(map,map.marks.length-1),v:()=>setView(camera===0?1:0),t:()=>setView(camera===2?0:2),m:()=>camera===2?$('compare').click():$('marker').click(),r:()=>camera!==2&&$('trail').click(),f:toggleFlag,z:enlarge,'/':()=>{if(focus)enlarge();browse(true);$('search').select()}};
 const act=e.key==='['?()=>stepSplit(-1):e.key===']'?()=>stepSplit(1):e.key==='j'?()=>stepMap(1):e.key==='k'?()=>stepMap(-1):actions[e.key.toLowerCase()];
 if(typeof act==='function'){e.preventDefault();act()}
});
window.addEventListener('hashchange',restore);
window.addEventListener('resize',centerThumb);
/*COURSE LOGIC*/
renderLibrary();restore();highlight(true);
})();
