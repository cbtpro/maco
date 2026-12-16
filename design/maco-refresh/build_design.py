#!/usr/bin/env python3
"""Build editable Sketch interchange + SVG previews from one small scene graph.

No production application state is read. All measurements and rows are design data.
Requires the official Sketch JSON schemas for validation (see README).
"""
from __future__ import annotations
import copy, html, json, math, os, sys, uuid, zipfile
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parent
TOOLS = Path(os.environ.get('MACO_DESIGN_TOOLS', '/Volumes/WD_BLACK/.maco-codex-validation/2026-12-15/design-tools'))
SCHEMA = TOOLS / 'node_modules/@sketch-hq/sketch-file-format/dist'
OUT = Path(os.environ.get('MACO_DESIGN_OUT', str(ROOT / 'output')))
BASENAME = os.environ.get('MACO_DESIGN_FILE', 'Maco-Quiet-Utility')
OUT.mkdir(parents=True, exist_ok=True)
LIGHT = dict(bg='#F3F4F1', card='#FCFCFA', text='#171B19', sub='#737970', line='#E0E4DC', soft='#EAEDE6', blue='#285DEB', blueSoft='#EAF0FF', green='#237B57', greenSoft='#E9F4EC', amber='#996126', amberSoft='#FFF1DC', rose='#A44D71', roseSoft='#FBEAF0', nav='#242925')
DARK = dict(bg='#171C1C', card='#202727', text='#F0F3EC', sub='#ABB4AB', line='#37413C', soft='#2C3531', blue='#8DAAFF', blueSoft='#28394D', green='#9CDAB9', greenSoft='#273D32', amber='#EBC28B', amberSoft='#443A2A', rose='#EEA4BF', roseSoft='#442D37', nav='#EAF0E7')
ARTS=[]

def uid(value): return str(uuid.uuid5(uuid.NAMESPACE_URL, 'maco-design-v1/'+value)).upper()

class Board:
    def __init__(self, slug, title, section='overview', dark=False, shell=True, subtitle='', page='02 · 产品界面'):
        self.slug,self.title,self.section,self.page=slug,title,section,page
        self.c=DARK.copy() if dark else LIGHT.copy()
        self.root=dict(type='artboard',name=title,x=0,y=0,w=1440,h=1000,children=[],slug=slug)
        self.stack=[self.root];self.n=0
        if shell: self.shell(subtitle)
        ARTS.append(self)
    def add(self,t,name,x,y,w,h,**kw):
        self.n+=1
        o=dict(type=t,name=name,x=x,y=y,w=w,h=h,id=uid(self.slug+'/'+str(self.n)),**kw)
        self.stack[-1]['children'].append(o);return o
    def rect(self,x,y,w,h,fill=None,r=0,stroke=None,name='Surface',gradient=None):
        return self.add('rect',name,x,y,w,h,fill=fill or self.c['card'],r=r,stroke=stroke,gradient=gradient)
    def text(self,x,y,s,size=14,color=None,w=None,h=None,weight='regular',name=None,align='left'):
        return self.add('text',name or s,x,y,w or max(20,len(s)*size*.9),h or math.ceil(size*1.65),text=s,size=size,color=color or self.c['text'],weight=weight,align=align)
    def line(self,x1,y1,x2,y2,color=None,width=1,name='Rule'):
        return self.add('path',name,min(x1,x2),min(y1,y2),max(abs(x2-x1),.01),max(abs(y2-y1),.01),points=[[x1-min(x1,x2),y1-min(y1,y2)],[x2-min(x1,x2),y2-min(y1,y2)]],color=color or self.c['line'],thickness=width)
    def poly(self,points,color=None,width=2,name='Trend'):
        x=min(p[0] for p in points);y=min(p[1] for p in points);w=max(p[0] for p in points)-x;h=max(p[1] for p in points)-y
        return self.add('path',name,x,y,max(w,.01),max(h,.01),points=[[p[0]-x,p[1]-y] for p in points],color=color or self.c['blue'],thickness=width)
    def circle(self,x,y,d,fill,stroke=None,name='Indicator'):
        return self.add('oval',name,x,y,d,d,fill=fill,stroke=stroke)
    @contextmanager
    def group(self,name,x,y,w,h,action=None):
        o=self.add('group',name,x,y,w,h,children=[],action=action);self.stack.append(o)
        yield o
        self.stack.pop()
    @contextmanager
    def card(self,name,x,y,w,h,gradient=False):
        with self.group(name,x,y,w,h):
            self.rect(0,0,w,h,r=22,stroke=None if gradient else self.c['line'],gradient=['#152243','#78AFCB','#F4B078'] if gradient else None,name='Card background')
            yield
    def icon(self,name,x,y,size=20,color=None):
        color=color or self.c['sub'];scale=size/24
        with self.group('Icon/'+name,x,y,size,size):
            def ln(*p):self.line(*(v*scale for v in p),color,1.5)
            def rc(a,b,c,d):self.rect(a*scale,b*scale,c*scale,d*scale,fill='none',r=2*scale,stroke=color,name='Icon stroke')
            def ci(a,b,d):self.circle(a*scale,b*scale,d*scale,'none',color)
            if name in ('overview','apps'):
                for a,b in [(3,3),(14,3),(3,14),(14,14)]:rc(a,b,7,7)
            elif name in ('storage','drive'):
                rc(3,4,18,16);ln(3,14,21,14);ci(16,16,1.5)
            elif name=='monitor':
                self.poly([[1*scale,13*scale],[6*scale,13*scale],[9*scale,5*scale],[14*scale,20*scale],[17*scale,11*scale],[23*scale,11*scale]],color,1.7)
            elif name=='cleanup':
                for p in [(12,2,12,20),(3,11,21,11),(6,5,18,17),(6,17,18,5)]:ln(*p)
            elif name in ('tasks','automation'):
                ci(3,3,18);ln(12,7,12,12);ln(12,12,16,14)
            elif name=='calendar':rc(3,5,18,16);ln(3,10,21,10);ln(8,2,8,7);ln(16,2,16,7)
            elif name=='containers':rc(3,5,18,15);ln(3,10,21,10);ln(9,5,9,20);ln(15,5,15,20)
            elif name=='gantt':ln(3,3,3,21);ln(3,21,22,21);ln(7,6,15,6);ln(10,12,21,12);ln(6,17,13,17)
            elif name=='search':ci(3,3,12);ln(14,14,21,21)
            elif name=='chevron':ln(9,5,16,12);ln(16,12,9,19)
            elif name=='copy':rc(8,8,13,13);ln(16,3,3,3);ln(3,3,3,16)
            elif name=='check':ln(4,12,10,18);ln(10,18,21,5)
            elif name=='pause':ln(8,5,8,19);ln(16,5,16,19)
            elif name=='arrow':ln(3,12,21,12);ln(15,6,21,12);ln(15,18,21,12)
            elif name=='lock':rc(5,10,14,11);ln(8,10,8,4);ln(8,4,16,4);ln(16,4,16,10)
            elif name=='logs':rc(4,3,16,18);ln(8,8,17,8);ln(8,12,17,12);ln(8,16,14,16)
            elif name=='settings':ci(4,4,16);ci(9,9,6)
            elif name=='network':ci(8,8,8);ln(12,1,12,8);ln(12,16,12,23);ln(1,12,8,12);ln(16,12,23,12)
            else:rc(3,4,18,16);ln(7,9,17,9);ln(7,14,14,14)
    def button(self,x,y,label,primary=False,w=None,action=None,icon=None):
        width=w or max(76,len(label)*14+30+(24 if icon else 0))
        with self.group('Button/'+label,x,y,width,36,action):
            self.rect(0,0,width,36,self.c['nav'] if primary else self.c['card'],10,None if primary else self.c['line'])
            fg=self.c['bg'] if primary else self.c['text']
            if icon:self.icon(icon,12,9,18,fg)
            self.text(12+(25 if icon else 0),7,label,13,fg,w=width-20-(25 if icon else 0),weight='medium',align='center' if not icon else 'left')
        return width
    def tag(self,x,y,label,kind='green',w=None):
        width=w or len(label)*12+20
        self.rect(x,y,width,26,self.c[kind+'Soft'],7,name='Status/'+label)
        self.text(x+10,y+3,label,11,self.c[kind],w=width-16,weight='medium')
    def progress(self,x,y,w,value,color=None,h=6):
        self.rect(x,y,w,h,self.c['soft'],h/2,name='Progress track')
        if value>0:self.rect(x,y,max(h,w*value),h,color or self.c['blue'],h/2,name='Progress value')
    def spark(self,x,y,w,h,values,color=None):
        pts=[[x+i*w/(len(values)-1),y+h-h*v/max(values)] for i,v in enumerate(values)]
        for v in [.25,.6,1]:self.line(x,y+h*v,x+w,y+h*v)
        self.poly(pts,color,2.2)
    def shell(self,subtitle):
        c=self.c
        self.rect(0,0,1440,1000,c['bg'],24,name='Window background')
        for i,col in enumerate(['#E99891','#E6C781','#9DC398']):self.circle(22+i*20,20,10,col)
        self.rect(20,62,32,32,'#E9A55B',10,name='Maco mark')
        self.text(26,65,'M',20,'#FFFFFF',30,weight='medium')
        self.text(62,60,'maco',24,weight='medium',w=130)
        self.rect(18,118,200,36,c['card'],10,c['line'],name='Global search')
        self.icon('search',30,126,18);self.text(57,125,'搜索功能',12,c['sub'],105);self.text(172,125,'⌘ K',11,c['sub'],40)
        nav=[('工作台',None,None),('概览','overview','01-overview'),('系统监控','monitor','02-monitor'),('磁盘管理','storage','03-storage'),('系统清理','cleanup','07-cleanup'),('后台任务','tasks','05-migration'),('工作空间',None,None),('日历与计划','calendar','08-calendar'),('容器管理','containers','10-containers'),('自动化','automation','11-automation'),('更多工具',None,None),('网络与连接','network','20-network'),('应用与开发','apps','21-tools')]
        y=180
        for label,key,action in nav:
            if not key:self.text(30,y+7,label,10,c['sub'],170,weight='medium');y+=34;continue
            active=key==self.section
            with self.group('Navigation/'+label,18,y,200,40,action):
                if active:self.rect(0,0,200,40,c['nav'],11)
                fg=c['bg'] if active else c['text'];self.icon(key,12,10,19,fg);self.text(44,9,label,13,fg,130,weight='medium' if active else 'regular')
                if key=='tasks':self.text(168,10,'2',12,fg,20,align='center')
            y+=44
        self.line(22,817,214,817)
        for i,(label,key,act) in enumerate([('Maco AI','cleanup','12-ai'),('操作日志','logs','13-logs'),('设置','settings','14-settings')]):
            with self.group('Navigation/'+label,18,834+i*38,200,36,act):
                self.icon(key,12,8,18);self.text(43,7,label,12,w=140)
        self.circle(29,959,7,c['green']);self.text(45,952,'本机运行 · 示例数据',10,c['sub'],170)
        self.text(260,44,self.title,30,w=660,weight='medium')
        self.text(261,91,subtitle,12,c['sub'],810)
        self.button(1190,49,'刷新',w=80);self.button(1280,49,'⌘ K',w=108)
    def header(self,x,y,title,sub=None):
        self.text(x,y,title,18,weight='medium',w=600)
        if sub:self.text(x,y+31,sub,12,self.c['sub'],900)

