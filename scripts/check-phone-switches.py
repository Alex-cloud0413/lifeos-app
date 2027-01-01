"""Verify paired logs from PhoneSwitchProbe. Usage: python3 scripts/check-phone-switches.py before.log after.log"""
import argparse
import math
import re
import statistics
from pathlib import Path

NAMES = ("任务", "日历", "记账", "复盘")
TOUR = [1, 2, 0, 3, 1, 0, 2, 3, 2, 1, 3, 0]
ROUTES = [a + "->" + b for a in NAMES for b in NAMES if a != b]


def require(value, message):
    if not value:
        raise SystemExit(message)


def read(filename):
    text = filename.read_text()
    session = re.search(r'^PHONE_BENCH build=(\d+) rounds=(\d+)$', text, re.M)
    require(session and "PHONE_BENCH FAIL" not in text, f"Missing session or failure in {filename}")
    version, rounds = map(int, session.groups())
    fixture = re.search(r"^fixture rows=(\d+)$", text, re.M)
    if fixture:
        require(int(fixture[1]) == 2400, f"Unexpected number of synthetic rows in {filename}")
    count = 4 + 12 * rounds
    require(rounds > 0 and f"PHONE_BENCH PASS n={count}" in text, f"Incomplete run in {filename}")
    records = re.findall(
        r'^PHONE_BENCH (first|round=\d+) (\S+) ms=(\d+) updateMS=(\d+) drawMS=(\d+) maxGapMS=(\d+)$',
        text, re.M,
    )
    require(len(records) == count, f"Unexpected number of samples in {filename}")
    values = {key: [] for key in ROUTES}
    visits = {}
    gaps = []
    prev = 0
    for i, (dest, record) in enumerate(zip([1, 2, 3, 0] + TOUR * rounds, records)):
        stage, route = record[:2]
        ms, update, draw, gap = map(int, record[2:])
        expected = "first" if i < 4 else f"round={(i-4)//12+1}"
        require(stage == expected and route == NAMES[prev] + "->" + NAMES[dest], f"Bad sequence in {filename}")
        require(update <= draw <= ms and gap > 0, f"Out of order timing: {record}")
        if stage == "first":
            visits[route] = ms
        else:
            values[route].append(ms)
            gaps.append(gap)
        prev = dest
    values["全部路径"] = [n for route in ROUTES for n in values[route]]
    values["最大帧间隔"] = gaps
    return version, rounds, visits, values


def summary(values):
    median = statistics.median(values)
    p95 = sorted(values)[math.ceil(0.95 * len(values)) - 1]
    return f"{median:g} | {p95} | {max(values)}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    old, rounds, first_old, before = read(args.before)
    new, new_rounds, first_new, after = read(args.after)
    require(rounds == new_rounds, "Different round counts")
    print(f"构建 {old} 和 {new} 各测 {rounds} 轮，每轮覆盖 12 个方向。时间单位为毫秒。")
    print("计时从调用底栏按钮的实际操作闭包开始，到选中标记完成绘制并在显示图层生效后的首个 CADisplayLink 刷新时间。")
    print("这个指标反映选中反馈和同一帧的主线程工作，不包含抬手前的触控时间，也不能证明异步内容已全部加载。")
    print("最大帧间隔统计每次操作至反馈后 300 毫秒内的最长显示回调间隔。P95 使用最近秩法，样本少于 20 时等于最大值。\n")
    print("| 路径 | 原中位 | 原 P95 | 原最大 | 新中位 | 新 P95 | 新最大 |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
    for key in before:
        print(f"| {key.replace('->', ' → ')} | {summary(before[key])} | {summary(after[key])} |")
    print("\n首次访问单独统计，任务是初始页面，最后一行是首次返回。\n")
    print("| 路径 | 原耗时 | 新耗时 |\n| --- | ---: | ---: |")
    for key in first_old:
        print(f"| {key.replace('->', ' → ')} | {first_old[key]} | {first_new[key]} |")
