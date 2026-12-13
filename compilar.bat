@echo off
rem Compila o Limpa HD usando o compilador C# que ja vem no Windows (.NET Framework 4)
cd /d "%~dp0"
"%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 ^
  /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:Microsoft.VisualBasic.dll /r:System.Core.dll ^
  /out:LimpaHD.exe src\LimpaHD.cs
if errorlevel 1 (echo. & echo ERRO na compilacao. & pause & exit /b 1)
echo Pronto: LimpaHD.exe
