# Compatible with Windows PowerShell 5.1. No filesystem or network activity on import.
$TgMaxCount = 100
$TgCommentPages = 3
$TgImagePattern = '\.(jpg|jpeg|jpe|jfif|png|bmp|gif|webp|tif|tiff|heic|heif|avif|jxl)$'
$TgMaxLinks = 30
$TgBatchLimit = 300
$TgBatchChunk = 20
$TgQuerySeconds = 30
$TgVideoPattern = '\.(mp4|m4v|mov|mkv|avi|webm|flv|ts|m2ts|mts|mpeg|mpg|wmv|3gp|3g2|ogv|vob|rmvb|asf|mxf|f4v|hevc|h264|h265)$'

function Get-TgId([string]$Number) {
    if ($Number -notmatch '^[1-9][0-9]{0,9}$' -or [long]$Number -gt 2147483647) {
        throw '消息和话题编号须为正整数（最大 2147483647）。'
    }
    return [int]$Number
}

function Get-TgPeer([string]$Name) {
    if ($Name -match '^[1-9][0-9]{0,15}$' -and [long]$Name -le 4503599627370495) { return $Name }
    if ($Name -notmatch '^[a-zA-Z][a-zA-Z0-9_]{2,31}$' -or
        $Name -match '^(joinchat|addlist|share|login|proxy|socks|boost|iv|addstickers|addemoji|giftcode|invoice|setlanguage|bg|confirmphone|addtheme|addemoji|m|nft|contact|addstyle|addtodolist|premium_offer|user|resolve|privatepost|publicvoicechat|videochat|settings|msg_url)$') {
        throw '请输入 Telegram 用户名或 tdl 正数聊天 ID。邀请、分享、登录和代理链接不可用。'
    }
    return $Name.ToLowerInvariant()
}

function Get-TgSourceKey([string]$PeerName, [string]$Mode) {
    if ($Mode -eq 'saved') { return '我的收藏夹' }
    $key=Get-TgPeer $PeerName
    if ($key -match '^[0-9]+$') { return "ID_$key" }
    return "@$key"
}

function Get-TgFolderName([string]$Key, [hashtable]$Names) {
    $name=if ($Names.ContainsKey($Key)) { [string]$Names[$Key] } else { $Key }
    # Always one Windows directory component, never a path supplied by the user.
    $name=$name.Trim()
    if (!$name -or $name.Length -gt 64 -or $name -match '[<>:"/\\|?*\x00-\x1F]|\.$' -or
        $name -match '^(con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³])\s*(\.|$)') {
        throw '请填写 1 至 64 个字符的合法文件夹名，不含路径、保留名或末尾句点。'
    }
    return $name
}

function Read-TgFolderNames([string]$Path) {
    $names=@{}
    if ([IO.File]::Exists($Path)) {
        $data=[IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop
        if ($data -isnot [pscustomobject]) { throw '目录设置文件格式错误。' }
        foreach ($prop in $data.PSObject.Properties) {
            if ($prop.Value -isnot [string]) { throw '目录设置包含无效名称。' }
            $names[$prop.Name]=$prop.Value
            $names[$prop.Name]=Get-TgFolderName $prop.Name $names
        }
    }
    return $names
}

function Save-TgFolderName([string]$Path,[hashtable]$Names,[string]$Key,[string]$Value) {
    $copy=$Names.Clone()
    $copy[$Key]=$Value.Trim()
    $name=Get-TgFolderName $Key $copy
    if ($name -ceq $Key) { $copy.Remove($Key) }
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $copy),[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp,$Path,[NullString]::Value) }
        else { [IO.File]::Move($temp,$Path) }
    } finally { [IO.File]::Delete($temp) }
    return $copy
}

