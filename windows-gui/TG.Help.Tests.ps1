# Windows PowerShell 5.1, STA. No account, tdl process or download directory needed.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'TG.ps1')
function Click-GuideControl($Button) {
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
function Get-GuideText($Block) {
    return [Windows.Documents.TextRange]::new($Block.ContentStart,$Block.ContentEnd).Text
}
try {
    Set-Page Links
    $ui.Links.Text='t.me/demo/40 t.me/demo/41'
    $state.Rows[1].Tick.IsChecked=$false
    $ui.Filter.Text='40'
    Click-GuideControl $ui.NavHelp
    if ($state.Page -ne 'Help' -or $ui.HelpPage.Visibility -ne 'Visible' -or $state.Guide.Count -lt 9) {
        throw 'Help did not open in the main window.'
    }
    foreach ($topic in $ui.HelpTopics.Children) {
        Click-GuideControl $topic
        if ($ui.HelpBody.Children.Count -lt 2 -or (Get-GuideText $ui.HelpBody.Children[0]) -ne $topic.Content) {
            throw "Unable to read $($topic.Content)"
        }
    }
    $ui.HelpSearch.Text='机器人'
    if ($ui.HelpBody.Children.Count -lt 3) { throw 'No cross-section search results.' }
    $ui.HelpSearch.Text='[+.*'
    if ((Get-GuideText $ui.HelpBody.Children[0]) -ne '没有找到相关说明') { throw 'Search must be literal.' }
    Click-GuideControl $ui.ClearHelp
    Click-GuideControl $ui.GoBack
    if ($state.Page -ne 'Links' -or $ui.Filter.Text -ne '40' -or $state.Rows[1].Tick.IsChecked -or @(Get-CheckedRows).Count -ne 1) {
        throw 'Filter or selection changed after reading help.'
    }
    if ($state.Busy -or $state.Current -or $state.Queue.Count -or $state.Temp) { throw 'Unexpected task.' }
    $state.Busy=$true
    Set-Page Help
    if ($state.Page -ne 'Help' -or !$state.Busy -or $ui.Stop.Visibility -ne 'Visible') { throw 'Stop control lost while reading help.' }
    $state.Busy=$false
    & (Join-Path $PSScriptRoot 'Sync-Readme.ps1') -Check
    Write-Output 'Embedded help, navigation, search, state preservation and README checks passed.'
} finally {
    $state.Busy=$false
    $form.Close()
}
