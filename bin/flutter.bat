@ECHO off
REM Copyright 2014 The Flutter Authors. All rights reserved.
REM Use of this source code is governed by a BSD-style license that can be
REM found in the LICENSE file.

REM ---------------------------------- NOTE ----------------------------------
REM
REM Please keep the logic in this file consistent with the logic in the
REM `flutter` script in the same directory to ensure that Flutter & Dart
REM continue to work across all platforms!
REM
REM --------------------------------------------------------------------------

SETLOCAL

REM To debug the tool, you can uncomment the following line to enable debug mode:
REM SET FLUTTER_TOOL_ARGS="--enable-asserts %FLUTTER_TOOL_ARGS%"

FOR %%i IN ("%~dp0..") DO SET FLUTTER_ROOT=%%~fi

REM If available, add location of bundled mingit to PATH
SET mingit_path=%FLUTTER_ROOT%\bin\mingit\cmd
IF EXIST "%mingit_path%" SET PATH=%PATH%;%mingit_path%

REM Test if Git is available on the host
WHERE /Q git
IF "%ERRORLEVEL%" NEQ "0" (
  ECHO Error: Unable to find git in your PATH.
  EXIT /B 1
)

REM Detect which PowerShell executable is available on the host
REM PowerShell version <= 5: PowerShell.exe
REM PowerShell version >= 6: pwsh.exe
WHERE /Q pwsh && (
    SET "powershell_executable=call pwsh"
) || WHERE /Q PowerShell.exe && (
    SET powershell_executable=PowerShell.exe
) || (
    ECHO Error: PowerShell executable not found.                        1>&2
    ECHO        Either pwsh.exe or PowerShell.exe must be in your PATH. 1>&2
    EXIT /B 1
)

REM  Test if the flutter directory is a git clone, otherwise git rev-parse HEAD would fail
IF NOT EXIST "%flutter_root%\.git" (
  ECHO Error: The Flutter directory is not a clone of the GitHub project.
  ECHO        The flutter tool requires Git in order to operate properly;
  ECHO        to set up Flutter, run the following command:
  ECHO        git clone -b stable https://github.com/flutter/flutter.git
  EXIT 1
)

REM Detect offline Flutter commands for the tool bootstrap.
SET "FLUTTER_BOOTSTRAP_OFFLINE="
SET "FLUTTER_BOOTSTRAP_COMMAND="
SET "FLUTTER_BOOTSTRAP_SKIP_VALUE="

:scan_flutter_bootstrap_args
SET _arg=%1
SETLOCAL EnableDelayedExpansion

IF NOT DEFINED _arg (
  ENDLOCAL
  GOTO flutter_bootstrap_args_scanned
)

SET "clean_arg=!_arg:"=!"

IF "!clean_arg!"=="--" (
  IF NOT "!FLUTTER_BOOTSTRAP_COMMAND!"=="pub" (
    ENDLOCAL
    GOTO flutter_bootstrap_args_scanned
  )
)

IF DEFINED FLUTTER_BOOTSTRAP_COMMAND (
  IF "!clean_arg!"=="--offline" (
    ENDLOCAL
    SET "FLUTTER_BOOTSTRAP_OFFLINE=true"
    SHIFT
    GOTO scan_flutter_bootstrap_args
  )
  IF "!clean_arg!"=="--no-offline" (
    ENDLOCAL
    SET "FLUTTER_BOOTSTRAP_OFFLINE="
    SHIFT
    GOTO scan_flutter_bootstrap_args
  )
  ENDLOCAL
  SHIFT
  GOTO scan_flutter_bootstrap_args
)

IF DEFINED FLUTTER_BOOTSTRAP_SKIP_VALUE (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE="
  SHIFT
  GOTO scan_flutter_bootstrap_args
)

IF "!clean_arg!"=="-d" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--device-id" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--wrap-column" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--packages" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--debug-logs-dir" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--local-engine-src-path" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--local-engine" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--local-engine-host" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="--local-web-sdk" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_SKIP_VALUE=1"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)

IF "!clean_arg!"=="pub" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_COMMAND=pub"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)
IF "!clean_arg!"=="create" (
  ENDLOCAL
  SET "FLUTTER_BOOTSTRAP_COMMAND=create"
  SHIFT
  GOTO scan_flutter_bootstrap_args
)

IF "!clean_arg:~0,1!"=="-" (
  ENDLOCAL
  SHIFT
  GOTO scan_flutter_bootstrap_args
)

ENDLOCAL
GOTO flutter_bootstrap_args_scanned

:flutter_bootstrap_args_scanned
SET "FLUTTER_BOOTSTRAP_COMMAND="
SET "FLUTTER_BOOTSTRAP_SKIP_VALUE="
SET "_arg="

REM Include shared scripts in shared.bat
SET shared_bin=%FLUTTER_ROOT%\bin\internal\shared.bat
CALL "%shared_bin%"
SET "shared_exit_code=%ERRORLEVEL%"
SET "FLUTTER_BOOTSTRAP_OFFLINE="
IF NOT "%shared_exit_code%"=="0" EXIT /B %shared_exit_code%
SET "shared_exit_code="

SET flutter_tools_dir=%FLUTTER_ROOT%\packages\flutter_tools
SET cache_dir=%FLUTTER_ROOT%\bin\cache
SET snapshot_path=%cache_dir%\flutter_tools.snapshot
SET dart_sdk_path=%cache_dir%\dart-sdk
SET dart=%dart_sdk_path%\bin\dart.exe

SET exit_with_errorlevel=%FLUTTER_ROOT%/bin/internal/exit_with_errorlevel.bat

REM Chaining the call to 'dart' and 'exit' with an ampersand ensures that
REM Windows reads both commands into memory once before executing them. This
REM avoids nasty errors that may otherwise occur when the dart command (e.g. as
REM part of 'flutter upgrade') modifies this batch script while it is executing.
REM
REM Do not use the CALL command in the next line to execute Dart. CALL causes
REM Windows to re-read the line from disk after the CALL command has finished
REM regardless of the ampersand chain.
"%dart%" --packages="%flutter_tools_dir%\.dart_tool\package_config.json" %FLUTTER_TOOL_ARGS% "%snapshot_path%" %* & "%exit_with_errorlevel%"
