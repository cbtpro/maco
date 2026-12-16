'use strict';
const containerState={id:'',environments:[],snapshot:null,selection:new Set(),tab:'containers',jobs:[],space:null,preview:null,log:null,logID:null,search:'',logSearch:'',timer:null,inflight:false,generation:0,autoRefresh:true,connectionState:"unknown"};
const containerNames={start:'启动',stop:'停止',restart:'重启'};
const containerCategory={Images:'镜像',Containers:'容器可写层','Local Volumes':'数据卷','Build Cache':'构建缓存'};
const cq=(action,values={})=>api('containers/query',{action,...values});
const canManageContainers=()=>containerState.connectionState==='ready' && session?.permissions.some(p=>['administrator','containersManage'].includes(p));
function containerIssues(c){const a=[];if(c.oomKilled)a.push('内存不足被终止');if(c.health==='unhealthy')a.push('健康检查失败');if(c.state==='restarting')a.push('反复重启');if(c.state==='exited'&&c.exitCode)a.push('退出码 '+c.exitCode);if(c.restartCount>3)a.push('累计重启 '+c.restartCount+' 次');return a;}
function containerUUID(){const a=new Uint8Array(16);crypto.getRandomValues(a);a[6]=(a[6]&15)|64;a[8]=(a[8]&63)|128;const h=Array.from(a,x=>x.toString(16).padStart(2,'0')).join('');return h.slice(0,8)+'-'+h.slice(8,12)+'-'+h.slice(12,16)+'-'+h.slice(16,20)+'-'+h.slice(20);}
async function containerPage(){
  clearTimeout(containerState.timer);
  if(session?.containerOperationsAvailable===false){const info=card('App Store 版本说明');add(info,el('p',session.containerUnavailableReason));$('content').replaceChildren(info);return;}
  if(!session.permissions.some(p=>['administrator','containersRead','containersManage'].includes(p)))throw new Error('当前令牌未获容器读取权限。');
  containerState.connectionState='checking';
  let response;try{response=await cq('environments');}catch(e){containerState.connectionState=e.connectionState||'unavailable';const info=card('容器连接状态');add(info,el('p',containerConnectionTitle()),el('p',e.message,'danger'),button('重新检测',containerPage));$('content').replaceChildren(info);return;}if(page!=='containers')return;
  containerState.environments=response.environments||[];
  if(!containerState.environments.some(e=>e.id===containerState.id))containerState.id=(containerState.environments.find(e=>e.isLocal&&e.isCurrent)||containerState.environments.find(e=>e.isLocal)||containerState.environments[0])?.id||'';
  drawContainers();await refreshContainers();
}
function containerConnectionTitle(){return ({unknown:'尚未检测容器引擎',checking:'正在检测容器引擎',ready:'容器引擎已连接',notRunning:'容器引擎尚未就绪，请打开 Docker Desktop / OrbStack 后重试',permissionRequired:'容器目录访问未获授权',sandboxDenied:'系统拒绝连接本地套接字：与引擎未启动不同，目录授权不一定能解除沙盒限制',clientMissing:'未找到容器客户端',remoteOnly:'远程连接仅供识别',unavailable:'容器引擎暂不可达'})[containerState.connectionState]||'容器引擎暂不可达';}
function containerEnvironment(){return containerState.environments.find(e=>e.id===containerState.id);}
async function refreshContainers(){
  clearTimeout(containerState.timer);if(page!=='containers'||containerState.inflight)return;containerState.inflight=true;
  const generation=containerState.generation,id=containerState.id;
  try{
    const result=await cq('jobs');if(page!=='containers'||generation!==containerState.generation)return;containerState.jobs=result.jobs||[];
    if(['containers','projects'].includes(containerState.tab)&&containerEnvironment()?.isLocal){const result=await cq('snapshot',{environmentID:id,includeMetrics:true});if(page!=='containers'||generation!==containerState.generation)return;containerState.snapshot=result.snapshot;containerState.connectionState=result.snapshot?"ready":"unavailable";}
    if(containerState.tab==='logs'&&containerState.logID){const result=await cq('logs',{environmentID:id,containerID:containerState.logID});if(page!=='containers'||generation!==containerState.generation)return;containerState.log=result.log;}
    if(!document.activeElement?.matches('input,select,textarea')&&!document.querySelector('dialog[open]'))drawContainerBody();
  }catch(e){if(generation===containerState.generation){containerState.connectionState=e.connectionState||"unavailable";notice(e.message);drawContainers();}}
  finally{const status=$('container-connection-state');if(status)status.textContent=containerConnectionTitle();containerState.inflight=false;if(page==='containers'&&containerState.autoRefresh)containerState.timer=setTimeout(()=>safe(refreshContainers),containerState.tab==='jobs'?2000:5000);}
}
function drawContainers(){
  const header=card('容器环境'), picker=select(containerState.environments.map(e=>[e.id,e.kind+' · '+e.name]));picker.value=containerState.id;
  picker.addEventListener('change',()=>safe(async()=>{
    containerState.generation++;containerState.connectionState='checking';containerState.id=picker.value;containerState.snapshot=null;containerState.space=null;containerState.preview=null;containerState.log=null;containerState.logID=null;containerState.selection.clear();
    drawContainers();if(containerState.inflight){containerState.timer=setTimeout(()=>safe(refreshContainers),500);}else await refreshContainers();
  }));
  const auto=checkbox('自动刷新',containerState.autoRefresh);auto.input.addEventListener('change',()=>{containerState.autoRefresh=auto.input.checked;if(containerState.autoRefresh)safe(refreshContainers);else clearTimeout(containerState.timer);});
  const environment=containerEnvironment();add(header,row(field('所选连接',picker),auto.label,el('span',environment?.isLocal?'本地':'远程 · 仅识别','badge'),button('重新识别',containerPage)),el('p',environment?.endpoint||'未发现连接','meta'),environment?.message?el('p',environment.message,'muted'):null);
  const status=el('p',containerConnectionTitle(),'meta');status.id='container-connection-state';add(header,status);
  const tabs=row(...[['containers','容器'],['projects','项目'],['space','空间分析'],['jobs','操作任务']].map(([id,name])=>button(name,async()=>{containerState.tab=id;drawContainerBody();if(id==='space'&&!containerState.space)await containerSpace(false);},containerState.tab===id?'primary':'')));
  const body=el('div');body.id='container-body';$('content').replaceChildren(header,tabs,body);drawContainerBody();
}
function selectedContainers(){return (containerState.snapshot?.containers||[]).filter(c=>containerState.selection.has(c.id));}
function filterContainers(values){const q=containerState.search.toLocaleLowerCase();return q?values.filter(c=>[c.name,c.project,c.service,c.image,c.ports,c.id].some(v=>(v||'').toLocaleLowerCase().includes(q))):values;}
function containerActions(values,project){
  return row(...['start','stop','restart'].map(action=>{const b=button(containerNames[action],()=>containerOperation(action,values,project));b.disabled=!canManageContainers()||!values.length||values.length>50||containerState.jobs.some(j=>['queued','running'].includes(j.state));return b;}));
}
function drawContainerBody(){
  const body=$('container-body');if(!body||page!=='containers')return;
  body.replaceChildren();
  if(containerState.tab==='jobs'){drawContainerJobs(body);return;}
  if(containerState.tab==='logs'){drawContainerLogs(body);return;}
  if(containerState.tab==='space'){drawContainerSpace(body);return;}
  const values=containerState.snapshot?.containers||[],metrics=containerState.snapshot?.metrics||[],c=card(containerState.tab==='projects'?'Compose 项目':'容器列表');
  const search=input('search',containerState.search);search.placeholder='搜索名称、项目、镜像或端口';search.setAttribute('aria-label','搜索容器');
  const searchForm=el('form');add(searchForm,row(search,add(el('button','搜索'))));searchForm.addEventListener('submit',e=>{e.preventDefault();containerState.search=search.value;drawContainerBody();});
  add(c,row(searchForm,containerState.tab==='containers'?containerActions(selectedContainers()):null));
  if(containerState.tab==='projects'){
    const names=new Set(filterContainers(values).map(c=>c.project).filter(Boolean));
    const rows=Array.from(names).sort().map(name=>{const group=values.filter(c=>c.project===name),samples=metrics.filter(m=>group.some(c=>c.id===m.id));return [name,group.filter(c=>c.state==='running').length+' / '+group.length,samples.reduce((v,m)=>v+(m.cpuPercent||0),0).toFixed(1)+'%',bytes(samples.reduce((v,m)=>v+(m.memoryBytes||0),0)),group.filter(c=>containerIssues(c).length).length,containerActions(group,name)];});
    add(c,table(['项目','运行 / 总数','CPU','内存','异常','操作'],rows));
  }else{
    const rows=filterContainers(values).map(v=>{const check=input('checkbox');check.checked=containerState.selection.has(v.id);check.setAttribute('aria-label','选择 '+v.name);check.addEventListener('change',()=>{if(check.checked)containerState.selection.add(v.id);else containerState.selection.delete(v.id);drawContainerBody();});const m=metrics.find(m=>m.id===v.id);
      const detail=row(button('详情',()=>containerDetail(v)),button('日志',async()=>{containerState.tab='logs';containerState.logID=v.id;containerState.log=null;drawContainerBody();await refreshContainers();}));
      return [check,v.name,v.project||'独立容器',v.health?v.state+' · '+v.health:v.state,m?.cpuPercent==null?'—':m.cpuPercent.toFixed(1)+'%',bytes(m?.memoryBytes),el('div',v.ports,'path'),v.image,containerIssues(v).join(' · ')||'—',detail];});
    add(c,table(['选择','名称','项目','状态','CPU','内存','端口','镜像','诊断','查看'],rows));
  }
  if(containerState.snapshot)add(c,el('p',`最后更新 ${date(containerState.snapshot.updatedAt)} · 每 5 秒刷新`,'meta'),...(containerState.snapshot.warnings||[]).map(w=>el('p',w,'muted')));
  body.append(c);
}
function containerDetail(value){
  const d=el('dialog');add(d,el('h2',value.name),el('p',value.status),el('code',value.id),el('p','重启次数：'+(value.restartCount??'—')),...containerIssues(value).map(i=>el('p',i,'danger')));
  add(d,table(['类型','来源','容器目录','权限'],value.mounts.map(m=>[m.type,el('div',m.source,'path'),el('div',m.destination,'path'),m.readOnly?'只读':'读写'])),button('关闭',()=>d.close()));d.addEventListener('close',()=>d.remove());document.body.append(d);d.showModal();
}
function containerOperation(action,values,project){
  const environment=containerEnvironment();if(!environment||!values.length)return;
  const operationID=containerUUID(),ids=values.map(v=>v.id);
  confirmAction('确认容器操作',`${environment.kind} · ${environment.name}\n${containerNames[action]} ${ids.length} 个容器\n${values.map(v=>v.name).join('\n')}\n停止或重启会中断这些服务；保留数据卷和容器文件。`,async()=>{
    const response=await cq('lifecycle',{environmentID:environment.id,containerIDs:ids,project:project||null,lifecycle:action,operationID,confirmed:true});
    containerState.jobs=response.jobs||[];containerState.tab='jobs';drawContainers();await refreshContainers();
  });
}
function drawContainerJobs(parent){
  const c=card('操作任务');if(!containerState.jobs.length)c.append(el('p','暂无容器操作任务','muted'));
  containerState.jobs.forEach(j=>{const node=el('div',null,'job');add(node,row(el('strong',containerNames[j.action]||j.action),el('span',j.state,'badge'),el('span',date(j.createdAt),'meta')),progress(j.completed/Math.max(1,j.containerIDs.length)),el('p',`${j.completed} / ${j.containerIDs.length} 个容器`,'meta'),table(['容器 ID','结果'],j.results.map(r=>[r.containerID.slice(0,12),el('span',r.message,r.succeeded?'status':'danger')])));
    if(j.state==='interrupted')node.append(el('p','辅助程序中断，请检查实际容器状态后重新操作，不会自动重放。','danger'));c.append(node);
  });parent.append(c);
}
function drawContainerLogs(parent){
  const value=containerState.snapshot?.containers.find(c=>c.id===containerState.logID),c=card('容器日志 · '+(value?.name||containerState.logID||'')),search=input('search',containerState.logSearch);search.setAttribute('aria-label','搜索日志');search.placeholder='搜索日志';
  const text=()=>{const raw=containerState.log?.text||'';return containerState.logSearch?raw.split('\n').filter(v=>v.toLocaleLowerCase().includes(containerState.logSearch.toLocaleLowerCase())).join('\n'):raw;};
  const form=el('form');add(form,row(search,add(el('button','搜索'))));form.addEventListener('submit',e=>{e.preventDefault();containerState.logSearch=search.value;drawContainerBody();});
  const download=()=>{const blob=new Blob([text()],{type:'text/plain;charset=utf-8'}),url=URL.createObjectURL(blob),a=el('a');a.href=url;a.download='container.log';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};
  add(c,row(form,button('复制日志',()=>copy(text())),button('导出日志',download)),el('p','最近 1000 行，最多 256 KiB，每 5 秒刷新；日志可能包含业务敏感信息。','meta'),el('pre',text()||'暂无日志'));parent.append(c);
}
async function containerSpace(preview){
  const generation=containerState.generation,id=containerState.id;
  const response=await cq(preview?'cleanupPreview':'space',{environmentID:id});if(page!=='containers'||generation!==containerState.generation)return;
  if(preview)containerState.preview=response.preview;else containerState.space=response.space;drawContainerBody();
}
function drawContainerSpace(parent){
  const c=card('空间分析');add(c,row(button('分析空间',()=>containerSpace(false)),button('清理预览',()=>containerSpace(true))));const s=containerState.space;
  if(s){add(c,table(['类型','总数','使用中','逻辑用量','预计可回收'],s.categories.map(v=>[containerCategory[v.name]||v.name,v.totalCount,v.activeCount,bytes(v.bytes),bytes(v.reclaimableBytes)])));
    if(s.diskImage)add(c,el('h3','宿主磁盘映像'),el('p',s.diskImage.path,'path'),el('p',`逻辑大小 ${bytes(s.diskImage.logicalBytes)} · 实际占盘 ${bytes(s.diskImage.allocatedBytes)}`));
    s.notices.forEach(n=>c.append(el('p',n,'muted')));
  }
  const p=containerState.preview;if(p){add(c,el('h3','仅预览，不执行删除'),el('p',`保留 ${p.retainedVolumeCount} 个数据卷`,'status'),table(['候选对象','类型','项目','影响'],p.candidates.map(v=>[v.name,v.category,v.project||'—',v.reason])),...p.notices.map(n=>el('p',n,'muted')));}
  parent.append(c);
}
pageRenderers.containers=containerPage;
