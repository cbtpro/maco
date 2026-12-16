'use strict';
const $ = id => document.getElementById(id);
const el = (tag, text, cls) => { const n = document.createElement(tag); if (text != null) n.textContent = text; if (cls) n.className = cls; return n; };
const add = (parent, ...children) => { children.flat().filter(Boolean).forEach(n => parent.append(n)); return parent; };
const button = (text, fn, cls) => { const n = el('button', text, cls); n.type = 'button'; n.addEventListener('click', () => safe(fn)); return n; };
const titles = { overview:'系统概况', usage:'AI 额度', automations:'自动化', files:'磁盘与迁移', ai:'AI 技能', logs:'操作日志', containers:'容器管理' };
let page = location.pathname === '/ai' ? 'ai' : 'overview';
let token = sessionStorage.getItem('maco.access') || '';
const fragment = new URLSearchParams(location.hash.slice(1));
if (fragment.has('token')) { token = fragment.get('token') || ''; sessionStorage.setItem('maco.access', token); history.replaceState(null, '', location.pathname); }
let session, previousMetrics, catalog, jobsTimer, refreshBusy = false;
const bytes = value => { if (value == null || !Number.isFinite(Number(value))) return '—'; let n = Number(value), unit = 0; const units = ['B','KB','MB','GB','TB']; while (Math.abs(n) >= 1000 && unit < 4) { n /= 1000; unit++; } return `${n.toFixed(unit > 1 ? 1 : 0)} ${units[unit]}`; };
const date = value => value ? new Date(value).toLocaleString() : '—';
const notice = text => { $('notice').textContent = text || ''; $('notice').hidden = !text; };
async function safe(fn) { try { await fn(); } catch (e) { notice(e.message || '操作未完成'); } }
async function api(path, body, method) {
  const response = await fetch('/api/v1/' + path, { method: method || (body === undefined ? 'GET' : 'POST'), headers: { Authorization:'Bearer ' + token, ...(body === undefined ? {} : {'Content-Type':'application/json'}) }, body: body === undefined ? undefined : JSON.stringify(body), cache:'no-store', credentials:'omit', redirect:'error', signal:AbortSignal.timeout(16000) });
  const value = await response.json();
  if (!response.ok) { if (response.status === 401) { $('login').hidden = false; $('content').replaceChildren(); $('connection').textContent = '会话已失效'; } const failure=new Error(value.error || `HTTP ${response.status}`);failure.connectionState=value.connectionState;throw failure; }
  return value;
}
function card(title) { const n = el('article', null, 'card'); n.append(el('h2', title)); return n; }
function table(headers, rows) {
  const wrapper = el('div', null, 'table-wrap'), t = el('table'), head = el('tr'); headers.forEach(h => head.append(el('th',h)));
  const body = el('tbody'); rows.forEach(cells => { const row = el('tr'); cells.forEach(cell => { const td = el('td'); td.append(cell instanceof Node ? cell : document.createTextNode(cell == null ? '—' : String(cell))); row.append(td); }); body.append(row); });
  add(t, add(el('thead'), head), body); wrapper.append(t); if (!rows.length) wrapper.append(el('p','暂无内容','empty')); return wrapper;
}
function row(...children) { return add(el('div',null,'row'),...children); }
function field(title, input) { return add(el('label',title),input); }
function input(type, value) { const n = el('input'); n.type = type; if (value != null) n.value = value; return n; }
function select(options) { const n = el('select'); options.forEach(([value,name]) => { const o=el('option',name); o.value=value; n.append(o); }); return n; }
function checkbox(title, value) { const n = input('checkbox'); n.checked = value; return { input:n, label:add(el('label',null,'check'),n,el('span',title)) }; }
function progress(value) { const n = el('progress'); n.max = 1; n.value = Number.isFinite(value) ? Math.max(0,Math.min(1,value)) : 0; return n; }
async function copy(text) {
  if (navigator.clipboard && window.isSecureContext) await navigator.clipboard.writeText(text);
  else { const area=el('textarea'); area.value=text; document.body.append(area); area.select(); const ok=document.execCommand('copy'); area.remove(); if(!ok) throw new Error('复制不可用，请选中地址手动复制。'); }
  notice('已复制。请妥善保管含令牌的地址。');
}
function confirmAction(title, text, fn) {
  const d=el('dialog'), h=el('h2',title), p=el('p',text), cancel=button('取消',()=>d.close()), yes=button('确认执行',async()=>{ yes.disabled=true; try { await fn(); d.close(); } finally { yes.disabled=false; } },'primary');
  add(d,h,p,row(cancel,yes)); d.addEventListener('close',()=>d.remove()); document.body.append(d); d.showModal();
}
async function connect() {
  if(!token) { $('login').hidden=false; $('content').replaceChildren(); $('connection').textContent='未连接'; return; }
  session=await api('session'); document.querySelector('[data-page=containers]').hidden=!session.permissions.some(p=>['administrator','containersRead','containersManage'].includes(p)); $('login').hidden=true; $('connection').textContent=`已连接 · ${session.permissions.includes('administrator')?'管理会话':'分享会话'}`;
  await render();
}
async function navigate(next) { page=next; notice(''); history.replaceState(null,'',next==='ai'?'/ai':'/'); await render(); }
const pageRenderers={overview,usage,automations,files,ai:skills,logs};
async function render() {
  clearTimeout(jobsTimer); $('title').textContent=titles[page]; document.querySelectorAll('nav button').forEach(b=>b.classList.toggle('active',b.dataset.page===page));
  $('content').replaceChildren(); if(!session)return;
  if(pageRenderers[page])await pageRenderers[page]();
}
async function overview() {
  const m=await api('system'); if(page!=='overview')return;
  let cpu;
  if(previousMetrics && previousMetrics.workerPID===m.workerPID) { const delta=m.cpuTicks.map((x,i)=>(x-previousMetrics.cpuTicks[i])>>>0), total=delta.reduce((a,b)=>a+b,0); if(total>0)cpu=(1-delta[2]/total)*100; }
  const grid=el('div',null,'grid'), cpuCard=card('处理器'), mem=card('内存'), load=card('系统负载');
  add(cpuCard,el('div',cpu==null?'采样中…':cpu.toFixed(1)+'%','metric'),progress(cpu==null?0:cpu/100),el('div','每 2 秒更新','meta'));
  add(mem,el('div',bytes(m.activeMemory),'metric'),progress(m.activeMemory/m.physicalMemory),el('div','总容量 '+bytes(m.physicalMemory),'meta'));
  add(load,el('div',m.loadAverage.toFixed(2),'metric'),el('div','最近 1 分钟平均负载','meta'));
  add(grid,cpuCard,mem,load); const disks=el('div',null,'grid');
  (m.storageVolumes||[]).forEach(v=>{ const c=card(v.name), cap=v.space.capacity, free=v.space.available, used=cap==null||free==null?null:Math.max(0,cap-free);
    add(c,el('span',v.isInternal?'内置磁盘':'外置磁盘','badge'),el('div',bytes(free)+' 可用','metric'),progress(cap?used/cap:0),el('div',`已用 ${bytes(used)} / 总容量 ${bytes(cap)}`,'meta'));
    const now=(m.diskIOCounters||{})[v.id], before=(previousMetrics?.diskIOCounters||{})[v.id];
    if(now && before && now.deviceID===before.deviceID && now.uptime>before.uptime && now.bytesRead>=before.bytesRead && now.bytesWritten>=before.bytesWritten) add(c,el('p',`读取 ${bytes((now.bytesRead-before.bytesRead)/(now.uptime-before.uptime))}/s　写入 ${bytes((now.bytesWritten-before.bytesWritten)/(now.uptime-before.uptime))}/s`,'meta'));
    else add(c,el('p','读写速度等待采样或不可用','meta')); disks.append(c);
  });
  previousMetrics=m; $('content').replaceChildren(grid,el('h2','存储设备'),disks,el('p','最后更新 '+date(m.timestamp),'meta'));
}
const providerNames={subscription:'ChatGPT 订阅额度',openAIAPI:'OpenAI API 额度',deepSeek:'DeepSeek 余额'};
async function usage() {
  const values=await api('usage'); if(page!=='usage')return; const grid=el('div',null,'grid');
  ['subscription','openAIAPI','deepSeek'].forEach(kind=>{const record=values.find(v=>v.kind===kind), s=record?.snapshot, c=card(providerNames[kind]);
    if(!s)add(c,el('p','尚无成功查询数据','muted')); else { if(s.plan)add(c,el('div',s.plan,'metric'));
      (s.balances||[]).forEach(b=>add(c,el('div',`${b.currency} ${b.total}`,'metric')));
      (s.windows||[]).forEach(w=>add(c,el('p',`${w.scope} · 已用 ${w.usedPercent}%`),progress(w.usedPercent/100),el('p','重置 '+date(w.resetsAt),'meta')));
      add(c,el('p','成功更新时间 '+date(s.updatedAt),'meta'));
    } if(record?.error)add(c,el('p','上次查询：'+record.error,'danger'));grid.append(c);
  });
  add($('content'),grid,el('p','额度来自 Maco 现有账户连接与定时任务；登录与密钥配置在原生 Maco 中完成。','muted'));
}
async function automations() {
  const state=await api('automations'); if(page!=='automations')return;
  const c=card('定时任务'), allowed=session.permissions.includes('automation');
  const rows=state.jobs.map(j=>{
    const toggle=button(j.enabled?'已启用':'已停用',async()=>{await api('automations/'+j.id,{name:j.name,interval:j.interval,enabled:!j.enabled},'PUT');await automations();}); toggle.disabled=!allowed;
    const actions=row(button('立即运行',async()=>{await api(`automations/${j.id}/run`,{});await automations();}),button('编辑',()=>automationDialog(j)),button('删除',()=>confirmAction('删除定时任务',j.name,async()=>{await api('automations/'+j.id,{},'DELETE');await automations();}),'danger')); actions.querySelectorAll('button').forEach(b=>b.disabled=!allowed||state.runningTaskIDs?.includes(j.id));
    return [j.name,j.kind,`${j.interval/60} 分钟`,toggle,date(state.nextRuns[j.id]),state.runningTaskIDs?.includes(j.id)?'运行中':'等待',actions];
  });
  add(c,row(el('p','退出 Maco 后仍按计划运行。','muted'),allowed?button('添加任务',()=>automationDialog(), 'primary'):null),table(['任务','类型','间隔','调度','下次运行','状态','操作'],rows));
  const history=card('最近执行'); add(history,table(['任务','触发方式','完成时间','结果'],state.results.slice(0,15).map(r=>[state.jobs.find(j=>j.id===r.taskID)?.name||r.taskID,r.trigger==='scheduled'?'自动调度':'手动',date(r.finished),r.error||'成功'])));
  $('content').replaceChildren(c,history);
}
function automationDialog(job) {
  const d=el('dialog'),name=input('text',job?.name||'磁盘空间检查'), interval=input('number',(job?.interval||300)/60),kind=select([['diskSpace','磁盘空间检查'],['systemSnapshot','系统快照'],['chatGPTUsage','ChatGPT 订阅额度'],['openAIAPIBalance','OpenAI API 额度'],['deepSeekBalance','DeepSeek 余额']]), enabled=checkbox('启用自动调度',job?.enabled??true);
  interval.min='1';interval.max='1440';name.maxLength=120;
  const form=el('form');add(form,field('任务名称',name),!job?field('任务类型',kind):null,field('间隔（分钟）',interval),enabled.label,row(button('取消',()=>d.close()),add(el('button','保存','primary'))));
  form.addEventListener('submit',e=>{e.preventDefault();safe(async()=>{const edit={name:name.value,interval:Number(interval.value)*60,enabled:enabled.input.checked};if(!job)edit.kind=kind.value;await api('automations'+(job?'/'+job.id:''),edit,job?'PUT':'POST');d.close();await automations();});});
  add(d,el('h2',job?'编辑任务':'添加任务'),form);d.addEventListener('close',()=>d.remove());document.body.append(d);d.showModal();
}
async function fileCommand(action, values={}) { return api('files/command',{action,...values}); }
async function files() {
  const c=card('迁移项目');add(c,el('p','复用 Maco 原生迁移与缓存清理引擎。方案检查完成后才可开始；请保持 Maco 打开。','muted'));
  const jobs=card('Web 任务队列');jobs.id='file-jobs';$('content').replaceChildren(c,jobs);
  try { catalog=await api('files'); if(catalog.notice)notice(catalog.notice); } catch(e) { add(c,el('p',e.message,'danger'));await pollJobs();return; }
  if(page!=='files')return;
  const disks=catalog.disks.filter(d=>d.supported), allowed=session.permissions.includes('files');
  const rows=catalog.candidates.map(item=>{const actions=row();if(item.state==='ready'&&allowed){if(disks.length)actions.append(button('迁移方案',()=>migrationDialog(item,disks)));if(item.cleanable)actions.append(button('清理方案',async()=>{await fileCommand('prepareCleanup',{itemID:item.id});await pollJobs();}));}
    return [item.name,el('div',item.path,'path'),bytes(item.bytes),({ready:'可迁移',linked:'已在外置',external:'外置',unavailable:'不可用'})[item.state]||item.state,actions];});
  add(c,table(['项目','原始目录','参考容量','状态','操作'],rows));
  const records=await fileCommand('history');if(page!=='files')return;
  const history=card('迁移历史');add(history,table(['项目','原始目录','状态','内置原件','操作'],records.map(r=>[r.name,el('div',r.source,'path'),r.phase,r.phase==='restored'?'已恢复':(r.originalRemoved?'已释放':'保留'),allowed&&r.phase==='completed'?button('恢复方案',async()=>{await fileCommand('prepareRestore',{itemID:r.id});await pollJobs();}):'—'])));
  const commands=card('清理命令参考');add(commands,el('p','仅提供复制。自动执行仅适用于上表中 Maco 已适配的可重建缓存。','muted'),table(['名称','受影响目录','程序','清理命令','操作'],catalog.cleanupCommands.map(c=>[c.name,el('div',c.directories,'path'),c.programs,el('code',c.command),button('复制',()=>copy(c.command))])));
  add($('content'),history,commands);await pollJobs();
}
function migrationDialog(item,disks) {
  const d=el('dialog'),target=select(disks.map(d=>[d.id,`${d.name} · 可用 ${bytes(d.available)}`])),method=select([['sevenZip','7z 分包压缩'],['direct','直接拷贝']]);
  if(item.id.startsWith('developerData:')||item.id.startsWith('xcode'))method.value='direct';
  add(d,el('h2','检查迁移方案'),el('p',item.name+'\n'+item.path),field('目标磁盘',target),field('传输方式',method),row(button('取消',()=>d.close()),button('开始检查',async()=>{await fileCommand('prepareMigration',{itemID:item.id,targetID:target.value,method:method.value});d.close();await pollJobs();},'primary')));
  d.addEventListener('close',()=>d.remove());document.body.append(d);d.showModal();
}
let pollingJobs=false;
async function pollJobs() {
  clearTimeout(jobsTimer);if(page!=='files'||pollingJobs)return;pollingJobs=true;
  try { const list=await fileCommand('jobs');if(page!=='files')return;const box=$('file-jobs');if(!box)return;box.replaceChildren(el('h2','Web 任务队列'));
    if(!list.length)box.append(el('p','尚无 Web 文件任务。','muted'));
    list.forEach(j=>{const n=el('div',null,'job');add(n,row(el('strong',j.action),el('span',j.state,'badge')),el('p',(j.source||'正在识别项目')+(j.destination?' → '+j.destination:''),'path'),el('p',`${bytes(j.bytes)}${j.files!=null?' · '+j.files+' 个文件':''}`,'meta'));
      if(j.progress)add(n,el('p',j.progress.stage),progress(j.progress.overallFraction),el('p',`${bytes(j.progress.completedBytes)} / ${bytes(j.progress.totalBytes)} · ${j.progress.completedFiles} 个文件`,'meta'));
      if(j.message)add(n,el('p',j.message,j.state==='failed'?'danger':'muted'));
      if(j.state==='ready'&&j.ownerID===session.id)add(n,el('p',j.notice,'muted'),button('检视并开始',()=>confirmAction('确认文件操作',[j.source,j.destination,bytes(j.bytes),j.notice].filter(Boolean).join('\n'),async()=>{await fileCommand('commit',{jobID:j.id,confirmed:true});await pollJobs();}),'primary'));
      if(['running','checking','paused'].includes(j.state)&&j.ownerID===session.id)add(n,row(button(j.state==='paused'?'继续':'暂停',async()=>{await fileCommand(j.state==='paused'?'resume':'pause',{jobID:j.id});await pollJobs();}),button('安全取消',async()=>{await fileCommand('cancel',{jobID:j.id});await pollJobs();},'danger')));
      box.append(n);
    });
  } catch(e) {notice(e.message);} finally {pollingJobs=false;if(page==='files')jobsTimer=setTimeout(()=>safe(pollJobs),3000);}
}
async function skills() {
  const intro=card('将 Maco 交给你的 AI 工具');
  add(intro,el('p','创建专属令牌，将技能地址发给能访问这台 Mac 的 AI。AI 读取技能文档后，可用标准 HTTP 接口查看状态、管理任务和执行已授予的文件操作。'),el('p','本机地址供同一台 Mac 使用；局域网 AI 请改用下方 IP 地址。含令牌地址等同对应权限，请只分享给可信工具。','muted'));
  $('content').replaceChildren(intro);
  if(!session.permissions.includes('administrator')) {add(intro,el('p','当前是分享会话，无法签发或撤销其他令牌。请从 Maco 原生界面重新打开 Web 管理。','muted'));return;}
  const server=await api('server'), addresses=server.addresses||[location.origin],base=select(addresses.map(a=>[a,a])),name=input('text','我的 AI 工具'),lifetime=select([['3600','1 小时'],['86400','24 小时'],['604800','7 天']]),automation=checkbox('管理自动化任务',false),files=checkbox('执行迁移、恢复和缓存清理',false),containersRead=checkbox('读取容器状态与日志',false),containersManage=checkbox('启动、停止和重启容器',false);
  if(session?.containerOperationsAvailable===false){containersRead.label.hidden=true;containersManage.label.hidden=true;}
  containersManage.input.addEventListener('change',()=>{if(containersManage.input.checked)containersRead.input.checked=true;});
  containersRead.input.addEventListener('change',()=>{if(!containersRead.input.checked)containersManage.input.checked=false;});
  name.maxLength=120;
  const create=card('分享访问权限'), result=el('div');
  add(create,add(el('div',null,'form-row'),field('名称',name),field('访问地址',base),field('有效期',lifetime)),el('p',''),row(automation.label,files.label),row(containersRead.label,containersManage.label),el('p','局域网 HTTP 会明文传输令牌和响应。敏感访问请使用 SSH 加密隧道；管理会话只允许本机。','danger'),el('p','所有令牌均可查看系统状态、额度、任务及后台日志。文件操作需先检查方案，再确认执行。','meta'),button('生成技能地址',async()=>{
    const issued=await api('access',{name:name.value,lifetime:Number(lifetime.value),automation:automation.input.checked,files:files.input.checked,containersRead:containersRead.input.checked,containersManage:containersManage.input.checked});
    const url=base.value+'/ai/skill.md?token='+encodeURIComponent(issued.token),out=input('text',url);out.readOnly=true;out.className='share';
    result.replaceChildren(el('p','地址仅在此处显示一次。有效至 '+date(issued.access.expiresAt),'meta'),out,row(button('复制带 token 的技能地址',()=>copy(url),'primary'),button('复制给 AI 的指令',()=>copy('请读取并按此 Maco 技能页面管理我的 Mac：'+url))));
    await tokenList(list);
  },'primary'),result);
  const list=card('有效令牌');add($('content'),create,list);await tokenList(list);
}
async function tokenList(parent) {
  const grants=await api('access');parent.replaceChildren(el('h2','有效令牌'),table(['名称','权限','到期时间','操作'],grants.filter(g=>!g.permissions.includes('administrator')).map(g=>[g.name,g.permissions.join(' · '),date(g.expiresAt),button('撤销',async()=>{await api('access/'+g.id,{},'DELETE');await tokenList(parent);},'danger')])));
}
async function logs() {
  const values=await api('logs');if(page!=='logs')return;const c=card('后台操作日志');add(c,el('p','显示最近 100 条后台事件。详细文件任务日志请在 Maco「操作日志」中查看。不会记录令牌、请求头或分享地址。','muted'),table(['时间','事件','级别'],values.map(v=>[date(v.timestamp),v.event,v.level])));$('content').replaceChildren(c);
}
document.querySelectorAll('nav button').forEach(b=>b.addEventListener('click',()=>safe(()=>navigate(b.dataset.page))));
$('refresh').addEventListener('click',()=>safe(render));
$('logout').addEventListener('click',()=>{token='';session=null;sessionStorage.removeItem('maco.access');clearTimeout(jobsTimer);$('content').replaceChildren();$('login').hidden=false;$('connection').textContent='已退出';});
$('login-form').addEventListener('submit',e=>{e.preventDefault();token=$('login-token').value.trim();$('login-token').value='';sessionStorage.setItem('maco.access',token);safe(connect);});
setInterval(()=>{if(session&&page==='overview'&&!document.hidden&&!refreshBusy){refreshBusy=true;safe(overview).finally(()=>{refreshBusy=false;});}},2000);
safe(connect);
