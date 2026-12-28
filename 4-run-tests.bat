@echo off
setlocal
cd /d "%~dp0"
docker compose up -d
if errorlevel 1 (
  echo Docker could not start. Check Docker Desktop and try again.
  exit /b 1
)
cd backend
call npm install
if errorlevel 1 exit /b 1
call npm test
if errorlevel 1 exit /b 1
cd ..\mobile
call flutter pub get
if errorlevel 1 (
  echo Flutter dependency installation failed.
  exit /b 1
)
call flutter test
set TEST_EXIT=%ERRORLEVEL%
cd ..
pause
exit /b %TEST_EXIT%
