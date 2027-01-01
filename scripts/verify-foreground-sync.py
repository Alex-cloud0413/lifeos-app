#!/usr/bin/env python3
"""验证 Life · OS 前台同步，连续三轮，单位为秒。

在 Mac 安装签名 Debug 个人版并开启本地 Agent，再退出应用。iPhone 须已配对、
解锁并安装同一开发版，双方使用相同 iCloud 账号。指定真实设备 ID 后脚本
会重新启动该手机上的 Life · OS，随后启动 Mac 应用。测速时保持两端在前台。

  PHONE=<设备ID> python3 scripts/verify-foreground-sync.py
  PHONE=<设备ID> python3 scripts/verify-foreground-sync.py --images
  PHONE=<设备ID> python3 scripts/verify-foreground-sync.py --collect <本轮UUID>
  PHONE=<设备ID> python3 scripts/verify-foreground-sync.py --images --collect <本轮UUID>

默认使用 /Applications/Life · OS.app 和 ~/.local/bin/lifeos-personal。
可用 APP、LCMD 指定其他安装路径。--collect 只读回执，需 Mac 应用仍在运行。
测试数据仅存在于独立内存索引和随机编号的 CloudKit 私有记录中。设备连接
只传回执。结果在 build/device/latency-<UUID>。
图片模式下双方各发送三条双图任务，核对原图内容、顺序和双端清理。
任务、两图预览、两张原图和上传时间均从发送端提交时起算。
单向时间受双方时钟偏差影响，上传和文本往返各自只使用一个设备的时钟。
"""
import argparse
import json
import math
import os
from pathlib import Path
import plistlib
import re
import statistics
import subprocess
import sys
import tempfile
import time
import uuid

BASE = Path(__file__).resolve().parents[1] / 'build/device'
ROUNDS = 3
CTL = ['xcrun', 'devicectl', 'device']


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def command(args, *, data=None, timeout=20):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                          input=json.dumps(data) if data is not None else None)


def stats(values):
    return dict(median=round(statistics.median(values), 3),
                minimum=round(min(values), 3), maximum=round(max(values), 3))


def image_direction(sender, receiver):
    sizes, hashes = sender['sizes'], sender['hashes']
    require(len(sizes) == 2 and all(type(n) is int and n > 0 for n in sizes),
            '每条任务必须包含两张非空图片')
    require(len(hashes) == 2 and all(re.fullmatch('[0-9a-fA-F]{64}', h) for h in hashes)
            and hashes == receiver['verified'], '两张原图的 SHA-256 或顺序不符')
    sent = sender['sent']
    require(all(math.isfinite(t) for t in (sent, sender['uploaded'], receiver['received'],
                                            receiver['previews'], receiver['originals']))
            and sent <= sender['uploaded']
            and receiver['received'] <= receiver['previews'] <= receiver['originals'],
            '图片回执本地计时异常')
    return dict(sizes=sizes, task=receiver['received'] - sent, previews=receiver['previews'] - sent,
                originals=receiver['originals'] - sent, upload=sender['uploaded'] - sent)


def summary(mac, phone, images=False):
    require(mac['run'] == phone['run'] and mac['erased'] is True and (not images or phone['erased'] is True),
            '测试记录清理或本轮编号不符')
    for receipt in (mac, phone):
        require(receipt['status'] == 'pass' and receipt['phase'] == 'verified'
                and receipt['events'] == ROUNDS * (2 if images else 3) and len(receipt['samples']) == ROUNDS,
                '请检查测速模式、轮数和事件数量')
    rows = []
    for m, p in zip(mac['samples'], phone['samples']):
        if images:
            rows.append(dict(macToPhone=image_direction(m, p), phoneToMac=image_direction(p, m)))
            continue
        for field in ('created', 'edited', 'completed'):
            require(abs(m[field] - p[field]) < 0.00001, '两端事件时间戳不符')
        require(all(math.isfinite(t) for t in [*m.values(), *p.values()])
                and m['created'] <= m['received']
                and p['received'] <= p['edited'] <= p['completed'], '设备本地计时异常')
        rows.append(dict(macToPhone=p['received'] - m['created'],
                         phoneToMac=m['received'] - p['completed'],
                         roundTrip=m['received'] - m['created']))
    interruptions = mac['interruptions'] + phone['interruptions']
    result = dict(run=mac['run'], status='interrupted' if interruptions else 'pass',
                  erased=True, interruptions=interruptions, macPID=mac['pid'],
                  phonePID=phone['pid'], unit='seconds', samples=rows)
    warning = any(d.get('clockWarning') for d in (mac, phone))
    if images:
        result.update(mode='images', hashesVerified=True)
        for direction in rows[0]:
            result[direction] = {key: stats([r[direction][key] for r in rows])
                                 for key in ('task', 'previews', 'originals', 'upload')}
            warning |= any(row[direction]['task'] < 0 for row in rows)
    else:
        for key in rows[0]:
            result[key] = stats([r[key] for r in rows])
        warning |= any(min(row.values()) < 0 for row in rows)
    result['clockWarning'] = warning
    return result


