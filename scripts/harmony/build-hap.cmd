@echo off
REM 构建鸿蒙端 Flux 客户端 HAP（release）
REM 用法：build-hap.cmd
REM 产出：%PROJ%\entry\build\default\outputs\default\entry-default-signed.hap
setlocal enabledelayedexpansion

if "%DEVECO%"=="" set "DEVECO=C:\Program Files\Huawei\DevEco Studio"
for %%i in ("%~dp0..\..\harmony") do set "PROJ=%%~fi"

set "DEVECO_SDK_HOME=%DEVECO%\sdk"
set "NODE_HOME=%DEVECO%\tools\node"
set "JAVA_HOME=%DEVECO%\jbr"
set "PATH=%DEVECO%\tools\node;%DEVECO%\tools\ohpm\bin;%DEVECO%\sdk\default\openharmony\toolchains;%DEVECO%\sdk\default\hms\toolchains;%DEVECO%\jbr\bin;%PATH%"

cd /d "%PROJ%" || exit /b 1
"%DEVECO%\tools\node\node.exe" "%DEVECO%\tools\hvigor\bin\hvigorw.js" --mode module -p product=default -p buildMode=release --no-daemon
echo HVIGOR_RC=%ERRORLEVEL%