def table(b,x,y,w,columns,rows,rowh=60,selected=(),actions=None):
    with b.group('Data table',x,y,w,40+len(rows)*rowh):
        b.rect(0,0,w,40,b.c['soft'],9,name='Table header')
        cursor=16
        for label,cw in columns:b.text(cursor,10,label,11,b.c['sub'],cw-18,weight='medium');cursor+=cw
        for i,row in enumerate(rows):
            yy=40+i*rowh
            if i in selected:b.rect(0,yy,w,rowh,b.c['blueSoft'],0,name='Selected row')
            b.line(0,yy+rowh,w,yy+rowh)
            cursor=16
            for j,(label,cw) in enumerate(columns):
                item=row[j]
                if isinstance(item,tuple):
                    if item[0]=='tag':b.tag(cursor,yy+16,item[1],item[2],min(cw-18,100))
                    elif item[0]=='two':b.text(cursor,yy+9,item[1],13,w=cw-18,weight='medium');b.text(cursor,yy+32,item[2],10,b.c['sub'],cw-18)
                    elif item[0]=='check':
                        b.rect(cursor+2,yy+21,16,16,b.c['blue'] if item[1] else b.c['card'],4,None if item[1] else b.c['line'])
                        if item[1]:b.icon('check',cursor+4,yy+23,12,'#FFFFFF')
                    elif item[0]=='copy':b.icon('copy',cursor+8,yy+20,17)
                else:b.text(cursor,yy+18,str(item),12,w=cw-18)
                cursor+=cw

def kpi(b,x,y,w,label,value,sub,kind='blue',chart=None):
    with b.card(label,x,y,w,150):
        b.text(22,20,label,12,b.c['sub'],w-44);b.text(20,45,value,38,w=w-40)
        b.text(22,110,sub,11,b.c[kind],w-44)
        if chart:b.spark(w-110,38,84,52,chart,b.c[kind])

def overview(slug='01-overview',dark=False):
    b=Board(slug,'一切井然有序',dark=dark,subtitle='MacBook Pro  /  工作台概览                                  最近更新 16:08')
    b.text(260,137,'磁盘与存储卷',16,weight='medium',w=400)
    b.text(914,141,'接入、弹出或重命名磁盘后自动更新',11,b.c['sub'],480,align='right')
    for i,(name,kind,free,used,total,path,fraction) in enumerate([
        ('Macintosh HD','内置 · APFS','102.1 GB','392.3 GB','494.4 GB','/',.794),
        ('WD_BLACK','外置 · APFS','1.42 TB','580 GB','2 TB','/Volumes/WD_BLACK',.29)]):
        with b.card('Storage volume / '+name,260+i*578,178,558,236):
            b.icon('drive',24,22,22);b.text(61,20,name,18,weight='medium',w=330)
            b.text(24,54,kind,12,b.c['sub'],480)
            b.text(24,82,free,39,w=480);b.text(24,132,'可用空间',11,b.c['sub'],480)
            b.progress(24,158,510,fraction)
            b.text(24,180,'总容量  '+total+'     已用空间  '+used,12,b.c['sub'],510)
            b.text(24,208,path,11,b.c['sub'],510)
    with b.card('Resource activity',260,434,558,220):
        b.text(24,20,'当前负载',18,weight='medium',w=440)
        for i,(label,value,fraction,kind) in enumerate([('CPU','18%',.18,'blue'),('活跃与已占用内存','14.2 GB',.59,'green')]):
            xx=24+i*267;b.text(xx,59,label,11,b.c['sub'],235);b.text(xx,81,value,27,w=235);b.progress(xx,124,243,fraction,b.c[kind])
        b.text(24,169,'系统负载（1 分钟）  2.18',11,b.c['sub'],290)
        b.button(355,160,'查看系统监控',w=179,action='02-monitor')
    with b.card('Storage insight',838,434,558,220,True):
        b.text(24,20,'✧  空间建议',12,'#FFFFFF',500)
        b.text(24,57,'让内置磁盘轻一点',24,'#FFFFFF',500,weight='medium')
        b.text(24,102,'外置磁盘已连接。先检视应用目录、磁盘格式与方案，',12,'#EEF4F5',510)
        b.text(24,124,'再决定迁移。',12,'#EEF4F5',510)
        b.button(24,160,'检视迁移项目',w=194,action='03-storage')
    with b.card('Storage trend',260,674,744,272):
        b.text(24,20,'空间变化',18,weight='medium',w=350);b.text(520,25,'内置可用空间 · 近 7 天',11,b.c['sub'],200)
        for i,label in enumerate(['150 GB','100 GB','50 GB']):b.text(24,70+i*48,label,10,b.c['sub'],70);b.line(90,81+i*48,710,81+i*48)
        vals=[44,48,50,47,55,61,57,66,72,74,71,77,83,92,96,99,94,98,101,100,102.1]
        for i,v in enumerate(vals):
            xx=94+i*28;b.rect(xx,210-v*1.1,17,v*1.1,b.c['blue'] if i==20 else '#A5BED4',3,name='Daily capacity bar')
        b.text(90,219,'12月9日',10,b.c['sub'],120);b.text(598,219,'今天 · 102.1 GB',10,b.c['sub'],140)
        b.text(24,247,'每小时保留实际容量记录，最多保存近 7 天。',11,b.c['sub'],660)
    with b.card('Attention list',1024,674,372,272):
        b.text(24,20,'需要你关注',18,weight='medium',w=300)
        for i,(title,sub,key,kind) in enumerate([('后台迁移任务','查看队列、进度与执行结果','tasks','blue'),('磁盘与存储卷','已连接 1 个外置存储卷','storage','green'),('AI 额度与余额','订阅额度与 API 余额分开查看','lock','amber')]):
            yy=67+i*66;b.circle(24,yy,30,b.c[kind+'Soft']);b.icon(key,30,yy+6,18,b.c[kind]);b.text(67,yy,title,13,w=275,weight='medium');b.text(67,yy+25,sub,10,b.c['sub'],275)
            if i<2:b.line(24,yy+53,347,yy+53)
    return b

def storage(slug='03-storage',dark=False):
    b=Board(slug,'磁盘管理','storage',dark,subtitle='自动识别应用数据目录，迁移后保留原路径符号链接。')
    for x,w,label,value,sub,kind in [(260,362,'内置可用','102.1 GB','Macintosh HD · APFS','blue'),(642,362,'外置可用','1.42 TB','WD_BLACK · APFS · 已授权','green'),(1024,372,'已选择迁移','48.6 GB','3 个项目 · 迁移前仍需检视方案','rose')]:kpi(b,x,142,w,label,value,sub,kind)
    with b.card('Migration candidates',260,312,1136,592):
        b.text(24,22,'应用数据',18,weight='medium',w=450);b.text(24,54,'自动识别 9 项 · 容量统计实时更新',11,b.c['sub'],500)
        b.button(655,24,'扫描',w=80);b.button(747,24,'添加项目',w=110);b.button(870,24,'导入 / 导出策略',w=242)
        b.rect(24,98,240,34,b.c['bg'],9,b.c['line']);b.icon('search',34,106,17);b.text(62,105,'搜索项目或目录',11,b.c['sub'],190)
        b.text(289,107,'全部  9',12,b.c['text'],100);b.text(402,107,'可迁移  6',12,b.c['sub'],120);b.text(538,107,'已在外置  3',12,b.c['sub'],145)
        rows=[]
        for name,path,size,state,checked in [('Apple 开发数据','~/Library/Developer','35.2 GB','可迁移',True),('Android 开发数据','~/Library/Android','9.4 GB','可迁移',True),('nvm Node 版本','~/.nvm','4.0 GB','可迁移',True),('VS Code','~/.vscode','2.6 GB','可迁移',False),('用户缓存','~/.cache','61.8 GB','已在外置',False),('鸿蒙开发数据','~/Library/Huawei','12.1 GB','已在外置',False)]:
            rows.append([('check',checked),('two',name,path),size,'WD_BLACK',('tag',state,'green' if state=='已在外置' else 'blue'),'•••'])
        table(b,24,151,1088,[('',42),('项目 / 数据目录',380),('逻辑容量',150),('目标磁盘',175),('状态',240),('',100)],rows,61,selected=(0,1,2))
        b.text(24,555,'右键复制目录 · 多选后统一检视 · 数据目录可编辑',11,b.c['sub'],800)
    b.rect(260,920,1136,60,b.c['card'],14,b.c['line']);b.text(282,941,'已选 3 项 · 预计迁移 48.6 GB',13,w=640,weight='medium');b.button(1191,932,'检视迁移方案',True,184,'04-review')
    return b

def monitor(slug='02-monitor',dark=False):
    b=Board(slug,'系统监控','monitor',dark=dark,subtitle='内置与外置磁盘分别展示，实时观察负载和读写趋势。')
    with b.card('Resource summary',260,142,1136,180):
        b.text(24,20,'资源概况',18,weight='medium',w=1000)
        for i,(label,value,detail,fraction) in enumerate([('CPU 使用率','18%','',.18),('活跃与已占用内存','14.2 GB','物理内存 24 GB',.59),('系统负载（1 分钟）','2.18','',None)]):
            xx=24+i*370;b.text(xx,60,label,12,b.c['sub'],335);b.text(xx,84,value,30,w=335)
            if fraction is not None:b.progress(xx,132,326,fraction)
            if detail:b.text(xx,148,detail,10,b.c['sub'],335)
    for i,(title,sub,free,used,total,read,write,values) in enumerate([('Macintosh HD','内置 · APFS','102.1 GB','392.3 GB','494.4 GB','18.4 MB/s','5.2 MB/s',[7,12,9,20,11,13,8,14,20,11,9,16,10,17]),('WD_BLACK','外置 · APFS','1.42 TB','580 GB','2 TB','128.6 MB/s','42.1 MB/s',[5,10,19,12,24,18,31,20,34,27,41,29,38,33])]):
        with b.card('Disk / '+title,260+i*578,342,558,550):
            b.icon('drive',24,24,22);b.text(61,23,title,18,w=450,weight='medium');b.text(25,61,sub,11,b.c['sub'],480)
            b.progress(24,98,510,.794 if i==0 else .29)
            b.text(24,124,'总容量  '+total+'   已用空间  '+used,12,b.c['sub'],510)
            b.text(24,150,'可用空间  '+free,12,b.c['sub'],510);b.line(24,187,534,187)
            b.text(24,212,read,27,w=245);b.text(287,212,write,27,w=245);b.text(25,252,'读取速度',11,b.c['blue'],230);b.text(288,252,'写入速度',11,b.c['rose'],230)
            b.text(25,294,'最近 5 分钟',11,b.c['sub'],480)
            b.spark(25,326,508,105,values);b.poly([[25+j*508/13,422-v*1.4] for j,v in enumerate(values[::-1])],b.c['rose'],1.5)
            b.text(25,445,'5 分钟前',10,b.c['sub'],250);b.text(481,445,'现在',10,b.c['sub'],60)
            b.text(25,477,'整盘读写速度，包含该磁盘上的所有卷。',11,b.c['sub'],500)
            b.text(25,515,'/' if i==0 else '/Volumes/WD_BLACK',11,b.c['sub'],500)
    b.text(260,920,'由辅助进程采样，离开页面后停止界面刷新。定时采样可在自动化中设置。',12,b.c['sub'],1120)
    return b

