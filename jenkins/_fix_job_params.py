# -*- coding: utf-8 -*-
"""Repair job '多账号预处理': add parameters{} block into the Pipeline script so
declarative Pipeline owns the parameter definitions and UI saves won't wipe them."""
import os, re
from xml.sax.saxutils import escape, unescape

JENKINS_HOME = r'C:\Users\onemt\jenkins-local\jenkins-home'
JOB = '多账号预处理'
cfg = os.path.join(JENKINS_HOME, 'jobs', JOB, 'config.xml')
s = open(cfg, encoding='utf-8').read()

# 1) the 11 parameter definitions XML (same as the original generator)
params_xml = '''    <hudson.model.ChoiceParameterDefinition>
      <name>PROFILE</name>
      <description>单账号/多账号: single=单账号(强制1连接) / multi=多账号</description>
      <choices class="java.util.Arrays$ArrayList">
        <a class="string-array"><string>multi</string><string>single</string></a>
      </choices>
    </hudson.model.ChoiceParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>CONNS</name>
      <description>压测总数(并发连接数);single 模式强制为 1</description>
      <defaultValue>5</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>THREADS</name>
      <description>线程数(不大于压测总数)</description>
      <defaultValue>1</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>HOST</name>
      <description>目标主机地址(纯文本,覆盖 config.lua host)</description>
      <defaultValue>10.0.0.142</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>PORT</name>
      <description>目标主机端口(覆盖 config.lua port)</description>
      <defaultValue>8005</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>CHEAT_HOST</name>
      <description>GM Web(cheat)服务器 host:port(覆盖 config.lua cheat_host)</description>
      <defaultValue>10.0.0.142:9005</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>ACCOUNT_FILE</name>
      <description>账号文件(相对 wrk_tcp 目录)</description>
      <defaultValue>robot/ycf_b.txt</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>TEMPLATE</name>
      <description>协议用例模板文件 xlsx(相对 wrk_tcp 目录)</description>
      <defaultValue>game_bw/protocol/protocol_model-lhs.xlsx</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.BooleanParameterDefinition>
      <name>RUN_PRECHECK</name>
      <description>离线回归预检</description>
      <defaultValue>true</defaultValue>
    </hudson.model.BooleanParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>SOCK_ERR_THRESHOLD</name>
      <description>阈值警告:Socket errors 超过该值判失败,-1=仅警告</description>
      <defaultValue>-1</defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>
    <hudson.model.StringParameterDefinition>
      <name>NOTIFY_WEBHOOK</name>
      <description>企业微信/钉钉机器人 URL,留空则不通知</description>
      <defaultValue></defaultValue><trim>false</trim>
    </hudson.model.StringParameterDefinition>'''

param_names = ['PROFILE','CONNS','THREADS','HOST','PORT','CHEAT_HOST','ACCOUNT_FILE',
               'TEMPLATE','RUN_PRECHECK','SOCK_ERR_THRESHOLD','NOTIFY_WEBHOOK']
param_names_xml = '\n'.join('        <string>%s</string>' % n for n in param_names)

# 2) restore tracker <parameters>...</parameters> in <actions>
s = s.replace('      <parameters/>\n', '      <parameters>\n%s\n      </parameters>\n' % param_names_xml)

# 3) restore ParametersDefinitionProperty at start of <properties>
prop = ('    <hudson.model.ParametersDefinitionProperty>\n'
        '      <parameterDefinitions>\n%s\n      </parameterDefinitions>\n'
        '    </hudson.model.ParametersDefinitionProperty>\n') % params_xml
s = s.replace('  <properties>\n', '  <properties>\n' + prop)

# 4) inject parameters{} block into the Pipeline script (right after options{})
m = re.search(r'(<script>)(.*?)(</script>)', s, re.S)
# NOTE: config.xml stores the script with XML entities (&quot; &apos;). Do NOT
# unescape() then escape() — unescape turns &amp;quot; into &quot; and escape
# then re-escapes the & into &amp;quot;, producing double-escaped garbage that
# Groovy sees as literal "&quot;" and fails to compile. Keep raw entities and
# operate on real characters only for the marker check/replace below.
raw_script = m.group(2)
script = raw_script  # keep XML-escaped form; we only need to insert raw-ASCII Groovy text
if 'parameters {' not in script:
    params_block = """
  parameters {
    choice(name: 'PROFILE', choices: ['multi', 'single'], description: '单账号/多账号: single=单账号 / multi=多账号')
    string(name: 'CONNS', defaultValue: '5', description: '压测总数(并发连接数),single 强制为 1')
    string(name: 'THREADS', defaultValue: '1', description: '线程数(不大于压测总数)')
    string(name: 'HOST', defaultValue: '10.0.0.142', description: '目标主机地址')
    string(name: 'PORT', defaultValue: '8005', description: '目标主机端口')
    string(name: 'CHEAT_HOST', defaultValue: '10.0.0.142:9005', description: 'GM Web(cheat)服务器 host:port')
    string(name: 'ACCOUNT_FILE', defaultValue: 'robot/ycf_b.txt', description: '账号文件(相对 wrk_tcp 目录)')
    string(name: 'TEMPLATE', defaultValue: 'game_bw/protocol/protocol_model-lhs.xlsx', description: '协议用例模板 xlsx(相对 wrk_tcp 目录)')
    booleanParam(name: 'RUN_PRECHECK', defaultValue: true, description: '离线回归预检')
    string(name: 'SOCK_ERR_THRESHOLD', defaultValue: '-1', description: 'Socket errors 阈值,-1=仅警告')
    string(name: 'NOTIFY_WEBHOOK', defaultValue: '', description: '企业微信/钉钉机器人 URL,留空则不通知')
  }
"""
    # params_block is pure ASCII, safe to insert directly into the XML-escaped script text
    marker = "    timestamps()\n  }\n"
    assert marker in script, 'options marker not found'
    script = script.replace(marker, "    timestamps()\n  }\n" + params_block, 1)
s = s[:m.start(2)] + script + s[m.end(2):]

open(cfg, 'w', encoding='utf-8', newline='\n').write(s)
print('repaired:', cfg)
print('bytes:', os.path.getsize(cfg))
print('has ParametersDefinitionProperty:', 'ParametersDefinitionProperty' in s)
print('has parameters{} block in script:', 'parameters {' in script)
