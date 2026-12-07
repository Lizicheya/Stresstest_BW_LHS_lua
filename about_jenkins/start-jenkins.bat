@echo off
setlocal
set "BASE=C:\Users\onemt\jenkins-local"
set "JENKINS_HOME=%BASE%\jenkins-home"
set "JAVA=%BASE%\jre21\jdk-21.0.13.1+2-jre\bin\java.exe"
if not exist "%JENKINS_HOME%" mkdir "%JENKINS_HOME%"
"%JAVA%" -Xmx1g -DJENKINS_HOME="%JENKINS_HOME%" -jar "%BASE%\jenkins.war" --httpPort=8080 --httpListenAddress=127.0.0.1
endlocal