let paths,active=0,ends=[],compare=true,heading=-.52,pitch=.77,magnify=1,panX=0,panY=0,gesture,screenDots=[],pending=0;
const canvas=$('drawing'),ctx=canvas.getContext('2d');
const duration=(t)=>t<60?t.toFixed(2)+' s':clock(t);
const endTick=i=>i<0?0:i===ends.length-1?map.ticks:map.marks[ends[i]-1].frame;
const seconds=i=>(endTick(i)-endTick(i-1))/128;
function stepSplit(direction){
 $('units').children[(active+direction+ends.length)%ends.length].click();
}
let playing=false,speed=4,stamp=0,animation=0,cursor=0,isolated=false,atFinish=false;
const playLabel=()=>map.unordered?'Play run':'Play S'+two(active+1);
function pauseSection(){
 playing=false;cancelAnimationFrame(animation);
 $('playSection').textContent=playLabel();
}
function playFrame(now){
 if(!playing)return;
 cursor=Math.min(endTick(active),cursor+Math.max(0,now-stamp)*speed*.128);
 stamp=now;$('scrub').value=Math.floor(cursor);repaint();
 if(Number($('scrub').value)>=endTick(active))pauseSection();
 else animation=requestAnimationFrame(playFrame);
}
$('playSection').onclick=()=>{
 if(playing){pauseSection();return}
 const t=Number($('scrub').value);
 if(t<endTick(active-1)||t>=endTick(active))$('scrub').value=endTick(active-1);
 playing=true;cursor=Number($('scrub').value);stamp=performance.now();$('playSection').textContent='Pause';
 animation=requestAnimationFrame(playFrame);
};
$('speed').onclick=()=>{
 speed=speed===4?10:speed===10?1:4;
 $('speed').textContent=speed+'×';
};
document.addEventListener('visibilitychange',()=>{if(document.hidden&&playing)pauseSection()});
function revealSplit(){
 const b=$('units').children[active];
 if(!b||focus)return;
 const box=b.getBoundingClientRect(),rail=$('units').getBoundingClientRect();
 if(box.right>rail.right||box.left<rail.left)$('units').scrollLeft+=box.left-rail.left+(box.width-rail.width)/2;
}
$('units').onwheel=e=>{
 const rail=$('units');
 if(Math.abs(e.deltaY)>Math.abs(e.deltaX)&&rail.scrollWidth>rail.clientWidth){
  e.preventDefault();rail.scrollLeft+=Math.sign(e.deltaY)*rail.firstChild.offsetWidth;
 }
};
function repaint(){
 if(camera!==2||pending)return;
 pending=requestAnimationFrame(()=>{pending=0;if(camera===2)paint()});
}
function resetCamera(){
 heading=-.47;pitch=.82;magnify=1;panX=0;panY=0;repaint();
}
function buildCourse(){
 compare=true;isolated=false;resetCamera();
 ends=[...map.splits,map.marks.length+1];
 $('units').replaceChildren();
 $('sectionCount').textContent=map.unordered?'Free order':ends.length+' timed split'+(ends.length===1?'':'s');
 $('whyText').textContent=map.notes;
 ends.forEach((cp,i)=>{
  const finish=i===ends.length-1,when=endTick(i)/128;
  const btn=document.createElement('button');
  const place=finish?'Finish':map.marks[cp-1].name||'Checkpoint '+two(cp);
  btn.innerHTML='<span class="timeRow"><b>'+(map.unordered?'Full run':'S'+two(i+1))+'</b><small>'+duration(seconds(i))+'</small></span><span class="endName"></span>';
  btn.lastChild.textContent=place;
  btn.title=(finish?'Finish':place+' · CP '+two(cp))+' · '+clock(when)+' · '+seconds(i).toFixed(2)+' s';
  if(!finish&&map.hits)btn.title+=' · '+map.hits[i]+' of '+map.total+' sampled runs';
  btn.setAttribute('aria-label','Split '+(i+1)+' · '+btn.title);
  btn.onclick=()=>{
   if(finish){camera=2;select(map,map.marks.length-1,true,true)}
   else select(map,cp-1);
  };
  $('units').appendChild(btn);
 });
 $('routeTitle').textContent=(map.inputs>1?'Composite ':'Single source ')+map.mode+' · '+clock(map.duration)+' · '+map.resets+' reset'+(map.resets===1?'':'s')+' retained';
 $('routeNote').textContent=map.notes;
 $('compare').textContent=map.otherLabel?'Compare '+map.otherMode+' '+clock(map.otherDuration):'';
 $('compare').title=map.otherLabel||'';
 press('compare',true);
}
function updateCourse(finish){
 atFinish=finish;
 const on=camera===2,cp=index+1;
 const previous=active;
 active=finish?ends.length-1:ends.findIndex(n=>n>=cp);
 if(isolated&&previous!==active)resetCamera();
 pauseSection();
 const boundary=map.splits.includes(cp);
 $('coverage').textContent=boundary&&map.hits?map.hits[active]+' of '+map.total+' runs hit this marker':'';
 $('coverage').classList.toggle('partial',!!(boundary&&map.hits&&map.hits[active]<map.total));
 $('boundary').textContent=map.unordered?'Any order':finish?'At finish':boundary?'Ends S'+two(active+1):'Practice';
 $('sectionTime').parentElement.firstElementChild.textContent=map.unordered?'Full run':'Split '+two(active+1);
 $('sectionTime').textContent=duration(seconds(active));
 $('legend').textContent=on?(map.otherLabel&&compare?'Teal route · Orange comparison':'Teal route · White position'):map.unordered?'One possible order':map.mode+' · '+map.inputs+' source replay'+(map.inputs===1?'':'s')+' · '+clock(map.duration);
 for(const [i,el] of [...$('units').children].entries())el.setAttribute('aria-pressed',String(i===active));
 revealSplit();
 document.body.classList.toggle('showRoute',on);
 $('frame').classList.toggle('inRoute',on);
 for(const id of ['drawing','routeTools','recenter','routeInfo'])$(id).hidden=!on;
 $('photo').hidden=on;$('marking').toggleAttribute('hidden',on);
 $('compare').hidden=!on||!map.otherLabel||isolated;
 $('isolate').hidden=!on||ends.length===1;
 $('isolate').textContent=isolated?'Full map':'Fit split';
 if(on){
  const first=active?map.marks[ends[active-1]-1].name||'CP '+two(ends[active-1]):'Start';
  const last=active===ends.length-1?'Finish':map.marks[ends[active]-1].name||'CP '+two(ends[active]);
  $('routeRange').textContent=(map.unordered?'Full run':'Split '+two(active+1))+' · '+first+' → '+last+' · '+clock(endTick(active-1)/128)+' – '+clock(endTick(active)/128)+' · '+seconds(active).toFixed(2)+' s';
  if(isolated)$('legend').textContent='Split '+two(active+1)+' · White position';
  $('scrub').min=isolated?endTick(active-1):0;
  $('scrub').max=isolated?endTick(active):map.ticks;
  $('scrub').value=finish?map.ticks:map.marks[index].frame;
  repaint();
 }
}
function paint(){
 const W=canvas.clientWidth,H=canvas.clientHeight;if(!W||!H)return;
 const scale=Math.min(2,window.devicePixelRatio||1);
 if(canvas.width!==Math.round(W*scale)||canvas.height!==Math.round(H*scale)){canvas.width=Math.round(W*scale);canvas.height=Math.round(H*scale)}
 ctx.setTransform(scale,0,0,scale,0,0);ctx.clearRect(0,0,W,H);
 const start=endTick(active-1),stop=endTick(active);
 const full=isolated?paths[0].filter(p=>Math.abs(p[3])>=start&&Math.abs(p[3])<=stop):paths[0];
 const other=isolated?[]:paths[1],small=W<600;
 const cosine=Math.cos(heading),sine=Math.sin(heading),rise=Math.sin(pitch),fall=Math.cos(pitch);
 function projectPoint(p){return [p[0]*cosine-p[1]*sine,-(p[0]*sine+p[1]*cosine)*rise-p[2]*fall]}
 const projected=full.map(projectPoint),alt=other.map(projectPoint);
 let left=Infinity,top=Infinity,right=-Infinity,bottom=-Infinity;
 for(const arr of [projected,alt])for(const [x,y] of arr){
  left=Math.min(left,x);right=Math.max(right,x);top=Math.min(top,y);bottom=Math.max(bottom,y);
 }
 const ratio=Math.min((W-(small?44:120))/Math.max(1,right-left),(H-(small?103:171))/Math.max(1,bottom-top))*magnify;
 const point=p=>[(p[0]-(left+right)/2)*ratio+W*.5+panX,(p[1]-(top+bottom)/2)*ratio+H*.5+panY];
 ctx.lineCap=ctx.lineJoin='round';
 const pts=projected.map(point),altPts=alt.map(point);
 function trace(data,xy,color,width,section=false){
  ctx.beginPath();let fresh=true;
  for(let i=0;i<xy.length;i++){
   const tick=data[i][3];
   if(section&&(Math.abs(tick)<start||Math.abs(tick)>stop)){fresh=true;continue}
   const [x,y]=xy[i];
   if(fresh||tick<0)ctx.moveTo(x,y);else ctx.lineTo(x,y);
   fresh=false;
  }
  ctx.strokeStyle=color;ctx.lineWidth=width;ctx.stroke();
 }
 trace(full,pts,'#4da499',small?1:1.75);
 trace(full,pts,'#5fffd9',small?2:3.3,true);
 if(compare&&other.length){
  ctx.setLineDash([6,3]);trace(other,altPts,'#ffb156',small?1.3:2.1);ctx.setLineDash([]);
 }
 function dot([x,y],size,color){
  ctx.fillStyle=color;ctx.strokeStyle='#07181f';ctx.lineWidth=1.5;
  ctx.beginPath();ctx.arc(x,y,size,0,Math.PI*2);ctx.fill();ctx.stroke();
 }
 function label([x,y],caption,color,dy){
  ctx.font=(small?'10':'12')+'px Segoe UI';ctx.textAlign='center';ctx.textBaseline='middle';
  const w=ctx.measureText(caption).width+14;
  x=Math.max(w/2+3,Math.min(W-w/2-3,x));y+=dy;
  ctx.fillStyle='#0b1318ed';ctx.fillRect(x-w/2,y-9,w,18);ctx.fillStyle=color;ctx.fillText(caption,x,y);
 }
 screenDots=map.marks.map(m=>isolated&&(m.frame<start||m.frame>stop)?[-1e6,-1e6]:point(projectPoint(m.point)));
 screenDots.forEach((p,n)=>{if(p[0]>-1e5)dot(p,map.splits.includes(n+1)?4.5:2.8,map.splits.includes(n+1)?'#ffde87':'#ace0df')});
 const t=Number($('scrub').value);
 let lo=0,hi=full.length;
 while(lo+1<hi){
  const k=Math.floor((lo+hi)/2);
  if(Math.abs(full[k][3])<=t)lo=k;else hi=k;
 }
 let current=pts[lo];
 if(hi<full.length&&full[hi][3]>0){
  const a=Math.abs(full[lo][3]),w=(t-a)/(full[hi][3]-a);
  current=current.map((v,k)=>v+(pts[hi][k]-v)*w);
 }
 const first=pts[0],last=pts.at(-1);
 dot(first,5,'#81f1b1');dot(last,5,'#ff909b');
 const from=isolated&&active?'CP '+two(ends[active-1]):'Start';
 const to=isolated&&active<ends.length-1?'CP '+two(ends[active]):'Finish';
 const selected=screenDots[index];
 const close=Math.hypot(first[0]-selected[0],first[1]-selected[1])<48&&!isolated&&!atFinish;
 label(first,from,'#93ffdb',close?-39:-15);label(last,to,'#ffbcc4',15);
 if(!atFinish&&!(isolated&&map.marks[index].frame===stop)&&selected[0]>0&&selected[0]<W&&selected[1]>0&&selected[1]<H){
  dot(selected,6.5,'#ffda78');label(selected,'CP '+two(index+1),'#ffdf84',-18);
 }
 dot(current,5.5,'#fff');
 $('at').textContent=clock(t/128);
}
function zoomBy(factor,x=canvas.clientWidth/2,y=canvas.clientHeight/2){
 const next=Math.max(.5,Math.min(25,magnify*factor));
 panX+=(x-canvas.clientWidth/2-panX)*(1-next/magnify);
 panY+=(y-canvas.clientHeight/2-panY)*(1-next/magnify);
 magnify=next;repaint();
}
canvas.onpointerdown=e=>{
 canvas.setPointerCapture(e.pointerId);
 gesture=[e.clientX,e.clientY,heading,pitch,panX,panY,e.shiftKey||e.button===1];
};
canvas.onpointermove=e=>{
 if(!gesture)return;
 const [x,y,yaw,angle,a,b,pan]=gesture;
 const dx=e.clientX-x,dy=e.clientY-y;
 if(pan){panX=a+dx;panY=b+dy}
 else{heading=yaw+dx*.009;pitch=Math.max(-1.57,Math.min(1.57,angle+dy*.009))}
 repaint();
};
canvas.onpointerup=e=>{
 if(gesture&&Math.hypot(e.clientX-gesture[0],e.clientY-gesture[1])<5){
  const dst=screenDots.map(p=>Math.hypot(p[0]-e.offsetX,p[1]-e.offsetY));
  const nearest=Math.min(...dst);
  if(nearest<15)select(map,dst.indexOf(nearest));
 }
 gesture=null;
};
canvas.onpointercancel=()=>gesture=null;
canvas.onwheel=e=>{e.preventDefault();zoomBy(e.deltaY>0?.83:1.2,e.offsetX,e.offsetY)};
$('plus').onclick=()=>zoomBy(1.3);$('minus').onclick=()=>zoomBy(1/1.3);
$('route').onclick=()=>setView(2);$('recenter').onclick=resetCamera;
$('isolate').onclick=()=>{
 const tick=Number($('scrub').value);
 isolated=!isolated;resetCamera();
 updateCourse(atFinish);
 if(tick>=Number($('scrub').min)&&tick<=Number($('scrub').max))$('scrub').value=tick;
};
$('compare').onclick=()=>{
 if(!map.otherLabel)return;
 compare=!compare;press('compare',compare);
 $('legend').textContent=compare?'Teal route · Orange comparison':'Teal route · White position';
 repaint();
};
$('scrub').oninput=()=>{pauseSection();repaint()};
window.addEventListener('resize',()=>{revealSplit();repaint()});