def cleanup():
    b=Board('07-cleanup','系统清理','cleanup',subtitle='先查看影响范围；优先使用工具官方清理命令，复制不会执行。')
    kpi(b,260,142,362,'可重建缓存','28.4 GB','4 类缓存 · 仅为扫描估算','blue')
    kpi(b,642,142,362,'动态视频壁纸','4.8 GB','Apple 4K 视频 · 可重新下载','rose')
    kpi(b,1024,142,372,'空间方案','8 项','迁移、缓存、快照与归档分开处理','green')
    with b.card('Command catalogue',260,312,1136,390):
        b.text(24,22,'清理命令',18,w=260,weight='medium');b.text(190,26,'可重建缓存     视频壁纸     空间方案',12,b.c['sub'],610)
        b.button(813,21,'管理 CSV',w=122);b.button(947,21,'重新扫描',w=165)
        rows=[[('two','npm 缓存','Node.js / npm'),'~/.npm','npm cache clean --force','9.1 GB',('copy',)], [('two','pip 缓存','Python / pip'),'~/Library/Caches/pip','pip cache purge','2.4 GB',('copy',)],[('two','Xcode 构建缓存','Xcode'),'~/Library/Developer/Xcode/DerivedData','打开 Xcode 路径设置','14.6 GB',('copy',)],[('two','Flutter 缓存','Flutter / Dart'),'~/.pub-cache','dart pub cache clean','2.3 GB',('copy',)]]
        table(b,24,83,1088,[('项目 / 受影响程序',255),('受影响目录',360),('命令或安全定位',300),('可释放',110),('复制',63)],rows,61,selected=(0,))
    with b.card('Selected method',260,722,743,224):
        b.text(24,22,'npm 缓存',18,weight='medium',w=430);b.tag(584,23,'可重新下载','green',132)
        b.rect(24,70,694,48,b.c['bg'],10);b.text(39,83,'npm cache clean --force',14,w=650,weight='mono')
        b.text(24,135,'影响范围：~/.npm/_cacache；后续安装依赖可能重新下载。',12,b.c['sub'],700)
        b.text(24,172,'不移除 node_modules，也不更改项目 package-lock.json。',12,b.c['sub'],700)
    with b.card('Command actions',1024,722,372,224):
        b.text(24,22,'由你决定如何执行',17,weight='medium',w=320)
        b.button(24,67,'复制命令',w=324,icon='copy');b.button(24,115,'检视并执行',True,324)
        b.text(24,170,'执行前再次确认目录、程序和删除范围。',11,b.c['sub'],325)
    return b

def review():
    b=Board('04-review','检视迁移方案','storage',subtitle='第 2 步 / 共 3 步 · 来源与目标 → 检视方案 → 确认开始',page='03 · 迁移与恢复')
    with b.card('Review steps',260,142,1136,102):
        for i,(label,state) in enumerate([('来源与目标','完成'),('检视方案','当前'),('确认开始','待确认')]):
            xx=26+i*370;b.circle(xx,29,30,b.c['blue'] if i<2 else b.c['soft']);b.text(xx+10,33,str(i+1),12,'#FFFFFF' if i<2 else b.c['sub'],20)
            b.text(xx+45,25,label,14,w=240,weight='medium');b.text(xx+45,52,state,10,b.c['sub'],240)
    with b.card('Transfer policy',260,264,1136,235):
        b.text(24,22,'传输方式',18,w=550,weight='medium');b.text(24,54,'切换方式只检查差异项，复用来源扫描与已有基线。',12,b.c['sub'],1040)
        for i,(title,sub,selected) in enumerate([('直接拷贝','保留权限与链接 · 可分批继续',True),('7z 分包压缩','适合海量小文件 · 需要额外解压空间',False)]):
            xx=24+i*552;b.rect(xx,93,536,112,b.c['blueSoft'] if selected else b.c['bg'],14,b.c['blue'] if selected else b.c['line']);b.circle(xx+20,113,17,b.c['blue'] if selected else b.c['card'],None if selected else b.c['line']);b.text(xx+51,109,title,16,w=460,weight='medium');b.text(xx+20,159,sub,12,b.c['sub'],500)
    with b.card('Review source table',260,519,1136,363):
        b.text(24,21,'3 个项目 · 48.6 GB',18,w=600,weight='medium')
        rows=[[('two','Apple 开发数据','~/Library/Developer'),'35.2 GB','直接拷贝 → 校验 → 链接','先正常退出 Xcode / Simulator'],[('two','Android 开发数据','~/Library/Android'),'9.4 GB','直接拷贝 → 校验 → 链接','停止 ADB 后检查'],[('two','nvm Node 版本','~/.nvm'),'4.0 GB','直接拷贝 → 校验 → 链接','显示确切占用程序与 PID']]
        table(b,24,69,1088,[('来源目录',360),('存储大小',130),('处理步骤',290),('程序处理',308)],rows,67)
        b.text(24,324,'目标 WD_BLACK / Maco-Migrations / UUID · 映射文件记录原目录与项目名',11,b.c['sub'],1050)
    b.rect(260,900,1136,81,b.c['card'],14,b.c['line']);b.text(284,916,'下一步将确认：停止占用任务、复制校验、保留原件与释放规则。',12,w=850)
    b.button(284,940,'上一步',w=96,action='03-storage');b.button(1192,924,'下一步：确认',True,181,'04-confirm')
    return b

def confirm():
    b=Board('04-confirm','确认后开始迁移','storage',subtitle='第 3 步 / 共 3 步 · 确认来源、目标、程序处理与原件释放规则',page='03 · 迁移与恢复')
    with b.card('Final review',260,142,1136,478):
        b.text(28,26,'这次会发生什么',21,w=1000,weight='medium')
        steps=[('01','停止相关任务','工具会先正常退出 Xcode、Simulator、ADB；仍被占用时展示程序与 PID。'),('02','复制到外置磁盘','共 3 项 48.6 GB，目标 WD_BLACK，使用已检视的直接拷贝方案。'),('03','校验并建立链接','按文件清单校验，再将原路径切换为符号链接；失败进入恢复流程。'),('04','保留原件，等待验证','你确认开发工具可正常使用后，才会开放释放内置原件的操作。')]
        for i,(num,title,sub) in enumerate(steps):
            yy=94+i*88;b.circle(28,yy,33,b.c['blueSoft']);b.text(37,yy+5,num,11,b.c['blue'],30);b.text(81,yy,title,16,w=970,weight='medium');b.text(81,yy+32,sub,12,b.c['sub'],970)
    with b.card('Destination summary',260,640,1136,204):
        b.icon('drive',28,29,24);b.text(72,26,'WD_BLACK',19,w=800,weight='medium');b.tag(978,29,'APFS · 已授权','green',129)
        b.text(28,83,'可用 1.42 TB · 预计写入 48.6 GB · 预留安全空间',14,w=1050);b.text(28,127,'原件暂存为同盘重命名，不新建一份内置数据；复制本身作为可验证副本。',12,b.c['sub'],1050)
        b.text(28,158,'暂停状态会保存到磁盘，退出或重启后可以继续。',12,b.c['sub'],1050)
    b.rect(260,865,1136,116,b.c['card'],14,b.c['line']);b.rect(286,890,18,18,b.c['blue'],4);b.icon('check',289,893,12,'#FFFFFF')
    b.text(318,889,'我已保存工作、停止相关任务，并确认以上来源、目标及原件释放规则。',12,w=970)
    b.button(285,931,'返回方案',w=120,action='04-review');b.button(1172,927,'开始迁移 3 个项目',True,202,'05-migration')
    return b

