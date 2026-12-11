# -*- coding: utf-8 -*-
"""Generate Jenkins job '多账号预处理' config.xml with inline declarative Pipeline."""
import os
from xml.sax.saxutils import escape

JENKINS_HOME = r'C:\Users\onemt\jenkins-local\jenkins-home'
JOB_NAME = '多账号预处理'
job_dir = os.path.join(JENKINS_HOME, 'jobs', JOB_NAME)
os.makedirs(job_dir, exist_ok=True)

# ---------- inline Pipeline script ----------
script = r"""// 多账号预处理 Pipeline
// 参数:单账号/多账号、压测总数、线程数、主机、端口、GM、账号文件、xlsx 模板、预检、阈值
// 真机阶段调用 wrk_tcp/run_jenkins_preprocess.bat(xlsx 主路径),post 统一归档/通知。

def notifyBuild(String status, String webhook) {
  withEnv(["WRK_WEBHOOK=${webhook}"]) {
    bat 'C:\\Python311\\python.exe "E:\\LuaYaCe\\jenkins\\notify.py" ' + status
  }
}

pipeline {
  agent any

  options {
    disableConcurrentBuilds()
    timeout(time: 45, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
    timestamps()
  }

  stages {
    stage('离线预检') {
      when { expression { params.RUN_PRECHECK } }
      steps {
        bat '''
@echo off
set "LUA_PATH=E:\\LuaYaCe\\luarocks\\share\\lua\\5.3\\?.lua;E:\\LuaYaCe\\luarocks\\share\\lua\\5.3\\?\\init.lua;;"
set "LUA_CPATH=E:\\LuaYaCe\\luarocks\\lib\\lua\\5.3\\?.dll;;"
cd /d E:\\LuaYaCe\\wrk_tcp
"E:\\LuaYaCe\\luarocks\\bin\\lua.exe" game_bw\\test\\test_find_attack_monster_offline.lua || exit /b 1
"E:\\LuaYaCe\\luarocks\\bin\\lua.exe" game_bw\\test\\test_multi_account_offline.lua || exit /b 1
        '''
      }
    }

    stage('真机执行与日志门禁') {
      steps {
        withEnv([
          "PROFILE=${params.PROFILE}",
          "CONNS=${params.CONNS}",
          "THREADS=${params.THREADS}",
          "HOST=${params.HOST}",
          "PORT=${params.PORT}",
          "CHEAT_HOST=${params.CHEAT_HOST}",
          "ACCOUNT_FILE=${params.ACCOUNT_FILE}",
          "TEMPLATE=${params.TEMPLATE}",
          "SOCK_ERR_THRESHOLD=${params.SOCK_ERR_THRESHOLD}",
          "RUN_PRECHECK=0"
        ]) {
          timeout(time: 35, unit: 'MINUTES') {
            bat 'call "E:\\LuaYaCe\\wrk_tcp\\run_jenkins_preprocess.bat"'
          }
        }
      }
    }
  }

  post {
    always {
      bat 'C:\\Python311\\python.exe "E:\\LuaYaCe\\jenkins\\collect_artifacts.py" wrk-artifacts'
      archiveArtifacts artifacts: 'wrk-artifacts/**', allowEmptyArchive: true
      junit allowEmptyResults: true, testResults: 'wrk-artifacts/junit.xml'
    }
    success {
      notifyBuild('SUCCESS', params.NOTIFY_WEBHOOK)
    }
    failure {
      notifyBuild('FAILURE', params.NOTIFY_WEBHOOK)
    }
    unstable {
      notifyBuild('UNSTABLE', params.NOTIFY_WEBHOOK)
    }
    aborted {
      notifyBuild('ABORTED', params.NOTIFY_WEBHOOK)
    }
  }
}
"""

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

xml = '''<?xml version='1.1' encoding='UTF-8'?>
<flow-definition plugin="workflow-job@1624.ve973eb_34e031">
  <actions>
    <org.jenkinsci.plugins.pipeline.modeldefinition.actions.DeclarativeJobAction plugin="pipeline-model-definition@2.2293.v6e7193cec599"/>
    <org.jenkinsci.plugins.pipeline.modeldefinition.actions.DeclarativeJobPropertyTrackerAction plugin="pipeline-model-definition@2.2293.v6e7193cec599">
      <jobProperties>
        <string>org.jenkinsci.plugins.workflow.job.properties.DisableConcurrentBuildsJobProperty</string>
        <string>jenkins.model.BuildDiscarderProperty</string>
      </jobProperties>
      <triggers/>
      <parameters>
%s
      </parameters>
      <options/>
    </org.jenkinsci.plugins.pipeline.modeldefinition.actions.DeclarativeJobPropertyTrackerAction>
  </actions>
  <description>多账号预处理:单/多账号-连接数-线程-主机-端口-GM-账号文件-xlsx 模板 全参数落地到 xlsx 主路径压测;post 统一归档/通知</description>
  <keepDependencies>false</keepDependencies>
  <properties>
    <hudson.model.ParametersDefinitionProperty>
      <parameterDefinitions>
%s
      </parameterDefinitions>
    </hudson.model.ParametersDefinitionProperty>
    <jenkins.model.BuildDiscarderProperty>
      <strategy class="hudson.tasks.LogRotator">
        <daysToKeep>-1</daysToKeep>
        <numToKeep>20</numToKeep>
        <artifactDaysToKeep>-1</artifactDaysToKeep>
        <artifactNumToKeep>-1</artifactNumToKeep>
        <removeLastBuild>false</removeLastBuild>
      </strategy>
    </jenkins.model.BuildDiscarderProperty>
    <org.jenkinsci.plugins.workflow.job.properties.DisableConcurrentBuildsJobProperty>
      <abortPrevious>false</abortPrevious>
    </org.jenkinsci.plugins.workflow.job.properties.DisableConcurrentBuildsJobProperty>
  </properties>
  <definition class="org.jenkinsci.plugins.workflow.cps.CpsFlowDefinition" plugin="workflow-cps@4403.4405.va_b_cdb_b_d0b_89f">
    <script>%s</script>
    <sandbox>true</sandbox>
  </definition>
  <triggers/>
  <disabled>false</disabled>
</flow-definition>
''' % (param_names_xml, params_xml, escape(script))

config_path = os.path.join(job_dir, 'config.xml')
with open(config_path, 'w', encoding='utf-8', newline='\n') as f:
    f.write(xml)
print('written:', config_path)
print('bytes:', os.path.getsize(config_path))
