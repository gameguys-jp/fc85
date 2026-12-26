# SPDX-License-Identifier: MIT
# Build fc85pci.sys, fc85pci_test.exe, fc85pci_view.exe, and fc85emu.dll (the FPGA behind the emulator's C interface) with the VS 2022 compiler and the WDK NuGet package. Nothing is signed or installed.
# -dll: only the library, its test and the view program (the driver stays as it was built).
# -wdk: the folder "c" of the unpacked package Microsoft.Windows.WDK.x64 (or the environment variable FC85_WDK).
param([string]$wdk = $env:FC85_WDK, [switch]$dll)
if (-not $wdk -or -not (Test-Path "$wdk\Include")) { 'give -wdk or set FC85_WDK'; exit 1 }
$d = Split-Path -Parent $MyInvocation.MyCommand.Path
$w = $wdk
$sdk = "${env:ProgramFiles(x86)}\Windows Kits\10"
$v = '10.0.26100.0'
$vc = Get-ChildItem "$env:ProgramFiles\Microsoft Visual Studio\2022\*\VC\Tools\MSVC\*" | Sort-Object Name | Select-Object -Last 1 | ForEach-Object FullName
$bin = "$vc\bin\Hostx64\x64"
if (-not (Test-Path "$bin\cl.exe")) { 'Visual Studio 2022 C++ tools not found'; exit 1 }
$o = "$d\build"
New-Item -ItemType Directory -Force $o, "$o\pkg" | Out-Null
Set-Location $d
"compiler $($vc.Split('\')[-1])"
if (-not $dll) {
& "$bin\cl.exe" /nologo /c /W4 /WX /wd4324 /O2 /Zi /GS /guard:cf /kernel /Zp8 /Gz /D_AMD64_ /D_WIN64 /DNTDDI_VERSION=0x0A000006 /D_WIN32_WINNT=0x0A00 /DKMDF_VERSION_MAJOR=1 /DKMDF_VERSION_MINOR=31 /DPOOL_NX_OPTIN=1 `
    "/I$w\Include\$v\km" "/I$w\Include\$v\shared" "/I$sdk\Include\$v\shared" "/I$w\Include\wdf\kmdf\1.31" "/I$w\Include\$v\km\crt" "/I$vc\include" "/Fo$o\fc85pci.obj" "/Fd$o\fc85pci.pdb" fc85pci.c
if ($LASTEXITCODE) { 'driver compile failed'; exit 1 }
& "$bin\link.exe" /nologo /DRIVER /SUBSYSTEM:NATIVE,10.00 /ENTRY:FxDriverEntry /NODEFAULTLIB /DEBUG /OPT:REF /OPT:ICF /RELEASE /MERGE:_TEXT=.text /MERGE:_PAGE=PAGE /guard:cf /NXCOMPAT /DYNAMICBASE `
    "/LIBPATH:$w\Lib\$v\km\x64" "/LIBPATH:$w\Lib\wdf\kmdf\x64\1.31" "/OUT:$o\pkg\fc85pci.sys" "/PDB:$o\fc85pci_link.pdb" "$o\fc85pci.obj" ntoskrnl.lib hal.lib wmilib.lib wdmsec.lib BufferOverflowFastFailK.lib WdfDriverEntry.lib WdfLdr.lib
if ($LASTEXITCODE) { 'driver link failed'; exit 1 }
& "$bin\cl.exe" /nologo /W4 /WX /O2 /MT /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\test.obj" "/Fe$o\pkg\fc85pci_test.exe" fc85pci_test.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib
if ($LASTEXITCODE) { 'test program failed'; exit 1 }
}
& "$bin\cl.exe" /nologo /W4 /WX /O2 /MT /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\pkg\fc85pci_view.exe" fc85pci_view.c fc85pci_unit.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib user32.lib gdi32.lib winmm.lib
if ($LASTEXITCODE) { 'view program failed'; exit 1 }
# The bend points (emulator/crates/panel) as a static library, with the same C runtime as the rest (/MT)
$emu = Resolve-Path "$d\..\..\..\emulator"
$flags = $env:RUSTFLAGS
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --release --manifest-path "$emu\Cargo.toml" -p fc85-panel --target-dir "$o\panel"
$rc = $LASTEXITCODE
$env:RUSTFLAGS = $flags
if ($rc) { 'the bend points (cargo) failed'; exit 1 }
$panel = @("$o\panel\release\fc85panel.lib", 'kernel32.lib', 'ntdll.lib', 'userenv.lib', 'ws2_32.lib', 'dbghelp.lib', 'advapi32.lib')
$capi = Resolve-Path "$d\..\..\..\emulator\crates\capi\include"
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /LD /DUNICODE "/I$capi" "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\pkg\fc85emu.dll" fc85hw.c fc85pci_unit.c /link /DEF:fc85hw.def "/IMPLIB:$o\fc85emu.lib" "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib $panel
if ($LASTEXITCODE) { 'the library failed'; exit 1 }
# The same under a second name, for a host that loads the emulator beside it
Copy-Item "$o\pkg\fc85emu.dll" "$o\pkg\fc85hw.dll" -Force
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /DUNICODE "/I$capi" "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\fc85hw_test.exe" fc85hw.c fc85hw_test.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" winmm.lib $panel
if ($LASTEXITCODE) { 'the test of the library failed'; exit 1 }
# The picture of a host as an NTSC signal (fc85ntsc.c), and its test
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /LD /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\pkg\fc85ntsc.dll" fc85ntsc.c /link /DEF:fc85ntsc.def "/IMPLIB:$o\fc85ntsc.lib" "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib ws2_32.lib
if ($LASTEXITCODE) { 'the NTSC library failed'; exit 1 }
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\fc85ntsc_test.exe" fc85ntsc.c fc85ntsc_test.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib ws2_32.lib
if ($LASTEXITCODE) { 'the test of the NTSC library failed'; exit 1 }
if ($dll) { exit 0 }
Copy-Item fc85pci.inf "$o\pkg\" -Force
"--- infverif"
$iv = Get-ChildItem "$w\tools" -Recurse -Filter infverif.exe | Where-Object { $_.FullName -match 'x64' } | Select-Object -First 1
& $iv.FullName /v /w "$o\pkg\fc85pci.inf"
"infverif $LASTEXITCODE"
Get-ChildItem "$o\pkg" | ForEach-Object { "$($_.Name) $($_.Length)" }
