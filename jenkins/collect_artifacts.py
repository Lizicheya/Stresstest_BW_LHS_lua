#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""收集本次压测产物到 Jenkins workspace，供 post{always} 统一归档。

用法: python collect_artifacts.py [输出目录]   默认 wrk-artifacts
来源: E:\LuaYaCe\jenkins\results\junit.xml 与 marker.txt 之后新产生的 test_*.log
"""
import os
import sys
import re
import glob
import shutil

BASE = r'E:\LuaYaCe'
RESULTS = os.path.join(BASE, 'jenkins', 'results')
LOGS = os.path.join(BASE, 'wrk_tcp', 'logs')

PLACEHOLDER = '''<?xml version="1.0" encoding="UTF-8"?>
<testsuites>
  <testsuite name="wrk-pipeline" tests="1" failures="1" errors="0" time="0">
    <testcase name="gate_not_reached" classname="wrk.pipeline" time="0">
      <failure message="预检失败或构建提前终止，门禁未产出 junit.xml">precheck failed or build aborted before log gate</failure>
    </testcase>
  </testsuite>
</testsuites>
'''


def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else 'wrk-artifacts'
    os.makedirs(outdir, exist_ok=True)

    src_junit = os.path.join(RESULTS, 'junit.xml')
    dst_junit = os.path.join(outdir, 'junit.xml')
    if os.path.exists(src_junit):
        shutil.copyfile(src_junit, dst_junit)
        gate = 'from-gate'
        print('[ART] junit.xml copied from results')
    else:
        with open(dst_junit, 'w', encoding='utf-8') as f:
            f.write(PLACEHOLDER)
        gate = 'not-reached'
        print('[ART] junit.xml placeholder (gate not reached)')

    # 判定结果：从 junit.xml 的 failures 属性读
    verdict = 'UNKNOWN'
    try:
        s = open(dst_junit, encoding='utf-8', errors='replace').read()
        m = re.search(r'failures="(\d+)"', s)
        if m:
            verdict = 'PASS' if m.group(1) == '0' else 'FAIL'
    except Exception:
        pass

    # 收集本次新日志（mtime 晚于 marker）
    marker = os.path.join(RESULTS, 'marker.txt')
    since = os.path.getmtime(marker) if os.path.exists(marker) else 0
    logs = [f for f in glob.glob(os.path.join(LOGS, 'test_*.log'))
            if os.path.getmtime(f) >= since - 1]
    for f in logs:
        try:
            shutil.copyfile(f, os.path.join(outdir, os.path.basename(f)))
        except Exception as e:
            print('[ART] copy log failed: %s' % e)

    summary = [
        'gate_source=%s' % gate,
        'gate_result=%s' % verdict,
        'logs_collected=%d' % len(logs),
        'log_files=%s' % ','.join(os.path.basename(f) for f in logs),
    ]
    with open(os.path.join(outdir, 'summary.txt'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(summary) + '\n')
    print('[ART] summary: %s, logs=%d' % (verdict, len(logs)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
