@echo off
rem 使い方: tests\run_tests.cmd "(localdb)\MSSQLLocalDB" 2016localdb
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_tests.ps1" -Server "%~1" -Label "%~2"
exit /b %ERRORLEVEL%
