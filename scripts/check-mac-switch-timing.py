"""Compare two MacSwitchTiming logs. Reject partial runs and changes in layout."""
import argparse
import collections
import math
import re
import statistics
from pathlib import Path

metrics = re.compile(
    r"^(?P<phase>first|round=\d+) (?P<route>\S+) ms=(?P<ms>\d+) "
    r"selectedMS=(?P<selected>\d+) pressMS=\d+ frames=\d+ railCenterY=(?P<rail>\[.*?\])$", re.M
)


def require(ok, msg):
    if not ok:
        raise SystemExit(msg)


def read(filename):
    source = filename.read_text()
    signature = re.search(r"^build=(\d+) rows=(\d+) start railCenterY=(\[.*?\])$", source, re.M)
    size = re.search(r"^window=(\(.*?\)), onscreen=true", source, re.M)
    require(signature and size and "SCStream=true" in source and "FAIL" not in source,
            f"{filename} missing measurements for the isolated Preview")
    version, count, rail = signature.groups()
    require(count == "2400", f"{filename} unexpected row count")
    data = collections.defaultdict(dict)
    for row in metrics.finditer(source):
        phase, route, ms, selected, centers = row.groups()
        require(centers == rail, f"{filename} rail moved during {route}")
        require(route not in data[phase], f"{filename} repeated {phase} {route}")
        data[phase][route] = int(ms), int(selected)
    require(list(data.get("first", {})) == ["任务->日历", "日历->记账", "记账->复盘", "复盘->任务"],
            f"{filename} missing initial visits")
    first = data.pop("first")
    require(len(data) > 0 and len(data) * 12 == len(re.findall("^round=", source, re.M)),
            f"{filename} partial or unmeasured round")
    names = ["任务", "日历", "记账", "复盘"]
    routes = [a + "->" + b for a in names for b in names if a != b]
    for i, (key, row) in enumerate(data.items(), 1):
        require(key == f"round={i}" and set(row) == set(routes), f"{filename} incomplete {key}")
    times = {route: [row[route][0] for row in data.values()] for route in routes}
    times["全部路径"] = [v for values in times.values() for v in values]
    times["选中反馈"] = [selected for row in data.values() for _, selected in row.values()]
    return version, (count, rail, size[1], len(data)), first, times


def summarize(values):
    p95 = sorted(values)[math.ceil(.95 * len(values)) - 1]
    return f"{statistics.median(values):g} | {p95} | {max(values)}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    old, inputs, first_old, before = read(args.before)
    new, inputs_after, first_new, after = read(args.after)
    require(inputs == inputs_after, "Input size, rail position, window size or number of rounds differ")
    print(f"构建 {old} 和 {new} 各运行 {inputs[3]} 轮，每版 {inputs[3] * 12} 次切换。时间单位为毫秒。")
    print("从 AXPress 触发到窗口内容与稳定帧的差异降至初始差异的 10% 以内，另测侧栏蓝色选中反馈达到最终变化的 90% 所需时间。")
    print("P95 使用最近秩法。每条路径少于 20 次时，P95 即该路径的最大值。\n")
    print("| 路径 | 原中位 | 原 P95 | 原最大 | 新中位 | 新 P95 | 新最大 |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
    for route in before:
        print(f"| {route.replace('->', ' → ')} | {summarize(before[route])} | {summarize(after[route])} |")
    print("\n首轮访问单独记录，任务是初始页面，因此最后一行表示首次返回。未包含应用启动时间。\n")
    print("| 路径 | 原耗时 | 新耗时 |\n| --- | ---: | ---: |")
    for route, (ms, _) in first_old.items():
        print(f"| {route.replace('->', ' → ')} | {ms} | {first_new[route][0]} |")
