@echo off
schtasks /end /tn "UTM Pen Bridge" >nul 2>&1
schtasks /delete /tn "UTM Pen Bridge" /f >nul 2>&1
taskkill /im utmpen.exe /f >nul 2>&1
rmdir /s /q "%ProgramFiles%\UTMPen" 2>nul
echo UTM Pen removed.
