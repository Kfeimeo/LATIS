param(
  [string]$Out='results/stage_e51/e51-20261030-final2',
  [string]$Compiler='E:/ghcup/ghc/9.10.3/bin/ghc.exe',
  [int]$Workers=4,
  [switch]$Resume,
  [switch]$NoFullPrior
)
# Formal pipeline: tests -> Quick40 -> regression26 -> mandatory paired Full400.
$ErrorActionPreference='Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
$env:TEMP=Join-Path $PWD 'build/e51-tmp'; $env:TMP=$env:TEMP
$env:LATIS_E51_OUT=$Out
New-Item -ItemType Directory -Force $env:TEMP,'build/e51-app',"$Out/validation" | Out-Null
function Run([string]$Exe,[string[]]$Arguments,[string]$Log) {
  & $Exe @Arguments *> $Log
  if ($LASTEXITCODE -ne 0) { throw "Exit $LASTEXITCODE; see $Log" }
  Get-Content $Log -Tail 4
}
$flags=@('-O2','-XGHC2021','-rtsopts','-eventlog','-fno-omit-yields','-isrc','-tmpdir','build/e51-tmp','-outputdir','build/e51-app')
if (-not $Resume) {
  foreach ($suite in @('Binding','Output','Region','E51')) {
    Run $Compiler ($flags+@("test/${suite}Main.hs",'-o',"build/e51-$suite-tests.exe")) "$Out/validation/$suite-build.log"
    Run "./build/e51-$suite-tests.exe" @('+RTS','-M3g','-RTS') "$Out/validation/$suite-tests.log"
  }
  Run $Compiler ($flags+@('app/Main.hs','-o','build/latis-stage-e51.exe')) "$Out/validation/app-build.log"
}
if (-not (Test-Path "$Out/code_version.json")) {
  Run 'python' @('-I','scripts/run_stage_e51.py','prepare','--out',$Out,'--binary','build/latis-stage-e51.exe','--workers',"$Workers") "$Out/validation/prepare.log"
}
Run 'python' @('-I','scripts/run_stage_e51.py','run','--out',$Out,'--mode','quick40','--timeout-ms','60000','--workers',"$Workers") "$Out/validation/quick40.log"
Run 'python' @('-I','scripts/run_stage_e51.py','run','--out',$Out,'--mode','regression26','--timeout-ms','300000','--workers',"$Workers") "$Out/validation/regression26.log"
$configs=if ($NoFullPrior) {'E51_FrozenE5,E51_Full'} else {'E51_FrozenE5,E51_Full,E51_NoStructuralPrior'}
Run 'python' @('-I','scripts/run_stage_e51.py','run','--out',$Out,'--mode','full400','--full400','--configs',$configs,'--timeout-ms','60000','--workers',"$Workers") "$Out/validation/full400.log"
Run 'python' @('-I','scripts/verify_stage_e51.py','--out',$Out) "$Out/validation/verify.log"
Run 'python' @('-I','scripts/report_stage_e51.py','--out',$Out) "$Out/validation/report.log"
Write-Output "Completed $Out"
