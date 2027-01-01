"""Run in-app dialogue checks on a blank local 3.0 Mac Preview."""
import os
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
app = root / 'build/mac/Build/Products/Preview/Dayline.app/Contents'
info = plistlib.loads((app / 'Info.plist').read_bytes())
if (info['CFBundleIdentifier'] not in {'com.example.LifeOS.V3Preview','com.example.LifeOS.Personal'}
        or not info['CFBundleShortVersionString'].startswith('3.')):
    raise RuntimeError('Only Life OS 3 Preview is allowed')
with tempfile.TemporaryDirectory(prefix='lifeos-dialogue.',dir='/tmp') as data:
    env = dict(os.environ, LIFEOS_PREVIEW_DATA_DIR=data, LIFEOS_PREVIEW_AGENT='1')
    proc = subprocess.Popen([app / 'MacOS/Dayline', '--dialogue-smoke'], env=env)
    try:
        result = Path(data) / 'smoke.txt'
        for _ in range(600):
            if result.exists():
                break
            if proc.poll() is not None:
                raise RuntimeError('Preview exited before dialogue smoke finished')
            time.sleep(0.1)
        text = result.read_text()
        print(text,end='')
        if not text.rstrip().endswith('PASS DialogueSmoke'):
            raise RuntimeError('Dialogue test failed')
        # Also verify readback across the app/CLI boundary, with the same
        # isolated local database that just handled the dialogue instructions.
        def query(*args):
            invocation = [root/'build/lifeos', *args, '--socket', Path(data)/'Agent/cli.sock']
            rows = json.loads(subprocess.check_output(invocation, text=True, timeout=10))
            assert rows['ok']
            return rows['records']
        assert sorted(row['fields']['cents'] for row in query('ledger','list')) == [2100,3200,10000]
        assert [row['fields']['title'] for row in query('tasks')] == ['核对明细']
        print('PASS A08 独立 CLI 回读内置对话写入的三笔账及一条待办')
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)
