"""Round trip CLI commands using only an isolated macOS Preview process."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'build/mac/Build/Products/Preview/Dayline.app/Contents'
CLI = ROOT / 'build/lifeos'


def wait_for_socket(folder, process):
    sock = folder / 'Agent/cli.sock'
    for _ in range(400):
        if process.poll() is not None:
            raise RuntimeError("Preview process unexpectedly exited")
        if sock.is_socket() and (folder/'Finance-Preview.store').exists():
            return sock
        time.sleep(0.05)
    raise RuntimeError("Missing isolated ledger or socket")


def check(folder):
    env = dict(os.environ, LIFEOS_PREVIEW_DATA_DIR=str(folder), LIFEOS_PREVIEW_AGENT='1')
    process = subprocess.Popen([APP/'MacOS/Dayline'], env=env)
    try:
        sock = wait_for_socket(folder, process)

        def request(*args, data=None, expected=None):
            result = subprocess.run([CLI, *args, '--socket', str(sock)], input=json.dumps(data) if data else None,
                                    capture_output=True, timeout=25, text=True)
            reply = json.loads(result.stdout)
            assert reply['ok'] == (expected is None) and reply.get('errorCode') == expected, reply
            return reply

        assert not request('ledger','list')['records']
        assert not request('tasks')['records']
        assert '本机预览' in request('status')['message']
        args = ['ledger','add','--amount','35','--category','餐饮','--note','午饭','--request-id','cli-A08']
        added = request(*args)
        entry = added['records'][0]['id']
        assert request(*args)['records'][0]['id'] == entry
        assert len(request('ledger','list','--search','午饭')['records']) == 1
        assert request('ledger','get',entry)['records'][0]['fields']['cents'] == 3500
        assert request('ledger','history',entry)['records'][0]['id'] == 'cli-A08'
        request('ledger','undo',added['eventID'])
        assert not request('ledger','list')['records']
        print('PASS A08 CLI 记账、重试、查询、历史、撤销及回读')
        lunch = request('ledger','add','--amount','25.82','--note','午餐')['records'][0]['id']
        book = request('ledger','add','--amount','85','--note','书籍')['records'][0]['id']
        changes = ['ledger','update',lunch,book,'--category','购物']
        draft = request(*changes, expected='confirmation_required')
        assert len(draft['records']) == 2
        assert request('ledger','get',lunch)['records'][0]['fields']['category'] == '其他'
        request(*changes,'--confirm',draft['eventID'])
        assert all(x['fields']['category'] == '购物' for x in request('ledger','list')['records'])
        pending = request('ledger','delete',lunch,expected='confirmation_required')
        assert len(request('ledger','list')['records']) == 2
        request('ledger','delete',lunch,'--confirm',pending['eventID'])
        assert len(request('ledger','list')['records']) == 1
        print('PASS A08 CLI 批量变更和删除仅预览不生效，逐次确认后执行')
        task = request('add','隔离测试甲')['records'][0]['id']
        task2 = request('add','隔离测试乙')['records'][0]['id']
        draft = request('trash',task,expected='confirmation_required')
        request('update',task,'--title','已修改')
        request('trash',task,'--confirm',draft['eventID'],expected='confirmation_required')
        assert len(request('tasks')['records']) == 2
        batch = dict(command='task.batch',fields=dict(action='complete',ids=[task,task2]))
        preview = request('rpc',data=batch,expected='confirmation_required')
        assert len(request('tasks')['records']) == 2
        batch['fields']['confirmation'] = preview['eventID']
        request('rpc',data=batch)
        assert len(request('tasks','--view','completed')['records']) == 2
        print('PASS A08 CLI 任务删除令牌绑定版本，批量勾选经预览确认生效')
    finally:
        process.terminate()
        process.wait(timeout=10)


if __name__ == '__main__':
    meta = plistlib.loads((APP/'Info.plist').read_bytes())
    if meta['CFBundleIdentifier'] not in {'com.example.LifeOS.V3Preview', 'com.example.LifeOS.Personal'} or not meta['CFBundleShortVersionString'].startswith('3.'):
        raise RuntimeError('Only Life OS 3 Preview is allowed')
    with tempfile.TemporaryDirectory(prefix='ledgerqa.', dir='/tmp') as folder:
        check(Path(folder))
