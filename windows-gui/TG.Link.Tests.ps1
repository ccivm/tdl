# Offline only. The dispatcher is replaced before any UI events are raised.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'TG.ps1')
function Start-Next { throw 'Unexpected native execution.' }
function Start-Batch {
    if ($state.Queue.Peek().Query) {
        $script:q=$state.Queue.Dequeue().Query
        $script:requests++
    }
}
function Click-LinkTool($Button) {
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
function Check-LinkTool($Ok,[string]$Name) {
    if (!$Ok) { throw "Failed $Name · $($ui.Status.Text)" }
    $script:checks++
}
function Set-LinkFixture([array]$Messages,[long]$Peer=11111) {
    $json=@{id=$Peer;messages=$Messages} | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($state.Temp,$json,[Text.UTF8Encoding]::new($false))
}
$checks=$requests=0
$queryPath=Join-Path $PSScriptRoot 'TG.ps1'
$fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('tg-test-'+[guid]::NewGuid().ToString('N'))
$saved=$null
try {
    New-TempList
    Set-Page Links
    $ui.Links.Text='t.me/demo/357?single t.me/other/77'
    Check-LinkTool ($ui.LinkTools.Visibility -ne 'Visible' -and !$requests) 'multiple inputs are not ambiguous'
    $ui.Album.IsChecked=$true
    $ui.Links.Text='https://t.me/demo/357?single'
    Check-LinkTool ($ui.LinkTools.Visibility -eq 'Visible' -and !$requests -and !$state.Rows[0].Data.Album) 'paste does not query, single honored'
    Click-LinkTool $ui.AnchorImages
    Check-LinkTool ($q.Mode -eq 'anchor' -and $q.Before -eq 358 -and $q.Count -eq 100 -and $q.Peer -eq 'demo' -and !$q.Content) 'inclusive anchor'
    Check-LinkTool (($q.Args -join ' ') -match '-T last -i 100 --scan-limit 100' -and $q.Args -notcontains '--reply') 'bounded history'
    Set-LinkFixture @(@{id=357;type='message';file='a.jpg'},@{id=312;type='message';file='clip.mp4'},@{id=200;type='message';file='b.PNG'})
    Show-Preview $q
    Update-Actions
    Check-LinkTool (@(Get-CheckedRows).Count -eq 2 -and !$state.Rows[1].Tick.IsChecked -and $state.Preview.Oldest -eq 200) 'image selection across ID gaps'
    $ui.AutoPick.SelectedIndex=1
    Check-LinkTool (@(Get-CheckedRows).Count -eq 1 -and $state.Rows[1].Tick.IsChecked) 'switch to videos'
    Click-LinkTool $ui.Images
    Check-LinkTool (@(Get-CheckedRows).Count -eq 2) 'manually choose images'
    Check-LinkTool (!(Get-TgCommentContinuation $q $state.Preview 1 $false)) 'channel does not auto-page'
    Set-Page Links
    Click-LinkTool $ui.RecentImages
    Check-LinkTool ($q.Mode -eq 'peer' -and !$q.Before -and $q.Peer -eq 'demo' -and $q.Bounded -and $q.Count -eq 100) 'latest ignores anchor'
    Set-Page Links
    Click-LinkTool $ui.PostComments
    Check-LinkTool ($requests -eq 3 -and $q.Mode -eq 'post' -and ($q.Args -join ' ') -match '--reply 357 ' -and $q.Content -and !$q.Before) 'post replies only'
    Set-LinkFixture @(@{id=80;type='message';file='a.jpeg';text='caption'},@{id=74;type='message';file='';text='plain comment'}) 22222
    Show-Preview $q
    Check-LinkTool ($state.Preview.PeerId -eq 22222 -and $state.Preview.SourceKey -eq '@demo' -and $state.Preview.Comments.Count -eq 2) 'linked group and archive'
    Check-LinkTool (!(Get-TgCommentContinuation $q $state.Preview 30 $false) -and !(Get-TgCommentContinuation $q $state.Preview 1 $true)) 'deadline and flood stop'
    $q=Get-TgCommentContinuation $q $state.Preview 1 $false
    Check-LinkTool ($q.Before -eq 74 -and $q.BatchPage -eq 2 -and $q.ExpectedPeer -eq 22222) 'continue using oldest text ID'
    Set-LinkFixture @(@{id=66;type='message';file='a.mp4';text='video'}) 22222
    Show-Preview $q
    $q=Get-TgCommentContinuation $q $state.Preview 2 $false
    Set-LinkFixture @(@{id=54;type='message';file='';text='oldest'}) 22222
    Show-Preview $q
    Update-Actions
    Check-LinkTool (!(Get-TgCommentContinuation $q $state.Preview 3 $false) -and $state.Preview.Total -eq 4 -and @(Get-CheckedRows).Count -eq 2) 'stop on third page'
    Click-LinkTool $ui.ReadComments
    Check-LinkTool ($ui.CommentsText.Text -match '(?s)oldest.*video.*plain comment.*caption') 'oldest first, includes text-only comments'
    Click-LinkTool $ui.CloseComments
    $saved=Join-Path $fixtureDir (Save-TgComments $state.Preview $fixtureDir)
    Check-LinkTool ([IO.File]::ReadAllText($saved) -eq (Format-TgComments $state.Preview) -and [IO.Path]::GetFileName($saved) -like '评论_357_*.txt') 'text export to isolated temp folder'
    $next=New-TgEarlierQuery $state.Preview
    Check-LinkTool ($next.BatchPage -eq 1 -and $next.Before -eq 54) 'manual continuation'
    Set-LinkFixture @() 22222
    Show-Preview $next
    Check-LinkTool (!(Get-TgCommentContinuation $next $state.Preview 1 $false) -and $state.Preview.Total -eq 4) 'empty page retains prior preview'
    Start-Download
    Check-LinkTool ($state.Queue.Peek().Selection.PeerId -eq 22222 -and $state.Queue.Peek().Folder -eq '@demo' -and $state.Queue.Peek().Selection.Media.Count -eq 2) 'only media to discussion group, original folder'
    Write-Output "$checks link checks passed."
} finally {
    Clear-TempList
    if ($saved) { [IO.File]::Delete($saved) }
    if ([IO.Directory]::Exists($fixtureDir)) { [IO.Directory]::Delete($fixtureDir) }
    $state.Busy=$false
    $form.Close()
}
