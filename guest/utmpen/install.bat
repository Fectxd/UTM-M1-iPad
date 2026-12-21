@echo off
rem UTM Pen bridge: install as a Windows service (starts with Windows, works on
rem the lock screen and UAC prompts).  Run as Administrator.
set DEST=%ProgramFiles%\UTMPen
rem remove the old logon task of the first version
schtasks /end /tn "UTM Pen Bridge" >nul 2>&1
schtasks /delete /tn "UTM Pen Bridge" /f >nul 2>&1
sc stop UTMPen >nul 2>&1
taskkill /im utmpen.exe /f >nul 2>&1
timeout /t 1 >nul
mkdir "%DEST%" 2>nul
copy /y "%~dp0utmpen.exe" "%DEST%\utmpen.exe" >nul || (echo copy failed & exit /b 1)
sc delete UTMPen >nul 2>&1
sc create UTMPen binPath= "\"%DEST%\utmpen.exe\" --service" start= auto obj= LocalSystem DisplayName= "UTM Pen Bridge" >nul || (echo sc create failed & exit /b 1)
sc description UTMPen "Apple Pencil to Windows Ink bridge for UTM (virtio-serial com.utm.pen.0)" >nul
sc failure UTMPen reset= 60 actions= restart/2000/restart/2000/restart/5000 >nul
sc start UTMPen >nul || (echo sc start failed & exit /b 1)
echo UTM Pen service installed and started. Log: %ProgramData%\UTMPen\utmpen.log
