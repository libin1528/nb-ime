# Deploy into a new dedicated directory after archive and host pin verification.
param([Parameter(Mandatory)][string]$Digest, [Parameter(Mandatory)][string]$Target)
$ErrorActionPreference='Stop'
$dir=Join-Path $HOME NBVoicePeer
if ($Target -notmatch '^[a-zA-Z0-9_.-]+@[a-zA-Z0-9.-]+$') {throw 'Bad SSH target'}
$asr=Join-Path $dir CapsWriter-Offline
$q4=Join-Path $dir nb-llm
$ssh="$env:SystemRoot\System32\OpenSSH\ssh.exe"
foreach($file in "$dir\peer","$dir\known_hosts",$ssh,"$dir\peer.zip") {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {throw 'Missing prerequisite'}
}
foreach($name in 'NBVoicePeerASR','NBVoicePeerQ4','NBVoicePeerLink'){
    if(Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue){throw "Existing task $name"}
}
if((Test-Path $asr) -or (Test-Path $q4)){throw 'Existing install'}
if((Get-FileHash "$dir\peer.zip").Hash -ne $Digest){throw 'Digest mismatch'}
if(Get-NetTCPConnection -State Listen | Where-Object {$_.LocalPort -in 6016,6017}) {throw 'Port occupied'}
tar.exe -xf "$dir\peer.zip" -C $dir
if($LASTEXITCODE -ne 0){throw 'Extraction failed'}
# The logger imports BASE_DIR from config_client even for server-only installs.
if (!(Test-Path "$asr\config_client.py")) {
    [IO.File]::WriteAllText("$asr\config_client.py","from pathlib import Path`r`nBASE_DIR = Path(__file__).resolve().parent`r`n")
}
$cfg=Join-Path $asr config_server.py
$content=[IO.File]::ReadAllText($cfg)
if(!$content.Contains("addr = '127.0.0.1'") -or !$content.Contains("port = '6016'")){throw 'Bad ASR endpoint'}
$content=$content.Replace("log_level = 'DEBUG'","log_level = 'WARNING'")
[IO.File]::WriteAllText($cfg,$content,[Text.UTF8Encoding]::new($false))
$bin="$asr\core\server\engines\llama\bin\llama-server.exe"
$model="$q4\Qwen3.5-4B-Q4_K_M.gguf"
foreach($file in $bin,$model,"$asr\start_server.exe"){if(!(Test-Path $file)){throw 'Missing engine'}}
$principal=New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType S4U -RunLevel Limited
$trigger=New-ScheduledTaskTrigger -AtStartup
$settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 50 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -Priority 2 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
function Register-VoiceService($name,$action) {
    Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings -Trigger $trigger | Out-Null
    Start-ScheduledTask -TaskName $name
}
Register-VoiceService NBVoicePeerASR (New-ScheduledTaskAction -Execute "$asr\start_server.exe" -WorkingDirectory $asr)
$argline='-m "'+$model+'" --host 127.0.0.1 --port 6017 -ngl 99 -c 4096 -np 1 --jinja --reasoning-budget 0 --chat-template-kwargs "{\"enable_thinking\":false}" --no-webui --no-mmap'
Register-VoiceService NBVoicePeerQ4 (New-ScheduledTaskAction -Execute $bin -Argument $argline -WorkingDirectory $q4)
for($i=0;$i -lt 45;$i++){
    $ready=@(Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -ErrorAction SilentlyContinue |Where-Object {$_.LocalPort -in 6016,6017})
    if($ready.Count -eq 2){break}
    Start-Sleep 2
}
if($ready.Count -ne 2){throw 'Not ready'}
$ready|Select-Object LocalAddress,LocalPort|Format-Table
curl.exe --noproxy "*" --max-time 20 -fsS http://127.0.0.1:6017/health
if($LASTEXITCODE -ne 0){throw 'Q4 failed health check'}
# A dedicated key on this PC. No shell, remote wildcard bind or agent forwarding.
$link='-N -T -o ServerAliveInterval=5 -o ServerAliveCountMax=2 -o ExitOnForwardFailure=yes -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o HostKeyAlias=nbvoice-itx -o UserKnownHostsFile=known_hosts -o ConnectTimeout=6 -i peer -R 127.0.0.1:6036:127.0.0.1:6016 -R 127.0.0.1:6037:127.0.0.1:6017 '+$Target
$settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -Priority 6 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-VoiceService NBVoicePeerLink (New-ScheduledTaskAction -Execute $ssh -Argument $link -WorkingDirectory $dir)
Start-Sleep 4
Get-ScheduledTask -TaskName 'NBVoicePeer*'|Select-Object TaskName,State|Format-Table
