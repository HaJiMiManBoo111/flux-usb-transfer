@echo off
REM 安装刚构建的 HAP 到真机
setlocal
set "HDC=C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
for %%i in ("%~dp0..\..\harmony\entry\build\default\outputs\default\entry-default-signed.hap") do set "HAP=%%~fi"

echo === hdc version ===
"%HDC%" version
echo === targets ===
"%HDC%" list targets
echo === install ===
"%HDC%" install -r "%HAP%"
echo INSTALL_RC=%ERRORLEVEL%