def migration(slug='05-migration',state='running',rollback=False,dark=False):
    title='恢复到内置磁盘' if rollback else '批量迁移'
    b=Board(slug,title,dark=dark,shell=False,page='03 · 迁移与恢复')
    c=b.c;b.rect(0,0,1440,1000,c['bg'],24);b.text(30,27,'maco  /  '+title,22,w=920,weight='medium');b.tag(1220,29,{'running':'执行中','paused':'已暂停','failed':'需要处理','complete':'等待验证'}[state],{'running':'blue','paused':'amber','failed':'rose','complete':'green'}[state],180)
    b.text(30,73,'独立任务窗口 · 其他模块可继续使用；磁盘管理在任务完成前锁定。',12,c['sub'],1250)
    b.rect(24,119,1392,84,c['card'],16,c['line']);b.text(46,136,'整体进度',12,c['sub'],220);b.text(46,160,'2 / 3 项',21,w=190,weight='medium');b.progress(250,160,830,.52);b.text(1104,145,'52%',33,w=140);b.text(1227,164,'约剩余 12 分钟',11,c['sub'],165)
    with b.card('Batch queue',24,225,253,671):
        b.text(20,22,'任务队列',17,w=210,weight='medium');b.text(20,54,'全部任务始终可见',11,c['sub'],220)
        for i,(name,size,status,kind) in enumerate([('nvm Node 版本','4.0 GB','已完成','green'),('Apple 开发数据','35.2 GB',{'running':'直接拷贝中','paused':'已保存断点','failed':'校验未通过','complete':'等待验证'}[state],{'running':'blue','paused':'amber','failed':'rose','complete':'green'}[state]),('Android 开发数据','9.4 GB','等待执行','amber')]):
            yy=99+i*138;b.rect(12,yy,229,119,c['blueSoft'] if i==1 else c['bg'],12,c['blue'] if i==1 else c['line']);b.text(25,yy+14,name,13,w=210,weight='medium');b.text(25,yy+45,size,12,c['sub'],200);b.tag(25,yy+77,status,kind,179)
        b.text(20,589,'WD_BLACK · APFS',11,c['sub'],215);b.text(20,617,'布局可滚动，队列不会消失。',10,c['sub'],215)
    with b.card('Workflow canvas',297,225,807,671):
        b.text(24,21,'Apple 开发数据',18,w=500,weight='medium');b.text(24,54,'35.2 GB  ·  ~/Library/Developer',11,c['sub'],720)
        b.rect(526,20,254,36,c['soft'],10);b.rect(530,24,119,28,c['card'],7);b.text(552,29,'概览',12,w=80);b.text(682,29,'详细',12,c['sub'],80)
        nodes=[(24,119,'01','检查与清单','来源、权限、目标磁盘','complete'),(283,119,'02','停止开发任务','Xcode / Simulator / ADB','complete'),(542,119,'03','直接拷贝','当前文件批次 182 / 286','current'),(542,331,'04','逐文件校验','复用基线 · 流式校验','wait'),(283,331,'05','切换符号链接','原件同盘重命名暂存','wait'),(24,331,'06','保留原件待确认','启动工具验证后可释放','wait')]
        if rollback:nodes=[(24,119,'01','恢复预检','内置空间、权限与占用','complete'),(283,119,'02','停止相关程序','正常退出后重新检查','complete'),(542,119,'03','复制回原目录','恢复暂存 · 保留外置数据','current'),(542,331,'04','校验恢复副本','逐文件对比恢复清单','wait'),(283,331,'05','恢复原路径','原子替换迁移符号链接','wait'),(24,331,'06','等待清理确认','保留外置副本待用户确认','wait')]
        for x1,y1,x2,y2 in [(260,179,280,179),(519,179,539,179),(661,238,661,328),(541,389,522,389),(282,389,263,389)]:b.line(x1,y1,x2,y2,c['blue'] if y1==179 else c['line'],2)
        b.text(590,270,'↓',22,c['sub'],100);b.text(267,449,'←',18,c['sub'],80)
        for x,y,num,label,sub,mode in nodes:
            b.rect(x,y,237,119,c['blueSoft'] if mode=='current' else c['bg'],13,c['blue'] if mode=='current' else c['line'])
            b.text(x+14,y+11,num,10,c['green'] if mode=='complete' else c['blue'] if mode=='current' else c['sub'],190)
            if mode=='complete':b.icon('check',x+199,y+12,16,c['green'])
            b.text(x+14,y+35,label,15,w=217,weight='medium');b.text(x+14,y+67,sub,10,c['sub'],215)
            if mode=='current':b.progress(x+14,y+99,207,.64)
        b.rect(789,109,4,395,c['soft'],2);b.rect(789,109,4,183,c['sub'],2)
        b.text(24,518,'完成的阶段持续保留 · 画布可拖拽、缩放与滚动',11,c['sub'],740)
        b.line(24,572,782,572);b.button(24,591,'−',w=42);b.text(84,599,'100%',12,w=80);b.button(149,591,'＋',w=42);b.button(578,591,'适应画布',w=200)
    with b.card('Current stage',1124,225,292,671):
        b.text(20,22,'当前阶段',16,w=245,weight='medium');b.tag(20,61,{'running':'直接拷贝','paused':'已暂停','failed':'校验失败','complete':'等待确认'}[state],{'running':'blue','paused':'amber','failed':'rose','complete':'green'}[state],249)
        b.text(20,110,'22.5 / 35.2 GB',26,w=252);b.progress(20,160,250,.64);b.text(20,183,'阶段进度 64%',12,c['sub'],250)
        for i,(k,v) in enumerate([('当前速度','82.4 MB/s'),('文件批次','182 / 286'),('内存占用','238 MB'),('传输方式','直接拷贝'),('剩余阶段','校验、链接、待验证')]):
            yy=238+i*60;b.text(20,yy,k,11,c['sub'],250);b.text(20,yy+22,v,13,w=250)
        b.button(20,579,'查看本次日志',w=252,action='13-logs')
    b.rect(24,916,1392,62,c['card'],14,c['line']);b.icon('lock',44,936,20);b.text(77,936,'断点已落盘；暂停后可退出 Maco，重启后继续。',12,w=900)
    if state=='running':b.button(1138,930,'暂停',w=118,action='05-paused',icon='pause');b.button(1268,930,'停止…',w=124)
    elif state=='paused':b.button(1138,930,'查看断点',w=118);b.button(1268,930,'继续迁移',True,124,'05-migration')
    elif state=='failed':b.button(1120,930,'查看失败原因',True,272,'05-result')
    else:b.button(1120,930,'查看验证与释放',True,272,'05-result')
    return b

def result():
    b=Board('05-result','任务结果与处理建议','tasks',subtitle='保留失败信息与恢复状态，解决后再继续，不会自动关闭结果页。',page='03 · 迁移与恢复')
    with b.card('Failure result',260,142,1136,356):
        b.circle(30,29,46,b.c['roseSoft']);b.text(48,34,'!',25,b.c['rose'],30)
        b.text(98,26,'Apple 开发数据迁移未完成',23,w=1000,weight='medium');b.text(98,67,'失败阶段：逐文件校验 · 原路径仍可访问，未删除内置原件。',13,b.c['sub'],1000)
        b.text(30,128,'检测到来源文件在复制期间发生变化',18,w=1000,weight='medium')
        table(b,30,175,1076,[('占用程序',300),('PID',120),('受影响目录',440),('建议',216)],[['CoreSimulatorService','4821','~/Library/Developer/CoreSimulator','正常停止后重试']],62)
        b.text(30,305,'这是设计示例；正式界面展示引擎返回的实际错误、路径、程序和恢复结果。',11,b.c['sub'],1050)
    with b.card('Recovery checklist',260,518,1136,312):
        b.text(28,26,'下一步',20,w=1020,weight='medium')
        for i,(title,sub) in enumerate([('保存开发工作并正常退出相关工具','不会自动强制结束未保存的工作。'),('重新检查变化文件与占用','继续复用未变化的清单和已验证副本。'),('由你选择重试或恢复','可查看日志、定位目录，明确知道数据保留在哪里。')]):
            yy=84+i*70;b.tag(28,yy,str(i+1),'blue',34);b.text(80,yy,title,14,w=975,weight='medium');b.text(80,yy+29,sub,12,b.c['sub'],975)
    b.button(260,861,'返回任务',w=128,action='05-migration');b.button(401,861,'复制错误详情',w=160);b.button(1106,861,'重新检查并继续',True,290,'04-review')
    return b

def rollback_review():
    b=Board('06-rollback-review','检视恢复方案','storage',subtitle='独立恢复流程 · 外置来源 → 内置原始位置 · 不使用迁移方案的传输选择',page='03 · 迁移与恢复')
    kpi(b,260,142,362,'待恢复','35.2 GB','Apple 开发数据 · 1 个项目','blue')
    kpi(b,642,142,362,'内置可用','102.1 GB','空间充足，保留安全余量','green')
    kpi(b,1024,142,372,'当前外置来源','WD_BLACK','外置副本在恢复确认前保留','rose')
    with b.card('Restore locations',260,312,1136,262):
        b.text(28,25,'恢复位置',21,w=1050,weight='medium')
        table(b,28,88,1080,[('项目',260),('外置来源',450),('内置原始目录',370)],[[('two','Apple 开发数据','35.2 GB'),'WD_BLACK / Maco-Migrations / UUID / data','~/Library/Developer']],76)
        b.text(28,218,'先复制到原目录同盘暂存并校验，成功后原子替换符号链接；失败保留可用副本。',12,b.c['sub'],1050)
    with b.card('Restore steps',260,594,1136,255):
        b.text(28,25,'恢复步骤',21,w=1050,weight='medium')
        for i,(label,sub) in enumerate([('检查空间与占用','显示程序与 PID'),('复制回内置磁盘','暂停与继续可用'),('校验并恢复原路径','不复用迁移确认'),('用户验证后再清理','外置副本不立即删除')]):
            xx=28+i*273;b.tag(xx,88,str(i+1),'blue',35);b.text(xx,135,label,14,w=255,weight='medium');b.text(xx,172,sub,11,b.c['sub'],255)
    b.rect(260,870,1136,111,b.c['card'],14,b.c['line']);b.rect(285,892,18,18,b.c['blue'],4);b.icon('check',288,895,12,'#FFFFFF');b.text(318,891,'我确认恢复到内置原始位置，保存相关工作，并保留外置副本直到验证完成。',12,w=1000)
    b.button(285,933,'返回记录',w=125,action='03-storage');b.button(1163,929,'开始恢复',True,209,'06-rollback')
    return b

def calendar_board():
    import calendar,datetime
    b=Board('08-calendar','日历与计划','calendar',subtitle='日程、跨天泳道与节假日，在同一个月视图里。')
    with b.card('Month calendar',260,142,831,804):
        b.text(24,24,'2026 年 12 月',25,w=360,weight='medium');b.button(471,22,'‹',w=42);b.button(518,22,'›',w=42);b.button(570,22,'今天',w=72);b.button(654,22,'甘特图',w=152,action='09-gantt')
        b.text(24,77,'月视图     周视图',12,w=400);b.tag(668,75,'中国内地','blue',139)
        for i,d in enumerate('一二三四五六日'):b.text(24+i*112,126,d,12,b.c['rose'] if i>4 else b.c['sub'],105,align='center')
        start=datetime.date(2026,11,30)
        terms={7:'大雪',22:'冬至',25:'圣诞节',26:'香港公众假期'}
        for i in range(42):
            d=start+datetime.timedelta(days=i);col=i%7;row=i//7;xx=24+col*112;yy=169+row*95
            if d.day==15 and d.month==12:b.rect(xx+3,yy-5,105,83,b.c['blueSoft'],13,b.c['blue'])
            color=b.c['sub'] if d.month!=12 else b.c['rose'] if col>4 else b.c['text']
            b.text(xx+12,yy,str(d.day),20,b.c['blue'] if d.day==15 and d.month==12 else color,90,weight='medium')
            if d.month==12 and d.day in terms:b.text(xx+12,yy+35,terms[d.day],10,b.c['green'],99)
            if row==0:b.line(xx,yy-17,xx+109,yy-17)
        for xx,yy,ww,label,kind in [(30,396,326,'SDK 下载与环境配置','blue'),(364,491,437,'Maco 体验优化 · 跨天任务','green'),(30,681,213,'发布检查','rose')]:
            b.rect(xx,yy,ww,23,b.c[kind+'Soft'],5);b.text(xx+8,yy+3,label,10,b.c[kind],ww-14)
        b.text(24,765,'● 工作    ● 个人    ● 中国内地假期    ● 香港假期',11,b.c['sub'],780)
    with b.card('Selected day',1111,142,285,804):
        b.text(22,25,'12 月 15 日',24,w=250,weight='medium');b.text(22,65,'星期二 · 农历冬月初七',12,b.c['sub'],245);b.tag(22,107,'今天','blue',72)
        b.text(22,178,'今日安排',17,w=250,weight='medium')
        for i,(time,title,sub) in enumerate([('09:30','检查迁移进度','Maco · 开发工具'),('14:00','整理缓存策略','工作 · 45 分钟'),('16:30','界面设计检视','Maco · 30 分钟')]):
            yy=226+i*129;b.text(22,yy,time,11,b.c['sub'],240);b.rect(22,yy+28,3,51,b.c['blue'],1);b.text(36,yy+27,title,14,w=220,weight='medium');b.text(36,yy+56,sub,10,b.c['sub'],220)
        b.button(22,723,'新建日程',True,241)
    return b