function ConvertFrom-TgLink([string]$Value, [switch]$PeerOnly) {
    $s = $Value.Trim()
    if ($PeerOnly -and $s -match '^@?([a-zA-Z0-9_]+)$') { return Get-TgPeer $Matches[1] }
    if ($s -notmatch '^[a-z]+://') { $s='https://' + $s }
    if ($s -match '[\s\\]' -or $s -match '/\.{1,2}(/|$)' -or $s.Length -gt 4096) {
        throw '请一次指定一个聊天，或检查链接格式。'
    }
    $uri = [uri]$s
    if (!$uri.IsAbsoluteUri -or $uri.UserInfo -or !$uri.IsDefaultPort) { throw '链接地址无效。' }
    $q = @{}
    foreach ($part in ($uri.Query.TrimStart('?') -split '&')) {
        if (!$part) { continue }
        $pair = $part -split '=',2
        $key = [uri]::UnescapeDataString($pair[0])
        if ($q.ContainsKey($key)) { throw '链接参数重复，请重新复制。' }
        $q[$key] = [uri]::UnescapeDataString([string]$pair[1])
    }
    $path = $uri.AbsolutePath.Trim('/')
    $inner = $false
    $topic = $null
    $post = $null
    if ($uri.Scheme -eq 'tg') {
        if ($path) { throw '无法识别此 tg 链接。' }
        switch ($uri.Host) {
            'privatepost' { $inner=$true; $peer=$q.channel }
            'resolve' { $peer=$q.domain }
            'user' { if ($PeerOnly -and $q.id -match '^[1-9][0-9]*$') { return Get-TgPeer $q.id }; throw '用户资料请在无链接模式打开。' }
            default { throw '此 tg 链接不指向聊天或消息。' }
        }
        $post=$q.post
    } elseif ($uri.Scheme -in 'http','https') {
        if ($uri.Host -match '^([a-z][a-z0-9_]{2,31})\.t\.me$' -and $uri.Host -ne 'www.t.me') {
            $path=($uri.Host.Split('.')[0] + '/' + $path).TrimEnd('/')
        } elseif ($uri.Host -notmatch '^(www\.)?(t\.me|telegram\.me|telegram\.dog)$') {
            throw '只接受 Telegram 链接。'
        }
        if ($path -match '^s/([^/]+/[0-9]+)$') { $path=$Matches[1] }
        if ($path -match '^[^/]+/s/[0-9]+$') { throw '这是限时动态，不是聊天附件。' }
        if ($path -match '^c/([0-9]+)(?:/([0-9]+))?/([0-9]+)$') {
            $inner=$true; $peer=$Matches[1]; $topic=$Matches[2]; $post=$Matches[3]
        } elseif ($path -match '^([a-z][a-z0-9_]{2,31})(?:(?:/([0-9]+))?/([0-9]+))?$') {
            $peer=$Matches[1]; $topic=$Matches[2]; $post=$Matches[3]
        } else { throw '无法识别此路径。邀请、外部播放器、小程序和网页链接不能当作媒体消息。' }
    } else { throw '不支持该链接协议。' }
    if ($inner -and $peer -notmatch '^[1-9][0-9]+$') { throw '私有频道 ID 格式不正确。' }
    $peer=Get-TgPeer $peer
    if ($PeerOnly) {
        if ($post -or $inner -or $q.ContainsKey('comment') -or $q.ContainsKey('thread')) {
            throw '这里需要一个用户名或聊天 ID。具体消息请用「消息链接」或「评论与话题」。'
        }
        return $peer
    }
    if (!$post) { throw '这是聊天或启动链接。请切换到「聊天与机器人」，按用户名列出媒体。' }
    $post=Get-TgId $post
    if ($q.ContainsKey('thread')) {
        $root=Get-TgId $q.thread
        if ($topic -and [long]$topic -ne $root) { throw '链接中的两个话题编号不一致。' }
        $topic=$root
    }
    if ($topic) { $topic=Get-TgId $topic }
    $comment=$null
    if ($q.ContainsKey('comment')) { $comment=Get-TgId $q.comment }
    if ($q.ContainsKey('story') -or $q.ContainsKey('start') -or $q.ContainsKey('startapp')) { throw '动态、机器人启动和小程序链接不是普通消息。' }
    $base=if ($inner) { "c/$peer" } else { $peer }
    $link="https://t.me/$base/$post"
    if ($comment) { $link+="?comment=$comment" }
    [pscustomobject]@{Peer=$peer; Post=$post; Topic=$topic; Comment=$comment; Private=$inner; Single=$q.ContainsKey('single'); Link=$link}
}

