@echo off
setlocal
cd /d "%~dp0"
set "PORT=51181"
set "CLOUD_POS_DATA_DIR=%~dp0cloud_platform\store-data"
python -m cloud_platform serve
pause
