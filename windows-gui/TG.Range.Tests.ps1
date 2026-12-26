# Windows PowerShell 5.1 -STA. Only synthetic messages are read.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'TG.ps1')
function Start-Next { throw 'Native calls are forbidden in this test.' }
function Start-Batch { $script:plan=$state.Queue.Dequeue().Query; $script:requests++ }
function Check-Range($Ok,[string]$Name) {
    if (!$Ok) { throw "Failed $Name · $($ui.Status.Text)" }
    $script:checks++
}
function Reject-Range([scriptblock]$Action,[string]$Name) {
    try { $null=& $Action } catch { $script:checks++; return }
    throw "Expected rejection of $Name"
}
function Click-Range($Button) {
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
function Set-RangeFixture([array]$Messages,[long]$Peer=88888) {
    $json=@{id=$Peer;messages=$Messages} | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($state.Temp,$json,[Text.UTF8Encoding]::new($false))
}
$checks=$requests=0
try {
    $ref=[datetime]::new(2024,3,1)
    foreach ($pair in @(@('today',0,0),@('yesterday',1,1),@('3d',2,0),@('7d',6,0),@('30d',29,0))) {
        $w=Get-TgDateWindow $pair[0] -ReferenceDay $ref
        Check-Range ([DateTimeOffset]::FromUnixTimeSeconds($w.Start).LocalDateTime -eq $ref.AddDays(-$pair[1])) "local start $($pair[0])"
        Check-Range ([DateTimeOffset]::FromUnixTimeSeconds($w.End+1).LocalDateTime -eq $ref.AddDays(1-$pair[2])) "local end $($pair[0])"
    }
    Reject-Range { Get-TgDateWindow custom $ref $null } 'missing end'
    Reject-Range { Get-TgDateWindow custom $ref $ref.AddDays(-1) } 'reverse range'
    Reject-Range { Get-TgDateWindow custom $ref $ref.AddDays(1) $ref } 'future date'
    Reject-Range { New-TgQuery peer demo 101 -Period 'today' } 'too many'
    Reject-Range { New-TgQuery peer demo 5 '42' -Period 'today' } 'ID and date conflict'
    $q=New-TgQuery replies 't.me/demo/8' 13 -Period '7d'
    Check-Range ($q.Bounded -and ($q.Args -join ' ') -match '--reply 8 -T time -i \d+,\d+ --scan-limit 13 --with-date$') 'reply dates always bounded'
    $q=New-TgQuery saved '' 100 -Period 'today'
    Check-Range ($q.Args -notcontains '-c' -and $q.Args -contains '--scan-limit') 'explicit saved messages'
    Set-Page Links
    Set-Page Batch
    Click-Range $ui.BatchFetch
    Check-Range ($state.Page -eq 'Peer' -and $ui.AutoPick.SelectedIndex -eq 1 -and !$requests) 'local navigation'
    # This inert file stands in for the existence check. The dispatcher above only captures jobs.
    $queryPath=Join-Path $PSScriptRoot 'TG.ps1'
    $ui.Target.Text='@DemoBot'
    $ui['Count'].Text='3'
    Click-Range $ui.Search
    Check-Range (($plan.Args -join ' ') -eq 'chat export --all -c demobot -T last -i 3 --scan-limit 3 --with-date') 'recent N'
    $ui.Period.SelectedIndex=6
    $ui.FromDay.SelectedDate=$ref
    $ui.ToDay.SelectedDate=$ref
    Check-Range ($ui.Dates.Visibility -eq 'Visible' -and $requests -eq 1) 'date changes do not query'
    Click-Range $ui.Search
    Check-Range ($requests -eq 2 -and $plan.Window.Label -eq '2024-03-01' -and $plan.Args -notcontains '--with-content') 'same-day range without text'
    $first=$plan.Window.Start
    $last=$plan.Window.End
    New-TempList
    Set-RangeFixture @(
        @{id=18;date=$last;type='message';file='a.MP4';text='do not show'},
        @{id=17;date=$first;type='message';file='photo.jpg'},
        @{id=12;date=$first;type='message';file=''}
    )
    Show-Preview $plan
    Update-Actions
    Check-Range ($state.Rows.Count -eq 2 -and @(Get-CheckedRows).Count -eq 1 -and !$state.Rows[0].Data.Note -and $state.Rows[0].Data.Date) 'inclusive bounds and video selection'
    Check-Range ($ui.LookupHint.Text -match '上限' -and $ui.Earlier.Visibility -eq 'Visible') 'limited result warning'
    Click-Range $ui.AddBatch
    $firstPage=$plan
    Click-Range $ui.Earlier
    Check-Range ($plan.Before -eq 12 -and $plan.Page -eq 2 -and !$firstPage.Before -and $plan.Window.Start -eq $first -and $requests -eq 3) 'one manual page with text cursor'
    Reject-Range { Read-TgPreview $plan $state.Temp } 'repeated page'
    Set-RangeFixture @(@{id=11;date=$first;type='message';file='b.mkv'}) 99999
    Reject-Range { Read-TgPreview $plan $state.Temp } 'different chat'
    foreach ($bad in ($first-1),($last+1),$null) {
        Set-RangeFixture @(@{id=11;type='message';date=$bad;file='b.mkv'})
        Reject-Range { Read-TgPreview $plan $state.Temp } 'outside date or missing timestamp'
    }
    Set-RangeFixture @(@{id=11;date=$first;type='message';file='b.mkv'})
    Show-Preview $plan
    Check-Range ($state.Rows.Count -eq 1 -and $state.Rows[0].Data.Id -eq 11 -and $state.Basket.Count -eq 1) 'replace preview and retain basket'
    Click-Range $ui.Earlier
    Set-RangeFixture @()
    Show-Preview $plan
    Check-Range ($ui.Earlier.Visibility -ne 'Visible' -and $state.Preview.Oldest -eq 11 -and $requests -eq 4) 'no further automatic requests'
    $ui.FromDay.SelectedDate=$ref.AddDays(-1)
    Check-Range (!$state.Preview -and !$state.Rows.Count -and !$ui.Go.IsEnabled -and $requests -eq 4) 'invalidate stale date'
    $ui.Period.SelectedIndex=7
    $ui.Until.Text='500'
    Click-Range $ui.Search
    Check-Range ($plan.Lo -eq 498 -and $plan.Hi -eq 500 -and !$plan.Window) 'explicit ID range'
    Set-Page Thread
    $ui.Period.SelectedIndex=2
    $ui.Mode.SelectedIndex=1
    $ui.Target.Text='t.me/demo/1?comment=35'
    Click-Range $ui.Search
    Check-Range ($plan.Count -eq 1 -and $plan.Hi -eq 35 -and !$plan.Window -and $ui.Period.Visibility -eq 'Collapsed') 'single comment stays single'
    Write-Output "$checks range checks passed."
} finally {
    Clear-TempList
    $state.Basket=@()
    $state.Busy=$false
    $form.Close()
}
