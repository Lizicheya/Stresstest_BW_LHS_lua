#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
wrk 压测日志门禁判定脚本

背景：定制版 wrk.exe 无论业务成功失败都 ExitProcess(0)，不能靠进程退出码判门禁。
     业务结论/运行证据写在日志里，本脚本解析日志并生成 JUnit XML 供 Jenkins 归档，
     同时用退出码 0/1 告诉 Jenkins 构建成败。

两种模式：
  --mode test (默认)  联调入口 test_find_attack_monster：日志里有「结论 : PASS/FAIL」行，
                     按每个账号的结论行判定。
  --mode xlsx         xlsx 主路径 main_bw：日志里没有结论行，改用
                     Running + Requests/sec + protocol_task sheets + 参数核对判定。

用法：
  python wrk_log_gate.py <log路径> [--expect N] [--junit results.xml]
                        [--since-file marker] [--socket-error-threshold N]
                        [--mode test|xlsx] [--expect-param KEY=VALUE]...

  --expect N：期望的结论行数(test 模式才用)。0=不校验数量。
  --expect-param KEY=VALUE：xlsx 模式下核对日志里 [config] JOB PARAMS 的实际值，
                            可重复多次；不匹配判 FAIL。
  --socket-error-threshold N：Socket errors 超过 N 才失败（默认 -1=仅警告）。