def gantt():
    b=Board('09-gantt','任务甘特图','calendar',subtitle='跨天任务以泳道呈现；日历与甘特图双向切换。')
    b.button(1244,102,'返回日历',w=150,action='08-calendar')
    with b.card('Gantt timeline',260,162,1136,784):
        b.text(24,22,'12 月工作计划',20,w=730,weight='medium');b.text(24,60,'本周     两周     本月',12,b.c['sub'],500)
        labels=['12/14 周一','12/15 周二','12/16 周三','12/17 周四','12/18 周五','12/19 周六','12/20 周日']
        for i,l in enumerate(labels):b.text(292+i*112,115,l,10,b.c['sub'],110)
        for j,(name,sub,start,length,color) in enumerate([('SDK 环境整理','开发环境',0,2,'blue'),('Maco 迁移策略','磁盘管理',1,4,'green'),('界面重新设计','产品体验',1,3,'blue'),('缓存清理策略','系统清理',3,2,'rose'),('发布与验证','应用发布',5,2,'green')]):
            yy=174+j*92;b.text(24,yy+12,name,14,w=240,weight='medium');b.text(24,yy+42,sub,10,b.c['sub'],240);b.line(24,yy+80,1107,yy+80)
            b.rect(284+start*112,yy+10,length*112-10,47,b.c[color+'Soft'],9);b.text(297+start*112,yy+22,name,11,b.c[color],length*112-25)
        b.line(395,147,395,676,b.c['blue'],1.5);b.tag(359,692,'今天','blue',73)
    return b

def containers():
    b=Board('10-containers','容器管理','containers',subtitle='Docker 兼容引擎 · 项目、容器与任务结果集中管理。')
    b.tag(1150,103,'Docker Desktop · 已连接','green',245)
    for x,label,value,sub,kind in [(260,'运行中','8 / 12','4 个容器已停止','green'),(648,'CPU / 内存','12% / 3.2 GB','全部运行容器合计','blue'),(1036,'可检视空间','6.4 GB','清理预览不包含数据卷','rose')]:kpi(b,x,152,360,label,value,sub,kind)
    with b.card('Containers table',260,322,1136,402):
        b.text(24,22,'容器',18,w=200,weight='medium');b.text(180,27,'项目     镜像     空间',12,b.c['sub'],400);b.button(902,23,'检视空间',w=210)
        rows=[[('check',False),('two','maco-web','maco / web'),('tag','运行中','green'),'0.4%','124 MB','127.0.0.1:8080'],[('check',True),('two','postgres','dev-stack / postgres'),('tag','运行中','green'),'2.1%','512 MB','127.0.0.1:5432'],[('check',False),('two','redis','dev-stack / redis'),('tag','运行中','green'),'0.1%','28 MB','127.0.0.1:6379'],[('check',False),('two','worker','dev-stack / worker'),('tag','已停止','amber'),'—','—','—']]
        table(b,24,84,1088,[('',42),('名称 / 项目',330),('状态',176),('CPU',140),('内存',160),('端口',240)],rows,62,selected=(1,))
    with b.card('Container details',260,744,1136,202):
        b.text(24,21,'postgres',18,w=700,weight='medium');b.text(24,57,'概况    日志    资源    挂载',12,b.c['sub'],900)
        b.rect(24,91,1088,77,b.c['bg'],10);b.text(40,104,'2026-12-15 16:00:00  database system is ready to accept connections',12,b.c['sub'],1040,weight='mono')
        b.text(40,136,'日志只读 · 任务执行结果会留在后台任务记录中。',11,b.c['sub'],1040)
    return b

def automation():
    b=Board('11-automation','自动化','automation',subtitle='定时任务由后台服务执行，退出 Maco 后仍可继续。')
    for x,label,value,sub,kind in [(260,'已启用任务','4 项','后台服务运行中','green'),(648,'下次执行','16:15','距离下次检查约 3 分钟','blue'),(1036,'最近结果','3 成功 / 1 待登录','手动执行与定时执行分开记录','amber')]:kpi(b,x,142,360,label,value,sub,kind)
    with b.card('Scheduled jobs',260,312,1136,422):
        b.text(24,22,'定时任务',19,w=650,weight='medium');b.button(944,22,'新增任务',True,168)
        rows=[[('two','磁盘空间检查','监测内置与外置可用空间'),'每 5 分钟','16:15',('tag','已启用','green'),'定时 · 成功','•••'],[('two','ChatGPT 订阅查询','读取本机授权的订阅窗口'),'每 5 分钟','16:15',('tag','已启用','green'),'定时 · 成功','•••'],[('two','OpenAI API 余额','会话到期时保留缓存并提示'),'每 5 分钟','16:15',('tag','已启用','green'),'定时 · 需登录','•••'],[('two','DeepSeek 余额','官方余额接口'),'每 5 分钟','16:15',('tag','已启用','green'),'定时 · 成功','•••']]
        table(b,24,80,1088,[('任务',390),('间隔',160),('下次执行',150),('调度开关',160),('最近来源与结果',180),('',48)],rows,64)
    with b.card('Run history',260,754,1136,192):
        b.text(24,22,'执行记录',18,w=650,weight='medium');b.text(24,76,'16:10:00     定时触发     磁盘空间检查     成功',13,w=1060);b.text(24,122,'16:08:22     手动运行     ChatGPT 订阅查询     成功',13,b.c['sub'],1060)
    return b

def ai():
    b=Board('12-ai','AI 额度与余额','overview',subtitle='订阅额度与 API 余额分开展示；失败保留最近成功结果和更新时间。')
    with b.card('Subscription balance',260,142,362,402,True):
        b.text(24,24,'ChatGPT 订阅',20,'#FFFFFF',310,weight='medium');b.text(24,69,'订阅档位 · 示例',12,'#ECF1ED',300);b.text(24,129,'87%',72,'#FFFFFF',310)
        b.text(24,227,'当前窗口剩余',14,'#EEF2EF',310);b.progress(24,274,313,.87,'#FFFFFF');b.text(24,314,'以账号实际返回的窗口与重置时间为准。',11,'#F1F4ED',310);b.button(24,349,'查看官方页面',w=313)
    with b.card('API balance',642,142,362,402):
        b.text(24,24,'OpenAI API',20,w=310,weight='medium');b.tag(24,69,'需要登录','amber',100)
        b.text(24,138,'—',72,w=310);b.text(24,237,'会话失效，最近余额尚不可用。',13,b.c['sub'],310);b.text(24,271,'不会以 API 已用费用推算剩余充值余额。',11,b.c['sub'],310);b.button(24,349,'登录 OpenAI',True,313)
    with b.card('DeepSeek balance',1024,142,372,402):
        b.text(24,24,'DeepSeek',20,w=310,weight='medium');b.tag(24,69,'已更新','green',100);b.text(24,138,'¥ 83.59',52,w=330)
        b.text(24,237,'充值余额 ¥83.59',13,w=310);b.text(24,271,'赠送余额 ¥0.00',13,b.c['sub'],310);b.text(24,309,'最近更新 16:10 · 示例数据',11,b.c['sub'],320);b.button(24,349,'查看官方页面',w=324)
    with b.card('Query strategy',260,564,1136,382):
        b.text(26,25,'查询与授权',20,w=1070,weight='medium')
        table(b,26,85,1084,[('来源',270),('凭据保存方式',350),('查询策略',300),('状态',164)],[['ChatGPT 订阅','本机已授权会话','每 5 分钟，后台自动查询',('tag','可查询','green')],['OpenAI API','应用内登录 / 导入浏览器授权','失效时提示，不自动重试登录',('tag','需登录','amber')],['DeepSeek','系统 Keychain','官方接口，失败使用缓存',('tag','可查询','green')]],64)
        b.text(26,331,'凭据不显示在日志里；访问权限、定时任务与更新时间均可检视。',12,b.c['sub'],1060)
    return b

def logs():
    b=Board('13-logs','操作日志','tasks',subtitle='按任务、时间与事件筛选，敏感凭据在展示和复制时脱敏。')
    with b.card('Audit log',260,142,1136,454):
        b.text(24,24,'最近活动',19,w=300,weight='medium');b.tag(385,25,'自动刷新','green',104);b.button(816,22,'打开原始日志',w=160);b.button(988,22,'刷新',w=124)
        b.rect(24,81,304,35,b.c['bg'],9,b.c['line']);b.icon('search',37,90,16);b.text(64,89,'搜索事件、任务或目录',11,b.c['sub'],250)
        b.text(356,91,'全部事件',12,w=150);b.text(524,91,'全部级别',12,w=150)
        rows=[['16:10:04',('tag','信息','green'),'background.task_completed','磁盘空间检查','定时触发'],['16:08:35',('tag','信息','green'),'migration.stage_started','Apple 开发数据','直接拷贝'],['16:08:32',('tag','信息','green'),'migration.preflight_passed','Apple 开发数据','权限 / APFS 检查'],['16:08:29',('tag','提示','amber'),'migration.process_found','Apple 开发数据','CoreSimulatorService · 4821']]
        table(b,24,141,1088,[('时间',130),('级别',120),('事件',370),('任务',270),('摘要',198)],rows,58,selected=(1,))
    with b.card('Selected audit detail',260,616,1136,330):
        b.text(24,24,'事件详情',18,w=700,weight='medium');b.button(925,22,'复制脱敏日志',w=187)
        b.rect(24,87,1088,169,b.c['bg'],12)
        for i,line in enumerate(['event: migration.stage_started','project: Apple 开发数据   ·   method: directCopy','source: ~/Library/Developer','authorization: [REDACTED]','timestamp: 2026-12-15T16:08:35+08:00']):b.text(45,103+i*27,line,12,b.c['sub'],1030,weight='mono')
        b.text(24,284,'当前加载最近 2,000 条；筛选只作用于已加载日志。',11,b.c['sub'],1050)
    return b

