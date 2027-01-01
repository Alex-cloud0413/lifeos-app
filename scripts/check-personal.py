"""Mac Preview smoke test. Never selects a default socket or an existing data store."""
from pathlib import Path
from datetime import date, timedelta
import argparse, json, os, plistlib, shutil, subprocess, tempfile, time, zlib

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / 'build/lifeos'
APP = ROOT / 'build/mac/Build/Products/Preview/Dayline.app/Contents/MacOS/Dayline'

def check(path):
    sock = path/'Agent/cli.sock'
    assert sock.is_socket() and path.name.startswith('lifeqa.') and (path/'Preview.store').exists()
    def call(*args, data=None, expect=True):
        cmd=[str(CLI), *args, '--socket',str(sock)]
        result=subprocess.run(cmd, input=json.dumps(data) if data is not None else None, text=True, capture_output=True,timeout=25)
        response=json.loads(result.stdout)
        assert response['ok'] is expect, (args, response)
        return response
    def get(task):
        return call('get',task)['records'][0]['fields']
    def add(title, *args):
        return call('add',title,*args)['records'][0]['id']
    assert '本机预览' in call('status')['message']
    assert not call('tasks')['records']
    bad = '![图片](lifeos-image://00000000-0000-0000-0000-000000000001)'
    assert call('add','不存在的图片','--notes',bad,expect=False)['errorCode']=='unknown_image'
    assert not call('tasks')['records']
    day = date.today().isoformat()
    next_day = (date.today()+timedelta(days=1)).isoformat()
    args=['--due',day]
    items=[{'title':'临时项目 A'}, {'title':'临时项目 B'}]
    resp=call('add-many','--request-id','qa-batch',data=items)
    call('add-many','--request-id','qa-batch',data=items)
    assert len(call('tasks')['records'])==2
    call('undo',resp['eventID'])
    assert not call('tasks')['records']
    print('PASS  单次批量创建、幂等重试和整批撤销')
    parent=add('检查旅行清单',*args)
    child=add('检查资料','--parent',parent,'--due',next_day)
    call('add','多余层级','--parent',child,expect=False)
    call('complete',parent)
    assert get(child)['completed'] and get(parent)['completed']
    assert len(call('tasks','--view','completed')['records'])==2
    print('PASS  完成父任务时完成未来子任务，拒绝孙任务')
    work=call('new-list','工作','--color','blue')['records'][0]['id']
    life=call('new-list','生活','--color','orange')['records'][0]['id']
    learn=call('new-list','学习','--color','green')['records'][0]['id']
    focus=add('整理项目评审材料','--list',work,'--due',day+' 15:00','--end',day+' 16:00','--pinned','true')
    call('update',focus,'--notes','确认方案、时间与分工。')
    pic=ROOT/'App/Assets.xcassets/AppIcon.appiconset/mac-128@2x.png'
    rich=call('attach',focus,str(pic),'--request-id','qa-image')
    call('attach',focus,str(pic),'--request-id','qa-image')
    assert get(focus)['notes'].count('lifeos-image:')==1 and get(focus)['richNotes']
    call('image',focus,'1',str(path/'copy.png'))
    assert pic.read_bytes()==(path/'copy.png').read_bytes()
    assert len(call('tasks','--search','分工')['records'])==1
    print('PASS  Agent 图片写入、重试、正文检索、原图逐字节回读')
    # Use a private ancillary PNG chunk to cross two request boundaries without changing pixels.
    png=pic.read_bytes()
    chunk=b'qaTs'+bytes(950_000)
    padded=png[:-12]+(len(chunk)-4).to_bytes(4,'big')+chunk+zlib.crc32(chunk).to_bytes(4,'big')+png[-12:]
    (path/'large.png').write_bytes(padded)
    old=call('get',focus)['records'][0]['revision']
    call('attach',focus,str(path/'large.png'))
    copy=path/'multi-part.png'
    assert call('image',focus,'2',str(copy),'--revision',old,expect=False)['errorCode']=='revision_conflict'
    assert not copy.exists()
    call('image',focus,'2',str(copy))
    assert copy.read_bytes()==padded
    print('PASS  拒绝无效图片引用，第二张图分片传输、旧版本拒读和原图校验')
    article=add('校对本周文章', '--list',work,*args)
    add('核对配图与图注','--parent',article,*args)
    add('整理参考链接','--parent',article,*args)
    add('德语听力练习','--list',learn,'--repeat','daily',*args)
    add('去花市挑一盆绿植','--list',life,*args)
    test=add('暂存', *args)
    rev=call('get',test)['records'][0]['revision']
    call('update',test,'--revision',rev,'--title','晚饭后散步')
    call('update',test,'--revision',rev,'--title','覆盖',expect=False)
    pending=call('trash',test,expect=False)
    assert pending['errorCode']=='confirmation_required' and not get(test)['trashed']
    call('trash',test,'--confirm',pending['eventID'])
    call('restore',test)
    assert get(test)['title']=='晚饭后散步'
    assert len(call('tasks','--view','today')['records'])==7
    print('PASS  清单、任务读写、时间段、重复、版本冲突和删除恢复')
    print('Opened task link:',call('link',focus)['message'])

