@echo off
rem Builds SceneTool.exe (the calibration tool with a window) and SceneHarness.exe (the console harness for sweep.py and compare.py).
rem Usage: build.bat RESHADE_SOURCE [OUTPUT_DIR]   (from a Visual Studio Developer Command Prompt, x64; the source needs its deps\imgui and
rem deps\utfcpp submodules). OUTPUT_DIR is 'compiled' beside this file unless given.
setlocal
set S=%~1\source
set I=%~1\deps\imgui
set O=%~2
if "%O%"=="" set O=%~dp0compiled
set T=%TEMP%\crcgi_scene_obj
if not exist "%O%" mkdir "%O%"
for %%d in (fx imgui tool) do if not exist "%T%\%%d" mkdir "%T%\%%d"
set F=/nologo /c /EHsc /O2 /MT /utf-8 /MP /bigobj /DNDEBUG /DNOMINMAX /DWIN32_LEAN_AND_MEAN /DUNICODE /D_UNICODE /I "%S%" /I "%~1\deps\utfcpp\source" /I "%I%"
rem ReShade builds its FX compiler as C++17 (u8 paths are std::string there)
cl /std:c++17 /w %F% /Fo"%T%\fx\\" "%S%\effect_codegen_dxbc.cpp" "%S%\effect_expression.cpp" "%S%\effect_lexer.cpp" ^
  "%S%\effect_parser_exp.cpp" "%S%\effect_parser_stmt.cpp" "%S%\effect_preprocessor.cpp" "%S%\effect_symbol_table.cpp" || exit /b 1
cl /std:c++17 /w %F% /Fo"%T%\imgui\\" "%I%\imgui.cpp" "%I%\imgui_draw.cpp" "%I%\imgui_tables.cpp" "%I%\imgui_widgets.cpp" ^
  "%I%\backends\imgui_impl_dx11.cpp" "%I%\backends\imgui_impl_win32.cpp" || exit /b 1
cl /std:c++20 /w %F% /Fo"%T%\tool\\" "%~dp0SceneTool.cpp" "%~dp0SceneHarness.cpp" "%~dp0..\..\addon\Manifest\ManifestLoader.cpp" "%~dp0..\..\addon\Core\ExprEval.cpp" || exit /b 1
set L=d3d11.lib d3dcompiler.lib dxgi.lib dxguid.lib ole32.lib user32.lib gdi32.lib shell32.lib imm32.lib dwmapi.lib windowscodecs.lib advapi32.lib
set C="%T%\fx\*.obj" "%T%\tool\ManifestLoader.obj" "%T%\tool\ExprEval.obj" %L%
link /nologo /SUBSYSTEM:WINDOWS /OUT:"%O%\SceneTool.exe" "%T%\tool\SceneTool.obj" "%T%\imgui\*.obj" %C% || exit /b 1
link /nologo /SUBSYSTEM:CONSOLE /OUT:"%O%\SceneHarness.exe" "%T%\tool\SceneHarness.obj" %C%