def settings(web=False):
    slug='15-web' if web else '14-settings'
    b=Board(slug,'Web 管理' if web else '设置','overview',subtitle='偏好设置、快捷键、安全授权与 Web 服务集中管理。')
    with b.card('Settings navigation',260,142,220,804):
        for i,(label,active,act) in enumerate([('通用',not web,'14-settings'),('快捷键',False,'14-shortcuts'),('Web 管理',web,'15-web'),('隐私与安全',False,'19-privacy')]):
            yy=23+i*52
            with b.group('Settings/'+label,14,yy,192,42,act):
                if active:b.rect(0,0,192,42,b.c['blueSoft'],9)
                b.text(15,10,label,13,b.c['blue'] if active else b.c['text'],165,weight='medium')
    with b.card('Settings content',500,142,896,804):
        b.text(28,24,'Web 后台服务' if web else '通用',24,w=830,weight='medium')
        if not web:
            rows=[('登录时启动 Maco','在系统登录项中也可关闭。',True),('跟随系统外观','自动切换浅色和深色主题。',True)]
            for i,(title,sub,enabled) in enumerate(rows):
                yy=98+i*100;b.text(28,yy,title,15,w=700,weight='medium');b.text(28,yy+32,sub,12,b.c['sub'],700);b.rect(803,yy+6,46,26,b.c['green'],13);b.circle(826,yy+9,20,b.c['card']);b.line(28,yy+81,867,yy+81)
            b.text(28,324,'应用语言',15,w=700,weight='medium');b.button(646,319,'跟随系统',w=202);b.text(28,361,'重启应用后生效；日期与容量格式跟随区域设置。',12,b.c['sub'],820)
            b.text(28,448,'全局快捷键',18,w=790,weight='medium')
            table(b,28,492,840,[('操作',480),('快捷键',200),('修改',160)],[['打开 Maco','⌃ ⌥ M','点击录制'],['打开日历','⌃ ⌥ C','点击录制']],62)
            b.text(28,699,'Maco 1.0 · 20261215.2',13,b.c['sub'],820);b.text(28,735,'设置自动保存，无需额外点击保存按钮。',11,b.c['sub'],820)
        else:
            b.tag(28,81,'正在监听','green',110);b.text(28,136,'开启 Web 后台服务',15,w=740,weight='medium');b.rect(803,yy:=137,46,26,b.c['green'],13);b.circle(826,yy+3,20,b.c['card'])
            b.text(28,185,'本机地址',11,b.c['sub'],800);b.text(28,213,'http://127.0.0.1:17863',16,w=810,weight='mono');b.line(28,262,867,262)
            b.text(28,292,'允许局域网 IP 访问',15,w=740,weight='medium');b.rect(803,294,46,26,b.c['green'],13);b.circle(826,297,20,b.c['card']);b.text(28,334,'管理员会话仅允许真实本机连接，忽略伪造的转发地址。',12,b.c['sub'],820)
            b.rect(28,392,840,108,b.c['amberSoft'],13);b.text(48,410,'局域网 HTTP 为明文连接',15,b.c['amber'],790,weight='medium');b.text(48,447,'敏感远程访问请使用 SSH 隧道。当前版本未提供原生 HTTPS。',12,b.c['amber'],790)
            b.button(28,531,'打开 Web 管理',True,223);b.text(28,592,'AI 访问授权',19,w=820,weight='medium');b.text(28,635,'新令牌默认只读；迁移、清理、自动化和容器管理需单独授予。',12,b.c['sub'],820)
            b.text(28,674,'分享页会显示权限、有效期与撤销入口。令牌不出现在操作日志中。',12,b.c['sub'],820);b.text(28,735,'后台调度随服务运行；需要原生引擎的文件操作请保持 Maco 打开。',11,b.c['sub'],820)
    return b

def privacy():
    b=Board('19-privacy','隐私与安全','overview',subtitle='清楚地知道 Maco 获得了哪些权限，以及权限用于什么操作。')
    with b.card('Privacy capabilities',260,142,1136,480):
        b.text(28,25,'应用访问权限',22,w=1050,weight='medium')
        rows=[[('two','文件与目录','迁移、校验、恢复与清理'),'仅已授权目录','来源 / 目标按任务检视',('tag','按需授权','blue')],[('two','日历','显示与创建日程'),'系统日历权限','系统设置中管理',('tag','已授权','green')],[('two','凭据','AI 服务 / Web 管理'),'Keychain / 令牌摘要','不在日志中显示明文',('tag','已保护','green')],[('two','后台服务','监控与定时任务'),'当前用户登录服务','系统登录项中可关闭',('tag','运行中','green')],[('two','Web 管理','本机与可选局域网监听'),'管理员仅限真实回环','新 AI 令牌默认只读',('tag','已启用','green')]]
        table(b,28,90,1080,[('能力 / 用途',340),('边界',270),('管理方式',300),('状态',170)],rows,66)
    with b.card('Security notice',260,642,1136,304):
        b.icon('lock',30,29,28);b.text(78,28,'安全能力持续演进',22,w=1000,weight='medium');b.text(30,101,'输入校验、并发限制、访问范围、日志脱敏和发布签名共同构成保护边界。',14,w=1070)
        b.text(30,151,'权限不足会展示具体原因；不会通过关闭系统保护来绕过访问限制。',13,b.c['sub'],1070);b.text(30,198,'局域网 HTTP 不加密，敏感远程访问请使用 SSH 隧道。',13,b.c['amber'],1070)
        b.button(30,241,'前往 Web 设置',w=220,action='15-web')
    return b

def network():
    b=Board('20-network','网络与连接','network',subtitle='查看连通性、延迟与上传下载趋势，不把复杂工具堆在概览里。')
    for x,label,value,sub,kind in [(260,'当前连接','Wi-Fi','信号良好 · 本机网络','green'),(648,'往返延迟','12 ms','最近 60 秒 · 示例目标','blue'),(1036,'下载 / 上传','2.4 / 0.3','MB/s · 当前速率','rose')]:kpi(b,x,142,360,label,value,sub,kind)
    with b.card('Network timeline',260,312,1136,350):
        b.text(26,23,'网络趋势',20,w=700,weight='medium');b.text(26,67,'蓝色 下载    玫红 上传',11,b.c['sub'],1000);vals=[3,6,5,12,7,9,8,17,12,8,19,15,22,14,20,18,13,20,17,13,21,18]
        b.spark(28,120,1080,151,vals);b.poly([[28+i*1080/21,260-v*3.2] for i,v in enumerate(vals[::-1])],b.c['rose'],2);b.text(28,305,'60 秒前',11,b.c['sub'],1000)
    with b.card('Connectivity checks',260,682,1136,264):
        b.text(26,22,'连接检查',19,w=800,weight='medium');table(b,26,78,1084,[('目标',430),('状态',220),('延迟',200),('最近更新',234)],[['路由器',('tag','正常','green'),'3 ms','16:10:12'],['公网连通性',('tag','正常','green'),'12 ms','16:10:12']],60)
    return b

