@echo off
setlocal
py -3 -c "import sys" >nul 2>&1
if not errorlevel 1 goto use_py
python -c "import sys" >nul 2>&1
if errorlevel 1 goto missing_python
python "%~dp0migrate_legacy_cashier_gui.py"
goto check_result

:use_py
py -3 "%~dp0migrate_legacy_cashier_gui.py"
goto check_result

:missing_python
echo Python 3 was not found. Install Python 3 for Windows.
pause
exit /b 1

:check_result
if not errorlevel 1 exit /b 0
echo The database converter could not be opened.
pause
exit /b 1
