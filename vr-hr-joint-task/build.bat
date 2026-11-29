@echo off
:: Builds dynamic-neural-field-composer into deps\dnfc-install, then this project into
:: build\x64-release (Release).
::
:: Wrapped as a subroutine so every exit /b returns here: the script's exit code is then
:: always the build's, and a double-clicked window pauses before closing so an error stays
:: readable. The pause is skipped when CI is set.
call :main %*
set "EXITCODE=%ERRORLEVEL%"
if not defined CI (
    echo.
    pause
)
exit /b %EXITCODE%

:main
setlocal EnableDelayedExpansion

:: Paths come from the script's own location, so it works from any directory.
set "PROJECT_ROOT=%~dp0"
set "PROJECT_ROOT=%PROJECT_ROOT:~0,-1%"
set "DEPS_DIR=%PROJECT_ROOT%\deps"

:: Check if the environment variable is set
IF NOT DEFINED VCPKG_ROOT (
    echo ERROR: The environment variable VCPKG_ROOT is not set.
    echo Download and install VCPKG from https://github.com/microsoft/vcpkg#quick-start-windows.
    echo Create an environment variable VCPKG_ROOT that points to the installation directory.
    exit /b 1
)

:: Every vcpkg dependency, imgui-platform-kit included, is declared in vcpkg.json and
:: installed by CMake on the first configure, at the versions of the vcpkg commit pinned
:: there as builtin-baseline. vcpkg reads those versions from the files it has checked
:: out, so VCPKG_ROOT has to be a full clone at that commit or a newer one.
set "BASELINE="
for /f "tokens=2 delims=:, " %%B in ('findstr /c:"builtin-baseline" "%PROJECT_ROOT%\vcpkg.json"') do set "BASELINE=%%~B"
if not defined BASELINE ( echo ERROR: no builtin-baseline found in vcpkg.json. & exit /b 1 )

set "SHALLOW="
for /f %%S in ('git -C "%VCPKG_ROOT%" rev-parse --is-shallow-repository 2^>nul') do set "SHALLOW=%%S"
if "%SHALLOW%"=="true" (
    echo vcpkg at "%VCPKG_ROOT%" is a shallow clone, fetching its full history...
    git -C "%VCPKG_ROOT%" fetch --unshallow origin
    if errorlevel 1 (
        echo ERROR: could not fetch the history of "%VCPKG_ROOT%". VCPKG_ROOT must be a clone you can write to.
        exit /b 1
    )
)
git -C "%VCPKG_ROOT%" merge-base --is-ancestor %BASELINE% HEAD 2>nul
if errorlevel 1 (
    echo ERROR: vcpkg at "%VCPKG_ROOT%" is older than the pinned baseline %BASELINE%, or is not a git clone.
    echo VCPKG_ROOT must be a git clone of https://github.com/microsoft/vcpkg at that commit or newer.
    echo To move it to the pinned baseline:
    echo   git -C "%VCPKG_ROOT%" fetch origin ^&^& git -C "%VCPKG_ROOT%" checkout %BASELINE% ^&^& "%VCPKG_ROOT%\bootstrap-vcpkg.bat" -disableMetrics
    exit /b 1
)

set "TREE=%PROJECT_ROOT%\build\x64-release"

:: Pick the Visual Studio, load its x64 tools and point vcpkg at the same install, so this
:: project, dynamic-neural-field-composer and their vcpkg ports are all compiled by one
:: toolset. See vs-env.bat for how it is chosen: VS_INSTALL_PATH, VS_VERSION, a developer
:: prompt, the existing tree, or the newest install. It runs before the generator reset
:: below, which deletes the cache it reads the tree's install from.
call "%PROJECT_ROOT%\vs-env.bat" "%TREE%"
if errorlevel 1 exit /b 1
set "TOOLCHAIN=!VCToolsInstallDir!"

:: A tree configured by the earlier Visual Studio generator is reconfigured for Ninja.
:: Only CMake's own files go; vcpkg_installed stays, so the dependencies are not rebuilt
:: unless the compiler changed.
call :reset_if_other_generator "%TREE%"

:: dynamic-neural-field-composer is built from source at the commit in dnfc-ref.txt and
:: against this project's vcpkg.json (VCPKG_MANIFEST_DIR), so it links the same
:: dependency versions. CMakeLists.txt finds it in deps\dnfc-install. The install is
:: stamped with the ref and a hash of the manifest, and records the toolset that built it
:: in .toolchain, so changing any of them rebuilds it. TOOLCHAIN is only read through
:: !TOOLCHAIN!: it is usually under "Program Files (x86)", whose ")" would end a block.
set DNFC_SRC=%DEPS_DIR%\dynamic-neural-field-composer
set DNFC_INSTALL=%DEPS_DIR%\dnfc-install
set "DNFC_REF="
for /f "usebackq delims=" %%R in ("%PROJECT_ROOT%\dnfc-ref.txt") do set "DNFC_REF=%%R"
set "MANIFEST_HASH="
for /f %%H in ('type "%PROJECT_ROOT%\vcpkg.json" "%PROJECT_ROOT%\vcpkg-configuration.json" "%PROJECT_ROOT%\ports\imgui-platform-kit\*" 2^>nul ^| git hash-object --stdin') do set "MANIFEST_HASH=%%H"
set "DNFC_STAMP=%DNFC_REF% %MANIFEST_HASH%"