def tools_board():
    b=Board('21-tools','应用与开发','apps',subtitle='规划页 · 将应用、开发者工具、文件和系统工具分组，避免侧栏继续增长。')
    tiles=[('应用管理','已安装应用、启动入口与应用数据','apps'),('开发者工具','Xcode 路径引导与开发环境检查','storage'),('文件管理','目录定位与文件工具','logs'),('系统工具','设备概况与系统入口','settings')]
    for i,(title,sub,key) in enumerate(tiles):
        with b.card(title,260+(i%2)*578,142+(i//2)*285,558,263):
            b.circle(28,27,47,b.c['blueSoft']);b.icon(key,41,40,21,b.c['blue']);b.text(28,101,title,25,w=490,weight='medium');b.text(28,148,sub,13,b.c['sub'],490);b.tag(28,202,'规划稿 · 待实现','amber',163)
    with b.card('Scope note',260,732,1136,214):
        b.text(28,27,'功能边界保持清晰',20,w=1050,weight='medium');b.text(28,82,'这些模块在当前仓库仍包含占位入口，本稿只确定导航与视觉规范，不把规划能力标为已完成。',14,b.c['sub'],1050)
        b.text(28,130,'已实现的迁移、清理、监控、日历、容器和自动化拥有独立高保真画板。',14,b.c['sub'],1050)
    return b

def shortcuts():
    b=Board('14-shortcuts','快捷键','overview',subtitle='全局唤起与应用内导航分组；点击组合录制新快捷键。')
    with b.card('Global shortcuts',260,142,1136,290):
        b.text(26,25,'全局快捷键',21,w=1060,weight='medium');b.text(26,65,'Maco 运行时，在其他应用前台也可使用。',12,b.c['sub'],1060)
        table(b,26,112,1084,[('操作',640),('组合',220),('修改',224)],[['打开 Maco','⌃ ⌥ M','点击录制'],['打开日历','⌃ ⌥ C','点击录制']],62)
    with b.card('Navigation shortcuts',260,452,1136,494):
        b.text(26,25,'应用内导航',21,w=1060,weight='medium')
        table(b,26,86,1084,[('操作',640),('组合',220),('修改',224)],[['概览','⌘ 1','点击录制'],['系统监控','⌘ 2','点击录制'],['磁盘管理','⌘ 3','点击录制'],['系统清理','⌘ 4','点击录制'],['日历与计划','⌘ 5','点击录制']],59)
        b.text(26,442,'录制时即时检查冲突；Esc 取消；清除快捷键不会影响系统组合。',12,b.c['sub'],1060)
    return b

def foundation():
    b=Board('00-foundation','Maco / Quiet Utility',shell=False,page='01 · 设计基础')
    b.rect(0,0,1440,1000,b.c['bg']);b.text(48,37,'Maco',26,weight='medium',w=1000);b.text(48,95,'让复杂任务，有序发生。',55,w=1320,weight='medium')
    b.text(50,179,'设计方向 / Quiet Utility · 参考图元素分析与产品转译',16,b.c['sub'],1300)
    for i,(name,color,desc) in enumerate([('Canvas','#F3F4F1','暖灰背景'),('Surface','#FCFCFA','纸白卡片'),('Ink','#171B19','深墨正文'),('Accent','#285DEB','清晰的动作蓝'),('Sage','#237B57','安全与完成'),('Rose','#A44D71','失败与关注')]):
        xx=48+i*225;b.rect(xx,247,205,100,color,16);b.text(xx,365,name,17,w=205,weight='medium');b.text(xx,399,color,12,b.c['sub'],205,weight='mono');b.text(xx,430,desc,12,b.c['sub'],205)
    with b.card('Reference analysis',48,502,660,420):
        b.text(28,26,'从参考图提取什么',23,w=600,weight='medium')
        notes=[('01','克制的层级','大数字主导信息，标题、说明、元数据依次降低权重。'),('02','安静的容器','暖灰底、细边框、20–24 px 圆角，少用重阴影。'),('03','小面积情绪色','蓝橙渐变只用于洞察卡片，其余交给数据表达。'),('04','有节奏的版面','侧栏与主区分离，卡片以统一网格对齐。')]
        for i,(n,t,s) in enumerate(notes):
            yy=96+i*77;b.text(28,yy,n,12,b.c['blue'],44);b.text(78,yy-3,t,16,w=550,weight='medium');b.text(78,yy+27,s,12,b.c['sub'],550)
    with b.card('Maco translation',732,502,660,420):
        b.text(28,26,'转译到 Maco',23,w=600,weight='medium')
        for i,(t,s) in enumerate([('1440 × 1000 基准画板','224 px 导航区 · 24 px 间距 · 内容按任务选择密度。'),('数据用表格，状态用卡片','迁移、清理和日志保留可扫描的列与固定操作区。'),('执行过程持续可见','独立窗口、可见队列、S 型流程、阶段与总进度分开。'),('安全是交互的一部分','先检视再执行；失败留结果；权限边界用明确文字说明。')]):
            yy=96+i*77;b.text(28,yy-3,t,16,w=600,weight='medium');b.text(28,yy+29,s,12,b.c['sub'],600)
    b.text(48,953,'样例内容仅用于设计 · 不读取账号凭据 · 不改变真实迁移任务',11,b.c['sub'],1300)
    return b

def components():
    b=Board('00-components','组件与交互规范',shell=False,page='01 · 设计基础');b.rect(0,0,1440,1000,b.c['bg']);b.text(48,37,'组件与交互规范',38,w=1320,weight='medium');b.text(50,100,'可复用视觉语言 · 表格密度、状态、进度与操作层级',15,b.c['sub'],1300)
    with b.card('Type scale',48,163,421,371):
        b.text(24,22,'Typography',17,w=370,weight='medium');b.text(24,77,'102.1',58,w=370);b.text(24,165,'页面标题 / 30',30,w=380,weight='medium');b.text(24,219,'卡片标题 / 18',18,w=370,weight='medium');b.text(24,267,'正文 / 14 · 数据可扫描',14,w=370);b.text(24,311,'辅助信息 / 12 · 不低于必要可读尺寸',12,b.c['sub'],370)
    with b.card('Controls',489,163,421,371):
        b.text(24,22,'Actions',17,w=370,weight='medium');b.button(24,78,'开始迁移',True,176,'05-migration');b.button(216,78,'返回方案',w=176,action='04-review')
        b.tag(24,148,'运行中','blue',100);b.tag(135,148,'已完成','green',100);b.tag(246,148,'已暂停','amber',145);b.tag(24,194,'需要处理','rose',145)
        b.text(24,250,'一个区域只保留一个主要动作。',13,w=370);b.text(24,285,'选择能平铺就平铺；次要操作放更多。',12,b.c['sub'],370);b.text(24,320,'按钮高 36 · 表格行 60 · 圆角 10',12,b.c['sub'],370)
    with b.card('Progress',930,163,462,371):
        b.text(24,22,'Progress & Motion',17,w=410,weight='medium');b.text(24,79,'已知进度 · 64%',13,w=410);b.progress(24,117,412,.64)
        b.text(24,162,'未知进度 · 尚未产生可量化数据',13,w=410);b.progress(24,200,412,0)
        b.text(24,244,'数值未到达前，不预填中间进度。',12,b.c['sub'],410);b.text(24,277,'进度更新 180 ms · 不伪造剩余时间。',12,b.c['sub'],410);b.text(24,310,'支持减少动态效果；执行图标旋转。',12,b.c['sub'],410)
    with b.card('Table design',48,554,1344,367):
        b.text(24,23,'Table / 紧凑但不拥挤',20,w=1260,weight='medium')
        table(b,24,83,1296,[('',44),('项目 / 目录',430),('逻辑容量',170),('状态',240),('操作',412)],[[('check',True),('two','Apple 开发数据','~/Library/Developer'),'35.2 GB',('tag','可迁移','blue'),'检视方案  →'],[('check',False),('two','用户缓存','~/.cache'),'61.8 GB',('tag','已在外置','green'),'查看记录  →']],68,selected=(0,))
        b.text(24,293,'行选中态不依赖颜色 alone：复选框、状态文字和对勾共同表达。右键与行内复制并存。',13,b.c['sub'],1270)
    b.text(48,955,'字体：PingFang SC / Helvetica Neue / Menlo · 间距：4 / 8 / 12 / 16 / 24 / 32',11,b.c['sub'],1300)
    return b

def widgets():
    b=Board('18-widgets','桌面小组件',shell=False,page='04 · 深色与小组件');b.rect(0,0,1440,1000,b.c['bg']);b.text(48,37,'桌面小组件',38,w=1320,weight='medium');b.text(50,103,'面向扫视的信息密度 · 小日历不放上月、下月等常用操作按钮',15,b.c['sub'],1300)
    with b.card('Calendar widget / medium',48,181,660,366):
        b.text(25,24,'12 月',25,w=580,weight='medium');b.tag(529,25,'星期二','blue',105)
        for col,d in enumerate('一二三四五六日'):b.text(24+col*88,83,d,12,b.c['sub'],84,align='center')
        for i in range(28):
            xx=24+(i%7)*88;yy=124+(i//7)*49;day=i+1
            if day==15:b.circle(xx+23,yy-3,37,b.c['blue'])
            b.text(xx,yy,str(day),16,'#FFFFFF' if day==15 else b.c['rose'] if i%7>4 else b.c['text'],84,align='center')
        b.text(24,325,'大雪 12/7  ·  冬至 12/22',11,b.c['sub'],610)
    with b.card('Task widget / medium',732,181,660,366):
        b.text(25,24,'本周任务',25,w=580,weight='medium');b.text(25,71,'12/14 — 12/20',12,b.c['sub'],580)
        for i,(label,left,length,color) in enumerate([('SDK 配置',0,2,'blue'),('Maco 体验',1,4,'green'),('发布验证',4,2,'rose')]):
            yy=124+i*63;b.text(25,yy,label,12,w=150);b.rect(182+left*60,yy-1,length*60,29,b.c[color+'Soft'],7);b.text(190+left*60,yy+4,label,10,b.c[color],length*60-10)
        b.text(25,324,'点击进入任务甘特图',11,b.c['sub'],580)
    with b.card('Disk widget / small',48,589,310,312):
        b.text(24,23,'Macintosh HD',16,w=260,weight='medium');b.text(24,82,'102.1',49,w=260);b.text(24,154,'GB 可用',13,b.c['sub'],260);b.progress(24,207,262,.794);b.text(24,249,'已用 79.4% · APFS',11,b.c['sub'],260)
    with b.card('Status widget / small',380,589,328,312):
        b.text(24,23,'迁移状态',16,w=280,weight='medium');b.tag(24,76,'执行中','blue',118);b.text(24,128,'52%',48,w=280);b.progress(24,202,280,.52);b.text(24,244,'Apple 开发数据 · 35.2 GB',11,b.c['sub'],280);b.text(24,273,'规划组件 · 先遵循只读边界',10,b.c['sub'],280)
    with b.card('Widget handoff notes',732,589,660,312):
        b.text(26,25,'小组件与主应用保持一致',22,w=600,weight='medium')
        for i,s in enumerate(['日历支持周末、节假日、补班、节气和跨天任务。','小组件优先只读；点击进入主应用对应页面。','容量与任务进度使用共享快照，不在扩展内启动迁移。','缺少快照或外置磁盘断开时，用文字展示状态。']):b.text(26,91+i*44,s,13,b.c['sub'],604)
    return b

def make_scenes():
    foundation();components();overview();monitor();storage();cleanup();review();confirm();migration();migration('05-paused','paused');migration('05-failed','failed');result();rollback_review();migration('06-rollback',rollback=True);calendar_board();gantt();containers();automation();ai();logs();settings();shortcuts();settings(True);privacy();network();tools_board();overview('16-dark-overview',True);storage('17-dark-storage',True);widgets()
    for b in ARTS:
        if b.slug.startswith(('16-','17-')):b.page='04 · 深色与小组件'

# SVG and Sketch share the scene graph: text stays text, all controls stay vectors.
def escape(s):return html.escape(str(s),quote=True)
def svg_node(n):
    x,y,w,h=(n[k] for k in ('x','y','w','h'));t=n['type']
    if t=='group':
        s=f'<g transform="translate({x},{y})"><title>{escape(n["name"])}</title>'+''.join(svg_node(o) for o in n['children'])+'</g>'
        return f'<a href="#{n["action"]}">{s}</a>' if n.get('action') else s
    if t=='text':
        font="Menlo, monospace" if n['weight']=='mono' else "Helvetica Neue, PingFang SC, sans-serif"
        weight=500 if n['weight']=='medium' else 300 if n['size']>40 else 400
        anchor='middle' if n['align']=='center' else 'start';xx=x+w/2 if anchor=='middle' else x
        return f'<text x="{xx}" y="{y+n["size"]*1.1}" fill="{n["color"]}" font-family="{font}" font-size="{n["size"]}" font-weight="{weight}" text-anchor="{anchor}">{escape(n["text"])}</text>'
    if t=='path':
        p=' '.join(f'{a+x},{bb+y}' for a,bb in n['points'])
        return f'<polyline points="{p}" fill="none" stroke="{n["color"]}" stroke-width="{n["thickness"]}" stroke-linejoin="round" stroke-linecap="round"/>'
    fill=n.get('fill','none');stroke=n.get('stroke') or 'none';prefix=''
    if n.get('gradient'):
        colors=n['gradient'];gid=n['id'];prefix=f'<defs><linearGradient id="{gid}" x1="0" y1="0" x2="1" y2="1">'+''.join(f'<stop offset="{i/(len(colors)-1)}" stop-color="{col}"/>' for i,col in enumerate(colors))+'</linearGradient></defs>';fill=f'url(#{gid})'
    if t=='oval':return prefix+f'<ellipse cx="{x+w/2}" cy="{y+h/2}" rx="{w/2}" ry="{h/2}" fill="{fill}" stroke="{stroke}"/>'
    return prefix+f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{n.get("r",0)}" fill="{fill}" stroke="{stroke}"/>'

def svg_board(b):return '<svg xmlns="http://www.w3.org/2000/svg" width="1440" height="1000" viewBox="0 0 1440 1000">'+''.join(svg_node(n) for n in b.root['children'])+'</svg>'

def generate_previews():
    (OUT/'svg').mkdir(exist_ok=True)
    for b in ARTS:(OUT/'svg'/f'{b.slug}.svg').write_text(svg_board(b))
    # Local, read-only presentation prototype. It performs no Maco operations.
    items=[{'slug':b.slug,'title':b.title,'page':b.page,'svg':svg_board(b)} for b in ARTS]
    data=json.dumps(items,ensure_ascii=False).replace('</','<\\/')
    page='''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>Maco · Quiet Utility 设计稿</title><style>*{box-sizing:border-box}body{margin:0;background:#dce0da;color:#171b19;font:13px -apple-system,BlinkMacSystemFont,sans-serif}header{height:58px;background:#fcfcfa;display:flex;gap:18px;align-items:center;padding:0 24px;position:sticky;top:0;z-index:2;border-bottom:1px solid #d7dcd4}header strong{font-size:17px}select{padding:7px 12px;border:1px solid #d7dcd4;border-radius:8px;background:white;max-width:540px}#stage{padding:32px;display:grid;place-items:start center}svg{max-width:100%;height:auto;box-shadow:0 18px 70px #202e1a15;border-radius:24px}a{cursor:pointer}#note{margin-left:auto;color:#737970;font-size:11px}button{border:1px solid #d7dcd4;border-radius:8px;background:#fcfcfa;padding:8px 12px;cursor:pointer}</style><header><strong>Maco / Quiet Utility</strong><select id="pages" aria-label="选择设计画板"></select><button id="prev">←</button><button id="next">→</button><span id="note">静态交互设计稿 · 所有数据均为示例</span></header><main id="stage"></main><script>const boards=__DATA__;const menu=document.querySelector('#pages');boards.forEach(b=>{let o=document.createElement('option');o.value=b.slug;o.textContent=b.page+' / '+b.title;menu.append(o)});function show(){let id=location.hash.slice(1)||'01-overview';let b=boards.find(x=>x.slug===id)||boards[0];menu.value=b.slug;document.querySelector('#stage').innerHTML=b.svg;document.title=b.title+' · Maco 设计稿'}menu.onchange=()=>location.hash=menu.value;document.querySelector('#prev').onclick=()=>{let i=boards.findIndex(x=>x.slug===menu.value);location.hash=boards[(i+boards.length-1)%boards.length].slug};document.querySelector('#next').onclick=()=>{let i=boards.findIndex(x=>x.slug===menu.value);location.hash=boards[(i+1)%boards.length].slug};window.onhashchange=show;show();</script></html>'''
    if '--complete' in sys.argv:
        page=page.replace("location.hash.slice(1)||'01-overview'","location.hash.slice(1)||'69-design-index'")
    (OUT/'index.html').write_text(page.replace('__DATA__',data))
    (OUT/'scenes.json').write_text(json.dumps([b.root for b in ARTS],ensure_ascii=False,indent=2))

def schema_defaults(schema,definitions):
    if '$ref' in schema:return schema_defaults(definitions[schema['$ref'].split('/')[-1]],definitions)
    if 'const' in schema:return schema['const']
    if 'enum' in schema:return schema['enum'][0]
    if 'oneOf' in schema:return schema_defaults(schema['oneOf'][0],definitions)
    t=schema.get('type')
    if t=='object':return {k:schema_defaults(schema['properties'][k],definitions) for k in schema.get('required',[])}
    if t=='array':return []
    if t=='boolean':return False
    if t in ('number','integer'):return 0
    if t=='string':
        if schema.get('title')=='UUID':return uid('default')
        return ''
    return {}

def color(hex):
    if hex=='none':hex='#00000000'
    v=hex.lstrip('#');a=int(v[6:8],16)/255 if len(v)==8 else 1
    return dict(_class='color',red=int(v[:2],16)/255,green=int(v[2:4],16)/255,blue=int(v[4:6],16)/255,alpha=a)

def write_sketch():
    import jsonschema
    ps=json.loads((SCHEMA/'page.schema.json').read_text());defs=ps['definitions']
    def template(name):return schema_defaults(defs[name],defs)
    def style(n):
        s=template('Style');s['do_objectID']=uid(n['id']+'/style');s.update(fills=[],borders=[],shadows=[],innerShadows=[])
        def valid_gradient(g):
            g.update(gradientType=0,elipseLength=0,**{'from':'{0, 0}','to':'{1, 1}'},stops=[dict(_class='gradientStop',color=color('#000000'),position=0),dict(_class='gradientStop',color=color('#FFFFFF'),position=1)])
        def fill(filltype,col):
            f=template('Fill');f.update(isEnabled=True,color=color(col),fillType=filltype);f['contextSettings']['opacity']=1;valid_gradient(f['gradient']);return f
        if n.get('fill') and n['fill']!='none' or n.get('gradient'):
            f=fill(1 if n.get('gradient') else 0,n.get('fill') or '#000000')
            if n.get('gradient'):
                f['gradient'].update(gradientType=0,elipseLength=0,**{'from':'{0, 0}','to':'{1, 1}'},stops=[dict(_class='gradientStop',color=color(c),position=i/(len(n['gradient'])-1)) for i,c in enumerate(n['gradient'])])
            s['fills']=[f]
        if n.get('stroke') or n['type']=='path':
            border=template('Border');border.update(isEnabled=True,color=color(n.get('stroke') or n['color']),thickness=n.get('thickness',1),fillType=0,position=0);border['contextSettings']['opacity']=1;valid_gradient(border['gradient']);s['borders']=[border]
            s['borderOptions'].update(isEnabled=True,lineCapStyle=1,lineJoinStyle=1)
        return s
    def convert(n):
        typ={'rect':'Rectangle','oval':'Oval','path':'ShapePath','text':'Text','group':'Group','artboard':'Artboard'}[n['type']]
        o=template(typ);o.update(do_objectID=n.get('id') or uid(n['slug']),name=n['name'],isVisible=True,resizingConstraint=63,booleanOperation=-1)
        o['frame'].update(x=n['x'],y=n['y'],width=n['w'],height=n['h'])
        o['exportOptions']['includedLayerIds']=[]
        if n['type']=='artboard':o.update(hasBackgroundColor=True,backgroundColor=color(LIGHT['bg']),includeBackgroundColorInExport=True,resizesContent=False,hasClickThrough=True)
        if n['type']=='group':o.update(hasClickThrough=False,groupLayout={'_class':'MSImmutableFreeformGroupLayout'})
        if n.get('action') and n['action'] in {b.slug for b in ARTS}:o['flow']=dict(_class='MSImmutableFlowConnection',destinationArtboardID=uid(n['action']),animationType=0)
        if 'children' in n:o['layers']=[convert(v) for v in n['children']]
        if n['type'] in ('rect','oval','path'):
            o['style']=style(n);o['isClosed']=n['type']!='path'
            if n['type']=='rect':o.update(fixedRadius=n.get('r',0),hasConvertedToNewRoundCorners=True,needsConvertionToNewRoundCorners=False)
            pts=[[0,0],[1,0],[1,1],[0,1]]
            if n['type']=='oval':pts=[[.5,0],[1,.5],[.5,1],[0,.5]]
            if n['type']=='path':pts=[[x/n['w'],y/n['h']] for x,y in n['points']]
            o['points']=[]
            for x,y in pts:
                p=template('CurvePoint');p.update(point='{'+f'{x}, {y}'+'}',curveFrom='{'+f'{x}, {y}'+'}',curveTo='{'+f'{x}, {y}'+'}',cornerRadius=n.get('r',0),curveMode=1)
                if n['type']=='oval':
                    controls={(0.5,0):((.223857625,0),(.776142375,0)),(1,.5):((1,.223857625),(1,.776142375)),(.5,1):((.776142375,1),(.223857625,1)),(0,.5):((0,.776142375),(0,.223857625))}
                    a,z=controls[(x,y)];p.update(curveMode=2,hasCurveFrom=True,hasCurveTo=True,curveFrom='{'+f'{a[0]}, {a[1]}'+'}',curveTo='{'+f'{z[0]}, {z[1]}'+'}')
                o['points'].append(p)
        if n['type']=='text':
            contains_cjk=any(ord(c)>0x2E7F for c in n['text'])
            font='Menlo-Regular' if n['weight']=='mono' else ('PingFangSC-Medium' if n['weight']=='medium' else 'PingFangSC-Regular') if contains_cjk else 'HelveticaNeue-Medium' if n['weight']=='medium' else 'HelveticaNeue-Light' if n['size']>40 else 'HelveticaNeue'
            attrs={'MSAttributedStringFontAttribute':dict(_class='fontDescriptor',attributes=dict(name=font,size=n['size'])),'MSAttributedStringColorAttribute':color(n['color']),'textStyleVerticalAlignmentKey':0,'paragraphStyle':dict(_class='paragraphStyle',alignment=2 if n['align']=='center' else 0,maximumLineHeight=n['size']*1.55,minimumLineHeight=n['size']*1.55)}
            o['attributedString']=dict(_class='attributedString',string=n['text'],attributes=[dict(_class='stringAttribute',location=0,length=len(n['text'].encode('utf-16-le'))//2,attributes=attrs)])
            o['textBehaviour']=1;o['glyphBounds']='{{0, 0}, {'+f'{n["w"]}, {n["h"]}'+'}}';o['lineSpacingBehaviour']=2
            o['style']=style(n);o['style']['textStyle']=dict(_class='textStyle',verticalAlignment=0,encodedAttributes=attrs)
        return o
    pages=[]
    for page_name in dict.fromkeys(b.page for b in ARTS):
        p=schema_defaults(ps,defs);p.update(do_objectID=uid(page_name),name=page_name,isVisible=True,hasClickThrough=True,resizingConstraint=63,booleanOperation=-1)
        p['frame'].update(width=0,height=0,x=0,y=0)
        p['layers']=[]
        for i,b in enumerate(x for x in ARTS if x.page==page_name):
            obj=convert(b.root);obj['frame'].update(x=(i%4)*1560,y=(i//4)*1140);p['layers'].append(obj)
        pages.append(p)
    ds=json.loads((SCHEMA/'document.schema.json').read_text());d=schema_defaults(ds,ds['definitions']);d['do_objectID']=uid('document');d['assets']['do_objectID']=uid('assets');d['currentPageIndex']=1;d['colorSpace']=1
    d['pages']=[dict(_class='MSJSONFileReference',_ref_class='MSImmutablePage',_ref='pages/'+p['do_objectID']) for p in pages]
    d['layerStyles']['do_objectID']=uid('shared-layer-styles');d['layerTextStyles']['do_objectID']=uid('shared-text-styles')
    classes={defs[k].get('properties',{}).get('_class',{}).get('const'):k for k in defs}
    validators={}
    def validate_layer(layer,schema):
        children=layer.get('layers',[]);own=dict(layer)
        if 'layers' in own:own['layers']=[]
        key=layer['_class']
        if key not in validators: validators[key]=jsonschema.Draft7Validator(dict(schema,definitions=defs))
        validator=validators[key]
        errors=list(validator.iter_errors(own))
        if errors:
            print('Invalid layer:',layer.get('name'),layer.get('_class'))
            for e in errors[:12]:print(list(e.path),e.message[:400])
            raise ValueError('Sketch schema validation failed')
        for child in children:validate_layer(child,defs[classes[child['_class']]])
    for p in pages:validate_layer(p,ps)
    jsonschema.Draft7Validator(ds).validate(d)
    ms=json.loads((SCHEMA/'meta.schema.json').read_text());meta=schema_defaults(ms,ms['definitions']);meta.update(version=136,compatibilityVersion=99,appVersion='73.1',build=97000,commit='maco-design-interchange',autosaved=0,variant='NONAPPSTORE',app='com.bohemiancoding.sketch3')
    meta['created']={k:meta[k] for k in meta['created']}
    meta['pagesAndArtboards']={p['do_objectID']:dict(name=p['name'],artboards={a['do_objectID']:dict(name=a['name']) for a in p['layers']}) for p in pages}
    jsonschema.Draft7Validator(ms).validate(meta)
    user={'document':{'pageListHeight':160,'pageListCollapsed':0}}
    # User schema allows per-document UI state only; no account metadata is exported.
    us=json.loads((SCHEMA/'user.schema.json').read_text());jsonschema.Draft7Validator(us).validate(user)
    with zipfile.ZipFile(OUT/(BASENAME+'.sketch'),'w',zipfile.ZIP_DEFLATED) as z:
        for name,obj in [('document.json',d),('meta.json',meta),('user.json',user)]+[('pages/'+p['do_objectID']+'.json',p) for p in pages]:z.writestr(name,json.dumps(obj,ensure_ascii=False))
        preview=OUT/'png/01-overview.png'
        if preview.exists():z.write(preview,'previews/preview.png')
    manifest=dict(title='Maco · Quiet Utility',version=2 if '--complete' in sys.argv else 1,artboards=len(ARTS),pages=len(pages),nativeText=True,editableVectors=True,productionCodeChanged=False,boards=[dict(slug=b.slug,title=b.title,page=b.page) for b in ARTS])
    (OUT/'manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2))
    print(json.dumps(manifest,ensure_ascii=False,indent=2))

if __name__=='__main__':
    make_scenes()
    if '--complete' in sys.argv:
        from supplemental_design import supplement
        coverage = supplement(globals())
        (OUT/'coverage.json').write_text(json.dumps(coverage,ensure_ascii=False,indent=2))
    generate_previews();write_sketch()
