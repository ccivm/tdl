# Windows PowerShell 5.1 desktop entry point
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
. (Join-Path $PSScriptRoot 'TG.Core.ps1')
$markup=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'TG.Window.xaml'))
$form=[Windows.Markup.XamlReader]::Parse($markup)
# Keep the action bar reachable on compact or high-DPI screens.
$area=[Windows.SystemParameters]::WorkArea
$scale=[math]::Min(1.0,[math]::Min(($area.Width-20)/$form.MinWidth,($area.Height-20)/$form.MinHeight))
if ($scale -lt 1 -and $scale -gt 0) {
    $form.MinWidth*=$scale
    $form.MinHeight*=$scale
    $form.Content.LayoutTransform=[Windows.Media.ScaleTransform]::new($scale,$scale)
}
$form.Width=[math]::Min($area.Width-10,$form.Width)
$form.Height=[math]::Min($area.Height-10,$form.Height)
$ui=@{}
foreach ($match in [regex]::Matches($markup,'\bName="(\w+)"')) {
    $id=$match.Groups[1].Value
    $item=$form.FindName($id)
    if ($item) { $ui[$id]=$item }
}
$folderConfig=Join-Path $PSScriptRoot 'TG.folder-names.json'
$settingsPath=Join-Path $PSScriptRoot 'TG.settings.json'
$queryPath=Join-Path $PSScriptRoot 'TG.Query.exe'
$periods=[ordered]@{last='最近 N 条';today='今天';yesterday='昨天';'3d'='近 3 天';'7d'='近 7 天';'30d'='近 30 天';custom='指定日期';id='截至消息 ID'}
foreach ($label in $periods.Values) { [void]$ui.Period.Items.Add($label) }
$ui.Period.SelectedIndex=0
foreach ($choice in '手动勾选','自动勾选视频','自动勾选图片','勾选全部附件') { [void]$ui.AutoPick.Items.Add($choice) }
$ui.AutoPick.SelectedIndex=0
foreach ($picker in $ui.FromDay,$ui.ToDay) {
    $picker.DisplayDateEnd=[datetime]::Today
    $picker.SelectedDate=[datetime]::Today
}
$ui.Root.Text=[IO.Path]::Combine($PSScriptRoot,'downloads')
$ui.Root.ToolTip=$ui.Root.Text
$timer=[Windows.Threading.DispatcherTimer]::new()
$timer.Interval=[TimeSpan]::FromMilliseconds(140)
$state=@{
    Page=''; Source=''; Drafts=@{}; LinkChoices=@{}; Busy=$false; Preview=$null; Current=$null; Temp=$null
    Queue=[Collections.Queue]::new(); History=[Collections.ArrayList]::new()
    Basket=@(); Pending=@(); BatchUndo=@(); BatchEditing=$false; DownloadPage='Links'
    Rows=@(); Editing=$false; Names=@{}; Total=0; Done=0; Failed=0; Timer=$null
    Options=@{Proxy='http://127.0.0.1:7890';Threads=16;Limit=4;Count=30}
}
$pages=@{
    Links=@('消息链接','支持公开和私有消息，粘贴后在本地识别来源与保存目录。')
    Peer=@('聊天与机器人','指定群组、频道、私聊或收藏夹，按日期或最近条数获取附件。')
    Thread=@('评论与话题','从一条帖子或话题链接中选择需要的回复附件。')
    Batch=@('批量下载','收集链接和已选附件，核对后统一下载。清单仅保留在本次窗口中。')
    Queue=@('传输任务','仅显示本次窗口内的任务。重试需要手动点击，不会再次查询聊天。')
    Settings=@('偏好设置','保存后用于接下来的任务。已下载的文件不受影响。')
    Help=@('使用说明','按章节阅读，或搜索全部说明。查看帮助不会查询 Telegram。')
}
function Set-Visible($Control,[bool]$Visible) {
    $Control.Visibility=if ($Visible) { 'Visible' } else { 'Collapsed' }
}
function Set-Notice([string]$Title,[string]$Detail='',[string]$Color='#1D3656') {
    $ui.Status.Text=$ui.Status.ToolTip=$Title
    $ui.Info.Text=$ui.Info.ToolTip=$Detail
    $ui.Status.Foreground=$Color
}
function Add-LogLine([string]$Line) {
    $line=($Line -replace '\x1b\[[0-9;?]*[ -/]*[@-~]','' -replace '[\x00-\x08\x0B-\x1F]','').Trim()
    if (!$line) { return }
    if ($state.Options.Proxy) { $line=$line.Replace($state.Options.Proxy,'[代理]') }
    $line=$line -replace '(\w+://)[^/\s]+@','$1***@'
    if ($line.Length -gt 540) { $line=$line.Substring(0,540) }
    if ($ui.Log.Text.Length -gt 18000) { $ui.Log.Text=$ui.Log.Text.Substring(9000) }
    $ui.Log.AppendText((Get-Date -Format 'HH:mm:ss')+'  '+$line+[Environment]::NewLine)
    $ui.Log.ScrollToEnd()
}
function Show-Failure([string]$Message) {
    Set-Notice $Message '可在「传输任务」查看日志。' '#B33B36'
    Add-LogLine $Message
}
function Set-Badge($Row,[string]$Value) {
    $Row.Badge.Text=$Value
    $colors=switch ($Value) {
        '已处理' { '#E1F6F0'; '#08785D' }
        '失败' { '#FDEAE8'; '#B5312D' }
        '传输中' { '#DDEBFF'; '#1857C6' }
        '已选择' { '#EAF2FF'; '#265FBF' }
        '已停止' { '#FFF3DB'; '#985903' }
        default { '#EFF3F9'; '#526983' }
    }
    $Row.Pill.Background=$colors[0]
    $Row.Badge.Foreground=$colors[1]
}
function New-DisplayRow($Record,[string]$Name,[string]$Note,[string]$Key,[bool]$Checked=$false,[switch]$Job,[switch]$Pending) {
    $root=$form.Resources['Row'].LoadContent()
    $r=@{Root=$root;Data=$Record;Key=$Key}
    foreach ($n in 'Main','Detail','Tick','Badge','Pill','Folder') { $r[$n]=$root.FindName($n) }
    $r.Main.Text=$Name
    $r.Detail.Text=$Note
    $r.Folder.Text=Get-TgFolderName $Key $state.Names
    $root.ToolTip=$Name+[Environment]::NewLine+$Note+[Environment]::NewLine+'downloads\'+$r.Folder.Text
    if ($Job) {
        $r.Tick.Visibility='Collapsed'
        $root.Child.ColumnDefinitions[0].Width='1'
        Set-Badge $r '排队中'
        [void]$ui.Jobs.Children.Add($root)
    } else {
        $r.Tick.IsChecked=$Checked
        $r.Tick.Tag=$Pending.IsPresent
        $r.Tick.Add_Click({ param($sender,$e) Update-RowChoice $sender })
        $root.Tag=$r.Tick
        $root.Cursor='Hand'
        $root.Add_MouseLeftButtonUp({
            param($sender,$e)
            if (!$state.Busy -and !$e.Handled) { $sender.Tag.IsChecked=!$sender.Tag.IsChecked; Update-RowChoice $sender.Tag }
        })
        $root.Add_MouseEnter({param($sender,$e) $sender.Background='#F5F9FF'})
        $root.Add_MouseLeave({param($sender,$e) $sender.Background='White'})
        if ($Pending) {
            $scope=if (!$Record.Url) { '附件' } elseif ($Record.Album) { '含相册' } else { '单条' }
            Set-Badge $r $scope
            [void]$ui.PendingRows.Children.Add($root)
        } else {
            Set-Badge $r '待选择'
            [void]$ui.Rows.Children.Add($root)
        }
    }
    return $r
}
function Update-RowChoice($Tick) {
    if ($Tick.Tag) { Update-BatchSummary }
    else { $state.Outcome=$false; Update-Actions }
}
function Get-VisibleRows {
    foreach ($r in $state.Rows) { if ($r.Root.Visibility -eq 'Visible') { $r } }
}
function Get-CheckedRows {
    foreach ($r in $state.Rows) { if ($r.Root.Visibility -eq 'Visible' -and $r.Tick.IsChecked) { $r } }
}
function Update-Actions {
    $idle=!$state.Busy
    $work=$state.Page -in 'Links','Peer','Thread'
    $visible=0; $selected=0; $hidden=0
    foreach ($r in $state.Rows) {
        if ($r.Root.Visibility -eq 'Visible') {
            $visible++
            if ($r.Tick.IsChecked) { $selected++ }
        } elseif ($r.Tick.IsChecked) { $hidden++ }
        if ($r.Badge.Text -in '待选择','已选择') {
            if ($r.Tick.IsChecked -and $r.Badge.Text -ne '已选择') { Set-Badge $r '已选择' }
            if (!$r.Tick.IsChecked -and $r.Badge.Text -ne '待选择') { Set-Badge $r '待选择' }
        }
    }
    $ui.RowCount.Text=if ($visible -eq $state.Rows.Count) { "$visible" } else { "$visible / $($state.Rows.Count)" }
    $ui.GoText.Text=if ($selected) { "下载勾选项  ($selected)" } else { '下载勾选项' }
    $ui.Go.IsEnabled=$idle -and ($selected -gt 0)
    $ui.AddBatch.IsEnabled=$ui.Go.IsEnabled
    $batch=$state.Page -eq 'Batch'
    $ui.Folders.IsEnabled=$idle -and $(if ($batch) { $state.Basket.Count -gt 0 } else { $state.Rows.Count -gt 0 })
    $ui.WorkPage.IsEnabled=$ui.SettingsPage.IsEnabled=$ui.BatchPage.IsEnabled=$idle
    foreach ($n in 'NavLinks','NavPeer','NavThread','NavSettings','NavBatch') {
        $ui[$n].IsEnabled=$idle -or ($n -eq ('Nav'+$state.Source))
    }
    foreach ($n in 'SelectAll','SelectNone','Invert','Video','Images') { $ui[$n].IsEnabled=$idle -and ($visible -gt 0) }
    $ui.Filter.IsEnabled=($state.Rows.Count -gt 0)
    $ui.Retry.IsEnabled=$idle -and (@($state.History | Where-Object { $_.Status -eq '失败' }).Count -gt 0)
    $ui.ClearJobs.IsEnabled=$idle -and $state.History.Count -gt 0
    $ui.ResumeStopped.IsEnabled=$idle -and (@($state.History | Where-Object { $_.Status -eq '已停止' }).Count -gt 0)
    Set-Visible $ui.Folders ($work -or $batch)
    Set-Visible $ui.AddBatch ($idle -and $work)
    Set-Visible $ui.RunBatch ($idle -and $batch)
    Set-Visible $ui.Stop $state.Busy
    Set-Visible $ui.Progress $state.Busy
    Set-Visible $ui.Go ($idle -and $work)
    Set-Visible $ui.Info $idle
    Set-Visible $ui.GoBack ($idle -and !$work -and !$batch)
    Set-Visible $ui.Empty ($visible -eq 0)
    Set-Visible $ui.Video ($state.Source -ne 'Links')
    Set-Visible $ui.Images ($state.Source -ne 'Links')
    $single=$state.Source -eq 'Links' -and $state.Rows.Count -eq 1 -and $visible -eq 1
    Set-Visible $ui.LinkTools $single
    Set-Visible $ui.LinkHelp (!$single)
    Set-Visible $ui.LinkCount (!$single)
    if ($idle -and $work -and $state.Rows.Count -and !$state.Outcome) {
        $info=if ($hidden) { "已隐藏 $hidden 个勾选项，本次仅下载当前筛选中勾选的项目。" }
              elseif ($state.Preview) { "保存到 downloads\$(Get-TgFolderName $state.Preview.SourceKey $state.Names)" }
              else { '按来源归档到 downloads，可在「文件夹命名」设置中文名称。' }
        Set-Notice "已选择 $selected 项  ·  当前显示 $visible 项" $info
    }
}
function Update-Filter {
    if ($state.Editing) { return }
    $state.Outcome=$false
    $s=$ui.Filter.Text.Trim()
    foreach ($r in $state.Rows) {
        $haystack=$r.Main.Text+' '+$r.Detail.Text+' '+$r.Folder.Text
        Set-Visible $r.Root ($haystack.IndexOf($s,[StringComparison]::OrdinalIgnoreCase) -ge 0)
    }
    if ($s) { $ui.EmptyTitle.Text='未找到匹配项'; $ui.EmptyHint.Text='清空筛选条件可查看全部结果' }
    $ui.Scroll.ScrollToHome()
    Update-Actions
}
function Reset-List {
    $state.Preview=$null
    Set-Visible $ui.Earlier $false
    Set-Visible $ui.ReadComments $false
    $state.Outcome=$false
    $state.Rows=@()
    $ui.Rows.Children.Clear()
    $ui.Filter.Clear()
    $ui.Scroll.ScrollToHome()
}
function Reset-Lookup {
    if ($state.Editing -or $state.Source -notin 'Peer','Thread') { return }
    Reset-List
    $one=$state.Source -eq 'Thread' -and $ui.Mode.SelectedIndex -eq 1
    $saved=$state.Source -eq 'Peer' -and $ui.Mode.SelectedIndex -eq 1
    $anchor=$state.Source -eq 'Peer' -and $ui.Mode.SelectedIndex -eq 2
    $post=$state.Source -eq 'Thread' -and $ui.Mode.SelectedIndex -eq 3
    $fixed=$one -or $post -or $anchor
    if ($state.Source -eq 'Peer') {
        $ui.Target.Tag=if ($anchor) { '粘贴起点消息链接' } else { '群组、频道或机器人的 @用户名，或聊天数字 ID' }
    }
    $ui.Target.IsEnabled=$ui.Paste.IsEnabled=!$saved
    $period=@($periods.Keys)[$ui.Period.SelectedIndex]
    Set-Visible $ui.Period (!$fixed)
    Set-Visible $ui.CountBox (!$one -and !$post)
    Set-Visible $ui.Until (!$fixed -and $period -eq 'id')
    Set-Visible $ui.Dates (!$fixed -and $period -eq 'custom')
    Set-Visible $ui.PeriodHint ($fixed -or $period -notin 'id','custom')
    $ui.PeriodHint.Text=if ($one) { '仅查询链接指定的那一条评论' }
        elseif ($post) { '只查本帖评论 · 最多 3 页，每页 100 条 · 30 秒超时' }
        elseif ($anchor) { '从链接指向的消息向前取，包含这条消息' }
        elseif ($period -eq 'last') { '从最新一条消息向前查找' }
        elseif ($period -notin 'id','custom') { (Get-TgDateWindow $period).Label+'  ·  本地时间' }
    $ui.EmptyTitle.Text='查询后在这里选择附件'
    $ui.EmptyHint.Text='仅查询指定的聊天，不会遍历群组或自动刷新'
    $ui.LookupHint.Text=if ($one) { '只取指定评论，不查询其他回复。' }
        elseif ($post) { '勾选「附带正文」可查看和保存文字评论。' }
        elseif ($anchor) { '按消息条数查询，缺号不占名额。' }
        elseif ($period -eq 'id') { '从该 ID 向前取连续编号，缺号不补。' }
        elseif ($period -eq 'last') { '文字也计入上限，不会自动翻页找满视频。' }
        else { '包含起止当天，从结束日期倒序取一页，最多 100 条。' }
    $hint=if ($saved) { '仅获取自己的收藏夹，忽略上方聊天输入框。' }
        elseif ($state.Source -eq 'Peer') { '只查询指定聊天，不向机器人发送消息。' }
        else { '只查询指定的帖子评论或话题。' }
    Set-Notice '点击「查询媒体」获取附件' $hint
    Update-Actions
}
function Save-LinkSelection {
    if ($state.Source -eq 'Links' -and $state.Rows.Count) {
        $state.LinkChoices=@{}
        foreach ($r in $state.Rows) { $state.LinkChoices[$r.Data.Url]=$r.Tick.IsChecked }
    }
}
function Update-Links {
    if ($state.Editing -or $state.Source -ne 'Links') { return }
    Save-LinkSelection
    if (!$ui.Links.Text.Trim()) { $state.LinkChoices=@{} }
    $before=$state.LinkChoices
    Reset-List
    $ui.LinkCount.Text="最多 $TgMaxLinks 条"
    $ui.EmptyTitle.Text='等待添加消息'
    $ui.EmptyHint.Text='粘贴链接后，先核对保存位置，再开始下载'
    Set-Notice '准备就绪' '要按日期或最近条数获取视频？请打开「聊天与机器人」。'
    if ($ui.Links.Text.Trim()) {
        try {
            $plan=@(Get-TgDirectPlan $ui.Links.Text $ui.Album.IsChecked)
            $ui.LinkCount.Text="已去重  ·  $($plan.Count) / $TgMaxLinks"
            foreach ($entry in $plan) {
                $scope=if ($entry.Album) { '包含同一相册' } else { '仅此消息' }
                $checked= !$before.ContainsKey($entry.Url) -or $before[$entry.Url]
                $state.Rows+=New-DisplayRow $entry $entry.Url ($entry.SourceKey+'   ·   '+$scope) $entry.SourceKey $checked
            }
        } catch {
            $ui.EmptyTitle.Text='请检查输入内容'
            $ui.EmptyHint.Text='每条消息需要独立链接，暂未提交任何下载'
            Set-Notice $_.Exception.Message '可复制 Telegram 消息链接或切换到其他来源。' '#B33B36'
        }
    }
    Update-Actions
}
function Start-LinkLookup([string]$Action) {
    if ($state.Busy -or $state.Page -ne 'Links' -or $state.Rows.Count -ne 1) { return }
    try {
        if (![IO.File]::Exists($queryPath)) { throw '按链接查询需要 TG.Query.exe，请先运行 Build-Query.ps1。' }
        $item=ConvertFrom-TgLink $state.Rows[0].Data.Url
        $comments=$Action -eq 'PostComments'
        $anchor=$Action -eq 'AnchorImages'
        if ($comments) { Set-Page Thread } else { Set-Page Peer }
        $ui.Mode.SelectedIndex=if ($comments) { 3 } elseif ($anchor) { 2 } else { 0 }
        $ui.Target.Text=if ($comments -or $anchor) { $item.Link } else { $item.Peer }
        $ui['Count'].Text=[string]$TgMaxCount
        $ui.WithContent.IsChecked=$comments
        $ui.AutoPick.SelectedIndex=if ($comments) { 3 } else { 2 }
        Start-Preview
    } catch { Show-Failure $_.Exception.Message }
}
function Show-Preview($Query) {
    $p=Read-TgPreview $Query $state.Temp
    $post=$Query.Mode -eq 'post'
    if ($Query.Page -gt 1 -and !$p.Total) {
        Set-Visible $ui.Earlier $false
        $ui.LookupHint.Text=if ($post) { "已收集 $($state.Preview.Total) 条评论，未返回更早内容。" } else { '本次没有取到更早的消息，保留上一页。' }
        return
    }
    $newMedia=$p.Media
    if ($post -and $Query.BatchPage -gt 1) {
        $p=Join-TgCommentPage $state.Preview $p
    } elseif ($Query.Page -gt 1) { Reset-List }
    $state.Preview=$p
    foreach ($m in $newMedia) {
        $note=(@("ID $($m.Id)",$m.Date,$m.Note) | Where-Object { $_ }) -join '   ·   '
        $check=switch ($ui.AutoPick.SelectedIndex) {
            1 { $m.Name -match $TgVideoPattern }
            2 { $m.Name -match $TgImagePattern }
            3 { $true }
            default { $false }
        }
        $state.Rows+=New-DisplayRow $m $m.Name $note $p.SourceKey $check
    }
    $ui.ListTitle.Text="附件清单"
    $canPage=$Query.Bounded -and !$Query.Hi -and $p.Oldest -gt 1
    Set-Visible $ui.Earlier $canPage
    $ui.Earlier.Content=if ($post) { '更早一批' } else { '更早一页' }
    $ui.Earlier.ToolTip=if ($post) { '再取最多 300 条，会替换当前批次。请先导出正文并下载或加入批量。' } else { '再取一页，会替换当前预览。请先把需要的附件加入批量。' }
    Set-Visible $ui.ReadComments ($p.Comments.Count -gt 0)
    $tail=if ($canPage -and $p.Total -ge $Query.Count) { '已达上限，可能还有更早消息' }
          elseif ($canPage) { '翻页前请先加入批量' }
          else { '可按文件名或消息 ID 筛选' }
    $ui.LookupHint.Text="第 $($Query.Page) 页 · $($p.Total) 条消息 · $($p.Media.Count) 个附件 · $tail"
    if ($post) {
        $ui.LookupHint.Text="$($p.Total) 条评论 · $($p.Media.Count) 个附件"
        if ($canPage -and $Query.BatchPage -ge $TgCommentPages) { $ui.LookupHint.Text+=' · 可能还有更早内容' }
    }
    Add-LogLine "$($p.Label) · 返回 $($p.Total) 条消息，$($p.Media.Count) 个附件"
    if (!$p.Media.Count) {
        $ui.EmptyTitle.Text='本次范围内没有可识别的附件'
        $ui.EmptyHint.Text='请检查聊天或消息范围，不会自动向前查询'
        Set-Notice '没有找到附件' '网页播放器和菜单按钮可能没有实际视频附件。'
        if ($p.Comments.Count) {
            $ui.EmptyTitle.Text="收集到 $($p.Comments.Count) 条评论，暂无可下载附件"
            $ui.EmptyHint.Text='点击「查看评论」阅读或保存正文。'
            Set-Notice '评论已就绪' '正文可以另存为 TXT。'
        }
    }
}
# These are the Markdown constructs used in the bundled guide. Content is
# rendered as WPF text, never parsed as XAML or executed as PowerShell.
function Initialize-Guide {
    try {
        $path=Join-Path $PSScriptRoot 'TG-使用与消息类型.md'
        $sections=[ordered]@{}
        $topic=''; $inTable=$false
        foreach ($line in [IO.File]::ReadAllLines($path)) {
            if ($line -match '^## (.+)') {
                $topic=$Matches[1].Trim()
                $inTable=$false
                $sections[$topic]=@()
                continue
            }
            if (!$topic -or !$line.Trim()) { continue }
            $s=$line.Trim()
            if ($s.StartsWith('|')) {
                if ($s -match '^\|[\s\-:|]+$') { continue }
                if (!$inTable) { $inTable=$true; continue }
                $cells=$s.Trim('|').Split('|')
                $s='**'+$cells[0].Trim().Replace('`','')+'**'+[Environment]::NewLine+($cells[1..($cells.Length-1)].Trim() -join '　')
            } else { $inTable=$false }
            $sections[$topic]+=($s -replace '^- ','')
        }
        if (!$sections.Count) { throw '未找到说明章节。' }
        $state.Guide=$sections
        $state.Topic=@($sections.Keys)[0]
        $ui.HelpTopics.Children.Clear()
        foreach ($title in $sections.Keys) {
            $b=[Windows.Controls.Button]::new()
            $b.Content=$title
            $b.Height=38
            $b.Margin='0,2'
            $b.HorizontalContentAlignment='Left'
            $b.Add_Click({
                param($sender,$e)
                $state.Topic=$sender.Content
                if ($ui.HelpSearch.Text) { $ui.HelpSearch.Clear() } else { Update-Guide }
            })
            [void]$ui.HelpTopics.Children.Add($b)
        }
        Update-Guide
    } catch {
        $state.Guide=$null
        $ui.HelpBody.Children.Clear()
        Add-HelpText '说明暂时无法显示' '' -Heading
        Add-HelpText '请将 TG-使用与消息类型.md 放在 TG.cmd 旁边，再次点击使用说明。' ''
        Add-LogLine $_.Exception.Message
    }
}
function Add-HelpText([string]$Line,[string]$Term,[switch]$Heading) {
    $block=[Windows.Controls.TextBlock]::new()
    $block.TextWrapping='Wrap'
    $block.TextTrimming='None'
    $block.LineHeight=25
    $block.Margin='0,3,0,10'
    $block.Foreground='#364E6A'
    if ($Heading) {
        $block.FontSize=18; $block.FontWeight='Bold'; $block.Foreground='#183358'
    }
    $pattern='(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\([^)]+\))'
    foreach ($piece in [regex]::Split($Line,$pattern)) {
        if (!$piece) { continue }
        $value=$piece; $url=''; $kind=''
        if ($piece.StartsWith('**')) { $value=$piece.Trim('*'); $kind='bold' }
        elseif ($piece.StartsWith('`')) { $value=$piece.Trim('`'); $kind='code' }
        elseif ($piece -match '^\[(.+?)\]\((.+)\)$') {
            $value=$Matches[1]; $href=$Matches[2]
            if ($href -match '^https://(core\.telegram\.org|github\.com|docs\.iyear\.me)/') { $url=$href }
        }
        $parts=if ($Term) { [regex]::Split($value,'(?i)('+[regex]::Escape($Term)+')') } else { $value }
        foreach ($part in $parts) {
            if (!$part) { continue }
            $run=[Windows.Documents.Run]::new($part)
            if ($kind -eq 'bold') { $run.FontWeight='Bold'; $run.Foreground='#193653' }
            if ($kind -eq 'code') { $run.Foreground='#2356A3'; $run.Background='#F0F5FC' }
            if ($Term -and $part -eq $Term) { $run.Background='#FFE69C' }
            if ($url) {
                $link=[Windows.Documents.Hyperlink]::new($run)
                $link.NavigateUri=[uri]$url
                $link.ToolTip=$url
                $link.Add_Click({
                    param($sender,$e)
                    try { Start-Process -FilePath $sender.NavigateUri.AbsoluteUri }
                    catch { Show-Failure '无法打开参考链接。' }
                    $e.Handled=$true
                })
                $block.Inlines.Add($link)
            } else { $block.Inlines.Add($run) }
        }
    }
    [void]$ui.HelpBody.Children.Add($block)
}
function Update-Guide {
    if (!$state.Guide) { return }
    $term=$ui.HelpSearch.Text.Trim()
    $ui.HelpBody.Children.Clear()
    $ui.ClearHelp.IsEnabled=($ui.HelpSearch.Text.Length -gt 0)
    foreach ($b in $ui.HelpTopics.Children) {
        $active=(!$term -and $b.Content -eq $state.Topic)
        $b.Background=if ($active) { '#E0ECFF' } else { 'Transparent' }
        $b.Foreground=if ($active) { '#164FAF' } else { '#526983' }
        $title=$b.Content
        if (!$active -and !$term) { continue }
        $include=$active -or $title.IndexOf($term,[StringComparison]::OrdinalIgnoreCase) -ge 0
        $lines=@($state.Guide[$title] | Where-Object {
            $include -or ($_ -replace '\[([^\]]+)\]\([^)]+\)','$1' -replace '\*\*|`','').IndexOf($term,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        if (!$lines.Count) { continue }
        Add-HelpText $title $term -Heading
        foreach ($s in $lines) { Add-HelpText $s $term }
    }
    if (!$ui.HelpBody.Children.Count) {
        Add-HelpText '没有找到相关说明' '' -Heading
        Add-HelpText '试试用“评论”“机器人”或“文件夹”等关键词搜索。' ''
    }
    $ui.HelpScroll.ScrollToHome()
}
function Set-Page([string]$Page) {
    if ($state.Busy -and $Page -notin @($state.Source,'Queue','Help')) { return }
    $previous=$state.Page
    $state.Page=$Page
    if ($Page -in 'Links','Peer','Thread','Batch') { $state.DownloadPage=$Page }
    if ($previous -eq 'Batch' -and $Page -ne 'Batch') {
        $state.Pending=@()
        $ui.PendingRows.Children.Clear()
    }
    $ui.Heading.Text=$pages[$Page][0]; $ui.Subheading.Text=$pages[$Page][1]
    foreach ($key in $pages.Keys) {
        $btn=$ui['Nav'+$key]
        $btn.Background=if ($key -eq $Page) { '#2659AC' } else { 'Transparent' }
        $btn.Foreground=if ($key -eq $Page) { 'White' } else { '#C0CDE2' }
    }
    Set-Visible $ui.WorkPage ($Page -in 'Links','Peer','Thread')
    Set-Visible $ui.QueuePage ($Page -eq 'Queue')
    Set-Visible $ui.SettingsPage ($Page -eq 'Settings')
    Set-Visible $ui.HelpPage ($Page -eq 'Help')
    Set-Visible $ui.BatchPage ($Page -eq 'Batch')
    if ($Page -eq 'Batch') {
        Show-BatchRows
        return
    }
    if ($Page -eq 'Help') {
        if ($previous -ne 'Help') { $state.HelpFrom=$previous }
        if (!$state.Busy) { Set-Notice '离线使用说明' '点击章节切换内容，返回下载后保留原来的勾选。' }
        if (!$state.Guide) { Initialize-Guide }
        Update-Actions
        return
    }
    if ($Page -in 'Links','Peer','Thread' -and $Page -ne $state.Source) {
        $state.Editing=$true
        try {
            Save-LinkSelection
            if ($state.Source -in 'Peer','Thread') { $state.Drafts[$state.Source]=@{Text=$ui.Target.Text;Mode=$ui.Mode.SelectedIndex} }
            $state.Source=$Page
            Reset-List
            Set-Visible $ui.LinkForm ($Page -eq 'Links')
            Set-Visible $ui.LookupForm ($Page -ne 'Links')
            $ui.ListTitle.Text=if ($Page -eq 'Links') { '下载清单' } else { '附件清单' }
            $ui.ColTitle.Text=if ($Page -eq 'Links') { '消息 / 范围' } else { '文件名 / 消息信息' }
            if ($Page -ne 'Links') {
                $ui.Mode.Items.Clear()
                $modes=if ($Page -eq 'Peer') { '指定聊天'; '我的收藏夹'; '从链接这条消息向前' } else { '评论或话题内的回复'; '仅链接中的这条评论'; '将链接作为话题入口'; '收集本帖评论' }
                foreach ($label in $modes) { [void]$ui.Mode.Items.Add($label) }
                $ui.Target.Tag=if ($Page -eq 'Peer') { '群组、频道或机器人的 @用户名，或聊天数字 ID' } else { '粘贴帖子、评论或话题链接' }
                $ui.Target.Text=[string]$state.Drafts[$Page].Text
                $ui.Mode.SelectedIndex=[int]$state.Drafts[$Page].Mode
                $ui.WithContent.IsChecked=$false
                $ui.AutoPick.SelectedIndex=0
                $ui.Period.SelectedIndex=0
                $ui.Until.Clear()
                $ui['Count'].Text=[string]$state.Options.Count
            }
        } finally { $state.Editing=$false }
        if ($Page -eq 'Links') { Update-Links } else { Reset-Lookup }
    } elseif (!$state.Busy) {
        if ($Page -eq 'Settings') {
            if ($previous -ne 'Help' -or $state.HelpFrom -ne 'Settings') { Show-Options $state.Options }
            Set-Notice '偏好保存在本机' '修改后请点击保存设置。'
        } elseif ($Page -eq 'Queue') {
            Set-Notice '传输记录仅本次有效' '按 tdl 任务统计，已处理包含跳过的文件，不扫描下载目录。'
        } elseif (!$state.Rows.Count) {
            Set-Notice '准备就绪' '查询或下载只在你点击按钮后执行。'
        } else { $state.Outcome=$false }
    }
    Update-Actions
}

function Show-Options($Options) {
    foreach ($k in 'Proxy','Threads','Limit') { $ui[$k].Text=[string]$Options[$k] }
    $ui.DefaultCount.Text=[string]$Options.Count
}
function Get-OptionNumber([string]$Text,[int]$Max,[string]$Label) {
    if ($Text -notmatch '^[1-9][0-9]{0,2}$' -or [int]$Text -gt $Max) { throw "$Label 需要填写 1 至 $Max 的整数。" }
    return [int]$Text
}
function Read-Options($Data) {
    $address=([string]$Data.Proxy).Trim()
    if ($address -and ($address -notmatch '^[a-z][a-z0-9+.-]*://[^\s"\\]+$' -or !([uri]$address).Host)) { throw '请填写完整的代理地址，或留空直连。' }
    return @{
        Proxy=$address
        Threads=(Get-OptionNumber $Data.Threads 256 '线程数')
        Limit=(Get-OptionNumber $Data.Limit 256 '并发数')
        Count=(Get-OptionNumber $Data.Count $TgMaxCount '默认查询条数')
    }
}
function Save-Options {
    try {
        $options=Read-Options @{Proxy=$ui.Proxy.Text;Threads=$ui.Threads.Text;Limit=$ui.Limit.Text;Count=$ui.DefaultCount.Text}
        $copy=$options.Clone()
        $privacy=$copy.Proxy -and $copy.Proxy -notmatch '^[a-zA-Z0-9+.-]+://([a-zA-Z0-9._-]+|\[[a-fA-F0-9:]+\])(:[0-9]+)?/?$'
        if ($privacy) { $copy.Proxy='http://127.0.0.1:7890' }
        $path=$settingsPath+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
        try {
            [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $copy),[Text.UTF8Encoding]::new($false))
            if ([IO.File]::Exists($settingsPath)) { [IO.File]::Replace($path,$settingsPath,[NullString]::Value) }
            else { [IO.File]::Move($path,$settingsPath) }
        } finally { [IO.File]::Delete($path) }
        if ($options.Count -ne $state.Options.Count -and $state.Source -ne 'Links') { $ui['Count'].Text=[string]$options.Count }
        $state.Options=$options
        if ($privacy) { Set-Notice '传输偏好已保存，当前代理只在本次生效' '下次启动将使用默认代理，不会保存凭据。' }
        else { Set-Notice '偏好已保存' '下一个任务将使用新设置。' '#08785D' }
    } catch { Show-Failure $_.Exception.Message }
}
function Open-FolderEditor {
    $rows=if ($state.Page -eq 'Batch') { $state.Pending } else { $state.Rows }
    if ($state.Busy -or !$rows) { return }
    $ui.Which.Items.Clear()
    foreach ($key in @($rows | ForEach-Object { $_.Key } | Select-Object -Unique)) { [void]$ui.Which.Items.Add($key) }
    $ui.Which.SelectedIndex=0
    $ui.FolderHint.Text='同名来源会合并保存。更名只影响今后的下载，不移动原有文件。'
    $ui.FolderHint.Foreground='#637389'
    Set-Visible $ui.NameDialog $true
    [void]$ui.FolderField.Focus()
    $ui.FolderField.SelectAll()
}
function Save-FolderEditor {
    try {
        $key=[string]$ui.Which.SelectedItem
        $state.Names=Save-TgFolderName $folderConfig $state.Names $key $ui.FolderField.Text
        foreach ($r in $state.Rows) {
            $r.Folder.Text=Get-TgFolderName $r.Key $state.Names
            $r.Root.ToolTip=$r.Main.Text+[Environment]::NewLine+$r.Detail.Text+[Environment]::NewLine+'downloads\'+$r.Folder.Text
        }
        Set-Visible $ui.NameDialog $false
        Update-Filter
        if ($state.Page -eq 'Batch') { Show-BatchRows }
        Set-Notice '归档设置已保存' "$key  →  downloads\$(Get-TgFolderName $key $state.Names)" '#08785D'
    } catch { $ui.FolderHint.Foreground='#B3342F'; $ui.FolderHint.Text=$_.Exception.Message }
}
function Update-BatchSummary {
    if ($state.BatchEditing -or $state.Page -ne 'Batch') { return }
    $shown=0; $selected=0; $hidden=0
    $sources=@{}
    foreach ($row in $state.Pending) {
        $row.Data.Checked=[bool]$row.Tick.IsChecked
        if ($row.Root.Visibility -eq 'Visible') {
            $shown++
            if ($row.Data.Checked) { $selected++; $sources[$row.Key]=$true }
        } elseif ($row.Data.Checked) { $hidden++ }
    }
    $n=$state.Basket.Count
    $ui.BatchCapacity.Text="$n / $TgBatchLimit 项"
    $ui.BatchTitle.Text="待下载  ·  $shown 项"
    $ui.BatchCount.Text=if ($n) { "$n" } else { '' }
    $ui.BatchAll.IsEnabled=$ui.BatchNone.IsEnabled=$ui.BatchInvert.IsEnabled=$shown -gt 0
    $ui.BatchRemove.IsEnabled=$selected -gt 0
    Set-Visible $ui.BatchUndo ($state.BatchUndo.Count -gt 0)
    $draft=$ui.BatchInput.Text.Trim().Length -gt 0
    $ui.RunBatch.Content="批量下载  ($selected)"
    $ui.RunBatch.IsEnabled=($selected -gt 0 -and !$draft -and !$state.Busy)
    $ui.BatchImport.IsEnabled=$draft
    Set-Visible $ui.BatchEmpty ($shown -eq 0)
    $ui.BatchEmptyTitle.Text=if ($n) { '没有匹配的项目' } else { '从多个来源收集到这里' }
    $ui.BatchEmptyHint.Text=if ($n) { '清空筛选即可查看整个清单' } else { '在上方粘贴链接，或在来源页点击「加入批量」' }
    if ($draft) { Set-Notice '输入框中的链接尚未加入' '请先点击「加入清单」，或清空输入框。'; return }
    $note=if ($hidden) { "已隐藏 $hidden 个勾选项，本次只处理当前显示的勾选项。" }
          else { '已提交的项目移到传输任务，未选项保留在这里。' }
    Set-Notice "已选 $selected 项  ·  $($sources.Count) 个来源" $note
}
function Filter-Batch {
    if ($state.BatchEditing -or $state.Page -ne 'Batch') { return }
    $text=$ui.BatchFilter.Text.Trim()
    foreach ($row in $state.Pending) {
        $all=$row.Main.Text+' '+$row.Detail.Text+' '+$row.Folder.Text
        Set-Visible $row.Root ($all.IndexOf($text,[StringComparison]::OrdinalIgnoreCase) -ge 0)
    }
    $ui.BatchScroll.ScrollToHome()
    Update-BatchSummary
}
function Show-BatchRows {
    $state.BatchEditing=$true
    try {
        $ui.PendingRows.Children.Clear()
        $state.Pending=@(foreach ($item in $state.Basket) {
            $note=if ($item.Url) { $item.Key } else { "$($item.Key)   ·   消息 $($item.Id)" }
            New-DisplayRow $item $item.Label $note $item.Key $item.Checked -Pending
        })
    } finally { $state.BatchEditing=$false }
    Filter-Batch
    Update-Actions
}
function Add-ToBatch {
    if ($state.Busy) { return }
    try {
        if ($state.Page -eq 'Batch') {
            $incoming=@(Get-TgBatchLinks $ui.BatchInput.Text $ui.BatchAlbum.IsChecked)
        } elseif ($state.Page -eq $state.Source) {
            $incoming=@(foreach ($row in @(Get-CheckedRows)) {
                if ($state.Source -eq 'Links') { New-TgBatchLink $row.Data }
                else { New-TgBatchMedia $state.Preview $row.Data }
            })
        } else { return }
        if (!$incoming.Count) { return }
        $result=Merge-TgBatch $state.Basket $incoming
        $state.Basket=$result.Items
        if ($result.Added -or $result.Narrowed) { $state.BatchUndo=@() }
        $ui.BatchCount.Text=[string]$state.Basket.Count
        $ui.BatchFilter.Clear()
        if ($state.Page -eq 'Batch') {
            $ui.BatchInput.Clear()
            $ui.BatchAlbum.IsChecked=$false
            Show-BatchRows
        }
        $note=if ($result.Narrowed) { "$($result.Narrowed) 项范围冲突，已保留单条下载。" }
              elseif ($state.Page -eq 'Batch') { '可继续添加，或核对下方的勾选项和保存文件夹后下载。' }
              else { '打开左侧「批量下载」核对后再开始。' }
        Set-Notice "新增 $($result.Added) 项，重复 $($result.Repeated) 项  ·  清单共 $($state.Basket.Count) 项" $note '#08785D'
    } catch { Set-Notice $_.Exception.Message '已保留原清单，请检查后重试。' '#B33B36' }
}
function Set-BatchChoice([string]$Action) {
    if ($state.Busy -or $state.Page -ne 'Batch') { return }
    foreach ($row in $state.Pending) {
        if ($row.Root.Visibility -ne 'Visible') { continue }
        $row.Tick.IsChecked=switch ($Action) {
            'BatchAll' { $true }
            'BatchInvert' { !$row.Tick.IsChecked }
            'BatchNone' { $false }
        }
    }
    Update-BatchSummary
}
function Undo-BatchRemoval {
    if ($state.Busy -or $state.Page -ne 'Batch' -or !$state.BatchUndo.Count) { return }
    $state.Basket=$state.BatchUndo
    $state.BatchUndo=@()
    Show-BatchRows
}
function Invoke-BatchSelection([switch]$Remove) {
    if ($state.Busy -or $state.Page -ne 'Batch') { return }
    if (!$Remove -and $ui.BatchInput.Text.Trim()) { Update-BatchSummary; return }
    $selected=@(); $keep=@()
    foreach ($row in $state.Pending) {
        if ($row.Tick.IsChecked -and $row.Root.Visibility -eq 'Visible') { $selected+=$row.Data }
        else { $keep+=$row.Data }
    }
    if (!$selected.Count) { return }
    if ($Remove) {
        $state.BatchUndo=$state.Basket
        $state.Basket=$keep
        Show-BatchRows
        Set-Notice "已移除 $($selected.Count) 项" '仅修改本次待下载清单，没有删除任何文件。'
        return
    }
    try {
        $packets=@(Get-TgBatchPackets $selected)
        foreach ($packet in $packets) { Add-DownloadJob -Packet $packet }
        $state.Basket=$keep
        $state.BatchUndo=@()
        $ui.BatchCount.Text=if ($keep.Count) { [string]$keep.Count } else { '' }
        Set-Page 'Queue'
        $ui.BatchFilter.Clear()
        Add-LogLine "批量提交 $($selected.Count) 项，共 $($packets.Count) 个传输任务"
        Start-Batch
    } catch { Stop-Current $_.Exception.Message -ErrorStop }
}
function Update-Stats {
    $n=$state.History.Count
    $bad=@($state.History | Where-Object { $_.Status -eq '失败' }).Count
    $done=@($state.History | Where-Object { $_.Status -eq '已处理' }).Count
    $ui.Stats.Text="本次 $n 项   ·   已处理 $done   ·   失败 $bad"
    $ui.Retry.ToolTip="每次重试最早的 $TgMaxLinks 个失败任务，沿用原目录。"
    $ui.ResumeStopped.ToolTip="每次重新提交最早的 $TgMaxLinks 个已停止任务，沿用原目录。"
    $ui.JobCount.Text=if ($n) {"$n"} else {''}
    Set-Visible $ui.NoJobs ($n -eq 0)
}
function Set-JobState($Job,[string]$Value,[switch]$Defer) {
    if (!$Job -or $Job.Query) { return }
    $Job.Status=$Value
    Set-Badge $Job.View $Value
    foreach ($r in $state.Rows) {
        if ($r.TaskId -eq $Job.Id) { Set-Badge $r $Value }
    }
    if (!$Defer) { Update-Stats }
}
function Add-DownloadJob([array]$Rows,$Packet) {
    $r=if ($Packet) { $Packet } else { $Rows[0] }
    $folder=Get-TgFolderName $r.Key $state.Names
    $dest=[IO.Path]::Combine($PSScriptRoot,'downloads',$folder)
    $task=@{Id=[guid]::NewGuid();Key=$r.Key;Folder=$folder;Dest=$dest;Status='排队中';Attempts=0;Album=$false}
    if ($Packet) {
        $task.Label=$Packet.Label
        $task.Link=$Packet.Link
        $task.Album=[bool]$Packet.Album
        $task.Selection=$Packet.Selection
    } elseif ($state.Source -eq 'Links') {
        $task.Link=$r.Data.Url
        $task.Album=[bool]$r.Data.Album
        $task.Label=$task.Link
    } else {
        # A retry keeps only checked media IDs and names. Captions stay in the current preview.
        $media=@(foreach ($one in $Rows) { [pscustomobject]@{Id=$one.Data.Id;Name=$one.Data.Name} })
        $task.Selection=@{PeerId=$state.Preview.PeerId;Media=$media}
        $task.Label=if ($media.Count -eq 1) { $media[0].Name } else { "$($state.Preview.Label) · $($media.Count) 个附件" }
    }
    foreach ($one in $Rows) { $one.TaskId=$task.Id }
    $task.View=New-DisplayRow $null $task.Label $r.Key $r.Key -Job
    [void]$state.History.Add($task)
    $state.Queue.Enqueue($task)
    Set-JobState $task '排队中' -Defer
}
function New-TempList {
    $state.Temp=[IO.Path]::Combine([IO.Path]::GetTempPath(),'tg-picker-'+[guid]::NewGuid().ToString('N')+'.json')
}
function Clear-TempList {
    if ($state.Temp) {
        [IO.File]::Delete($state.Temp)
        $state.Temp=$null
    }
}
function Set-Idle {
    $timer.Stop()
    $state.Busy=$false
    $state.Current=$state.Starting=$null
    $ui.Clock.Text=''
    $ui.Progress.IsIndeterminate=$false
    Update-Actions
    try { Clear-TempList } catch { Show-Failure "清理临时清单失败，请检查 $($state.Temp)" }
}
function Stop-Current([string]$Reason,[switch]$ErrorStop) {
    $timer.Stop()
    $c=$state.Current
    $job=$state.Starting
    if ($c) {
        $job=$c.Job
        try {
            if (!$c.Process.HasExited) { $c.Process.Kill(); $c.Process.WaitForExit() }
            $c.Process.Dispose()
        } catch { $timer.Start(); Show-Failure $_.Exception.Message; return }
    }
    $value=if ($ErrorStop) { '失败' } else { '已停止' }
    Set-JobState $job $value
    while ($state.Queue.Count) { Set-JobState ($state.Queue.Dequeue()) '已停止' -Defer }
    Update-Stats
    $state.Outcome=$true
    Set-Idle
    Show-Failure $Reason
}
function Start-Next {
    $job=$state.Queue.Dequeue()
    $state.Starting=$job
    $params=@('-t',[string]$state.Options.Threads,'-l',[string]$state.Options.Limit)
    if ($state.Options.Proxy) { $params+=@('--proxy',$state.Options.Proxy) }
    if ($job.Query) {
        New-TempList
        $params+=$job.Query.Args+@('-o',$state.Temp)
        if ($job.Query.Before) { $params+=@('--before-id',"$($job.Query.Before)") }
    } else {
        $job.Attempts++
        $job.View.Detail.Text=(Get-Date -Format 'HH:mm:ss')+"   ·   $($job.Key)   ·   第 $($job.Attempts) 次"
        Set-JobState $job '传输中'
        $params+=@('dl','-d',$job.Dest,'--restart')
        if ($job.Link) { $params+=@('-u',$job.Link) }
        else {
            New-TempList
            $ids=@(foreach ($m in $job.Selection.Media) { $m.Id })
            Write-TgSelection $job.Selection $ids $state.Temp
            $params+=@('-f',$state.Temp)
        }
        # On tdl 0.19.2, skipping all files in a grouped album can block the iterator.
        if ($job.Album) { $params+='--group' } else { $params+='--skip-same' }
        Add-LogLine "保存到 $($job.Dest)"
    }
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.WorkingDirectory=$PSScriptRoot
    if ($job.Query.Bounded) {
        if (![IO.File]::Exists($queryPath)) { throw '此查询需要 TG.Query.exe，请先运行 Build-Query.ps1。' }
        $info.FileName=$queryPath
    } else { $info.FileName=Join-Path $PSScriptRoot 'tdl.exe' }
    $info.Arguments=($params | ForEach-Object {
        if ($_ -match '["\r\n]' -or $_.EndsWith('\')) { throw '无效的程序参数。' }
        '"'+$_+'"'
    }) -join ' '
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$info.RedirectStandardError=$true
    $info.StandardOutputEncoding=$info.StandardErrorEncoding=[Text.Encoding]::UTF8
    $proc=[Diagnostics.Process]::Start($info)
    $c=@{Process=$proc;Job=$job;Clock=[Diagnostics.Stopwatch]::StartNew()}
    $state.Current=$c
    $state.Starting=$null
    $proc.StandardInput.Close()
    $c.Out=$proc.StandardOutput.ReadLineAsync()
    $c.Err=$proc.StandardError.ReadLineAsync()
    $ui.Progress.IsIndeterminate=($state.Total -eq 1)
    $ui.Progress.Value=100*$state.Done/$state.Total
    $title=if ($job.Query) { "查询中 · $($job.Label)" } else { "传输 $($state.Done+1) / $($state.Total)  ·  $($job.Label)" }
    Set-Notice $title
    Add-LogLine $title
    $timer.Start()
}
function Start-Batch {
    if (!$state.Queue.Count) { return }
    $state.Failed=$state.Done=0
    $state.Total=$state.Queue.Count
    $state.Busy=$true
    $state.Timer=[Diagnostics.Stopwatch]::StartNew()
    $ui.Clock.Text='00:00'
    Update-Actions
    $ui.JobScroll.ScrollToEnd()
    Start-Next
}
function Start-Preview([switch]$Earlier) {
    if ($state.Busy -or $state.Page -notin 'Peer','Thread') { return }
    try {
        if ($Earlier) {
            $q=New-TgEarlierQuery $state.Preview
            $state.Queue.Enqueue(@{Query=$q;Label="$($q.Label) · 第 $($q.Page) 页 · 最多 $($q.Count) 条"})
            Start-Batch
            return
        }
        Reset-Lookup
        $mode=if ($state.Source -eq 'Peer') { @('peer','saved','anchor')[$ui.Mode.SelectedIndex] }
              else { @('replies','comment','topic','post')[$ui.Mode.SelectedIndex] }
        $amount=if ($mode -eq 'comment') { 1 } elseif ($mode -eq 'post') { $TgMaxCount } else { Get-OptionNumber $ui['Count'].Text $TgMaxCount '查询条数' }
        $period=if ($mode -in 'comment','anchor','post') { 'last' } else { @($periods.Keys)[$ui.Period.SelectedIndex] }
        $until=''
        if ($period -eq 'id') {
            $until=$ui.Until.Text.Trim()
            if (!$until) { throw '请填写截止消息 ID。' }
            $period='last'
        }
        $bounded=[IO.File]::Exists($queryPath)
        $q=New-TgQuery $mode $ui.Target.Text $amount $until $ui.WithContent.IsChecked -Period $period -FromDay $ui.FromDay.SelectedDate -ToDay $ui.ToDay.SelectedDate -Bounded:$bounded
        $title=if ($mode -eq 'post') { "$($q.Label) · 第 1 / $TgCommentPages 页" } else { "$($q.Label) · 最多 $($q.Count) 条" }
        $state.Queue.Enqueue(@{Query=$q;Label=$title})
        Start-Batch
    } catch { Stop-Current $_.Exception.Message -ErrorStop }
}
function Start-Download {
    if ($state.Busy -or $state.Page -ne $state.Source) { return }
    try {
        $selected=@(Get-CheckedRows)
        if (!$selected.Count) { return }
        if ($state.Source -eq 'Links') {
            foreach ($r in $selected) { Add-DownloadJob @($r) }
        } elseif ($state.Preview.Query.Mode -eq 'post' -or $selected.Count -gt $TgMaxCount) {
            for ($i=0;$i -lt $selected.Count;$i+=$TgBatchChunk) {
                $end=[Math]::Min($selected.Count,$i+$TgBatchChunk)-1
                Add-DownloadJob $selected[$i..$end]
            }
        } else { Add-DownloadJob $selected }
        Start-Batch
    } catch { Stop-Current $_.Exception.Message -ErrorStop }
}
function Retry-Downloads([string]$Status='失败') {
    if ($state.Busy) { return }
    try {
        foreach ($task in $state.History) {
            if ($task.Status -eq $Status) {
                $state.Queue.Enqueue($task)
                Set-JobState $task '排队中' -Defer
                if ($state.Queue.Count -ge $TgMaxLinks) { break }
            }
        }
        Start-Batch
    } catch { Stop-Current $_.Exception.Message -ErrorStop }
}
function Read-OutputLines($c,$key,$reader) {
    $last=''
    for ($k=0; $k -lt 180 -and $null -ne $c[$key] -and $c[$key].IsCompleted; $k++) {
        $line=$c[$key].GetAwaiter().GetResult()
        if ($null -eq $line) { $c[$key]=$null; break }
        $c[$key]=$reader.ReadLineAsync()
        if (!$line.Trim()) { continue }
        if ($line -match 'FLOOD_WAIT') { $c.Flood=$true }
        if ($key -eq 'Err' -or $line -match 'error|fail|skipped|flood.wait') {
            Add-LogLine $line
        } else { $last=$line }
    }
    if ($last -and !$c.Job.Query) { Add-LogLine $last }
}
function Update-Task {
    $c=$state.Current
    if (!$c) { return }
    $ui.Clock.Text=$state.Timer.Elapsed.ToString('hh\:mm\:ss')
    if ($c.Job.Query -and $state.Timer.Elapsed.TotalSeconds -ge $TgQuerySeconds -and !$c.Process.HasExited) {
        Stop-Current "查询已超过 $TgQuerySeconds 秒，请检查代理或稍后手动重试。"
        return
    }
    Read-OutputLines $c 'Out' $c.Process.StandardOutput
    Read-OutputLines $c 'Err' $c.Process.StandardError
    if (!$c.Process.HasExited -or $null -ne $c.Out -or $null -ne $c.Err) { return }
    $code=$c.Process.ExitCode
    $c.Process.Dispose()
    $state.Current=$null
    if ($c.Job.Query) {
        if ($code -eq 0) {
            $q=$c.Job.Query
            Show-Preview $q
            # Only explicit single-post collection can chain history requests.
            # An empty page leaves the previous preview intact and ends the scan.
            $next=Get-TgCommentContinuation $q $state.Preview $state.Timer.Elapsed.TotalSeconds ([bool]$c.Flood)
            if ($next) {
                Clear-TempList
                $state.Queue.Enqueue(@{Query=$next;Label="$($q.Label) · 第 $($next.BatchPage) / $TgCommentPages 页"})
                Start-Next
                return
            }
            if ($q.Mode -eq 'post' -and ($c.Flood -or $state.Timer.Elapsed.TotalSeconds -ge $TgQuerySeconds)) {
                $state.Outcome=$true
                Set-Notice '遇到限流或达到时间上限，已停止翻页。' '已保留取到的评论。遇到限流请按日志提示等待。' '#B33B36'
            } elseif ($state.Page -in 'Queue','Help') { Set-Notice "查询结束，找到 $($state.Rows.Count) 个附件" '点击「返回下载」核对附件。' }
        }
        else {
            $state.Outcome=$true
            Show-Failure "查询失败（$code），请检查 tdl 登录、聊天权限或代理。"
        }
        Set-Idle
        return
    }
    $state.Done++
    if ($code -ne 0) {
        $state.Failed++
        Set-JobState $c.Job '失败'
        Add-LogLine "任务 $($state.Done) 返回错误 $code"
    } else { Set-JobState $c.Job '已处理' }
    Clear-TempList
    if ($c.Flood -and $code -ne 0) {
        Stop-Current "Telegram 已限流，已停止后续任务。请按日志提示等待后再操作。"
        return
    }
    if ($state.Queue.Count) { Start-Next; return }
    $state.Outcome=$true
    $duration=$ui.Clock.Text
    Set-Idle
    if ($state.Failed) { Show-Failure "$($state.Total) 个任务中有 $($state.Failed) 个失败，可到「传输任务」手动重试。" }
    else { Set-Notice "已处理 $($state.Done) 个任务   ·   用时 $duration" '包含 tdl 跳过的项目。具体输出请查看「传输任务」。' '#08785D' }
}

function Set-Selection([string]$Mode) {
    if ($state.Busy) { return }
    foreach ($r in @(Get-VisibleRows)) {
        $r.Tick.IsChecked=switch ($Mode) {
            'Video' { $r.Data.Name -match $TgVideoPattern }
            'Images' { $r.Data.Name -match $TgImagePattern }
            'Invert' { !$r.Tick.IsChecked }
            'SelectAll' { $true }
            default { $false }
        }
    }
    $state.Outcome=$false
    Update-Actions
}
function Request-Paste {
    try {
        $s=[Windows.Clipboard]::GetText().Trim()
        if (!$s) { return }
        if ($state.Page -eq 'Batch') {
            $text=($ui.BatchInput.Text.Trim()+[Environment]::NewLine+$s).Trim()
            if ($text.Length -gt $ui.BatchInput.MaxLength) { throw '链接过长，请分次粘贴。' }
            $ui.BatchInput.Text=$text
            $ui.BatchInput.ScrollToEnd()
        } elseif ($state.Source -eq 'Links') {
            $ui.Links.Text=($ui.Links.Text.Trim()+[Environment]::NewLine+$s).Trim()
            $ui.Links.ScrollToEnd()
        } else { $ui.Target.Text=$s }
    } catch { Set-Notice '无法追加剪贴板内容。' $_.Exception.Message '#B33B36' }
}
foreach ($key in $pages.Keys) { $ui['Nav'+$key].Add_Click({param($sender,$e) Set-Page $sender.Name.Substring(3) }) }
foreach ($n in 'SelectAll','SelectNone','Invert','Video','Images') { $ui[$n].Add_Click({param($sender,$e) Set-Selection $sender.Name}) }
foreach ($n in 'AnchorImages','RecentImages','PostComments') { $ui[$n].Add_Click({param($sender,$e) Start-LinkLookup $sender.Name}) }
$ui.GoBack.Add_Click({ Set-Page $state.DownloadPage })
$ui.Folders.Add_Click({ Open-FolderEditor })
$ui.Which.Add_SelectionChanged({
    if ($ui.Which.SelectedIndex -ge 0) { $ui.FolderField.Text=Get-TgFolderName $ui.Which.SelectedItem $state.Names }
})
$ui.SaveFolder.Add_Click({ Save-FolderEditor })
$ui.ResetFolder.Add_Click({ $ui.FolderField.Text=$ui.Which.SelectedItem })
$ui.CancelFolder.Add_Click({ Set-Visible $ui.NameDialog $false })
$ui.Save.Add_Click({ Save-Options })
$ui.Defaults.Add_Click({ Show-Options @{Proxy='http://127.0.0.1:7890';Threads=16;Limit=4;Count=30} })
$ui.HelpSearch.Add_TextChanged({ Update-Guide })
$ui.ClearHelp.Add_Click({ $ui.HelpSearch.Clear(); [void]$ui.HelpSearch.Focus() })
$ui.Filter.Add_TextChanged({ Update-Filter })
$ui.Links.Add_TextChanged({ Update-Links })
$ui.Album.Add_Click({ Update-Links })
$ui.ClearLinks.Add_Click({ $ui.Links.Clear() })
$ui.Paste.Add_Click({ Request-Paste })
$ui.Append.Add_Click({ Request-Paste })
$ui.Mode.Add_SelectionChanged({ Reset-Lookup })
$ui.Period.Add_SelectionChanged({ Reset-Lookup })
foreach ($picker in $ui.FromDay,$ui.ToDay) {
    $picker.Add_CalendarOpened({ param($sender,$e) $sender.DisplayDateEnd=[datetime]::Today })
    $picker.Add_SelectedDateChanged({ Reset-Lookup })
}
$ui.AutoPick.Add_SelectionChanged({
    if (!$state.Editing -and $state.Preview) { Set-Selection @('SelectNone','Video','Images','SelectAll')[$ui.AutoPick.SelectedIndex] }
})
$ui.ReadComments.Add_Click({
    try {
        $p=$state.Preview
        $ui.CommentsTitle.Text='评论正文  ·  从早到晚'
        $ui.CommentsText.Text=Format-TgComments $p
        $ui.CommentsText.ScrollToHome()
        $ui.CommentsHint.Text="保存到 downloads\$(Get-TgFolderName $p.SourceKey $state.Names) · 包含本批全部评论"
        $ui.SaveComments.IsEnabled=$true
        Set-Visible $ui.CommentsDialog $true
        [void]$ui.CommentsText.Focus()
    } catch { Show-Failure $_.Exception.Message }
})
$ui.SaveComments.Add_Click({
    try {
        $p=$state.Preview
        $dest=[IO.Path]::Combine($PSScriptRoot,'downloads',(Get-TgFolderName $p.SourceKey $state.Names))
        $name=Save-TgComments $p $dest
        $ui.CommentsHint.Text="已保存 $name"
        $ui.SaveComments.IsEnabled=$false
    } catch { $ui.CommentsHint.Text=$_.Exception.Message }
})
$ui.CloseComments.Add_Click({
    $ui.CommentsText.Clear()
    Set-Visible $ui.CommentsDialog $false
    [void]$ui.ReadComments.Focus()
})
foreach ($n in 'Target','Count','Until') { $ui[$n].Add_TextChanged({ Reset-Lookup }) }
$ui.WithContent.Add_Click({ Reset-Lookup })
$ui.Search.Add_Click({ Start-Preview })
$ui.Earlier.Add_Click({ Start-Preview -Earlier })
$ui.Go.Add_Click({ Start-Download })
$ui.AddBatch.Add_Click({ Add-ToBatch })
$ui.BatchFetch.Add_Click({
    Set-Page Peer
    if (!$state.Preview) { $ui.AutoPick.SelectedIndex=1 }
    if ($ui.Target.IsEnabled) { [void]$ui.Target.Focus() }
})
$ui.BatchPaste.Add_Click({ Request-Paste })
$ui.BatchImport.Add_Click({ Add-ToBatch })
$ui.BatchInput.Add_TextChanged({ Update-BatchSummary })
$ui.BatchFilter.Add_TextChanged({ Filter-Batch })
foreach ($n in 'BatchAll','BatchInvert','BatchNone') { $ui[$n].Add_Click({param($sender,$e) Set-BatchChoice $sender.Name}) }
$ui.BatchRemove.Add_Click({ Invoke-BatchSelection -Remove })
$ui.BatchUndo.Add_Click({ Undo-BatchRemoval })
$ui.RunBatch.Add_Click({ Invoke-BatchSelection })
$ui.ResumeStopped.Add_Click({ Retry-Downloads '已停止' })
$ui.Stop.Add_Click({ Stop-Current '已停止当前操作并取消其余任务。中断下载可能留下部分文件。' })
$ui.Retry.Add_Click({ Retry-Downloads })
$ui.ClearLog.Add_Click({ $ui.Log.Clear() })
$ui.ClearJobs.Add_Click({
    if ($state.Busy) {return}
    $state.History.Clear()
    $ui.Jobs.Children.Clear()
    $ui.Log.Clear()
    foreach ($r in $state.Rows) { $r.TaskId=$null; Set-Badge $r '待选择' }
    Update-Stats
    Update-Actions
    Set-Notice '已清空本次传输记录和日志' '没有更改下载文件。'
})
$form.Add_PreviewKeyDown({
    param($sender,$e)
    if ($ui.CommentsDialog.IsVisible) {
        if ($e.Key -eq 'Escape') {
            $ui.CommentsText.Clear()
            Set-Visible $ui.CommentsDialog $false
            [void]$ui.ReadComments.Focus()
            $e.Handled=$true
        }
        return
    }
    if ($ui.NameDialog.IsVisible) {
        if ($e.Key -eq 'Escape') { Set-Visible $ui.NameDialog $false; $e.Handled=$true }
        elseif ($e.Key -eq 'Return' -and !$ui.Which.IsDropDownOpen) { Save-FolderEditor; $e.Handled=$true }
        return
    }
    if ($e.Key -eq 'F1') { Set-Page 'Help'; $e.Handled=$true; return }
    if ($state.Page -eq 'Batch') {
        if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') {
            [void]$ui.BatchFilter.Focus(); $ui.BatchFilter.SelectAll(); $e.Handled=$true
        } elseif ($e.Key -eq 'Escape') { $ui.BatchFilter.Clear(); $e.Handled=$true }
        return
    }
    if ($state.Page -eq 'Help') {
        if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') {
            [void]$ui.HelpSearch.Focus(); $ui.HelpSearch.SelectAll(); $e.Handled=$true
        } elseif ($e.Key -eq 'Escape') { $ui.HelpSearch.Clear(); $e.Handled=$true }
        return
    }
    if ($state.Busy -or $state.Source -ne $state.Page) { return }
    if ([Windows.Input.Keyboard]::Modifiers -eq 'Control') {
        if ($e.Key -eq 'F') { [void]$ui.Filter.Focus(); $ui.Filter.SelectAll(); $e.Handled=$true }
        if ($e.Key -eq 'Return') {
            if ($state.Page -ne 'Links' -and !$state.Preview) { Start-Preview }
            elseif ($ui.Go.IsEnabled) { Start-Download }
            $e.Handled=$true
        }
    } elseif ($e.Key -eq 'Escape') { $ui.Filter.Clear() }
})
$timer.Add_Tick({ try { Update-Task } catch { Stop-Current $_.Exception.Message -ErrorStop } })
$form.Add_Closing({
    param($sender,$e)
    if ($state.Busy) { $e.Cancel=$true; $ui.Status.Text='任务还在运行，请先停止或等待结束。' }
    elseif ($state.Basket.Count -or $ui.BatchInput.Text.Trim()) {
        $e.Cancel=[Windows.MessageBox]::Show($form,'批量清单或输入框中还有未提交的内容，关闭后不会保留。确定退出吗？','批量下载','YesNo','Question','No') -ne 'Yes'
    }
})
function Show-Downloader {
    $lock=[Threading.Mutex]::new($false,'Local\TdlDesktopPicker')
    $acquired=$false
    try {
        try { $acquired=$lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired=$true }
        if (!$acquired) { [void][Windows.MessageBox]::Show('下载助手已打开，请使用现有窗口。'); return }
        $state.Names=Read-TgFolderNames $folderConfig
        Update-Stats
        Set-Page 'Links'
        if ([IO.File]::Exists($settingsPath)) {
            try { $state.Options=Read-Options ([IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json) }
            catch { Show-Failure '偏好设置不可用，本次使用默认值。' }
        }
        [void]$form.ShowDialog()
    } finally {
        $timer.Stop()
        if ($acquired) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}
if ($MyInvocation.InvocationName -ne '.') {
    try { Show-Downloader } catch { [void][Windows.MessageBox]::Show($_.Exception.Message,'TG 下载助手') }
}
