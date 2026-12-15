"""Editable secondary screens. Uses only authored example data, never production state."""
import math


def supplement(d):
    Board, table, kpi = d['Board'], d['table'], d['kpi']
    coverage=[]
    pages=['05 · 磁盘与项目','06 · 清理与日历','07 · 容器与自动化','08 · 账号与网络','09 · 工具规划','10 · Web 与适配']
    def board(slug,title,section,page,source,subtitle='',state='现有功能设计',dark=False,shell=True):
        b=Board(slug,title,section,dark=dark,shell=shell,subtitle=subtitle,page=pages[page])
        coverage.append(dict(slug=slug,title=title,source=source,scope=state,page=pages[page]))
        return b
    def cut(text,width,size=12):
        used=0;out=''
        for ch in str(text):
            used+=size*(1 if ord(ch)>0x2e7f else .57)
            if used>width-size:return out+'…'
            out+=ch
        return out
    def para(b,x,y,text,w=1000,size=13,color=None,line=24):
        rows=[]
        for chunk in text.split('\n'):
            row='';used=0
            for ch in chunk:
                amount=size*(1 if ord(ch)>0x2e7f else .57)
                if used+amount>w and row: rows.append(row);row='';used=0
                row+=ch;used+=amount
            rows.append(row)
        for i,row in enumerate(rows): b.text(x,y+i*line,row,size,color,w,h=line)
        return len(rows)*line
    def tabs(b,items,selected=0,y=142):
        xx=260
        for i,(label,target) in enumerate(items):
            ww=max(105,len(label)*14+36)
            b.button(xx,y,label,i==selected,ww,target);xx+=ww+10
    def banner(b,text,kind='blue',x=260,y=870,w=1136):
        b.rect(x,y,w,72,b.c[kind+'Soft'],14)
        b.icon('lock' if kind=='amber' else 'check',x+18,y+23,20,b.c[kind])
        para(b,x+52,y+16,text,w-74,12,b.c[kind],22)
    def field(b,x,y,label,value,w=1000,helper=None):
        b.text(x,y+9,label,13,b.c['sub'],190)
        b.rect(x+200,y,w-200,38,b.c['bg'],9,b.c['line'])
        b.text(x+213,y+9,cut(value,w-230,13),13,w=w-228)
        if helper:para(b,x+200,y+48,helper,w-210,11,b.c['sub'],20)
    def check(b,x,y,label,checked=True,w=980):
        b.rect(x,y+3,17,17,b.c['blue'] if checked else b.c['card'],4,None if checked else b.c['line'])
        if checked:b.icon('check',x+2,y+5,13,'#FFFFFF')
        b.text(x+29,y,label,13,w=w-29)
    def grid(b,x,y,w,cols,rows,rowh=62,selected=()):
        safe=[]
        for row in rows:
            result=[]
            for item,(_,cw) in zip(row,cols):
                if isinstance(item,tuple) and item[0]=='two': item=('two',cut(item[1],cw-26,13),cut(item[2],cw-26,10))
                elif not isinstance(item,tuple):item=cut(item,cw-26,12)
                result.append(item)
            safe.append(result)
        table(b,x,y,w,cols,safe,rowh,selected)
    def info(b,title,lines,y=682,h=155,x=260,w=1136,kind=None):
        with b.card(title,x,y,w,h):
            b.text(24,20,title,18,w=w-48,weight='medium')
            para(b,24,56,lines,w-48,12,b.c[kind] if kind else b.c['sub'],23)
    def footer(b,left,right,target,back='03-storage',note=''):
        if note:para(b,260,902,note,760,11,b.c['sub'],20)
        b.button(260,942,left,w=130,action=back)
        b.button(1166,942,right,True,230,target)
    def modal(slug,title,section,page,source,subtitle='',state='现有功能设计',h=710):
        b=board(slug,title,section,page,source,subtitle,state)
        b.rect(242,126,1176,852,b.c['soft'],22)
        b.rect(358,150,920,h,b.c['card'],22,b.c['line'],name='Dialog')
        b.text(394,181,title,25,w=810,weight='medium')
        para(b,394,231,subtitle,810,12,b.c['sub'],22)
        return b
    def modal_footer(b,right,target,back,w=230,y=806):
        b.line(394,y-20,1240,y-20)
        b.button(394,y,'取消',w=100,action=back)
        b.button(1240-w,y,right,True,w,target)

    # Disk management and project configuration.
    b=board('22-background-tasks','后台迁移任务','tasks',0,'BackgroundMigrationTasksView','只读任务台 · 主窗口关闭后，仍可查看后台状态。')
    tabs(b,[('全部任务','22-background-tasks'),('仅未结束','22-background-tasks')])
    b.tag(1236,146,'每 2 秒更新','blue',150)
    with b.card('Tasks table',260,202,1136,380):
        grid(b,20,20,1096,[('项目',230),('状态',135),('当前阶段',300),('传输方式',180),('容量',251)],[[('two','Apple 开发数据','~/Library/Developer'),('tag','执行中','blue'),'逐文件校验','直接拷贝','35.2 GB'],[('two','Android 开发数据','~/Library/Android'),('tag','已完成','green'),'保留原件待验证','7z 分包','18.6 GB'],[('two','nvm Node 版本','~/.nvm'),('tag','已暂停','amber'),'分包 003 / 008','7z 分包','4.0 GB']],78,(0,))
    with b.card('Task detail read only',260,602,1136,244):
        b.text(24,23,'Apple 开发数据',21,w=700,weight='medium');b.tag(934,23,'查看状态','blue',170)
        b.text(24,74,'阶段进度 78%   ·   27.5 / 35.2 GB',15,w=800);b.progress(24,112,1088,.78)
        b.text(24,145,'来源：~/Library/Developer',12,b.c['sub'],1060)
        b.text(24,175,'目标：/Volumes/ExternalSSD/Maco-Migrations/UUID/data',12,b.c['sub'],1060)
        b.text(24,205,'此页不提供暂停、取消、继续或重试。需要操作时返回对应任务窗口。',11,b.c['sub'],1060)
    banner(b,'实时进度中断时显示最后更新时间与未知状态，不把历史记录当成仍在运行的任务。','amber')
    b=board('23-migration-history','记录与恢复','storage',0,'StorageMigrationView.history','已完成、暂停与失败的记录持续保留；每条记录对应原始目录。')
    tabs(b,[('数据迁移','03-storage'),('记录与恢复','23-migration-history')],1)
    with b.card('Migration records',260,202,1136,458):
        grid(b,20,20,1096,[('项目与原目录',360),('记录状态',170),('原件规则',240),('更新日期',186),('操作',140)],[[('two','Apple 开发数据','~/Library/Developer'),('tag','已迁移','green'),'内置原件待清理','12 月 15 日','检视恢复'],[('two','Android 开发数据','~/Library/Android'),('tag','已迁移','green'),'内置原件已释放','12 月 14 日','检视恢复'],[('two','nvm Node 版本','~/.nvm'),('tag','已暂停','amber'),'原路径未切换','12 月 14 日','继续任务'],[('two','npm 缓存','~/.npm'),('tag','失败','rose'),'已恢复原路径','12 月 13 日','查看结果']],84)
    info(b,'选中记录 · Apple 开发数据','UUID 映射记录项目名、原始目录、迁移目录与状态。恢复有独立预检与确认页。\n外置盘未连接时保留记录并禁用依赖该盘的操作；不通过路径名称猜测可删除数据。',y=680,h=178)
    footer(b,'返回项目','检视恢复方案','06-rollback-review')
    b=modal('24-project-editor','添加或修改项目','storage',0,'StorageMigrationView.projectEditor','通用数据目录作为高级入口；容量和状态由扫描服务读取，不需要手填。')
    field(b,394,303,'项目名称','我的构建数据',810)
    field(b,394,372,'数据目录','~/BuildData',810,'选择项目根目录；父子项目重叠时先提示范围。')
    b.button(1024,444,'选择目录…',w=180,action='27-directory-access')
    field(b,394,507,'逻辑容量','保存后自动统计',810)
    field(b,394,576,'状态','自动检测原路径、符号链接和所在磁盘',810)
    para(b,394,659,'修改配置只改变识别目录；不会在保存时移动、删除数据，也不会自动授予目录访问权限。',810,12,b.c['sub'])
    modal_footer(b,'保存并重新识别','03-storage','03-storage')
    b=board('25-project-policies','项目识别策略','storage',0,'MigrationProjectPolicyView','内置适配与自定义项目分开维护，可导入、导出和恢复上一版配置。')
    b.button(260,142,'导入策略…',w=145,action='26-policy-import');b.button(417,142,'导出策略…',w=145);b.button(574,142,'恢复上次配置',w=170)
    with b.card('Policy table',260,202,1136,536):
        grid(b,20,20,1096,[('启用',80),('项目',260),('项目根目录',450),('策略来源',180),('版本',126)],[[('check',True),'Apple 开发数据','~/Library/Developer','内置适配','v2'],[('check',True),'Android 开发数据','~/Library/Android','内置适配','v2'],[('check',True),'VS Code 数据','~/.vscode','内置适配','v2'],[('check',True),'用户缓存','~/.cache','内置适配','v2'],[('check',True),'我的构建数据','~/BuildData','自定义','v1']],84)
    banner(b,'禁用识别不会删除数据或迁移记录。策略导入只修改配置，不执行文件操作或自动授权。','amber',y=768)
    b.button(260,872,'返回磁盘管理',w=170,action='03-storage')
    b=modal('26-policy-import','检视策略变更','storage',0,'MigrationProjectPolicyView.preview','先检查策略版本、目录重叠和变更项，再决定应用。')
    b.tag(394,295,'maco-projects.json · v2','blue',320)
    grid(b,394,349,846,[('变更',110),('项目',240),('原目录 / 新目录',496)], [['新增','我的构建数据','~/BuildData'],['修改','VS Code 数据','~/.vscode/extensions → ~/.vscode'],['保留','Apple 开发数据','~/Library/Developer']],76)
    para(b,394,665,'检测到父子目录重叠时列出冲突并阻止应用。未知策略版本保留原配置，不直接覆盖。',810,12,b.c['amber'])
    modal_footer(b,'应用策略','25-project-policies','25-project-policies')
    b=board('27-directory-access','磁盘与目录访问','storage',0,'DirectoryAccess / StorageMigrationView','优先复用已授权的磁盘根目录；系统保护与隐私限制仍然生效。')
    with b.card('Permissions table',260,142,1136,360):
        grid(b,24,24,1088,[('范围',240),('路径',500),('状态',178),('操作',170)],[['内置磁盘','/',('tag','已授权','green'),'重新选择'],['外置磁盘','/Volumes/ExternalSSD',('tag','待授权','amber'),'授权磁盘'],['受保护数据','CoreSimulator / 系统隐私目录',('tag','需检查','amber'),'查看说明']],80)
    with b.card('Access instructions',260,522,1136,314):
        b.text(26,25,'这次授权用于什么',21,w=1000,weight='medium')
        for i,(t,s) in enumerate([('选择磁盘根目录','系统文件选择器中选定该磁盘；用户决定是否允许持久访问。'),('复用子目录访问','扫描、备份、迁移与恢复使用同一授权范围，避免逐目录重复选择。'),('遇到系统限制','显示实际受限目录和系统设置引导；不会承诺绕过 SIP、TCC 或只读卷。')]):
            y=85+i*70;b.tag(26,y,str(i+1),'blue',34);b.text(80,y,t,15,w=980,weight='medium');b.text(80,y+28,s,12,b.c['sub'],980)
    footer(b,'返回','选择外置磁盘…','03-storage')
    b=board('28-performance','性能检测与传输策略','storage',0,'SystemPerformanceProbe / MigrationPerformancePolicy','公共性能能力 · 检测结果用于建议，不代表真实迁移速度承诺。')
    for x,label,value,sub in [(260,'CPU 可用能力','4 线程','基于当前负载动态收敛'),(644,'可用内存','7.8 GB','保留内存保护与系统余量'),(1028,'外置顺序写入','420 MB/s','小样本检测 · 数据为示例')]:kpi(b,x,142,368,label,value,sub)
    with b.card('Policy results',260,316,1136,395):
        b.text(26,25,'建议迁移配置',21,w=1040,weight='medium')
        grid(b,26,82,1084,[('策略项',290),('建议值',250),('说明',544)],[['传输方式','7z 分包 / 直接拷贝','可在检视页再次选择，只检查差异项'],['分包与线程','每包 2 GB · 2 个线程','根据文件分布、磁盘吞吐和负载调整'],['资源保护','内存保护启用','压力下降后继续，不用过窄 CPU 限额反复失败']],80)
    info(b,'检测说明','检测有独立进度、取消和时间限制。检测失败沿用保守配置；界面展示检测时间与来源，不把旧结果标成实时。',y=732,h=128)
    b.button(260,894,'重新检测…',w=160);b.button(1136,894,'返回检视方案',True,260,'04-review')
    b=board('29-archive-details','7z 分包 · 详细进度','tasks',0,'MigrationArchiveTransfer / MigrationWorkflowView','详细模式在对应流程节点上展示当前分包，而不是只显示一个总百分比。')
    with b.card('Pipeline',260,142,1136,218):
        for i,(t,s,col) in enumerate([('创建分包','003 / 008 · 71%','blue'),('写入目标盘','002 / 008 · 已完成','green'),('解压分包','002 / 008 · 待处理','amber')]):
            x=26+i*368;b.tag(x,26,f'0{i+1}',col,42);b.text(x,76,t,19,w=330,weight='medium');b.text(x,116,s,13,b.c['sub'],330);b.progress(x,164,320,.71 if i==0 else 1 if i==1 else 0,b.c[col])
    with b.card('Archive table',260,380,1136,360):
        grid(b,24,24,1088,[('分包',350),('大小',140),('创建',160),('传输',160),('解压 / 校验',278)],[['migration.7z.001','2.0 GB',('tag','完成','green'),('tag','完成','green'),'已校验'],['migration.7z.002','2.0 GB',('tag','完成','green'),('tag','完成','green'),'等待解压'],['migration.7z.003','1.4 / 2.0 GB',('tag','进行中','blue'),'等待','等待']],80)
    banner(b,'压缩文件使用独立 archives 暂存目录，不能混在最终 data 目录。失败分包需按记录安全清理。','amber',y=766)
    footer(b,'返回流程','查看迁移日志','13-logs','05-migration')
    b=modal('30-release-original','验证工具后释放内置原件','storage',0,'MigrationTaskWindowController / StorageMigrationView','此步骤会永久删除记录中保留的内置原件；只有验证后才可确认。')
    grid(b,394,298,846,[('项目',260),('待删除的保留原件',416),('容量',170)],[['Apple 开发数据','~/Library/.maco-original-UUID','35.2 GB']],86)
    para(b,394,460,'外置副本已经完成文件校验，原路径通过符号链接访问。请实际打开 Xcode 并检验项目、模拟器和设备支持。',810,14)
    check(b,394,555,'我已验证相关应用可正常使用，并确认释放记录中的内置原件。',False,810)
    para(b,394,615,'如验证失败，保留原件并返回问题详情；不会自动清空其他目录，也不会删除迁移后的外置数据。',810,12,b.c['amber'])
    modal_footer(b,'确认释放原件','05-result','23-migration-history')
    b=board('31-failed-cleanup','失败残留检视','storage',0,'StorageMigrationView.failedCleanup','只处理有记录、已核对且不再被活动任务引用的残留。')
    with b.card('Residual data',260,142,1136,430):
        grid(b,24,24,1088,[('选择',70),('记录 / 目录',450),('容量',150),('引用检查',230),('方案',188)],[[('check',True),('two','压缩失败 · UUID A','archives / migration.7z.003'),'1.4 GB',('tag','无活动引用','green'),'可清理'],[('check',False),('two','已迁移项目 · UUID B','data / 最终迁移数据'),'18.6 GB',('tag','仍被链接使用','amber'),'保留'],[('check',True),('two','中断的备份 · UUID C','backup / 临时副本'),'3.2 GB',('tag','已恢复原路径','green'),'可清理']],92)
    info(b,'预计可释放 4.6 GB','先展示精确路径、来源记录和引用检查，再请求清理确认。无法证明为失败残留的目录不默认勾选。\n清理完成给出结果与实际释放空间；失败项保留，日志可复制。',y=592,h=220)
    footer(b,'返回','检视清理确认','35-cleanup-confirm')

    # Cleanup sub-pages and calendar secondary flows.
    b=board('32-space-plans','空间方案','cleanup',1,'SpaceReclaimView','将空间问题按数据类型组织：能清理、适合迁移、应在原应用管理。')
    tabs(b,[('空间方案','32-space-plans'),('清理缓存','33-cache-catalog'),('视频壁纸','34-wallpapers'),('清理命令','07-cleanup')])
    with b.card('Space plans',260,202,1136,412):
        grid(b,24,24,1088,[('方案',300),('受影响程序',220),('目录范围',360),('处理方式',208)],[['开发工具缓存','npm / pip / Xcode','工具实际配置的缓存目录','优先工具命令'],['照片图库','照片 / iCloud Photos','用户选定的 .photoslibrary','官方迁移引导'],['旧设备备份','Finder / iPhone / iPad','MobileSync / Backup','应用内管理'],['删除后仍被占用的文件','lsof / 持有文件的程序','诊断输出中的文件路径','只读检查']],76)
    info(b,'开发工具可重建缓存','优先使用对应工具命令。复制命令不会执行；一键执行先检查工具、目录、权限与占用，并展示确认。',y=634,h=182)
    b.button(288,752,'查看缓存目录',w=180,action='33-cache-catalog');b.button(480,752,'查看清理命令',w=180,action='07-cleanup')
    banner(b,'空间方案目录不自动删除。系统存储、照片图库与 Time Machine 等方案跳转到各自的官方管理入口。','amber')
    b=board('33-cache-catalog','可重建缓存','cleanup',1,'RebuildableCacheView','按实际目录统计逻辑容量与占盘，保留工具命令和复制入口。')
    tabs(b,[('空间方案','32-space-plans'),('清理缓存','33-cache-catalog'),('视频壁纸','34-wallpapers'),('清理命令','07-cleanup')],1)
    with b.card('Cache table',260,202,1136,444):
        grid(b,24,24,1088,[('项目',220),('程序',170),('目录',290),('占盘',130),('清理方法',170),('操作',108)],[['npm 缓存','npm / Node.js','~/.npm','3.2 GB','npm cache clean','复制'],['nvm 下载缓存','nvm','~/.nvm/.cache','620 MB','nvm cache clear','复制'],['pip 缓存','Python / pip','~/Library/Caches/pip','1.1 GB','pip cache purge','复制'],['Xcode 构建缓存','Xcode','Developer / DerivedData','9.8 GB','核对后删除','检视']],80)
    info(b,'选中 · npm 缓存','命令：npm cache clean --force\n清理当前 npm 配置指向的缓存；保留项目 node_modules，下次安装可能重新下载。',y=666,h=170)
    b.button(288,776,'复制清理命令',w=180);b.button(1090,776,'检视并执行…',True,276,'35-cleanup-confirm')
    banner(b,'来源目录可能已经通过链接迁移。清理前显示实际数据所在磁盘，不能把外置缓存当成可释放的内置空间。','amber')
    b=board('34-wallpapers','macOS 视频壁纸','cleanup',1,'WallpaperCacheView','仅检视已下载的视频资源；先切换为静态壁纸与非航拍屏保。')
    kpi(b,260,142,362,'已发现视频','28 个','来自已识别的壁纸缓存目录')
    kpi(b,642,142,362,'实际占盘','12.4 GB','示例统计，不是系统保证可释放量','green')
    kpi(b,1024,142,372,'已选资源','0 个','默认不选择当前使用的资源','amber')
    with b.card('Wallpaper cache list',260,312,1136,374):
        grid(b,24,24,1088,[('选择',70),('资源',310),('受影响程序',200),('所在目录',330),('占盘',178)],[[('check',False),'航拍视频 A.mov','macOS 壁纸 / 屏保','idleassetsd / 4KSDR240FPS','510 MB'],[('check',False),'航拍视频 B.mov','macOS 壁纸 / 屏保','idleassetsd / 4KHDR','460 MB'],[('check',False),'航拍视频 C.mp4','macOS 壁纸 / 屏保','wallpaper / aerials / videos','380 MB']],80)
    info(b,'清理范围与影响','只处理已列出的 .mov / .mp4 下载资源；不删除系统数据库、壁纸设置或其他文件。系统可能在再次选择该壁纸时重新下载。',y=706,h=138)
    footer(b,'返回清理','检视选中视频…','35-cleanup-confirm','07-cleanup')
    b=modal('35-cleanup-confirm','检视清理操作','cleanup',1,'CleanupCommandViewModel / RebuildableCacheView','每次执行前展示命令、实际目录、影响范围和预计释放空间。')
    grid(b,394,296,846,[('项目',220),('实际目录 / 所在磁盘',446),('占盘',180)],[['npm 缓存','~/.npm · ExternalSSD','3.2 GB']],80)
    b.rect(394,455,810,62,b.c['bg'],10);b.text(414,472,'npm cache clean --force',15,w=770,weight='mono')
    para(b,394,548,'此命令清理 npm 包内容缓存，后续安装可能重新下载。不会清理项目 node_modules；占盘统计不等于立刻可释放空间。',810,13)
    check(b,394,647,'我已核对清理范围，保存工作并停止相关安装任务。',False,810)
    para(b,394,705,'命令不可用时明确提示；只有没有工具命令的项目才进入目录删除方案。永久删除仍需用户确认。',810,12,b.c['amber'])
    modal_footer(b,'确认执行清理','36-cleanup-result','33-cache-catalog')
    b=board('36-cleanup-result','清理结果','cleanup',1,'RebuildableCacheView / CleanupCommandViewModel','保留每一项的结果、错误和日志；不会用关闭弹窗代替反馈。')
    kpi(b,260,142,362,'已完成','2 项','工具命令执行成功','green');kpi(b,642,142,362,'需处理','1 项','目录权限不足，保留该项','amber');kpi(b,1024,142,372,'可用空间变化','+4.1 GB','以清理前后同一磁盘采样为准','blue')
    with b.card('Cleanup results',260,312,1136,372):
        grid(b,24,24,1088,[('项目',260),('结果',170),('处理方式',330),('后续操作',328)],[['npm 缓存',('tag','完成','green'),'npm cache clean --force','下次安装可能重新下载'],['pip 缓存',('tag','完成','green'),'python3 -m pip cache purge','已记录命令退出状态'],['视频壁纸',('tag','未完成','amber'),'目录无写入权限','查看受限目录与授权说明']],84)
    info(b,'空间统计说明','展示统计时间和磁盘名称；APFS 快照、延迟回收与正在使用的文件可能影响可用空间变化。失败项不计入已完成。',y=704,h=145)
    b.button(260,892,'查看操作日志',w=180,action='13-logs');b.button(1136,892,'完成',True,260,'07-cleanup')
    b=modal('37-csv-invalid','CSV 配置格式错误','cleanup',1,'CleanupCSVViewModel / CleanupCSVRepository','先备份错误文件，再恢复默认配置，并告诉用户具体的行列与处理结果。')
    b.tag(394,298,'第 12 行 · command 列','rose',350)
    para(b,394,359,'检测到未闭合的双引号，当前 CSV 无法加载。原文件已按原样备份，默认配置已重新初始化。',810,15)
    grid(b,394,457,846,[('项目',220),('路径 / 结果',626)],[['原配置','Maco / Cleanup / cleanup.csv'],['错误备份','cleanup.invalid-2026-12-15.csv'],['加载状态','默认 37 条命令和 23 个空间方案（示例）']],66)
    para(b,394,728,'若备份失败，不覆盖错误文件；显示路径与权限原因，让用户自行保存。导入自定义命令仍需先检视执行范围。',810,12,b.c['amber'])
    modal_footer(b,'使用默认配置','07-cleanup','07-cleanup')
    b=modal('38-calendar-settings','日历设置','calendar',1,'CalendarSettingsView','内容撑开至最大高度；超出后仅内容滚动，标题与完成按钮固定。',h=790)
    for i,(label,value) in enumerate([('每周开始','跟随系统'),('日程显示天数','7 天'),('节假日地区','中国香港')]):field(b,394,294+i*62,label,value,810)
    for i,t in enumerate(['高亮周末','显示公众假期与补假','显示农历与节气','显示跨天日程与提醒事项']):check(b,394,502+i*40,t,True,810)
    b.line(394,682,1204,682);b.text(394,705,'显示的日历',17,w=800,weight='medium')
    grid(b,394,747,810,[('日历来源',440),('显示',180),('标记',190)],[['个人 · 本机',('check',True),('check',True)]],48)
    b.rect(1230,292,4,530,b.c['soft'],2);b.rect(1230,292,4,225,b.c['sub'],2)
    b.rect(358,850,920,90,b.c['card'],0);para(b,394,863,'香港显示政府公众假期及补假；无内地式周末补班。未收录年份不推算。',610,11,b.c['sub'],20)
    b.button(1080,182,'完成',True,124,'08-calendar')
    b=modal('39-event-editor','新建日程','calendar',1,'NewCalendarEventView','先检验日历写入权限与必填项；保存成功才关闭。')
    for i,(label,value) in enumerate([('标题','项目评审'),('开始','2026 / 12 / 18   10:00'),('结束','2026 / 12 / 18   11:00'),('日历','个人 · 本机'),('地点','会议室 / 会议链接')]):field(b,394,292+i*62,label,value,810)
    check(b,394,628,'全天日程',False,810)
    para(b,394,687,'结束时间不能早于开始时间；无可写日历时禁用保存并提供授权引导，避免“点击没有反应”。',810,12,b.c['amber'])
    modal_footer(b,'保存日程','40-day-detail','08-calendar')
    b=board('40-day-detail','日期与日程详情','calendar',1,'CalendarPanelView.agenda','选中日期、农历、节日和时间安排集中查看；保留进入甘特图入口。')
    with b.card('Selected day',260,142,350,700):
        b.text(28,28,'12 月',22,w=280);b.text(22,85,'18',104,w=280);b.text(28,223,'星期五 · 农历冬月初十',14,b.c['sub'],290)
        b.line(28,278,322,278);b.text(28,310,'当天安排',18,w=285,weight='medium');b.text(28,353,'2 项日程 · 1 项提醒',13,b.c['sub'],290)
        b.button(28,421,'返回月历',w=294,action='08-calendar');b.button(28,471,'查看甘特图',w=294,action='09-gantt')
    with b.card('Agenda timeline',630,142,766,700):
        b.text(28,28,'日程与提醒事项',22,w=650,weight='medium');b.button(565,24,'新建日程',True,170,'39-event-editor')
        for i,(time,title,sub,col) in enumerate([('10:00','项目评审','10:00—11:00 · 个人日历','blue'),('14:00','资料整理','14:00—15:30 · 本机日历','green'),('18:00','提交本周记录','提醒事项 · 未完成','amber')]):
            y=116+i*162;b.text(28,y,time,15,b.c['sub'],96);b.rect(130,y-6,604,123,b.c[col+'Soft'],14);b.text(152,y+11,title,20,w=540,weight='medium');b.text(152,y+54,sub,13,b.c[col],540)
    b.button(260,888,'日历设置',w=160,action='38-calendar-settings')

    # Container sub-pages, keeping destructive operations in explicit review.
    b=board('41-container-projects','Compose 项目','containers',2,'ContainerManagementView.projectTable','按项目汇总运行状态与资源，批量动作仍展示具体容器。')
    tabs(b,[('容器','10-containers'),('项目','41-container-projects'),('空间分析','44-container-space'),('操作任务','45-container-jobs')],1)
    with b.card('Projects',260,202,1136,466):
        grid(b,24,24,1088,[('项目',290),('运行 / 总数',160),('CPU',130),('内存',170),('异常',150),('操作',188)],[['workspace-api','4 / 4','8.2%','1.4 GB','无','停止 / 重启'],['design-preview','2 / 2','0.4%','128 MB','无','停止 / 重启'],['demo-stack','0 / 3','—','—','1 项需关注','启动']],92)
    info(b,'批量操作范围','操作前展示项目实际匹配的容器 ID、当前状态与停止影响。重启可能中断连接，保留挂载与数据卷，不删除容器。',y=688,h=160)
    b.button(1136,894,'检视项目操作…',True,260,'46-container-confirm')
    b=board('42-container-detail','容器详情与挂载','containers',2,'ContainerManagementView.detail','选择一行后查看详情；表格与详情独立滚动，不能让全部行撑高窗口。')
    tabs(b,[('详情与挂载','42-container-detail'),('日志','43-container-logs')])
    with b.card('Container identity',260,202,1136,193):
        b.tag(24,24,'运行中','green',110);b.text(156,24,'workspace-api-1',23,w=700,weight='medium')
        b.text(24,86,'镜像：example/workspace-api:1.0',14,w=1050);b.text(24,127,'健康：healthy    重启：0    端口：127.0.0.1:8080 → 8080/tcp',13,b.c['sub'],1050)
    with b.card('Mount points',260,415,1136,355):
        b.text(24,24,'挂载与访问模式',21,w=1060,weight='medium')
        grid(b,24,82,1088,[('类型',140),('宿主来源',440),('容器目标',320),('权限',188)],[['bind','~/Workspace/config','/app/config','只读'],['volume','workspace-db-data','/var/lib/db','读写']],90)
    banner(b,'详情为只读。停止与重启通过检视操作执行；敏感路径、日志和导出按现有权限控制。','amber',y=800)
    b.button(260,912,'返回容器列表',w=180,action='10-containers')
    b=board('43-container-logs','容器日志','containers',2,'ContainerManagementView.detail.logs','仅最近 1000 行，支持搜索、复制和导出；明确保留日志可能包含业务数据的提示。')
    tabs(b,[('详情与挂载','42-container-detail'),('日志','43-container-logs')],1)
    b.rect(260,202,690,38,b.c['card'],9,b.c['line']);b.text(278,211,'搜索日志',13,b.c['sub'],650)
    b.button(980,202,'复制',w=128);b.button(1118,202,'导出…',w=128);b.button(1256,202,'刷新',w=140)
    with b.card('Log output',260,260,1136,545):
        for i,t in enumerate(['10:21:04 INFO  Application started','10:21:06 INFO  Health probe succeeded','10:21:10 INFO  HTTP GET /health 200','10:21:18 WARN  Request exceeded the configured timeout','10:21:20 INFO  Connection recovered','10:21:25 INFO  HTTP GET /health 200']):
            b.text(24,28+i*45,t,14,b.c['amber'] if 'WARN' in t else b.c['text'],1070,weight='mono')
        b.text(24,492,'最近更新 10:21:25 · 6 / 1000 行 · 示例日志',11,b.c['sub'],1050)
    banner(b,'容器日志可能含业务敏感信息；复制或导出前请核对，不自动上传给外部服务。','amber',y=830)
    b=board('44-container-space','容器空间分析','containers',2,'ContainerManagementView.spacePage','引擎内部资源与宿主磁盘映像分开统计，避免把逻辑映像大小当成实际占盘。')
    tabs(b,[('容器','10-containers'),('项目','41-container-projects'),('空间分析','44-container-space'),('操作任务','45-container-jobs')],2)
    with b.card('Engine space',260,202,710,438):
        b.text(24,24,'引擎资源',22,w=620,weight='medium')
        grid(b,24,86,662,[('类型',210),('总计',150),('预计可回收',160),('使用中',142)],[['镜像','18.2 GB','5.4 GB','14'],['容器层','2.1 GB','240 MB','8'],['数据卷','9.6 GB','全部保留','12'],['构建缓存','7.8 GB','4.1 GB','—']],70)
    with b.card('Host disk image',990,202,406,438):
        b.text(24,24,'宿主磁盘映像',21,w=350,weight='medium');b.text(24,86,'64.2 GB',42,w=350);b.text(24,151,'实际占盘',12,b.c['sub'],350)
        b.line(24,203,382,203);b.text(24,233,'逻辑上限 1 TB',20,w=350);para(b,24,282,'映像位于外置磁盘。引擎内部清理与宿主自动收缩不同；路径通过 Docker 官方设置管理。',350,13,b.c['sub'])
    info(b,'清理仅预览','列出预计处理资源和保留的数据卷。本版不执行镜像、容器或数据卷删除；不承诺预估量等于内置磁盘释放量。',y=660,h=180)
    b.button(260,884,'重新分析',w=150);b.button(1136,884,'查看清理预览',True,260,'44-container-space')
    b=board('45-container-jobs','容器操作任务','containers',2,'ContainerManagementView.jobsPage','逐个展示成功、失败和中断；后台任务结果不会执行后消失。')
    tabs(b,[('容器','10-containers'),('项目','41-container-projects'),('空间分析','44-container-space'),('操作任务','45-container-jobs')],3)
    with b.card('Job list',260,202,1136,415):
        grid(b,24,24,1088,[('任务',280),('创建时间',190),('进度',170),('状态',170),('结果',278)],[['重启 workspace-api','今天 10:20','3 / 4',('tag','需处理','amber'),'1 项失败，其余已完成'],['启动 demo-stack','昨天 18:40','3 / 3',('tag','完成','green'),'全部启动完成'],['停止 design-preview','昨天 17:10','1 / 2',('tag','中断','rose'),'不会自动重放']],88)
    info(b,'重启 workspace-api · 结果','api-1：成功；worker-1：成功；web-1：成功。\nqueue-1：连接引擎超时，请核对容器实际状态后重新操作。已完成的动作不自动重复执行。',y=637,h=195)
    b.button(260,878,'查看日志',w=160,action='13-logs');b.button(1136,878,'返回容器列表',True,260,'10-containers')
    b=modal('46-container-confirm','检视容器操作','containers',2,'ContainerManagementView.confirmation','本次操作：停止 · 会中断所列服务的连接，保留容器、挂载和数据卷。')
    grid(b,394,302,846,[('容器',350),('当前状态',180),('项目',316)],[['workspace-api-1','运行中','workspace-api'],['workspace-worker-1','运行中','workspace-api']],90)
    para(b,394,575,'仅作用于当前引擎与以上容器，逐个执行并记录结果。无法确认引擎范围时禁用操作；不会转而执行删除命令。',810,14)
    check(b,394,680,'我已确认服务中断影响和本次操作范围。',False,810)
    modal_footer(b,'确认停止 2 个容器','45-container-jobs','10-containers',w=260)
    b=modal('47-automation-editor','新增定时任务','automation',2,'AutomationView.creationForm','创建后默认关闭；“立即运行”与“启用调度”始终是两个动作。')
    for i,(label,value) in enumerate([('任务名称','磁盘空间检查'),('任务类型','磁盘空间检查'),('执行间隔','每 5 分钟')]):field(b,394,298+i*76,label,value,810)
    b.tag(394,568,'新任务默认关闭','amber',260)
    para(b,394,633,'任务需要登录后台服务。启用后退出 Maco 仍会执行；可在系统设置中关闭。睡眠或重启错过的任务只补执行一次。',810,13,b.c['sub'])
    modal_footer(b,'添加任务（默认关闭）','11-automation','11-automation',w=280)
    b=board('48-automation-history','任务执行历史','automation',2,'AutomationView results / BackgroundScheduleStore','明确区分定时运行、手动运行与历史记录，不用一次手动成功代替定时验证。')
    kpi(b,260,142,362,'调度状态','已启用','后台服务已开启 · 每 5 分钟','green');kpi(b,642,142,362,'下次执行','10:30','依据真实 nextRun 展示');kpi(b,1024,142,372,'最近执行','定时运行','完成于 10:25','green')
    with b.card('Run history',260,312,1136,418):
        grid(b,24,24,1088,[('完成时间',230),('触发方式',180),('状态',170),('结果',508)],[['今天 10:25',('tag','定时运行','blue'),'完成','内置可用 102.1 GB'],['今天 10:20',('tag','定时运行','blue'),'完成','内置可用 101.7 GB'],['今天 10:17',('tag','手动运行','amber'),'完成','内置可用 101.6 GB'],['今天 10:15',('tag','定时运行','blue'),'失败','辅助程序通信中断，保留上次数据']],76)
    info(b,'调度与异常','历史保留失败原因和实际触发方式。停用只改变之后的调度，不删除已有记录；查看历史不立即运行任务。',y=750,h=132)
    b.button(260,918,'后台任务日志',w=180,action='13-logs');b.button(1136,918,'返回自动化',True,260,'11-automation')

    # AI credentials, browser import and network configuration.
    b=modal('49-ai-settings','DeepSeek 连接设置','cleanup',3,'AIUsageSettingsView','密钥只保存在本机钥匙串，仅发送给官方余额接口。设计稿不含真实密钥。')
    field(b,394,310,'API Key','••••••••••••••••••••',810,'已保存时留空不会展示旧密钥；输入新密钥才替换。')
    info(b,'凭据与查询范围','余额查询不调用模型、不自动充值。查询失败保留缓存和错误时间；日志、导出与设计文件不包含密钥。',x=394,y=449,w=810,h=170)
    b.button(394,679,'移除本机凭据…',w=230)
    modal_footer(b,'保存并查询','12-ai','12-ai')
    b=board('50-openai-login','登录 OpenAI','cleanup',3,'OpenAILoginWindow','独立登录窗口 · 在官方页面完成验证，不要求用户手动复制会话。',shell=False)
    b.rect(0,0,1440,1000,b.c['bg'],24);b.text(36,28,'Maco / OpenAI 登录',24,w=900,weight='medium');b.tag(1115,28,'官方网页登录','blue',280)
    b.rect(32,88,1376,62,b.c['card'],14,b.c['line']);b.icon('lock',54,108,20,b.c['green']);b.text(91,107,'https://platform.openai.com',14,w=920);b.button(1112,101,'导入浏览器登录…',w=270,action='51-browser-import')
    with b.card('Official web content placeholder',32,170,930,725):
        b.text(56,68,'官方登录页面',31,w=800,weight='medium');para(b,56,134,'此区域由官方网页提供，视觉内容和验证步骤可能变化。\nMaco 不仿制账号、密码或一次性验证码输入界面。',790,16,b.c['sub'],30)
        b.rect(56,278,818,222,b.c['bg'],16,b.c['line']);b.icon('lock',93,315,28,b.c['sub']);b.text(145,318,'在官方站点完成登录',22,w=650);para(b,93,388,'以地址栏中的官方域名与真实网页为准。需要系统或网站验证时，保留清晰的等待状态。',730,14,b.c['sub'])
    with b.card('Login status',982,170,426,725):
        b.text(26,26,'连接进度',21,w=370,weight='medium')
        for i,(t,col) in enumerate([('打开官方平台','green'),('等待完成登录','blue'),('验证账单组织与会话','amber'),('读取余额并保存状态','amber')]):b.tag(26,94+i*92,str(i+1),col,36);b.text(80,96+i*92,t,15,w=315)
        para(b,26,500,'仅在验证成功后显示已连接；过期会话不显示为可用。',370,13,b.c['sub'])
    b.button(32,930,'关闭',w=120,action='12-ai');b.button(1138,930,'验证登录状态',True,270,'12-ai')
    b=modal('51-browser-import','导入浏览器登录','cleanup',3,'BrowserLoginImportView','只导入 platform.openai.com 的本地存储；不读取密码库、Cookie 或其他网站数据。')
    grid(b,394,305,846,[('浏览器',220),('用户资料',300),('状态',326)],[['Chrome','Default',('tag','可读取','green')],['Edge','Profile 1',('tag','请先退出浏览器','amber')]],88,(0,))
    para(b,394,588,'导入会替换 Maco 中 OpenAI 网页的本地存储，源浏览器保持原样。浏览器运行时禁用导入，避免读取正在写入的数据。',810,13)
    para(b,394,681,'导入后仍需官方网页和余额接口验证；发现资料不代表有效登录，不自动扩展目录权限。',810,12,b.c['amber'])
    modal_footer(b,'导入并验证登录','50-openai-login','50-openai-login',w=250)
    b=board('52-ai-errors','额度连接与缓存状态','cleanup',3,'AIUsageDashboardView / AIUsageViewModel','过期、超时、未配置与读取成功使用不同文案；保留缓存时间和来源。')
    states=[('订阅额度','缓存数据','查询超时，显示上次结果。','78%','blue'),('OpenAI API','需要重新登录','会话过期，剩余余额未知。','—','amber'),('DeepSeek','未配置凭据','连接后自动读取官方余额。','—','rose')]
    for i,(title,status,sub,value,col) in enumerate(states):
        with b.card(title,260+i*384,142,368,446):
            b.text(24,24,title,22,w=320,weight='medium');b.tag(24,76,status,col,190);b.text(24,137,value,55,w=320);para(b,24,242,sub,320,14,b.c['sub']);b.text(24,320,'缓存时间：今天 09:45',11,b.c['sub'],320)
            b.button(24,372,'重新登录' if i==1 else '设置连接' if i==2 else '重试查询',w=320,action='50-openai-login' if i==1 else '49-ai-settings' if i==2 else '12-ai')
    info(b,'金额与订阅窗口分开处理','订阅额度不等于 API 余额。未知额度显示“—”，不以费用推算剩余余额，不将缓存刷新失败误报为余额为零。',y=622,h=186)
    b=board('53-network-targets','监控配置','network',3,'NetworkMonitoring.SettingsView targets','目标列表按名称、地址和协议展示；常用编辑展开，避免使用过宽下拉框。')
    tabs(b,[('监控目标','53-network-targets'),('告警规则','54-network-alerts'),('通知渠道','55-network-notifications'),('监控设置','56-network-settings')])
    with b.card('Targets',260,202,1136,372):
        grid(b,24,24,1088,[('名称',240),('地址',360),('协议',140),('状态',170),('操作',178)],[['应用健康检查','https://example.com/health','HTTP',('tag','正常','green'),'编辑'],['开发主机','dev.example.com','TCP',('tag','正常','green'),'编辑'],['默认网关','192.0.2.1','ICMP',('tag','超时','amber'),'编辑']],82)
    with b.card('Target editor',260,594,1136,275):
        b.text(24,22,'编辑目标 · 开发主机',21,w=1000,weight='medium')
        field(b,24,80,'名称','开发主机',1080);field(b,24,140,'IP / 域名 / URL','dev.example.com:443',1080)
        b.button(806,212,'取消',w=120,action='20-network');b.button(940,212,'保存',True,164,'20-network')
    b=board('54-network-alerts','网络告警规则','network',3,'NetworkMonitoring.SettingsView alertRulesSection','明确条件、目标与冷却时间；编辑规则不立即发送通知。')
    tabs(b,[('监控目标','53-network-targets'),('告警规则','54-network-alerts'),('通知渠道','55-network-notifications'),('监控设置','56-network-settings')],1)
    with b.card('Rules',260,202,1136,304):
        grid(b,24,24,1088,[('规则',260),('目标',240),('触发条件',310),('冷却',138),('启用',140)],[['连续超时','应用健康检查','连续 3 次不可达','60 秒',('check',True)],['高延迟','默认网关','延迟高于 200 ms','120 秒',('check',True)]],90)
    with b.card('Rule detail',260,526,1136,310):
        b.text(24,23,'编辑规则 · 连续超时',21,w=1050,weight='medium')
        field(b,24,82,'触发目标','应用健康检查',1080);field(b,24,148,'规则条件','连续失败 ≥ 3 次',1080);field(b,24,214,'通知渠道','系统通知 / 已配置渠道',1080)
    b.button(260,886,'返回监控',w=160,action='20-network');b.button(1136,886,'保存规则',True,260,'54-network-alerts')
    b=modal('55-network-notifications','新增通知渠道','network',3,'NetworkMonitoring.WebhookEditView','密钥和 Webhook 地址视为敏感配置，不出现在设计稿示例中。')
    field(b,394,300,'名称','运维通知',810);field(b,394,370,'类型','已支持的通知服务',810);field(b,394,440,'Webhook URL','https://example.invalid/…',810)
    check(b,394,532,'启用该通知渠道',False,810)
    para(b,394,600,'保存不自动发送测试通知。发送测试前展示目的地和内容，失败保留配置编辑界面并显示原因。',810,13,b.c['sub'])
    b.button(394,707,'测试通知…',w=190)
    modal_footer(b,'保存渠道','54-network-alerts','54-network-alerts')
    b=board('56-network-settings','网络监控设置','network',3,'NetworkMonitoring.SettingsView general','监控频率、阈值与通知节流集中设置，不与系统权限混为一个开关。')
    with b.card('Monitor defaults',260,142,1136,405):
        b.text(26,24,'采样与通知',22,w=1040,weight='medium')
        for i,(label,value) in enumerate([('检测间隔','每 10 秒'),('高延迟阈值','200 ms'),('通知冷却时间','60 秒'),('目标单独配置','未配置时沿用全局值')]):field(b,26,87+i*67,label,value,1080)
    info(b,'通知权限与错误','系统通知权限单独显示当前状态。用户拒绝时提供系统设置入口，不重复自动弹出请求，也不影响只读监控。',y=567,h=183)
    b.button(288,684,'查看系统通知设置',w=250)
    b.button(1136,800,'返回网络监控',True,260,'20-network')

    # Planned modules: clearly separate conceptual design from implemented features.
    planned=[('57-apps','应用管理','应用卸载、体积与残留检视','Applications placeholder',[('Xcode','开发工具','12.8 GB','官方卸载引导'),('Example Editor','编辑器','720 MB','检视关联目录'),('Example Browser','浏览器','510 MB','保留用户资料')],['先按应用归属梳理安装位置和数据目录','卸载前展示保留项、风险和可恢复方案','不把 Library 中相似名称目录直接当成残留']),('58-developer','开发者工具','环境与工具链集中管理','Developer placeholder',[('Node / nvm','版本管理','4.0 GB','转到数据迁移'),('Android SDK','工具链','18.6 GB','官方路径设置'),('Xcode 缓存','可重建数据','9.8 GB','优先工具清理')],['只读识别版本、路径和当前磁盘','连接现有迁移、清理与官方配置入口','环境变量若使用原路径链接，优先保持透明']),('59-files','文件管理','大文件、重复项与目录检视','Files placeholder',[('下载目录','用户指定目录','8.2 GB','先扫描预览'),('旧安装包','DMG / PKG / ZIP','3.1 GB','核对后移入废纸篓'),('重复候选','内容一致需验证','1.8 GB','保留唯一副本')],['默认只读，先选范围再扫描','展示路径、大小、修改时间与重复依据','未来删除以可恢复方式为先，保留排除规则']),('60-system','系统工具','维护能力按风险与权限分类','System placeholder',[('系统存储','官方入口','只读','打开系统设置'),('登录后台服务','调度与监控','可配置','已有自动化入口'),('诊断与日志','问题定位','只读','已有日志入口')],['汇总已经存在的能力与系统官方入口','高风险维护单独说明影响，不提供一键盲目优化','未来辅助程序按最小权限拆分，不承诺绕过保护'])]
    for slug,title,sub,source,rows,notes in planned:
        b=board(slug,title,'apps',4,source,sub,state='规划稿 / 未实现')
        b.tag(1190,142,'规划稿 · 未实现','amber',206)
        with b.card('Planned inventory',260,202,1136,372):
            grid(b,24,24,1088,[('项目',280),('类别',250),('大小 / 范围',230),('方案',328)],rows,88)
        with b.card('Implementation boundaries',260,594,1136,250):
            b.text(24,24,'规划边界',21,w=1040,weight='medium')
            for i,t in enumerate(notes):b.tag(24,82+i*48,str(i+1),'blue',32);b.text(76,83+i*48,t,14,w=990)
        b.button(260,892,'返回应用与开发',w=210,action='21-tools');b.button(1136,892,'查看现有空间方案',True,260,'32-space-plans')

    # Web management is an existing backend; browser capability boundaries are explicit.
    def web(slug,title,source):
        b=board(slug,title,'overview',5,source,'浏览器管理 · 仅设计示例，不包含真实访问令牌。',shell=False)
        b.rect(0,0,1440,1000,b.c['bg'],24);b.rect(0,0,1440,76,b.c['card'],0,b.c['line']);b.text(30,21,'maco / web',24,w=250,weight='medium')
        xx=348
        for label,target in [('概览','61-web-overview'),('迁移任务','62-web-tasks'),('自动化','11-automation'),('AI 技能','63-web-skills')]:b.button(xx,21,label,w=164,action=target);xx+=176
        b.tag(1190,26,'本机管理员会话','blue',220);b.text(32,110,title,32,w=1000,weight='medium')
        return b
    b=web('61-web-overview','Web 工作台','WebManagementRouter HTML overview')
    for x,label,value,sub in [(32,'内置可用','102.1 GB','Macintosh HD · APFS'),(498,'外置可用','1.42 TB','ExternalSSD · APFS'),(964,'后台任务','2 项','迁移写操作需要 Maco 保持打开')]:kpi(b,x,180,444,label,value,sub)
    with b.card('Web status',32,354,908,475):
        b.text(24,24,'系统与任务状态',23,w=820,weight='medium');grid(b,24,91,860,[('项目',300),('状态',220),('最近更新',340)],[['CPU / 内存','18% / 14.2 GB','今天 10:25'],['磁盘空间检查','定时任务已启用','今天 10:25'],['Apple 开发数据','复制中 · 64%','今天 10:25']],90)
    with b.card('Web access boundary',964,354,444,475):
        b.text(24,24,'当前访问范围',23,w=390,weight='medium');para(b,24,89,'管理员会话仅限本机。\n局域网令牌按权限范围读取和操作。\nHTTP 明文环境建议使用 SSH 加密隧道。\n迁移、恢复和清理仍保留原生检视与确认。',390,15,b.c['sub'],29);b.button(24,365,'管理 AI 技能访问',True,396,'63-web-skills')
    b=web('62-web-tasks','Web 迁移任务','WebFileOperations / WebManagementRouter')
    with b.card('Web task table',32,180,1376,392):
        grid(b,24,24,1328,[('项目',300),('状态',180),('阶段',320),('容量 / 进度',240),('操作',288)],[['Apple 开发数据',('tag','进行中','blue'),'直接拷贝','35.2 GB · 64%','查看任务'],['Android 开发数据',('tag','等待确认','amber'),'检视恢复方案','18.6 GB','回到 Maco 确认'],['npm 缓存',('tag','已完成','green'),'等待用户验证','3.2 GB','查看结果']],90)
    info(b,'写操作边界','Web / AI 调用先检查令牌与路径范围，再进入与原生一致的预检和确认。无权限时返回拒绝原因，不自动扩大令牌权限。',x=32,y=596,w=1376,h=205)
    b.button(1136,850,'打开 Maco 查看任务',True,272,'05-migration')
    b=web('63-web-skills','AI 技能与访问令牌','WebSkillDocument / WebAccessStore')
    with b.card('Create AI access',32,180,590,638):
        b.text(24,24,'创建 AI 技能地址',23,w=530,weight='medium')
        field(b,24,94,'名称','本机 AI 工具',540);field(b,24,163,'有效期','1 小时',540)
        for i,(t,yes) in enumerate([('只读：系统、磁盘与状态',True),('修改自动化调度',False),('迁移、恢复与清理',False),('读取容器状态与日志',False),('启停容器',False)]):check(b,24,260+i*46,t,yes,540)
        para(b,24,508,'默认只读。勾选额外权限后先检视范围；仅创建成功时显示一次完整令牌地址。',540,12,b.c['sub'])
        b.button(24,568,'检视访问权限',True,542,'64-token-review')
    with b.card('Issued grants',642,180,766,638):
        b.text(24,24,'已创建的访问',23,w=700,weight='medium')
        grid(b,24,94,718,[('名称',230),('范围',230),('剩余有效期',158),('操作',100)],[['只读工具','系统 / 磁盘','48 分钟','撤销'],['维护工具','文件 / 自动化','20 分钟','撤销']],86)
        para(b,24,352,'遗失地址不能从已保存摘要中找回，需重新签发。撤销立即使旧地址失效；不扩展已有令牌范围。',718,13,b.c['sub'])
        b.rect(24,474,718,96,b.c['bg'],12,b.c['line']);para(b,42,493,'地址预览（设计占位符）\nhttp://127.0.0.1:17863/skill?token=<created-once>',680,13,b.c['sub'])
    b=web('64-token-review','检视 AI 访问权限','WebManagementRouter token creation')
    with b.card('Permission review',170,180,1100,600):
        b.text(30,26,'本机 AI 工具 · 有效期 1 小时',26,w=1000,weight='medium')
        grid(b,30,106,1040,[('权限',300),('本次授予',170),('影响范围',570)],[['系统与磁盘状态','允许','查看状态，不操作文件'],['自动化调度','不允许','不能新增、启用或删除定时任务'],['文件迁移 / 恢复 / 清理','不允许','不能发起文件写操作'],['容器读取 / 启停','不允许','容器能力需单独授予']],74)
        para(b,30,478,'拥有地址的工具即可使用已授予的能力。请只分享给信任的工具；按任务设置最短有效期，并在任务结束后撤销。',1040,14,b.c['amber'])
    b.button(170,828,'返回修改',w=160,action='63-web-skills');b.button(1000,828,'确认创建只读地址',True,270,'63-web-skills')
    b=board('65-narrow-layout','窄窗口 · 工作台','overview',5,'RootView / adaptive layout','820 pt 窗口规范 · 不等比缩小整个桌面界面。',state='响应式设计规范',shell=False)
    b.rect(0,0,1440,1000,b.c['bg'],24);b.text(34,24,'窄窗口 · 820 pt',28,w=900,weight='medium')
    with b.group('820-point window',32,91,820,850):
        b.rect(0,0,820,850,b.c['card'],22,b.c['line']);b.rect(0,0,180,850,b.c['bg'],22);b.text(22,24,'maco',24,w=130,weight='medium')
        for i,t in enumerate(['概览','系统监控','磁盘管理','系统清理','后台任务','日历与计划']):b.text(22,98+i*48,t,13,w=144)
        b.text(204,24,'一切井然有序',26,w=590,weight='medium')
        for i,(label,value) in enumerate([('内置可用','102.1 GB'),('当前负载','18%'),('外置可用','1.42 TB')]):
            x=204+(i%2)*296;y=90+(i//2)*183;b.rect(x,y,276,163,b.c['bg'],18,b.c['line']);b.text(x+18,y+20,label,13,b.c['sub'],240);b.text(x+18,y+66,value,31,w=240)
        b.rect(204,466,572,292,b.c['bg'],18,b.c['line']);b.text(226,492,'长表格在区域内滚动',21,w=520,weight='medium')
        for i,t in enumerate(['名称 / 容量 / 状态','项目 A     4.0 GB     可迁移','项目 B     18.6 GB    已迁移','项目 C     3.2 GB     等待统计']):b.text(226,547+i*44,t,13,b.c['sub'],500)
    with b.card('Responsive rules',880,91,528,850):
        b.text(26,26,'布局规则',24,w=470,weight='medium')
        for i,(t,s) in enumerate([('标题与动作换行','先保留可读的标题宽度；工具动作不足时下移。'),('卡片按列重排','指标从三列变两列或一列；不把文字缩得过小。'),('表格有界','按可用高度滚动，列宽不够时允许水平滚动。'),('固定底部动作','迁移确认与主动作留在底部，正文单独滚动。'),('设置独立窗口','保持阅读宽度；内容超过最大高度时滚动。')]):
            y=96+i*139;b.tag(26,y,str(i+1),'blue',35);b.text(82,y,t,19,w=415,weight='medium');para(b,82,y+41,s,398,13,b.c['sub'])
    b=board('66-narrow-task','窄窗口 · 迁移任务','tasks',5,'MigrationExecutionPanel / MigrationWorkflowView','概览优先任务、总进度与当前阶段；详细模式提供完整流程和每包信息。',state='响应式设计规范',shell=False)
    b.rect(0,0,1440,1000,b.c['bg'],24);b.text(32,25,'窄窗口 · 独立任务窗口',28,w=1100,weight='medium')
    with b.card('Task window at narrow width',32,92,820,851):
        b.text(24,24,'批量迁移 · 2 / 4',25,w=720,weight='medium');b.progress(24,82,772,.48);b.text(24,108,'总进度 48% · 当前 Apple 开发数据 35.2 GB',13,b.c['sub'],740)
        b.rect(24,154,772,98,b.c['bg'],12,b.c['line']);b.text(44,174,'完整队列（4 项）',16,w=690,weight='medium');b.text(44,211,'Android ✓   Apple 开发数据 →   nvm 等待   VS Code 等待',12,b.c['sub'],690)
        for i,(t,col) in enumerate([('检查与清单 · 完成','green'),('直接拷贝 · 64%','blue'),('逐文件校验 · 等待','amber'),('切换链接 · 等待','amber')]):
            y=282+i*96;b.rect(24,y,772,76,b.c[col+'Soft'],12);b.text(44,y+24,t,17,b.c[col],720)
        b.rect(24,684,772,4,b.c['line']);b.text(24,710,'已完成阶段保留 · S 型画布可拖拽、缩放与滚动',12,b.c['sub'],740)
        b.button(24,776,'查看日志',w=180,action='13-logs');b.button(602,776,'暂停',True,194,'05-paused')
    with b.card('Narrow execution rules',880,92,528,851):
        b.text(26,26,'执行与恢复一致',24,w=470,weight='medium');para(b,26,97,'队列不会隐藏已完成项目。\n流程图优先按行折返成 S 型。\n超出高度时滚动，而非继续拉高窗口。\n当前阶段显示真实大小、速度与剩余阶段。\n未知进度从左侧初始位置开始。\n恢复使用独立检视和确认，不能复用迁移表单。',470,17,b.c['sub'],40)
        b.button(26,690,'查看宽窗口迁移',w=470,action='05-migration');b.button(26,742,'查看恢复执行',w=470,action='06-rollback')
    b=board('67-dark-settings','深色 · 设置与表单','settings',5,'MacoSettingsView / MacoPalette','深色模式保留层级与语义，不依赖纯黑背景或颜色单独表达状态。',state='深色设计规范',dark=True)
    with b.card('Appearance dark',260,142,1136,318):
        b.text(26,24,'外观',24,w=1000,weight='medium');b.text(26,73,'所有主要窗口立即同步；小组件跟随系统的展示环境。',13,b.c['sub'],1040)
        for i,t in enumerate(['跟随系统','浅色','深色']):b.button(26+i*270,139,t,i==2,250,'67-dark-settings')
        b.text(26,232,'暗色表面 #202727  /  画布 #171C1C  /  正文 #F0F3EC',14,b.c['sub'],1040)
    with b.card('Dark state examples',260,480,1136,364):
        b.text(26,24,'状态与焦点',23,w=1040,weight='medium')
        for i,(t,col) in enumerate([('已完成','green'),('进行中','blue'),('等待确认','amber'),('失败保留原件','rose')]):b.tag(26+i*270,88,t,col,240)
        b.rect(26,165,1084,62,b.c['bg'],12,b.c['blue']);b.text(46,184,'键盘焦点清晰可见；禁用动作仍能读取原因。',15,w=1030)
        para(b,26,271,'错误、权限限制与离线状态保留文字说明。按钮、表格和内容区均使用同一语义色板。',1040,13,b.c['sub'])
    b.button(260,890,'返回浅色设置',w=210,action='14-settings')
    b=board('68-state-gallery','空、载入与异常状态','overview',5,'Shared states across implemented modules','各模块沿用统一状态语言，保留可重试入口与最后更新时间。',state='状态设计规范')
    cases=[('首次使用','还没有容量历史','积累真实记录后显示趋势；不填示例数。','blue','返回概览','01-overview'),('正在读取','等待第一份采样','只有运行提示；未知比例不填 50%。','blue','查看监控','02-monitor'),('权限受限','无法读取所选目录','列出路径和系统限制；提供授权引导。','amber','查看授权','27-directory-access'),('外置离线','请连接 ExternalSSD','保留记录；不把离线副本当作已丢失。','amber','查看记录','23-migration-history'),('读取失败','保留上次有效缓存','显示失败原因、缓存时间与重试入口。','rose','查看连接','52-ai-errors'),('操作完成','结果持续保留','显示逐项结果与实际统计，不自动消失。','green','查看结果','36-cleanup-result')]
    for i,(tag,title,body,col,label,target) in enumerate(cases):
        x=260+(i%3)*384;y=142+(i//3)*365
        with b.card(title,x,y,368,345):b.tag(24,24,tag,col,190);b.text(24,83,title,22,w=320,weight='medium');para(b,24,137,body,320,14,b.c['sub']);b.button(24,270,label,w=320,action=target)

    b=board('70-restore-result','恢复结果与外置副本','storage',0,'MigrationTaskWindowController.restoreResult','恢复与迁移使用独立结果；原路径已回内置，外置副本在确认前保留。')
    kpi(b,260,142,362,'恢复状态','已恢复原目录','~/Library/Android','green')
    kpi(b,642,142,362,'内容校验','已通过','依据恢复清单，不用目录大小代替校验','green')
    kpi(b,1024,142,372,'外置保留副本','18.6 GB','验证工具后再决定是否清理','amber')
    with b.card('Restore paths and results',260,312,1136,339):
        grid(b,24,24,1088,[('检查项',300),('结果',220),('位置 / 说明',568)],[['内置原路径','已恢复','~/Library/Android'],['原路径链接','已替换为内置目录','不再依赖外置盘读取此项目'],['外置副本','保留','ExternalSSD / Maco-Migrations / UUID / data']],82)
    info(b,'请先验证 Android Studio 与 SDK 工具','打开相关开发工具，核对项目、SDK 路径与设备连接。若有问题，保留外置副本并查看恢复日志。清理只处理此记录关联的副本，不删除其他迁移数据。',y=671,h=176)
    b.button(260,894,'查看恢复日志',w=180,action='13-logs');b.button(1136,894,'检视外置副本清理…',True,260,'31-failed-cleanup')
    b=modal('71-custom-transfer','高级自定义迁移','storage',0,'StorageMigrationView.customMigration','自动适配不支持时使用。用户核对目录与应用配置，仍需完整预检和方案检视。')
    for i,(label,value) in enumerate([('项目名称','自定义工具数据'),('来源目录','~/ExampleData'),('目标磁盘','ExternalSSD · APFS')]):field(b,394,298+i*74,label,value,810)
    b.tag(394,550,'优先建议：7z 分包','blue',290);b.tag(704,550,'备选：直接拷贝','green',290)
    para(b,394,616,'通用迁移通过原路径符号链接维持访问。涉及应用专有数据库、系统保护或外部链接时，显示实际限制与专属迁移建议。',810,13,b.c['sub'])
    modal_footer(b,'检查并检视方案','04-review','03-storage')
    b=modal('72-network-profile','监控配置集','network',3,'NetworkMonitoringView profile creation / rename','使用配置集切换整组监控目标和告警；新增、重命名与删除都有明确范围。')
    grid(b,394,300,846,[('配置集',350),('目标数',150),('最近使用',346)],[['开发环境','3','今天 10:20'],['个人网络','2','昨天 19:30']],76,(0,))
    field(b,394,544,'配置集名称','开发环境',810)
    para(b,394,624,'名称不能为空或与现有配置集冲突。删除配置集前展示受影响目标与规则；不会把“切换配置”变成删除操作。',810,13,b.c['sub'])
    modal_footer(b,'保存配置集','53-network-targets','20-network')
    b=modal('73-openai-account','OpenAI 账号连接','cleanup',3,'AIUsageSettingsView OpenAI','订阅窗口与 API 账单余额分开显示连接来源、账号与组织范围。')
    grid(b,394,302,846,[('连接项',270),('状态 / 来源',576)],[['ChatGPT 订阅额度','本机订阅窗口 / 以实际账号返回为准'],['OpenAI API 余额','官方账单网页登录 / 实验性读取'],['账单组织','Example workspace（设计示例）']],76)
    b.button(394,624,'重新登录…',w=230,action='50-openai-login');b.button(638,624,'切换账号…',w=230,action='50-openai-login')
    para(b,394,694,'移除本机凭据不删除官方账号、不取消订阅或充值；已有登录窗口忙碌时显示原因，避免并发覆盖会话。',810,12,b.c['amber'])
    modal_footer(b,'完成','12-ai','12-ai')
    b=board('74-csv-management','维护清理 CSV','cleanup',1,'CleanupCSVViewModel / CleanupCSVRepository','用户可维护命令与空间方案；导入只更新目录，执行仍需逐项检视。')
    with b.card('CSV files and actions',260,142,1136,250):
        grid(b,24,24,1088,[('配置',270),('路径',530),('校验状态',288)],[['清理命令与空间方案','Maco / Cleanup / cleanup.csv',('tag','格式有效','green')],['上次备份','cleanup.backup-2026-12-14.csv','可恢复']],80)
    with b.card('CSV format reference',260,412,1136,380):
        b.text(24,24,'格式与校验',23,w=1040,weight='medium')
        grid(b,24,88,1088,[('字段',250),('含义',380),('校验',458)],[['项目 / 类别','表格名称和分组','必填；名称用于识别'],['程序 / 受影响目录','解释操作范围','不能省略影响说明'],['命令 / 文档 / 注意事项','执行方案与参考来源','引号、列数和危险范围须检查']],76)
    b.button(260,838,'打开 CSV 目录',w=180);b.button(454,838,'导出当前 CSV',w=180);b.button(648,838,'导入并校验…',w=200,action='37-csv-invalid')
    banner(b,'错误 CSV 先备份，再初始化默认文件。备份失败时停止覆盖，显示具体路径与原因。','amber',y=896)

    # Original screens keep their geometry. Connect their existing controls.
    targets={'添加项目':'24-project-editor','导入 / 导出策略':'25-project-policies','管理 CSV':'37-csv-invalid','日历设置':'38-calendar-settings','新增任务':'47-automation-editor','监控配置':'53-network-targets','登录 OpenAI…':'50-openai-login'}
    for existing in d['ARTS'][:29]:
        def links(node):
            if node.get('action')=='05-migration' and node.get('name')=='Navigation/后台任务':node['action']='22-background-tasks'
            if node.get('name','').startswith('Button/'):
                label=node['name'].split('/',1)[1]
                if label in targets:node['action']=targets[label]
            for child in node.get('children',[]):links(child)
        links(existing.root)
    b=board('69-design-index','设计补全索引','overview',0,'Design coverage inventory',state='设计交付导航',shell=False)
    b.page='01 · 设计基础'
    coverage[-1]['page']=b.page
    b.rect(0,0,1440,1000,b.c['bg'],24)
    b.text(32,28,'Quiet Utility / 完整页面设计',35,w=1320,weight='medium')
    b.text(34,91,'保留首轮 29 张画板 + 补齐 53 张二级页面、状态与规范 · 所有数据均为示例',16,b.c['sub'],1320)
    entries=[('磁盘与项目','12 张','后台任务、迁移记录、项目编辑、策略与权限、性能、分包、残留清理','22-background-tasks'),('清理与日历','10 张','空间方案、缓存、壁纸、确认与结果、CSV 错误、日历设置与日程','32-space-plans'),('容器与自动化','8 张','项目、详情、日志、空间、任务、确认、计划编辑与执行历史','41-container-projects'),('账号与网络','10 张','连接、官方登录、浏览器导入、缓存异常、目标、告警、通知与设置','49-ai-settings'),('工具规划','4 张 · 未实现','应用管理、开发者工具、文件管理和系统工具的独立规划页面','57-apps'),('Web 与适配','8 张','Web 工作台与 AI 技能、权限检视、窄窗口、深色和通用状态规范','61-web-overview')]
    for i,(title,count,desc,target) in enumerate(entries):
        x=32+(i%3)*472;y=160+(i//3)*325
        with b.card(title,x,y,448,301):
            b.tag(24,24,count,'amber' if i==4 else 'blue',210)
            b.text(24,79,title,26,w=400,weight='medium')
            para(b,24,132,desc,400,14,b.c['sub'],25)
            b.button(24,235,'查看页面',True,400,target)
    b.text(34,852,'可编辑文字与矢量 · 10 个设计页面 / 82 张画板 · 完整版与首轮文件分别保留',15,b.c['sub'],1320)
    b.button(32,910,'返回概览设计',w=200,action='01-overview')
    b.button(246,910,'原始设计基础',w=200,action='00-foundation')
    return coverage
