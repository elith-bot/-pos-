@echo off
setlocal
pushd "%~dp0.."
python admin_console\flutter_bridge.py --web --host 0.0.0.0 %*
set "pos_admin_exit=%errorlevel%"
popd
if not "%pos_admin_exit%"=="0" pause
exit /b %pos_admin_exit%