if exist "%DNFC_INSTALL%" (
    set "REVISION="
    set "BUILT_WITH="
    if exist "%DNFC_INSTALL%\.revision" set /p REVISION=<"%DNFC_INSTALL%\.revision"
    if exist "%DNFC_INSTALL%\.toolchain" set /p BUILT_WITH=<"%DNFC_INSTALL%\.toolchain"
    if not "!REVISION!"=="%DNFC_STAMP%" (
        echo dnfc-install was built from a different revision or dependency set, rebuilding.
        rmdir /s /q "%DNFC_INSTALL%"
    ) else if /i not "!BUILT_WITH!"=="!TOOLCHAIN!" (
        echo dnfc-install was built with another Visual Studio toolset, rebuilding.
        rmdir /s /q "%DNFC_INSTALL%"
    )
)

if not exist "%DNFC_INSTALL%" (
    call :build_dnfc
    if errorlevel 1 exit /b 1
)

:: Ninja Multi-Config keeps the Visual Studio generator's layout (build\x64-release\
:: Release\...) and its --config flag.
cmake -G "Ninja Multi-Config" -S "%PROJECT_ROOT%" -B "%TREE%" -DCMAKE_TOOLCHAIN_FILE="%VCPKG_ROOT%/scripts/buildsystems/vcpkg.cmake" -DCMAKE_BUILD_TYPE=Release
if errorlevel 1 ( echo ERROR: CMake configure failed. & exit /b 1 )

cmake --build "%TREE%" --config Release --parallel
if errorlevel 1 ( echo ERROR: Build failed. & exit /b 1 )

echo.
echo Build complete: %TREE%\bin\Release
exit /b 0

:build_dnfc
if not exist "%DNFC_SRC%" (
    git clone https://github.com/Jgocunha/dynamic-neural-field-composer.git "%DNFC_SRC%"
    if errorlevel 1 ( echo ERROR: Failed to clone dynamic-neural-field-composer. & exit /b 1 )
)
git -C "%DNFC_SRC%" cat-file -e %DNFC_REF% 2>nul || git -C "%DNFC_SRC%" fetch origin
git -C "%DNFC_SRC%" checkout %DNFC_REF%
if errorlevel 1 ( echo ERROR: Failed to checkout %DNFC_REF%. & exit /b 1 )

if exist "%DNFC_SRC%\build" rmdir /s /q "%DNFC_SRC%\build"
cmake -G "Ninja Multi-Config" -S "%DNFC_SRC%\dynamic-neural-field-composer" -B "%DNFC_SRC%\build" -DCMAKE_TOOLCHAIN_FILE="%VCPKG_ROOT%/scripts/buildsystems/vcpkg.cmake" -DVCPKG_MANIFEST_DIR="%PROJECT_ROOT%" -DCMAKE_INSTALL_PREFIX="%DNFC_INSTALL%"
if errorlevel 1 ( echo ERROR: dynamic-neural-field-composer configure failed. & exit /b 1 )
cmake --build "%DNFC_SRC%\build" --config Release --parallel
if errorlevel 1 ( echo ERROR: dynamic-neural-field-composer build failed. & exit /b 1 )
cmake --install "%DNFC_SRC%\build" --config Release
if errorlevel 1 ( echo ERROR: dynamic-neural-field-composer install failed. & exit /b 1 )
>"%DNFC_INSTALL%\.revision" echo %DNFC_STAMP%
>"%DNFC_INSTALL%\.toolchain" echo(!TOOLCHAIN!
exit /b 0

:reset_if_other_generator
set "RESET_TREE=%~1"
if not exist "!RESET_TREE!\CMakeCache.txt" goto :eof
set "TREE_GENERATOR="
for /f "usebackq tokens=1,* delims==" %%A in (`findstr /b /c:"CMAKE_GENERATOR:" "!RESET_TREE!\CMakeCache.txt"`) do set "TREE_GENERATOR=%%B"
if "!TREE_GENERATOR!"=="Ninja Multi-Config" goto :eof
echo !RESET_TREE! was configured with the "!TREE_GENERATOR!" generator; reconfiguring it for Ninja Multi-Config.
del /q "!RESET_TREE!\CMakeCache.txt"
if exist "!RESET_TREE!\CMakeFiles" rmdir /s /q "!RESET_TREE!\CMakeFiles"
goto :eof