def read_phone(device, bundle, folder, run):
    name = f'lifeos-{run}-latency.json'
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        dst = Path(tmp) / name
        cmd = CTL + ['copy', 'from', '--device', device, '--timeout', '12', '--quiet',
                     '--domain-type', 'appDataContainer', '--domain-identifier', bundle,
                     '--source', 'Documents/' + name, '--destination', str(dst)]
        if not command(cmd).returncode and dst.is_file():
            return json.loads(dst.read_text())
    return None


def read_mac(cli, bundle, run):
    # Explicit socket prevents the CLI from silently restarting an interrupted run.
    socket = Path.home() / 'Library/Containers' / bundle / 'Data/.lifeos/cli.sock'
    proc = command([str(cli), 'rpc', '--socket', str(socket)],
                   data={'command': 'latency.receipt', 'requestID': run})
    if proc.returncode or not proc.stdout.strip():
        return None
    raw = json.loads(proc.stdout).get('message')
    return json.loads(raw) if raw else None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--device', default=os.environ.get('PHONE'), help='指定 iPhone ID，默认读取 PHONE')
    parser.add_argument('--images', action='store_true', help='双向发送双图任务，核对原图及各阶段耗时')
    parser.add_argument('--collect', type=uuid.UUID, help='只收集已有回执，不启动或结束任何应用')
    args = parser.parse_args()
    device = (args.device or '').strip()
    require(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*', device), '请先用 PHONE 或 --device 指定设备 ID')
    app = Path(os.environ.get('APP', '/Applications/Life · OS.app')).expanduser().resolve()
    cli = Path(os.environ.get('LCMD', '~/.local/bin/lifeos-personal')).expanduser()
    executable = app / 'Contents/MacOS/Dayline'
    require(executable.is_file() and cli.is_file() and os.access(cli, os.X_OK), '请检查 Mac 应用及 CLI 安装路径')
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    bundle = info['CFBundleIdentifier']
    require(info.get('LifeOSCloudEnvironment') == 'Development'
            and info.get('CFBundleExecutable') == 'Dayline' and bundle == os.environ.get('BID', bundle)
            and re.fullmatch(r'[a-zA-Z0-9-]+(?:[.][a-zA-Z0-9-]+)+', bundle), '请检查开发版 Bundle ID 和环境')
    if not args.collect:
        check = command(['pgrep', '-f', '^' + re.escape(str(executable)) + '([[:space:]]|$)'])
        require(check.returncode == 1, 'Mac 应用正在运行或进程检查失败，未启动验收')

    run = str(args.collect or uuid.uuid4()).upper()
    folder = BASE / ('latency-' + run)
    folder.mkdir(mode=0o700, parents=True, exist_ok=bool(args.collect))
    flag = ['--lifeos-image-latency-check' if args.images else '--lifeos-latency-check', run]
    print('验收编号', run, flush=True)
    mac_started = bool(args.collect)
    if not mac_started:
        launch = command(CTL + ['process', 'launch', '--device', device, '--timeout', '20',
                                '--terminate-existing', bundle, '--', *flag], timeout=28)
        require(not launch.returncode, 'iPhone 未启动，请检查连接或解锁状态')

    deadline = time.monotonic() + (645 if args.images else 225)
    last, pids, receipts = {}, {}, {}
    while time.monotonic() < deadline:
        for role in ('phone', 'mac'):
            if role == 'mac' and not mac_started:
                continue
            d = read_phone(device, bundle, folder, run) if role == 'phone' else read_mac(cli, bundle, run)
            if d is None:
                continue
            require(d['role'] == role and d['run'] == run and pids.setdefault(role, d['pid']) == d['pid'],
                    '设备、运行编号或进程标识发生变化')
            receipts[role] = d
            (folder / (role + '.json')).write_text(json.dumps(d, indent=2))
            marker = (d['status'], d['phase'], d['events'], d.get('codes', []), d['interruptions'])
            if marker != last.get(role):
                print(time.strftime('%T'), role, *marker, flush=True)
                last[role] = marker
            if role == 'phone' and not mac_started:
                require(d['status'] == 'waiting', '手机未进入验收状态')
                require(not command(['/usr/bin/open', str(app), '--args', *flag]).returncode, 'Mac 启动失败')
                mac_started = True
        if 'mac' in receipts and receipts['mac']['status'] == 'fail':
            raise SystemExit('Mac 验收失败，检查阶段及 erased 字段')
        if len(receipts) == 2 and all(d['status'] != 'waiting' for d in receipts.values()):
            result = summary(receipts['mac'], receipts['phone'], images=args.images)
            (folder / 'summary.json').write_text(json.dumps(result, indent=2))
            print(json.dumps(result, ensure_ascii=False), flush=True)
            if result['clockWarning']:
                print('时钟警告：单向耗时受设备时钟偏差影响，请勿据此判断单向速度。', file=sys.stderr)
            require(not result['interruptions'], '验收期间进入过后台，本轮不能作为连续前台测速结果')
            return
        time.sleep(1)
    option = '--images ' if args.images else ''
    raise SystemExit('等待回执超时，可用 ' + option + '--collect ' + run + ' 只读检查')


if __name__ == '__main__':
    main()
