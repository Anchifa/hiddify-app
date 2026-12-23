# Extract the original DLLs and launchers without running Setup.
$ErrorActionPreference = 'Stop'
$target = New-Item -ItemType Directory -Force -Path 'hiddify-core/bin'
$dir = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'trail-core-601')
Push-Location $dir.FullName
try {
    Invoke-WebRequest 'https://github.com/jrathlev/InnoUnpacker-Windows-GUI/releases/download/ui_2_2_14/innounp-2.zip' -OutFile tool.zip
    if ((Get-FileHash tool.zip).Hash -ne '078ddb005aa17e669f0b5545980bff92200f7401418174172dca0d75f9e5d8f0') { throw 'Unexpected extractor digest' }
    Expand-Archive tool.zip -DestinationPath tool
    Invoke-WebRequest 'https://github.com/Anchifa/hiddify-app/releases/download/v6.0.1/Hiddify-Windows-Setup-x64.exe' -OutFile trail.exe
    if ((Get-FileHash trail.exe).Hash -ne '3d14a85abfe84544ca5b737d64bc9539656da0733d1f6a876d9f00147b4efa0b') { throw 'Unexpected installer digest' }
    & .\tool\innounp.exe -x -y trail.exe
    if ($LASTEXITCODE) { throw 'Cannot unpack Trail 6.0.1' }
    foreach ($file in 'hiddify-core.dll','HiddifyCore.exe','HiddifyAdmin.exe','HiddifyCoreEngine.exe','libcronet.dll') {
        $matchesFound = @(Get-ChildItem -Recurse -File -Filter $file)
        if ($matchesFound.Count -ne 1) { throw "Expected one copy of $file" }
        Copy-Item -LiteralPath $matchesFound[0].FullName -Destination $target.FullName
    }
} finally {
    Pop-Location
}
