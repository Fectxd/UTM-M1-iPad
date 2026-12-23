@echo off
sc stop UTMPen >nul 2>&1
sc delete UTMPen >nul 2>&1
schtasks /end /tn "UTM Pen Bridge" >nul 2>&1
schtasks /delete /tn "UTM Pen Bridge" /f >nul 2>&1
taskkill /im utmpen.exe /f >nul 2>&1
if exist "%~dp0devcon.exe" "%~dp0devcon.exe" remove "{6B34C467-CE1F-4c0d-A3E4-F98A5718A9D6}\SimBatt" >nul 2>&1
timeout /t 1 >nul
rmdir /s /q "%ProgramFiles%\UTMPen" 2>nul
echo UTM Pen + Battery removed.