function Get-TgDirectPlan([string]$Value,[bool]$Album) {
    $seen=@{}
    $items=@($Value.Trim() -split '[\s，,；;。]+' | Where-Object { $_ })
    if (!$items.Count -or $items.Count -gt $TgMaxLinks) { throw "此处接受 1 至 $TgMaxLinks 条链接，更多链接请到「批量下载」粘贴。" }
    foreach ($s in $items) {
        $item=ConvertFrom-TgLink $s
        if ($item.Private -and $item.Comment) {
            throw '私有帖的评论请使用「评论与话题」并选「仅链接中的这条评论」，避免 tdl 误读私有链接。'
        }
        $group=$Album -and !$item.Single
        if ($seen.ContainsKey($item.Link)) {
            if (!$group) { $seen[$item.Link].Album=$false }
            continue
        }
        $seen[$item.Link]=[pscustomobject]@{Url=$item.Link;Album=$group;SourceKey=(Get-TgSourceKey $item.Peer 'link')}
        $seen[$item.Link]
    }
}

# A pending item never contains a UI control, caption, bot start token or raw message.
function New-TgBatchLink($Entry) {
    return [pscustomobject]@{
        Token='url|'+$Entry.Url; Key=$Entry.SourceKey; Label=$Entry.Url
        Url=$Entry.Url; Album=[bool]$Entry.Album; Checked=$true
    }
}

function New-TgBatchMedia($Preview,$Media) {
    $id=Get-TgId $Media.Id
    return [pscustomobject]@{
        Token="msg|$($Preview.PeerId)|$id"; Key=$Preview.SourceKey; Label=[string]$Media.Name
        PeerId=[long]$Preview.PeerId; Id=$id; Checked=$true
    }
}

function Get-TgBatchLinks([string]$Text,[bool]$Album) {
    $parts=@($Text.Trim() -split '[\s，,；;。]+' | Where-Object { $_ })
    if (!$parts.Count -or $parts.Count -gt $TgBatchLimit) { throw "每次可导入 1 至 $TgBatchLimit 条链接。" }
    $index=0
    foreach ($part in $parts) {
        $index++
        try {
            $entry=Get-TgDirectPlan $part $Album
            New-TgBatchLink $entry
        } catch { throw "第 $index 项无效，整批未加入。$($_.Exception.Message)" }
    }
}

function Merge-TgBatch([array]$Existing,[array]$Incoming) {
    $unique=[ordered]@{}
    $narrowed=0
    foreach ($item in @($Existing)+@($Incoming)) {
        if ($unique.Contains($item.Token)) {
            # If the scope conflicts, never expand an explicit single into an album.
            if ($unique[$item.Token].Album -and !$item.Album) {
                $unique[$item.Token].Album=$false
                $narrowed++
            }
            continue
        }
        if ($unique.Count -ge $TgBatchLimit) { throw "清单最多 $TgBatchLimit 项，本次未加入。请先下载或移除部分项目。" }
        # Copy before merging so an over-limit import cannot mutate the original.
        $unique[$item.Token]=$item.PSObject.Copy()
    }
    $added=$unique.Count-$Existing.Count
    [pscustomobject]@{Items=@($unique.Values); Added=$added; Repeated=$Incoming.Count-$added; Narrowed=$narrowed}
}

function Get-TgBatchPackets([array]$Items) {
    # Never put two physical chats in one manifest, even when folder aliases match.
    # Keep direct links separate so a deleted message cannot abort later links.
    $groups=@{}
    $packets=[Collections.ArrayList]::new()
    foreach ($item in $Items) {
        if ($item.Url) {
            [void]$packets.Add([pscustomobject]@{Key=$item.Key; Link=$item.Url; Album=$item.Album; Label=$item.Url})
            continue
        }
        $key="$($item.Key)|$($item.PeerId)"
        if (!$groups.ContainsKey($key) -or $groups[$key].Selection.Media.Count -ge $TgBatchChunk) {
            $packet=[pscustomobject]@{Key=$item.Key;Selection=@{PeerId=$item.PeerId;Media=@()};Label=''}
            $groups[$key]=$packet
            [void]$packets.Add($packet)
        }
        $p=$groups[$key]
        $p.Selection.Media+=[pscustomobject]@{Id=$item.Id;Name=$item.Label}
        $p.Label=if ($p.Selection.Media.Count -eq 1) { $item.Label } else { "$($item.Key) · $($p.Selection.Media.Count) 个附件" }
    }
    $packets
}