退出码：0 = 门禁通过；1 = 门禁失败（Jenkins 据此 FAIL 构建）。
"""
import argparse
import os
import re
import sys
import glob
import time
from xml.sax.saxutils import escape

# 结论行： [时间][test][账号] 结论        : PASS (原因)
RE_CONCLUSION = re.compile(
    r'结论\s*:\s*(PASS|FAIL)\s*(\(([^)]*)\))?'
)
RE_ACCOUNT_TAG = re.compile(r'\[test\]\[([^\]]+)\]')
RE_ACCOUNT_FIELD = re.compile(r'账号\s*:\s*(\S+)')
RE_RUNNING = re.compile(r'Running\s+\d+s\s+test\s+skynet')
RE_REQSEC = re.compile(r'Requests/sec\s*:')
RE_THREAD_CONN = re.compile(r'(\d+)\s+threads?\s+and\s+(\d+)\s+connections?')
RE_PROTO_SHEETS = re.compile(r'protocol_task:\s*sheets=(\d+)')
RE_JOB_PARAMS = re.compile(r'\[config\]\s*JOB PARAMS\s+(.*)')

# 致命错误特征：出现任一即判失败
FATAL_PATTERNS = [
    (r'PANIC:', 'Lua PANIC（C 层吞了 readable 报错）'),
    (r"module ['\"]([^'\"]+)['\"] not found", 'Lua 模块缺失'),
    (r'invalid config param', 'config.lua 参数非法'),
    (r'number of connections must be >= threads', '连接数小于线程数'),
    (r'attempt to (?:index|call|concatenate)', 'Lua 运行时错误'),
    (r'\bstack traceback\b', 'Lua 报错栈'),
]
FATAL_COMPILED = [(re.compile(p, re.I), desc) for p, desc in FATAL_PATTERNS]


def pick_log(path, since_file=None):
    if os.path.isfile(path):
        return path
    if os.path.isdir(path):
        candidates = glob.glob(os.path.join(path, 'test_*.log'))
        if since_file and os.path.isfile(since_file):
            marker = os.path.getmtime(since_file)
            candidates = [f for f in candidates if os.path.getmtime(f) >= marker - 1]
        if not candidates:
            return None
        return max(candidates, key=os.path.getmtime)
    return None


def parse_account(line):
    m = RE_ACCOUNT_TAG.search(line)
    if m:
        return m.group(1)
    m = RE_ACCOUNT_FIELD.search(line)
    if m:
        return m.group(1)
    return None


def analyze(log_path):
    with open(log_path, encoding='utf-8', errors='replace') as f:
        lines = f.read().splitlines()

    verdicts = []          # list of (account, PASS/FAIL, reason)
    fatal = []
    last_account = None
    job_params = {}        # 日志里 [config] JOB PARAMS 的实际生效值
    for i, line in enumerate(lines):
        m = RE_ACCOUNT_FIELD.search(line)
        if m:
            last_account = m.group(1)
        m = RE_CONCLUSION.search(line)
        if m:
            status = m.group(1)
            reason = (m.group(3) or '').strip()
            verdicts.append((parse_account(line) or last_account, status, reason))
        m = RE_JOB_PARAMS.search(line)
        if m:
            for token in m.group(1).split():
                if '=' in token:
                    k, v = token.split('=', 1)
                    job_params[k.strip()] = v.strip()
        for pat, desc in FATAL_COMPILED:
            if pat.search(line):
                fatal.append((i + 1, desc, line.strip()[:160]))

    has_running = any(RE_RUNNING.search(l) for l in lines)
    has_reqsec = any(RE_REQSEC.search(l) for l in lines)
    has_protocol = any(RE_PROTO_SHEETS.search(l) for l in lines)
    sock_err = None
    for l in lines:
        if 'Socket errors' in l:
            sock_err = l.strip()
            break

    thread_conn = None
    for l in lines:
        m = RE_THREAD_CONN.search(l)
        if m:
            thread_conn = (int(m.group(1)), int(m.group(2)))
            break

    return {
        'lines': lines,
        'verdicts': verdicts,
        'fatal': fatal,
        'has_running': has_running,
        'has_reqsec': has_reqsec,
        'has_protocol': has_protocol,
        'job_params': job_params,
        'sock_err': sock_err,
        'thread_conn': thread_conn,
    }


def build_junit(log_path, result, junit_path, extra_failures, xlsx_mode=False):
    verdicts = result['verdicts']
    total = len(verdicts)
    fails = sum(1 for _, s, _ in verdicts if s == 'FAIL')
    fails += len(extra_failures)
    elapsed = 0.0

    cases = []
    if xlsx_mode:
        # 主路径没有逐账号结论,生成一个整体用例承载判定结果
        ok = not extra_failures
        cases.append('    <testcase name="wrk.xlsx.run" classname="wrk.stress" time="0">')
        if not ok:
            msg = '; '.join(label for label, _ in extra_failures)
            cases.append('      <failure message="%s">%s</failure>' % (escape(msg), escape(msg)))
        cases.append('    </testcase>')
    else:
        for idx, (acct, status, reason) in enumerate(verdicts, 1):
            name = acct or ('case%d' % idx)
            case = ['    <testcase name="%s" classname="wrk.stress" time="0">' % escape(name)]
            if status == 'FAIL':
                msg = reason or '结论 FAIL'
                case.append('      <failure message="%s">%s</failure>' % (escape(msg), escape(msg)))
            case.append('    </testcase>')
            cases.extend(case)

    for idx, (label, msg) in enumerate(extra_failures, 1):
        if xlsx_mode:
            continue  # 整体用例已承载,避免重复
        cases.append('    <testcase name="gate.%s.%d" classname="wrk.gate" time="0">' % (escape(label), idx))
        cases.append('      <failure message="%s">%s</failure>' % (escape(msg), escape(msg)))
        cases.append('    </testcase>')

    total_all = (1 if xlsx_mode else total) + (0 if xlsx_mode else len(extra_failures))
    header = '<?xml version="1.0" encoding="UTF-8"?>\n'
    header += '<testsuites>\n'
    header += '  <testsuite name="wrk-log-gate" tests="%d" failures="%d" errors="0" time="%.3f" timestamp="%s">\n' % (
        total_all, fails, elapsed, time.strftime('%Y-%m-%dT%H:%M:%S'))
    for c in cases:
        header += c + '\n'
    header += '  </testsuite>\n</testsuites>\n'

    d = os.path.dirname(os.path.abspath(junit_path))
    if d and not os.path.isdir(d):
        os.makedirs(d, exist_ok=True)
    with open(junit_path, 'w', encoding='utf-8') as f:
        f.write(header)


def main():
    ap = argparse.ArgumentParser(description='wrk 压测日志门禁')
    ap.add_argument('log', help='日志文件路径或含 test_*.log 的目录')
    ap.add_argument('--expect', type=int, default=0, help='期望账号数(test 模式)，0=不校验')
    ap.add_argument('--junit', default='', help='JUnit XML 输出路径')
    ap.add_argument('--since-file', default='', help='标记文件：只认 mtime 晚于它的 test_*.log')
    ap.add_argument('--socket-error-threshold', type=int, default=-1,
                    help='Socket errors 超过此值判失败，-1=仅警告')
    ap.add_argument('--mode', choices=['test', 'xlsx'], default='test',
                    help='test=联调入口(按结论行) / xlsx=主路径(按运行证据+参数核对)')
    ap.add_argument('--expect-param', action='append', default=[], metavar='KEY=VALUE',
                    help='xlsx 模式核对 JOB PARAMS 实际值，可重复')
    args = ap.parse_args()

    log_path = pick_log(args.log, args.since_file or None)
    if not log_path or not os.path.isfile(log_path):
        print('[GATE] FAIL: 未找到日志: %s' % args.log)
        if args.junit:
            build_junit(args.log or 'none', {'verdicts': []}, args.junit,
                        [('log_missing', '未找到日志文件')], xlsx_mode=(args.mode == 'xlsx'))
        return 1

    print('[GATE] 模式: %s' % args.mode)
    print('[GATE] 日志: %s' % log_path)
    result = analyze(log_path)
    verdicts = result['verdicts']
    extra_failures = []

    # 1) 压测是否真的跑起来（两种模式都要）
    if not result['has_running']:
        extra_failures.append(('not_started', '缺少 "Running Ns test skynet"，压测未启动或 xlsx 降级'))
    if not result['has_reqsec']:
        extra_failures.append(('no_stats', '缺少 Requests/sec，wrk 未产出统计'))

    # 2) 致命错误（两种模式都要）
    for ln, desc, text in result['fatal']:
        extra_failures.append((desc, '第%d行 %s: %s' % (ln, desc, text)))

    # 3) 线程/连接配置（两种模式都要）
    if result['thread_conn']:
        t, c = result['thread_conn']
        if t > c:
            extra_failures.append(('thread_gt_conn', '线程(%d) > 连接(%d)' % (t, c)))

    if args.mode == 'xlsx':
        # 4a) xlsx 模板确实加载了
        if not result['has_protocol']:
            extra_failures.append(('no_protocol', '缺少 "protocol_task: sheets="，xlsx 用例模板未加载'))
        # 4b) 参数真的进入了压测进程
        jp = result['job_params']
        if jp:
            print('[GATE] JOB PARAMS: %s' % ' '.join('%s=%s' % (k, v) for k, v in jp.items()))
        else:
            extra_failures.append(('no_job_params', '日志缺少 [config] JOB PARAMS，参数未生效'))
        for spec in args.expect_param:
            if '=' not in spec:
                continue
            k, v = spec.split('=', 1)
            actual = jp.get(k)
            if actual is None:
                extra_failures.append(('param_missing_%s' % k, '缺少参数 %s (期望 %s)' % (k, v)))
            elif actual != v:
                extra_failures.append(('param_mismatch_%s' % k,
                                       '参数 %s 实际=%s 期望=%s' % (k, actual, v)))
            else:
                print('[GATE] 参数核对 OK: %s=%s' % (k, actual))
    else:
        # 4b) 联调模式：账号结论
        pass_n = sum(1 for _, s, _ in verdicts if s == 'PASS')
        fail_n = sum(1 for _, s, _ in verdicts if s == 'FAIL')
        print('[GATE] 结论行: %d (PASS=%d FAIL=%d)' % (len(verdicts), pass_n, fail_n))
        for acct, status, reason in verdicts:
            print('[GATE]   %-8s %-4s %s' % (acct or '-', status, reason))
        if not verdicts:
            extra_failures.append(('no_verdict', '日志中没有任何「结论」行'))
        if args.expect > 0 and len(verdicts) != args.expect:
            extra_failures.append(('count_mismatch',
                                   '结论行数 %d != 期望 %d' % (len(verdicts), args.expect)))

    # 5) Socket errors（默认仅警告，可设阈值）
    if result['sock_err']:
        print('[GATE] 警告: %s' % result['sock_err'])
        if args.socket_error_threshold >= 0:
            nums = [int(x) for x in re.findall(r'\b(\d+)\b', result['sock_err'])]
            total_err = sum(nums)
            if total_err > args.socket_error_threshold:
                extra_failures.append(('socket_errors',
                                       'Socket errors %d > 阈值 %d' % (total_err, args.socket_error_threshold)))

    if args.junit:
        build_junit(log_path, result, args.junit, extra_failures, xlsx_mode=(args.mode == 'xlsx'))
        print('[GATE] JUnit: %s' % args.junit)

    fail_n = sum(1 for _, s, _ in verdicts if s == 'FAIL')
    if args.mode == 'test' and fail_n:
        print('[GATE] FAIL: %d 个账号结论为 FAIL' % fail_n)
    for label, msg in extra_failures:
        print('[GATE] FAIL[%s]: %s' % (label, msg))

    ok = not extra_failures and (fail_n == 0 if args.mode == 'test' else True)
    print('[GATE] 结果: %s' % ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
