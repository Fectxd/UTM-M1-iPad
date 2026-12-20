@echo off
rem UTM Pen bridge: install for the current user, start at every logon.
rem Run as Administrator (the virtio serial port needs it).
set DEST=%ProgramFiles%\UTMPen
mkdir "%DEST%" 2>nul
copy /y "%~dp0utmpen.exe" "%DEST%\utmpen.exe" >nul || (echo copy failed & exit /b 1)
schtasks /create /tn "UTM Pen Bridge" /tr "\"%DEST%\utmpen.exe\"" /sc onlogon /rl highest /f >nul || (echo schtasks failed & exit /b 1)
schtasks /run /tn "UTM Pen Bridge" >nul
echo UTM Pen installed. Log: %%TEMP%%\utmpen.log