function Get-TgDateWindow([string]$Period,$FromDay,$ToDay,[datetime]$ReferenceDay=[datetime]::Today) {
    $last=$ReferenceDay.Date
    switch ($Period) {
        'today' { $first=$last }
        'yesterday' { $last=$last.AddDays(-1); $first=$last }
        '3d' { $first=$last.AddDays(-2) }
        '7d' { $first=$last.AddDays(-6) }
        '30d' { $first=$last.AddDays(-29) }
        'custom' {
            if ($FromDay -isnot [datetime] -or $ToDay -isnot [datetime]) { throw '请选择开始和结束日期。' }
            $first=$FromDay.Date
            $last=$ToDay.Date
        }
        default { throw '请选择有效的日期范围。' }
    }
    if ($last -lt $first) { throw '结束日期不能早于开始日期。' }
    if ($last -gt $ReferenceDay.Date) { throw '结束日期不能晚于今天。' }
    # Convert each local midnight separately, including across DST transitions.
    $start=[DateTimeOffset]::new($first).ToUnixTimeSeconds()
    $end=[DateTimeOffset]::new($last.AddDays(1)).ToUnixTimeSeconds()-1
    if ($start -lt 1 -or $end -ge [int]::MaxValue) { throw '日期超出 Telegram 支持的时间范围。' }
    $label=$first.ToString('yyyy-MM-dd')
    if ($first -ne $last) { $label+=' 至 '+$last.ToString('yyyy-MM-dd') }
    [pscustomobject]@{Start=$start;End=$end;Label=$label}
}

function New-TgQuery {
    param([string]$Mode,[string]$Value,[int]$Count=30,[string]$Until='',[bool]$Content=$false,
        [string]$Period='last',$FromDay=$null,$ToDay=$null,[switch]$Bounded)
    if ($Count -lt 1 -or $Count -gt $TgMaxCount) {throw "一次只能请求 1 至 $TgMaxCount 条消息。"}
    $a=@('chat','export','--all')
    $peer=''
    $target=''
    $before=0; $post=0
    switch ($Mode) {
        'saved' { $target='收藏夹' }
        'peer' {
            $peer=ConvertFrom-TgLink $Value -PeerOnly
            $target=$peer
            $a+=@('-c',$peer)
        }
        {$_ -in 'anchor','post','replies','comment','topic'} {
            $item=ConvertFrom-TgLink $Value
            $peer=$item.Peer
            $post=$item.Post
            $a+=@('-c',$peer)
            if ($Mode -in 'anchor','post' -and ($Period -ne 'last' -or $Until.Trim())) { throw '按链接获取时不能再指定时间或截止 ID。' }
            if ($Mode -eq 'comment') {
                if (!$item.Comment) { throw '请提供带 ?comment=编号 的链接。' }
                $Count=1
                $Until=[string]$item.Comment
            }
            if ($Mode -eq 'anchor') {
                # Seek by exclusive ID, counting messages rather than consecutive IDs.
                if ($post -lt [int]::MaxValue) { $before=$post+1 }
                $target="$peer · 从消息 $post 向前"
            } elseif ($Mode -eq 'topic' -or ($Mode -eq 'replies' -and $item.Topic -and !$item.Comment)) {
                $root=if ($item.Topic) { $item.Topic } else { $item.Post }
                $a+=@('--topic',"$root")
                $target="$peer · 话题 $root"
            } else {
                $a+=@('--reply',"$($item.Post)")
                $target="$peer · 帖子 $($item.Post) 的回复"
            }
        }
        default {throw '未知查询模式。'}
    }
    $lo=0; $hi=0; $window=$null
    if ($Period -ne 'last') {
        if ($Until.Trim()) { throw '日期查询不能同时指定截止 ID。' }
        $window=Get-TgDateWindow $Period $FromDay $ToDay
        $a+=@('-T','time','-i',"$($window.Start),$($window.End)")
        $target+=" · $($window.Label)"
    } elseif ($Until.Trim()) {
        $hi=Get-TgId $Until.Trim()
        $lo=[math]::Max(1,($hi-$Count+1))
        $a+=@('-T','id','-i',"$lo,$hi")
    } else {
        # Count ordinary messages before filtering out text.
        $a+=@('-T','last','-i',"$Count")
    }
    # Time exports must never fall through to an unbounded stock tdl command.
    $limited=$Bounded.IsPresent -or $null -ne $window -or $Mode -in 'anchor','post'
    if ($limited) { $a+=@('--scan-limit',"$Count",'--with-date') }
    if ($Content) { $a+='--with-content' }
    [pscustomobject]@{Args=$a; Count=$Count; Label=$target; Lo=$lo; Hi=$hi; Content=$Content; Peer=$peer; Mode=$Mode; Window=$window; Bounded=$limited; Before=$before; ExpectedPeer=0; Page=1; Post=$post; BatchPage=1}
}

