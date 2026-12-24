# Run only after staging verification. Keep the clients' loopback endpoints unchanged.
param([switch]$Rollback,[switch]$Inspect)
$ErrorActionPreference='Stop'
$dir="$HOME\NBVoiceRelay"
$backup="$dir\previous"
$cfg="$HOME\CapsWriter-Offline\config_server.py"
$asr="$HOME\CapsWriter-Offline\start_server.exe"
$bin="$HOME\CapsWriter-Offline\core\server\engines\llama\bin\llama-server.exe"
$py=py -3 -c "import sys;print(sys.executable)"
$asrTask='CapsWriterServer'
$llmTask='NBPolishLLM'
$relayTask='NBVoiceRelay'
$oldConfig=[IO.File]::ReadAllText($cfg)
$oldAction=(Get-ScheduledTask -TaskName $llmTask).Actions[0]
function Wait-LocalVoice([int]$Port) {
    for($i=0;$i -lt 60;$i++){
        $listeners=@(Get-NetTCPConnection -LocalAddress '127.0.0.1' -State Listen -ErrorAction SilentlyContinue | Where-Object {$_.LocalPort -in $Port,($Port+1)})
        if($listeners.Count -eq 2){
            $check=curl.exe --max-time 2 --noproxy '*' -fs "http://127.0.0.1:$($Port+1)/health"
            if($LASTEXITCODE -eq 0 -and $check -match 'ok'){return}
        }
        Start-Sleep -Milliseconds 700
    }
    throw "Voice not ready $Port"
}
function Stop-LocalVoice {
    # Only the two verified installations, never kill by process name alone.
    $owned=@(Get-CimInstance Win32_Process -Filter "Name='start_server.exe' OR Name='llama-server.exe'" |
        Where-Object {$_.ExecutablePath -in @($asr,$bin)})
    Stop-ScheduledTask -TaskName $llmTask
    Stop-ScheduledTask -TaskName $asrTask
    # Windows can leave the multiprocessing children alive after stopping the
    # main task. Only touch original worker PIDs whose exact identity still matches.
    Start-Sleep -Seconds 2
    $parents=@($owned | Where-Object {$_.ExecutablePath -eq $asr} | ForEach-Object {$_.ProcessId})
    foreach ($row in $owned) {
        if ($row.ParentProcessId -notin $parents -or $row.ExecutablePath -ne $asr) {continue}
        $current=Get-CimInstance Win32_Process -Filter "ProcessId=$($row.ProcessId)"
        if (!$current) {continue}
        if ($current.CreationDate -ne $row.CreationDate -or $current.ExecutablePath -ne $asr -or
            $current.ParentProcessId -ne $row.ParentProcessId) {throw 'Worker changed'}
        if (Get-Process -Id $current.ParentProcessId -ErrorAction SilentlyContinue) {throw 'Parent still active'}
        if (Get-NetTCPConnection -OwningProcess $current.ProcessId -State Listen -ErrorAction SilentlyContinue) {throw 'Worker is a listener'}
        taskkill.exe /PID $current.ProcessId /F | Out-Null
    }
    Start-Sleep -Seconds 1
    if (Get-CimInstance Win32_Process -Filter "Name='start_server.exe' OR Name='llama-server.exe'" |
        Where-Object {$_.ExecutablePath -in @($asr,$bin)}) {throw 'Engine still alive'}
}
function Wait-PortsReleased {
    for ($i=0;$i -lt 25;$i++){
        if (!(Get-NetTCPConnection -State Listen | Where-Object {$_.LocalPort -in 6016,6017})){return}
        Start-Sleep -Milliseconds 400
    }
    throw 'Voice endpoints still in use'
}
function Start-LocalVoice {
    Start-ScheduledTask -TaskName $asrTask
    Start-ScheduledTask -TaskName $llmTask
}
function Set-VoiceAction($arg) {
    $a=New-ScheduledTaskAction -Execute $bin -Argument $arg -WorkingDirectory $oldAction.WorkingDirectory
    Set-ScheduledTask -TaskName $llmTask -Action $a|Out-Null
}
function Restore-LocalVoice {
    if(!(Test-Path "$backup\ready")){throw 'Missing rollback backup'}
    $current=Get-ScheduledTask -TaskName $relayTask -ErrorAction SilentlyContinue
    if($current){
        if($current.Actions[0].WorkingDirectory -ne $dir){throw 'Unknown relay task'}
        Stop-ScheduledTask -TaskName $relayTask
        Unregister-ScheduledTask -TaskName $relayTask -Confirm:$false
    }
    if ((Get-FileHash $cfg).Hash -ne (Get-FileHash "$backup\config_server.py").Hash -or
        (Get-ScheduledTask -TaskName $llmTask).Actions[0].Arguments -ne [IO.File]::ReadAllText("$backup\llm.args")) {
        Stop-LocalVoice
        Wait-PortsReleased
    }
    [IO.File]::WriteAllBytes($cfg,[IO.File]::ReadAllBytes("$backup\config_server.py"))
    if((Get-ScheduledTask -TaskName $llmTask).Actions[0].Arguments -ne [IO.File]::ReadAllText("$backup\llm.args")){
        Set-VoiceAction ([IO.File]::ReadAllText("$backup\llm.args"))
    }
    Start-LocalVoice
    Wait-LocalVoice 6016
    Write-Output 'Restored original ITX endpoints'
}
if($Rollback){Restore-LocalVoice;return}
if((Test-Path $backup) -or (Get-ScheduledTask -TaskName $relayTask -ErrorAction SilentlyContinue)){throw 'Backup or task already exists'}
if((Get-ScheduledTask -TaskName $asrTask).Actions[0].Execute -ne $asr -or $oldAction.Execute -ne $bin){throw 'Unexpected executable'}
if($oldConfig.Split([string[]]@("port = '6016'"),[StringSplitOptions]::None).Count -ne 2 -or !$oldAction.Arguments.Contains('--port 6017 ')){throw 'Changed configuration'}
if(Get-NetTCPConnection -State Listen |Where-Object {$_.LocalPort -in 6026,6027}){throw 'Backend ports busy'}
$running=@(Get-CimInstance Win32_Process -Filter "Name='start_server.exe' OR Name='llama-server.exe'" | Where-Object {$_.ExecutablePath -in @($asr,$bin)})
if($running.Count -ne 4){throw 'Unexpected process set'}
if(!$oldAction.WorkingDirectory){throw 'Missing Q4 working directory'}
Wait-LocalVoice 6016
Wait-LocalVoice 6036
Wait-LocalVoice 6046
if($Inspect){Write-Output 'Ready to switch';return}
New-Item -ItemType Directory $backup|Out-Null
Copy-Item -LiteralPath $cfg -Destination "$backup\config_server.py"
[IO.File]::WriteAllText("$backup\llm.args",$oldAction.Arguments)
foreach($name in $llmTask,$asrTask){
    [IO.File]::WriteAllText("$backup\$name.xml",(Export-ScheduledTask -TaskName $name),[Text.Encoding]::Unicode)
}
if((Get-FileHash "$backup\config_server.py").Hash -ne (Get-FileHash $cfg).Hash -or [IO.File]::ReadAllText("$backup\llm.args") -cne $oldAction.Arguments){throw 'Backup failed'}
Set-Content "$backup\ready" 'OK'
try {
    Stop-LocalVoice
    Wait-PortsReleased
    $new=$oldConfig.Replace("port = '6016'","port = '6026'")
    [IO.File]::WriteAllText($cfg,$new,[Text.UTF8Encoding]::new($false))
    Set-VoiceAction ($oldAction.Arguments.Replace('--port 6017 ','--port 6027 '))
    Start-LocalVoice
    $action=New-ScheduledTaskAction -Execute $py -Argument '-B relay.py' -WorkingDirectory $dir
    $principal=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType S4U -RunLevel Limited
    $opts=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 50 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -Priority 2 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $relayTask -Action $action -Principal $principal -Trigger (New-ScheduledTaskTrigger -AtStartup) -Settings $opts | Out-Null
    Start-ScheduledTask -TaskName $relayTask
    Wait-LocalVoice 6016
    Wait-LocalVoice 6026
    py -3 -B "$dir\verify.py" 6026 6036 6016
    if($LASTEXITCODE -ne 0){throw 'Live smoke failed'}
    Get-Content "$dir\route-6016.log" -Tail 10
} catch {
    $problem=$_
    Restore-LocalVoice
    throw $problem
}
