@echo off
setlocal
cd /d "%~dp0mobile"
call flutter pub get
if errorlevel 1 exit /b 1
call flutter build web --no-web-resources-cdn
pause