function New-TgEarlierQuery($Preview,[switch]$ContinueBatch) {
    if (!$Preview.Query.Bounded -or $Preview.Query.Hi -or $Preview.Oldest -le 1) { throw '没有可用的上一页。' }
    $q=$Preview.Query.PSObject.Copy()
    if ($ContinueBatch -and ($q.Mode -ne 'post' -or $q.BatchPage -ge $TgCommentPages)) { throw '本次评论查询已达到上限。' }
    $q.BatchPage=if ($ContinueBatch) { $q.BatchPage+1 } else { 1 }
    $q.Before=Get-TgId $Preview.Oldest
    $q.ExpectedPeer=$Preview.PeerId
    $q.Page++
    return $q
}

function Read-TgPreview($Query,[string]$Path) {
    $info=[IO.FileInfo]::new($Path)
    if (!$info.Exists -or $info.Length -gt 8388608) { throw '预览清单缺失或过大，请缩小范围。' }
    $obj=[IO.File]::ReadAllText($Path,[Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    if ("$($obj.id)" -notmatch '^[1-9][0-9]{0,15}$' -or $obj.messages -isnot [array] -or $obj.messages.Count -gt $Query.Count) {
        throw '清单格式或返回数量不符合请求，已停止。'
    }
    if ($Query.Mode -in 'peer','anchor' -and $Query.Peer -match '^[0-9]+$' -and "$($obj.id)" -ne $Query.Peer) { throw '返回的聊天 ID 与请求不一致。' }
    if ($Query.ExpectedPeer -and [long]$obj.id -ne $Query.ExpectedPeer) { throw '聊天已变更，已停止翻页。' }
    $seen=@{}
    $comments=[Collections.Generic.List[object]]::new()
    $oldest=0
    $media=@(foreach ($m in $obj.messages) {
        $id=Get-TgId $m.id
        if ($Query.Before -and $id -ge $Query.Before) { throw '未收到更早的消息，已停止翻页。' }
        if (!$oldest -or $id -lt $oldest) { $oldest=$id }
        if ($Query.Hi -and ($id -lt $Query.Lo -or $id -gt $Query.Hi)) { throw '收到范围之外的消息，已停止。' }
        if ($Query.Window -and ("$($m.date)" -notmatch '^[0-9]{1,10}$' -or [long]$m.date -lt $Query.Window.Start -or [long]$m.date -gt $Query.Window.End)) {
            throw '消息时间缺失或超出所选日期，已停止。'
        }
        if ($m.type -ne 'message' -or $seen.ContainsKey($id)) { continue }
        $seen[$id]=$true
        $date=''; $note=''
        if (($Query.Content -or $Query.Bounded) -and $m.date) {
            $date=[DateTimeOffset]::FromUnixTimeSeconds([long]$m.date).LocalDateTime.ToString('yyyy-MM-dd HH:mm')
        }
        if ($Query.Content) {
            if ($Query.Mode -in 'post','replies') {
                $comments.Add([pscustomobject]@{Id=$id;Date=$date;Text=[string]$m.text;File=[string]$m.file})
            }
            $note=([string]$m.text -replace '\s+',' ').Trim()
            if ($note.Length -gt 160) { $note=$note.Substring(0,160)+'…' }
        }
        if ($m.file) { [pscustomobject]@{Id=$id;Name=[string]$m.file;Date=$date;Note=$note} }
    })
    # A comment's actual download peer may be a linked discussion group.
    # Keep it under the original channel, but keep the actual ID for tdl.
    $key=Get-TgSourceKey $Query.Peer $Query.Mode
    [pscustomobject]@{PeerId=[long]$obj.id; Total=$obj.messages.Count; Media=$media; Label=$Query.Label; SourceKey=$key; Query=$Query; Oldest=$oldest; Comments=$comments.ToArray()}
}

function Join-TgCommentPage($Previous,$Page) {
    $q=$Page.Query
    if ($q.Mode -ne 'post' -or $Previous.Query.Mode -ne 'post' -or $q.Post -ne $Previous.Query.Post -or
        $Page.SourceKey -ne $Previous.SourceKey -or $Page.PeerId -ne $Previous.PeerId -or
        $q.Before -ne $Previous.Oldest -or $q.BatchPage -ne ($Previous.Query.BatchPage+1) -or
        $q.BatchPage -gt $TgCommentPages -or ($Previous.Total+$Page.Total) -gt ($TgCommentPages*$TgMaxCount)) {
        throw '评论来源、页码或数量不一致，已停止收集。'
    }
    $Page.Media=@($Previous.Media)+@($Page.Media)
    $Page.Comments=@($Previous.Comments)+@($Page.Comments)
    $Page.Total+=$Previous.Total
    $Page
}

function Get-TgCommentContinuation($Query,$Preview,[double]$Elapsed,[bool]$Flood) {
    if ($Query.Mode -ne 'post' -or !$Query.Bounded -or $Flood -or $Elapsed -ge $TgQuerySeconds -or
        $Query.BatchPage -ge $TgCommentPages -or $Preview.Oldest -le 1 -or
        $Preview.Query.Page -ne $Query.Page) { return }
    New-TgEarlierQuery $Preview -ContinueBatch
}

function Format-TgComments($Preview) {
    if (!$Preview.Comments.Count) { throw '当前没有可导出的评论。' }
    $lines=foreach ($m in ($Preview.Comments | Sort-Object Id)) {
        "[$($m.Date)]  #$($m.Id)"
        if ($m.Text) { $m.Text }
        if ($m.File) { "附件  $($m.File)" }
        ''
    }
    (@("$($Preview.Label)  ·  $($Preview.Comments.Count) 条评论",'')+$lines) -join [Environment]::NewLine
}

function Save-TgComments($Preview,[string]$Directory) {
    $text=Format-TgComments $Preview
    $name='评论_'+$Preview.Query.Post+'_'+(Get-Date -Format 'yyyyMMdd_HHmmss_fff')+'.txt'
    $path=[IO.Path]::Combine($Directory,$name)
    [void][IO.Directory]::CreateDirectory($Directory)
    $file=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
    try {
        $writer=[IO.StreamWriter]::new($file,[Text.UTF8Encoding]::new($true))
        try { $writer.Write($text) } finally { $writer.Dispose() }
    } finally { $file.Dispose() }
    return $name
}

function Write-TgSelection($Preview,[int[]]$Ids,[string]$Path) {
    if (!$Ids.Count -or $Ids.Count -gt $TgMaxCount) { throw '请先勾选媒体。' }
    $messages=@(foreach ($m in $Preview.Media) {
        if ($Ids -contains $m.Id) { [ordered]@{id=$m.Id;type='message';file=$m.Name} }
    })
    if ($messages.Count -ne $Ids.Count) { throw '所选消息与当前预览不符，请重新查询。' }
    $data=[ordered]@{id=$Preview.PeerId;messages=$messages} | ConvertTo-Json -Depth 5 -Compress
    [IO.File]::WriteAllText($Path,$data,[Text.UTF8Encoding]::new($false))
}
