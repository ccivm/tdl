# Offline regression checks. Run with Windows PowerShell -NoProfile -File .\TG.Tests.ps1
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'TG.Core.ps1')
$script:passed=0
function Assert-Tg($Condition,[string]$Label) {
    if (!$Condition) { throw "FAILED $Label" }
    $script:passed++
}
function Assert-TgRejected([scriptblock]$Task,[string]$Label) {
    $ok=$false
    try { $null=& $Task } catch { $ok=$true }
    Assert-Tg $ok $Label
}
function Check-Query($q,$expected) {
    Assert-Tg (($q.Args -join ' ') -ceq $expected) ($q.Args -join ' ')
}
Check-Query (New-TgQuery peer '@DemoBot') 'chat export --all -c demobot -T last -i 30'
Check-Query (New-TgQuery peer 'https://t.me/DemoBot?start=anything' 10) 'chat export --all -c demobot -T last -i 10'
Check-Query (New-TgQuery peer 'tg://resolve?domain=DemoBot&start=test' 1) 'chat export --all -c demobot -T last -i 1'
Check-Query (New-TgQuery peer '12345678901' 100 '12345') 'chat export --all -c 12345678901 -T id -i 12246,12345'
Check-Query (New-TgQuery saved '' 30 '8' $true) 'chat export --all -T id -i 1,8 --with-content'
Check-Query (New-TgQuery replies 'https://t.me/Example/12?comment=34') 'chat export --all -c example --reply 12 -T last -i 30'
Check-Query (New-TgQuery replies 't.me/c/12345678/22/46') 'chat export --all -c 12345678 --topic 22 -T last -i 30'
Check-Query (New-TgQuery replies 'https://t.me/c/12345678/46?thread=22') 'chat export --all -c 12345678 --topic 22 -T last -i 30'
Check-Query (New-TgQuery replies 'https://t.me/demo/22/46') 'chat export --all -c demo --topic 22 -T last -i 30'
Check-Query (New-TgQuery topic 't.me/c/12345678/1') 'chat export --all -c 12345678 --topic 1 -T last -i 30'
Check-Query (New-TgQuery comment 'tg://privatepost?channel=12345678&post=20&comment=44') 'chat export --all -c 12345678 --reply 20 -T id -i 44,44'
Check-Query (New-TgQuery peer 'tg://user?id=456789') 'chat export --all -c 456789 -T last -i 30'
$plan=@(Get-TgDirectPlan 'https://t.me/Example/12?comment=34 tg://resolve?domain=example&post=12&comment=34&single t.me/c/1246789/24/25?t=12 https://t.me/s/demo/7 demo.t.me/8' $true)
Assert-Tg ($plan.Count -eq 4) 'deduplicate'
Assert-Tg ($plan[0].Url -eq 'https://t.me/example/12?comment=34' -and !$plan[0].Album) 'single wins'
Assert-Tg ($plan[1].Url -eq 'https://t.me/c/1246789/25' -and $plan[1].Album) 'private'
Assert-Tg ($plan[2].Url -eq 'https://t.me/demo/7') 'public preview'
Assert-Tg ($plan[3].Url -eq 'https://t.me/demo/8') 'short hostname'
Assert-Tg ($plan[2].SourceKey -eq '@demo' -and $plan[2].SourceKey -eq $plan[3].SourceKey) 'one folder across posts and link formats'
Assert-Tg ($plan[1].SourceKey -eq 'ID_1246789') 'private links by numeric chat id'
Assert-Tg ($plan[0].SourceKey -eq '@example') 'comment grouped under original channel'
Assert-Tg ((Get-TgSourceKey 'DemoBOT' 'peer') -ceq '@demobot') 'stable lowercase username'
Assert-Tg ((Get-TgSourceKey '1246789' 'peer') -eq $plan[1].SourceKey) 'numeric private query shares link folder'
Assert-Tg ((Get-TgSourceKey '' 'saved') -eq '我的收藏夹') 'saved messages'
foreach ($bad in @('','..','./name','sub\name','C:\test','nul.txt','LPT1','x.','a?"b',('x'*65))) {
    Assert-TgRejected { Get-TgFolderName '@demo' @{'@demo'=$bad} } 'unsafe folder name'
}
$config=Join-Path ([IO.Path]::GetTempPath()) ('tg-test-'+[guid]::NewGuid().ToString('N')+'.json')
try {
    $map=Read-TgFolderNames $config
    $map=Save-TgFolderName $config $map '@demo' '示例 视频'
    $map=Save-TgFolderName $config $map 'ID_1246789' '示例 视频'
    $map=Read-TgFolderNames $config
    Assert-Tg ((Get-TgFolderName '@demo' $map) -ceq '示例 视频') 'persist custom folder'
    Assert-Tg ((Get-TgFolderName 'ID_1246789' $map) -ceq '示例 视频') 'merge names'
    $map=Save-TgFolderName $config $map '@demo' '@demo'
    Assert-Tg ((Get-TgFolderName '@demo' $map) -eq '@demo' -and $map.Count -eq 1) 'reset only one source'
} finally { [IO.File]::Delete($config) }
foreach ($bad in @('','https://t.me/+Hash','https://t.me/joinchat/123','https://t.me/demo/s/12','https://t.me/demo?start=x','https://t.me/demo/0','https://t.me/c/chat/2','https://t.me/demo/12?comment=x','https://t.me/demo/12?comment=32&comment=88','tg://privatepost?channel=x&post=5','https://t.me.evil.net/demo/5','https://t.me/demo/99/88?thread=11','https://t.me/c/1234/5?comment=99','https://t.me/demo/1/2/3')) {
    Assert-TgRejected {Get-TgDirectPlan $bad $false} $bad
}
foreach ($bad in @('','@foo @bar','@testbot;echo x','-10012345','t.me/demo/123','t.me/+invite','https://example.org','t.me/first t.me/second','--all')) {
    Assert-TgRejected { New-TgQuery peer $bad } $bad
}
Assert-TgRejected { Get-TgDirectPlan ('t.me/demo/9 '*31) $false } 'maximum direct links'
Assert-TgRejected { New-TgQuery peer demo 101 } 'over count'
Assert-TgRejected { New-TgQuery saved '' 0 } 'zero count'
Assert-TgRejected { New-TgQuery replies 't.me/demo/42' 5 '0' } 'zero id'
Assert-TgRejected { New-TgQuery comment 't.me/demo/42' } 'missing comment'
Assert-TgRejected { New-TgQuery peer demo 1 '999999999999' } 'invalid id'
$path=[IO.Path]::GetTempFileName()
try {
    $q=New-TgQuery peer demo 3
    [IO.File]::WriteAllText($path,'{"id":12345678901,"messages":[{"id":42,"type":"message","file":"中文.MP4","text":"private"},{"id":41,"type":"message","file":""},{"id":39,"type":"message","file":"x.jpg"}]}')
    $p=Read-TgPreview $q $path
    Assert-Tg ($p.Total -eq 3 -and $p.Media.Count -eq 2 -and !$p.Media[0].Note) 'text not listed'
    Assert-Tg ($p.SourceKey -eq $plan[2].SourceKey) 'same folder from preview or direct link'
    $comments=Read-TgPreview (New-TgQuery replies 'https://t.me/demo/42?comment=123') $path
    Assert-Tg ($comments.SourceKey -eq '@demo' -and $comments.PeerId -eq 12345678901) 'original channel folder with linked discussion id'
    Assert-Tg ($p.Media[0].Name -match $TgVideoPattern -and $p.Media[1].Name -notmatch $TgVideoPattern) 'video hints'
    Assert-TgRejected { Read-TgPreview (New-TgQuery peer demo 2) $path } 'excess results'
    Assert-TgRejected { Read-TgPreview (New-TgQuery peer demo 3 '40') $path } 'wrong range'
    Assert-TgRejected { Write-TgSelection $p @(41) $path } 'cannot select unlisted item'
    Write-TgSelection $p @(42) $path
    $data=[IO.File]::ReadAllText($path)
    Assert-Tg ($data -ceq '{"id":12345678901,"messages":[{"id":42,"type":"message","file":"中文.MP4"}]}') 'download only checked media'
    Assert-Tg ([IO.File]::ReadAllBytes($path)[0] -eq 123) 'no BOM in download manifest'
    [IO.File]::WriteAllText($path,'{"id":55,"messages":[]}')
    $p=Read-TgPreview $q $path
    Assert-Tg ($p.Total -eq 0 -and !$p.Media.Count) 'empty result'
} finally { [IO.File]::Delete($path) }
Write-Output "$script:passed offline checks passed."
