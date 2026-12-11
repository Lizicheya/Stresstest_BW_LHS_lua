#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""构建结果通知（企业微信 / 钉钉群机器人），供 post 块调用。

用法: python notify.py <SUCCESS|FAILURE|UNSTABLE|ABORTED> [webhook_url]
      webhook 也可由环境变量 WRK_WEBHOOK 提供；两者都为空则跳过（不报错）。
      机器人 URL 建议存 Jenkins Credentials(secret text)，不要写进 Job 参数。
"""
import os
import sys
import json
import urllib.request

JOB = os.getenv('JOB_NAME', 'wrk-pipeline')
NUM = os.getenv('BUILD_NUMBER', '?')
URL = os.getenv('BUILD_URL', '')
STATUS = sys.argv[1] if len(sys.argv) > 1 else os.getenv('BUILD_STATUS', 'UNKNOWN')
WEBHOOK = (sys.argv[2] if len(sys.argv) > 2 else '') or os.getenv('WRK_WEBHOOK', '')

SUMMARY_FILE = os.path.join(os.getcwd(), 'wrk-artifacts', 'summary.txt')
summary = ''
if os.path.exists(SUMMARY_FILE):
    summary = open(SUMMARY_FILE, encoding='utf-8', errors='replace').read().strip()

ICON = {'SUCCESS': '✅', 'FAILURE': '❌', 'UNSTABLE': '⚠️', 'ABORTED': '⏹️'}.get(STATUS, 'ℹ️')
content = (
    '### %s wrk 压测 %s #%s\n'
    '> 状态: **%s**\n'
    '> %s\n\n'
    '[查看构建详情](%s)\n'
) % (ICON, JOB, NUM, STATUS, summary.replace('\n', '\n> '), URL or '（无 BUILD_URL）')


def build_payload(url, text):
    if 'oapi.dingtalk.com' in url:
        return {'msgtype': 'markdown',
                'markdown': {'title': 'wrk 压测 %s #%s' % (JOB, NUM), 'text': text}}
    if 'qyapi.weixin.qq.com' in url:
        return {'msgtype': 'markdown', 'markdown': {'content': text}}
    return {'msgtype': 'markdown', 'markdown': {'content': text}}


def main():
    if not WEBHOOK:
        print('[NOTIFY] no webhook configured, skip (set WRK_WEBHOOK or pass url)')
        return 0
    payload = json.dumps(build_payload(WEBHOOK, content)).encode('utf-8')
    req = urllib.request.Request(WEBHOOK, data=payload,
                                 headers={'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            body = r.read().decode('utf-8', 'replace')
            print('[NOTIFY] sent to webhook, http=%s resp=%s' % (r.status, body[:120]))
    except Exception as e:
        # 通知失败不影响构建结果
        print('[NOTIFY] webhook failed (ignored): %s' % str(e)[:120])
    return 0


if __name__ == '__main__':
    sys.exit(main())
