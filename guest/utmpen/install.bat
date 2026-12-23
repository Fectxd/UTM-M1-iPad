@echo off
rem UTM Pen + Battery: Windows service (Apple Pencil -> Windows Ink, iPad battery
rem -> Windows battery).  Run as Administrator; test signing must be on.
set DEST=%ProgramFiles%\UTMPen
schtasks /end /tn "UTM Pen Bridge" >nul 2>&1
schtasks /delete /tn "UTM Pen Bridge" /f >nul 2>&1
sc stop UTMPen >nul 2>&1
taskkill /im utmpen.exe /f >nul 2>&1
timeout /t 1 >nul
mkdir "%DEST%" 2>nul
copy /y "%~dp0utmpen.exe" "%DEST%\utmpen.exe" >nul || (echo copy failed & exit /b 1)
rem simulated battery driver (Microsoft simbatt sample, test-signed)
if exist "%~dp0simbatt\simbatt.inf" (
  certutil -f -addstore Root "%~dp0simbatt\utm-simbatt-test.cer" >nul
  certutil -f -addstore TrustedPublisher "%~dp0simbatt\utm-simbatt-test.cer" >nul
  "%~dp0devcon.exe" find "{6B34C467-CE1F-4c0d-A3E4-F98A5718A9D6}\SimBatt" | find /i "SimBatt" >nul
  if errorlevel 1 (
    "%~dp0devcon.exe" install "%~dp0simbatt\simbatt.inf" "{6B34C467-CE1F-4c0d-A3E4-F98A5718A9D6}\SimBatt" || echo battery driver install failed
  ) else (
    "%~dp0devcon.exe" update "%~dp0simbatt\simbatt.inf" "{6B34C467-CE1F-4c0d-A3E4-F98A5718A9D6}\SimBatt" >nul
  )
)
sc delete UTMPen >nul 2>&1
sc create UTMPen binPath= "\"%DEST%\utmpen.exe\" --service" start= auto obj= LocalSystem DisplayName= "UTM Pen Bridge" >nul || (echo sc create failed & exit /b 1)
sc description UTMPen "Apple Pencil and iPad battery bridge for UTM (virtio-serial)" >nul
sc failure UTMPen reset= 60 actions= restart/2000/restart/2000/restart/5000 >nul
sc start UTMPen >nul || (echo sc start failed & exit /b 1)
echo UTM Pen + Battery installed. Log: %ProgramData%\UTMPen\utmpen.log
