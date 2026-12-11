@echo off
setlocal
cd /d "%~dp0"
if exist "%~dp0.venv\Scripts\pythonw.exe" (
    start "" "%~dp0.venv\Scripts\pythonw.exe" "%~dp0desktop_console.py" %*
    exit /b 0
)
if exist "D:\Personal\agent_remote\.venv\Scripts\pythonw.exe" (
    start "" "D:\Personal\agent_remote\.venv\Scripts\pythonw.exe" "%~dp0desktop_console.py" %*
    exit /b 0
)
python "%~dp0desktop_console.py" %*