def check_simulator(path, env, udid):
    """Exercise the real restore code in a fresh, isolated Preview directory."""
    def sim(*args, launch_env=None):
        return subprocess.check_output(['xcrun', 'simctl', *args], env=launch_env,
                                       timeout=120, text=True).strip()
    devices = json.loads(sim('list','devices','booted','-j'))['devices']
    if not any(d['udid']==udid and d['name']=='Life OS Preview' for group in devices.values() for d in group):
        raise RuntimeError('请指定已启动的专用模拟器 Life OS Preview 的 UDID。')
    product=ROOT/'build/ios/Build/Products/Preview-iphonesimulator/Dayline.app'
    bundle=plistlib.loads((product/'Info.plist').read_bytes())['CFBundleIdentifier']
    if bundle not in {'com.example.LifeOS.V3Preview', 'com.example.LifeOS.Personal'}:
        raise RuntimeError('只允许测试默认 Preview 包。')
    def wait_archive(directory):
        archive=directory/'roundtrip.json'
        for _ in range(200):
            if archive.is_file():
                return json.loads(archive.read_text())
            time.sleep(0.1)
        raise TimeoutError('测试库导出未完成')
    mac=subprocess.Popen([str(APP)],env=dict(env,LIFEOS_PREVIEW_ROUNDTRIP='1'))
    try:
        before=wait_archive(path)
    finally:
        mac.terminate()
        mac.wait(timeout=10)
    assert before['events'] and len(before['images']) == 2
    sim('install',udid,str(product))
    docs=Path(sim('get_app_container',udid,bundle,'data'))/'Documents'
    docs.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='lifeqa.',dir=docs) as folder:
        mobile=Path(folder)
        shutil.copyfile(path/'roundtrip.json',mobile/'fixture.json')
        child=dict(os.environ,SIMCTL_CHILD_LIFEOS_PREVIEW_DATA_DIR=folder,
                   SIMCTL_CHILD_LIFEOS_PREVIEW_ROUNDTRIP='1')
        sim('launch','--terminate-running-process',udid,bundle,launch_env=child)
        try:
            after=wait_archive(mobile)
            for key in ('format','version','events','images'):
                assert before[key]==after[key],key
        finally:
            sim('terminate',udid,bundle)
    print('PASS  Mac 备份恢复到 iPhone 模拟器并回读',len(after['events']),'条操作和',len(after['images']),'张原图')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--simulator',help='已启动的 Life OS Preview 专用模拟器 UDID，将安装本地 Preview 包')
    options=parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='lifeqa.',dir='/tmp') as directory:
        path=Path(directory)
        env=dict(os.environ,LIFEOS_PREVIEW_DATA_DIR=directory,LIFEOS_PREVIEW_AGENT='1')
        app=subprocess.Popen([str(APP)],env=env)
        try:
            for _ in range(100):
                if (path/'Agent/cli.sock').is_socket(): break
                time.sleep(0.1)
            check(path)
        finally:
            app.terminate()
            app.wait(timeout=10)
        if options.simulator:
            check_simulator(path,env,options.simulator)
