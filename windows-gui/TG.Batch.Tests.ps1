# Run with Windows PowerShell 5.1 -STA. Never start a real tdl process.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'TG.ps1')
function Start-Next { throw 'Unexpected native process request.' }
function Start-Batch { $script:submissions++ }
function Check-Batch($Ok,[string]$Label) {
    if (!$Ok) { throw "Failed $Label · $($ui.Status.Text)" }
    $script:checks++
}
function Click-Batch($Button) {
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
$checks=0
$submissions=0
try {
    Update-Stats
    Set-Page Links
    $ui.Links.Text='t.me/demo/11 t.me/other/22'
    $ui.Album.IsChecked=$true
    Update-Links
    $ui.Filter.Text='demo'
    Click-Batch $ui.AddBatch
    Check-Batch ($state.Basket.Count -eq 1 -and $state.Basket[0].Album) 'only visible items staged'
    Click-Batch $ui.NavBatch
    $ui.BatchInput.Text='t.me/demo/11?single t.me/other/22 invalid-link'
    Click-Batch $ui.BatchImport
    Check-Batch ($state.Basket.Count -eq 1 -and $state.Basket[0].Album -and !$ui.RunBatch.IsEnabled) 'bad input is atomic'
    $ui.BatchInput.Text='t.me/demo/11?single t.me/other/22 https://telegram.me/other/22?t=8'
    Click-Batch $ui.BatchImport
    Check-Batch ($state.Pending.Count -eq 2 -and !$state.Basket[0].Album) 'dedup and retain narrowest scope'
    $ui.BatchFilter.Text='other'
    Click-Batch $ui.BatchRemove
    Check-Batch ($state.Basket.Count -eq 1 -and $state.Basket[0].Key -eq '@demo') 'remove only visible'
    Click-Batch $ui.BatchUndo
    Check-Batch ($state.Basket.Count -eq 2 -and $state.Basket[1].Key -eq '@other' -and !$state.BatchUndo.Count) 'undo restores ordering'
    Click-Batch $ui.BatchRemove
    Click-Batch $ui.NavPeer
    $state.Preview=@{PeerId=12345678901L;SourceKey='@demobot'}
    $m=[pscustomobject]@{Id=11;Name='sample.mp4';Note='do not retain'}
    $state.Rows=@(New-DisplayRow $m $m.Name $m.Note '@demobot' $true)
    Update-Actions
    Click-Batch $ui.AddBatch
    Click-Batch $ui.AddBatch
    Check-Batch ($state.Basket.Count -eq 2 -and !$state.Basket[1].Note) 'duplicate preview and no caption'
    Click-Batch $ui.NavBatch
    Check-Batch (!$submissions -and !$state.Queue.Count -and !$state.Temp -and !$state.BatchUndo.Count) 'staging is offline and resets undo'
    Click-Batch $ui.BatchNone
    Check-Batch (!$ui.RunBatch.IsEnabled) 'no selection'
    $ui.BatchFilter.Text='sample'
    Click-Batch $ui.NavHelp
    Click-Batch $ui.GoBack
    Check-Batch ($state.Page -eq 'Batch' -and $ui.BatchFilter.Text -eq 'sample' -and !$state.Pending[1].Tick.IsChecked) 'return from help with filter and selection'
    $ui.BatchFilter.Clear()
    Click-Batch $ui.BatchInvert
    $ui.BatchFilter.Text='sample'
    Click-Batch $ui.RunBatch
    Check-Batch ($submissions -eq 1 -and $state.Queue.Count -eq 1 -and $state.Page -eq 'Queue') 'one batch submitted'
    $job=$state.Queue.Peek()
    Check-Batch ($job.Selection.PeerId -eq 12345678901L -and $job.Selection.Media[0].Id -eq 11 -and $job.Folder -eq '@demobot') 'selection routed by peer'
    Check-Batch ($state.Basket.Count -eq 1 -and $state.Basket[0].Key -eq '@demo') 'hidden retained'
    Stop-Current 'test stop'
    Click-Batch $ui.ResumeStopped
    Check-Batch ($submissions -eq 2 -and $state.Queue.Peek().Id -eq $job.Id) 're-submit stopped job'
    $state.Queue.Clear()
    Click-Batch $ui.GoBack
    Check-Batch ($state.Page -eq 'Batch' -and $state.Pending.Count -eq 1 -and !$ui.BatchFilter.Text) 'return to unsubmitted items'
    $ui.BatchInput.Text=((1..300 | ForEach-Object { "t.me/photos/$_" }) -join ' ')
    Click-Batch $ui.BatchImport
    Check-Batch ($state.Basket.Count -eq 1 -and $ui.BatchInput.Text) 'combined capacity enforced'
    Click-Batch $ui.BatchRemove
    $ui.BatchInput.Text+=' t.me/photos/301'
    Click-Batch $ui.BatchImport
    Check-Batch (!$state.Basket.Count -and $ui.BatchInput.Text -and $state.BatchUndo.Count) 'overlong paste rejected without changing undo'
    $ui.BatchInput.Text=$ui.BatchInput.Text.Replace(' t.me/photos/301','')
    Click-Batch $ui.BatchImport
    Check-Batch ($state.Basket.Count -eq 300 -and $state.Pending.Count -eq 300) '300-item import'
    Click-Batch $ui.RunBatch
    Check-Batch ($state.Queue.Count -eq 300 -and $state.Queue.Peek().Link -eq 'https://t.me/photos/1' -and !$state.Basket.Count) '300 jobs in order'
    Stop-Current 'test user stop'
    Click-Batch $ui.ResumeStopped
    Check-Batch ($state.Queue.Count -eq 30 -and @($state.History | Where-Object { $_.Status -eq '已停止' }).Count -eq 270) 'bounded manual re-submit'
    $items=@(foreach ($number in 1..41) {
        New-TgBatchMedia @{PeerId=111;SourceKey='@demo'} @{Id=$number;Name='same.mp4'}
    })
    $items+=New-TgBatchMedia @{PeerId=222;SourceKey='@demo'} @{Id=1;Name='same.mp4'}
    $items+=New-TgBatchMedia @{PeerId=111;SourceKey='@demo'} @{Id=1;Name='renamed.mp4'}
    $combined=Merge-TgBatch @() $items
    $packets=@(Get-TgBatchPackets $combined.Items)
    Check-Batch ($combined.Items.Count -eq 42 -and $packets.Count -eq 4) 'peer and ID dedup'
    Check-Batch (($packets | ForEach-Object {$_.Selection.Media.Count}) -join ',' -eq '20,20,1,1') 'chunk boundaries'
    Check-Batch ($packets[3].Selection.PeerId -eq 222 -and $packets[2].Selection.Media[0].Id -eq 41) 'separate linked chats'
    Write-Output "$checks batch checks passed."
} finally {
    $state.Busy=$false
    $state.Basket=@()
    $ui.BatchInput.Clear()
    $form.Close()
}
