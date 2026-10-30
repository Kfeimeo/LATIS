param(
  [string]$Out='results/stage_f0/f0-20261030-final',
  [string]$Compiler='E:/ghcup/ghc/9.10.3/bin/ghc.exe',
  [int]$Workers=4,
  [switch]$Resume,
  [string]$Full400Configs='F0_FrozenE51,F0_Integrated,F0_ConstructOnly,F0_NoGroupPriority'
)
# Formal pipeline: unit tests -> mechanism matrix (dev seeds 1-3 and evaluation seeds 4-6) -> Quick40 -> regression26 -> mandatory paired Full400 -> verify -> report.
$ErrorActionPreference='Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
$env:TEMP=Join-Path $PWD 'build/f0-tmp'; $env:TMP=$env:TEMP
New-Item -ItemType Directory -Force $env:TEMP,'build/f0-app',"$Out/validation" | Out-Null
function Run([string]$Exe,[string[]]$Arguments,[string]$Log) {
  $p=Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -Wait -PassThru -RedirectStandardOutput $Log -RedirectStandardError "$Log.err"
  if ($p.ExitCode -ne 0) { throw "Exit $($p.ExitCode); see $Log" }
  Get-Content $Log -Tail 4
}
$flags=@('-O2','-XGHC2021','-rtsopts','-eventlog','-fno-omit-yields','-isrc','-tmpdir','build/f0-tmp','-outputdir','build/f0-app')
if (-not $Resume) {
  Run $Compiler (@('-O1','-XGHC2021','-rtsopts','-isrc','-tmpdir','build/f0-tmp','-outputdir','build/f0-tests','test/ConstructMain.hs','-o','build/f0-Construct-tests.exe')) "$Out/validation/Construct-build.log"
  Run './build/f0-Construct-tests.exe' @('+RTS','-M3g','-RTS') "$Out/validation/Construct-tests.log"
  Run $Compiler ($flags+@('app/Main.hs','-o','build/latis-stage-f0.exe')) "$Out/validation/app-build.log"
}
if (-not (Test-Path "$Out/code_version.json")) {
  Run 'python' @('-I','scripts/run_stage_f0.py','prepare','--out',$Out,'--binary','build/latis-stage-f0.exe','--workers',"$Workers") "$Out/validation/prepare.log"
}
Run "$Out/solver.exe" @('construct-mechanism','--out',"$Out/mechanism_dev",'--seeds','1,2,3') "$Out/validation/mechanism_dev.log"
Run "$Out/solver.exe" @('construct-mechanism','--out',"$Out/mechanism_eval",'--seeds','4,5,6') "$Out/validation/mechanism_eval.log"
Run 'python' @('-I','scripts/run_stage_f0.py','run','--out',$Out,'--mode','quick40','--timeout-ms','60000','--workers',"$Workers",'--configs','F0_FrozenE51,F0_ConstructOnly,F0_Integrated,F0_NoGroupPriority,F0_IndividualFirst,F0_NoRelationAxis,F0_NoSetObservation,F0_NoSemanticDAG') "$Out/validation/quick40.log"
Run 'python' @('-I','scripts/run_stage_f0.py','run','--out',$Out,'--mode','regression26','--timeout-ms','300000','--workers',"$Workers") "$Out/validation/regression26.log"
Run 'python' @('-I','scripts/run_stage_f0.py','run','--out',$Out,'--mode','full400','--full400','--configs',$Full400Configs,'--timeout-ms','60000','--workers',"$Workers") "$Out/validation/full400.log"
Run 'python' @('-I','scripts/verify_stage_f0.py','--out',$Out) "$Out/validation/verify.log"
Run 'python' @('-I','scripts/report_stage_f0.py','--out',$Out) "$Out/validation/report.log"
Write-Output "Completed $Out"
