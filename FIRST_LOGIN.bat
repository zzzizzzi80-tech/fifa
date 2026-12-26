@echo off
cd /d "%~dp0"
py -3 updater.py --login
if errorlevel 1 (
 echo Authentication was not completed.
 pause
 exit /b 1
)
echo Authentication complete. You can now run start.bat for updates.
pause
