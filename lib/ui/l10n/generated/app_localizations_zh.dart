// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => '竹叶局域网传输';

  @override
  String get startupFailureTitle => '竹叶局域网传输无法启动';

  @override
  String get tabConversation => '对话';

  @override
  String get tabTransfers => '传输';

  @override
  String get tabAi => 'AI';

  @override
  String get tabMy => '我的';

  @override
  String get tabDevices => '设备';

  @override
  String get tabClipboard => '剪贴板';

  @override
  String get tabSettings => '设置';

  @override
  String get tabAbout => '关于';

  @override
  String failureUnreachable(String detail) {
    return '无法连接到该设备：$detail';
  }

  @override
  String failurePairing(String detail) {
    return '自动连接失败：$detail';
  }

  @override
  String failureCannotReach(String detail) {
    return '连不上对方设备：$detail。请确认对方程序正在运行、两台机器在同一网络，并在对方的防火墙里允许本程序接受连接（默认入站 TCP 47656）。';
  }

  @override
  String refusalSessionAlreadyOpen(String peer) {
    return '与 $peer 的连接已经打开了。';
  }

  @override
  String refusalPeerAddressUnknown(String peer) {
    return '还不知道 $peer 在哪里。请等本机发现它之后再试。';
  }

  @override
  String get refusalNoAddressGiven => '没有填写地址。';

  @override
  String refusalPortNotAPort(String value) {
    return '$value 不是合法的端口号。';
  }

  @override
  String get refusalOfferAlreadyAnswered => '这个传输请求已经处理过了。';

  @override
  String get refusalNoPeerConnected => '当前没有已连接的设备。';

  @override
  String refusalNoSessionOpen(String peer) {
    return '与 $peer 之间没有打开的连接。';
  }

  @override
  String get refusalSeveralPeersConnected => '当前连接了多台设备，需要指明发给哪一台。';

  @override
  String get refusalNotPaired => '本机还没有加入设备组，不接受任何连接。';

  @override
  String refusalNoFreeFileName(String name) {
    return '在那个文件夹里已经找不到 \"$name\" 可用的名字了。';
  }

  @override
  String get refusalInvalidAddress => '请输入 IP 地址。';

  @override
  String refusalDeviceNotReachable(String address) {
    return '在 $address 没有设备应答。';
  }

  @override
  String get refusalEmptyFolder => '那个文件夹里没有可发送的文件。';

  @override
  String refusalTooManyFiles(String count) {
    return '那个文件夹里有 $count 个文件，超过一次传输能携带的数量。';
  }

  @override
  String get refusalFilesTooLarge => '那个文件夹太大，一次传输带不下。';

  @override
  String refusalFileTooLarge(String name) {
    return '\"$name\" 超过单个文件的大小上限。';
  }

  @override
  String refusalLocalFileMissing(String name) {
    return '\"$name\" 已不在这台设备上。';
  }

  @override
  String get kindText => '文本';

  @override
  String get kindFiles => '文件';

  @override
  String get kindImages => '图片';

  @override
  String get kindClipboard => '剪贴板';

  @override
  String get kindEmoji => '表情';

  @override
  String get stateAwaitingDecision => '等待对方确认';

  @override
  String get stateTransferring => '传输中';

  @override
  String get stateVerifying => '校验中';

  @override
  String get stateCompleted => '已完成';

  @override
  String get stateRejected => '被拒绝';

  @override
  String get stateCancelled => '已取消';

  @override
  String get stateWithdrawn => '已撤回';

  @override
  String get stateFailed => '失败';

  @override
  String transferElapsed(String duration) {
    return '已用 $duration';
  }

  @override
  String transferTook(String duration) {
    return '用时 $duration';
  }

  @override
  String durationSeconds(int seconds) {
    return '$seconds 秒';
  }

  @override
  String durationMinutes(int minutes, int seconds) {
    return '$minutes 分 $seconds 秒';
  }

  @override
  String durationHours(int hours, int minutes) {
    return '$hours 小时 $minutes 分';
  }

  @override
  String get clipboardModeOff => '关闭';

  @override
  String get clipboardModeStage => '问我';

  @override
  String get clipboardModeMirror => '镜像';

  @override
  String get clipboardModeOffMeans => '不采集本机剪贴板，也不接收组内内容。';

  @override
  String get clipboardModeStageMeans => '在本机复制会发给组内设备；组内发来的内容会先等你确认，再写入剪贴板。';

  @override
  String get clipboardModeMirrorMeans => '在本机复制会发给组内设备；组内发来的内容会自动替换本机剪贴板。';

  @override
  String get yes => '是';

  @override
  String get no => '否';

  @override
  String get neverSeen => '从未出现';

  @override
  String peerNotAccepting(String address) {
    return '$address，不接受连接';
  }

  @override
  String get timeNever => '从未';

  @override
  String get timeJustNow => '刚刚';

  @override
  String get timeAMinuteAgo => '1 分钟前';

  @override
  String timeMinutesAgo(int count) {
    return '$count 分钟前';
  }

  @override
  String get timeAnHourAgo => '1 小时前';

  @override
  String timeHoursAgo(int count) {
    return '$count 小时前';
  }

  @override
  String get timeYesterday => '昨天';

  @override
  String timeDaysAgo(int count) {
    return '$count 天前';
  }

  @override
  String get byAddress => '按地址连接';

  @override
  String get devicesEmptyHint =>
      '还没有发现任何设备。同一网络里运行本程序的设备会显示在这里；自动发现不到的设备，也可以按地址直接连接。';

  @override
  String get localIpAddress => '本机 IP';

  @override
  String get localIpUnavailable => '暂时读不到本机地址';

  @override
  String get rename => '重命名';

  @override
  String get factPlatform => '平台';

  @override
  String get factOwnerGroup => '设备组';

  @override
  String get factSessions => '连接数';

  @override
  String get factListening => '监听';

  @override
  String clipboardCanOriginate(String value) {
    return '可发出：$value';
  }

  @override
  String clipboardCanApply(String value) {
    return '可接收：$value';
  }

  @override
  String groupDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 台设备',
    );
    return '$_temp0';
  }

  @override
  String sessionsOpen(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个已打开',
    );
    return '$_temp0';
  }

  @override
  String get sessionsAutoConnectPending => '正在自动建立连接';

  @override
  String get connectionNotReady => '连接通道暂未就绪';

  @override
  String onPort(int port) {
    return '端口 $port';
  }

  @override
  String get automaticConnectionsTitle => '自动连接';

  @override
  String get automaticConnectionsBody =>
      '同一局域网内运行本程序的设备被发现后会自动建立连接。无需配对或接受请求，即可直接发送文字、图片、文件和表情。';

  @override
  String get automaticConnectionsReady => '已就绪：发现设备后自动连接';

  @override
  String get automaticConnectionsUnavailable => '本机当前无法接受自动连接；仍可主动连接其他设备。';

  @override
  String get factAutomaticConnections => '自动连接';

  @override
  String get peerNameNotAnnounced => '对方还没广播名称';

  @override
  String get sessionOpen => '已连接';

  @override
  String lastSeen(String when) {
    return '最后出现于 $when';
  }

  @override
  String get notInOwnerGroup => '不在本设备组中';

  @override
  String get trusted => '已信任';

  @override
  String get presenceOnline => '在线';

  @override
  String get presenceConnecting => '连接中';

  @override
  String get presenceOffline => '离线';

  @override
  String presenceOfflineWithLastSeen(String when) {
    return '离线 · $when';
  }

  @override
  String get menuSendFile => '发送文件';

  @override
  String get menuSendFolder => '发送文件夹';

  @override
  String get menuSendEmoji => '发送表情';

  @override
  String get emojiRecent => '最近使用';

  @override
  String get dropToAttach => '松手加入输入框';

  @override
  String get trustDevice => '信任这台设备';

  @override
  String get stopTrustingDevice => '不再信任这台设备';

  @override
  String get openSession => '建立连接';

  @override
  String get nothingToDialYet => '暂时无法连接：还没有发现这台设备';

  @override
  String get nothingKnownAboutPeer => '不知道这台设备在哪里';

  @override
  String get connect => '连接';

  @override
  String get connectingAutomatically => '正在自动连接';

  @override
  String get autoReconnectPending => '会自动重新连接';

  @override
  String get autoConnectingSoon => '正在等待对方可连接';

  @override
  String get transfersEmptyHint => '还没有传输过文件。文字内容在对话里，不在这里显示。';

  @override
  String transferTo(String peer) {
    return '发给 $peer';
  }

  @override
  String transferFrom(String peer) {
    return '来自 $peer';
  }

  @override
  String andMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '还有 $count 项',
    );
    return '$_temp0';
  }

  @override
  String bytesOf(String transferred, String total) {
    return '$transferred / $total';
  }

  @override
  String get accept => '接收';

  @override
  String get refuse => '拒绝';

  @override
  String get cancelSend => '取消发送';

  @override
  String get messageUnsent => '未发送';

  @override
  String get messageUnsentHint => '未发送——对方回来后自动送达，点此立即重发';

  @override
  String get resendMessageTitle => '重发这条消息？';

  @override
  String get resendMessageBody => '这条消息还没有送达。对方上线后会自动送达，也可以现在重发。';

  @override
  String get resend => '重发';

  @override
  String get whereShouldFilesLand => '这些文件保存到哪个文件夹？';

  @override
  String get whereShouldThisArrive => '保存到哪个文件夹？';

  @override
  String get openContainingFolder => '打开所在目录';

  @override
  String get cannotOpenFolder => '没能打开那个文件夹。';

  @override
  String get openFile => '打开';

  @override
  String get cannotOpenFile => '没能打开这个文件。';

  @override
  String get copyFile => '复制文件';

  @override
  String get cannotCopyFile => '没能复制这个文件。';

  @override
  String get copyImage => '复制图片';

  @override
  String get cannotCopyImage => '没能复制这张图片。';

  @override
  String get copyText => '复制文字';

  @override
  String get cannotCopyText => '没能复制这段文字。';

  @override
  String get copySelection => '复制';

  @override
  String get deleteMessage => '删除';

  @override
  String get withdrawMessage => '撤回';

  @override
  String get shareFile => '分享';

  @override
  String get cannotShareFile => '没能分享这个文件。';

  @override
  String get shareByLink => '通过链接分享';

  @override
  String get shareByLinkTitle => '通过链接分享';

  @override
  String get shareByLinkDesc => '任何拥有此链接的人都可以下载文件。链接30分钟后过期。';

  @override
  String get shareByLinkExpiry => '链接30分钟后过期';

  @override
  String get shareByLinkCopied => '链接已复制到剪贴板';

  @override
  String get shareByLinkCopy => '复制';

  @override
  String get shareByLinkFailed => '创建链接失败';

  @override
  String get shareByLinkCopyQr => '复制二维码';

  @override
  String get shareByLinkCopiedQr => '二维码已复制到剪贴板';

  @override
  String get shareByLinkCopyQrFailed => '无法复制二维码。';

  @override
  String get shareByLinkNoFiles => '没有可分享的文件。';

  @override
  String get shareByLinkDropHint => '松开生成分享链接';

  @override
  String get shareByLinkQrEnlarge => '点击放大二维码';

  @override
  String shareByLinkFileCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个文件',
    );
    return '$_temp0';
  }

  @override
  String get forward => '转发';

  @override
  String get multiSelect => '多选';

  @override
  String get forwardTo => '转发给';

  @override
  String get noDevicesToForward => '暂无可转发的设备。';

  @override
  String get searchForwardTargets => '搜索设备';

  @override
  String get forwardTargetNoMatch => '没有匹配的设备。';

  @override
  String selectedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已选 $count 条',
    );
    return '$_temp0';
  }

  @override
  String forwardFailedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条消息未能转发。',
    );
    return '$_temp0';
  }

  @override
  String get clipboardSyncHeader => '剪贴板同步';

  @override
  String get clipboardWaitingHeader => '等待你处理';

  @override
  String get clipboardAppliedHeader => '已写入本机剪贴板';

  @override
  String get clipboardNothingStaged => '没有等待处理的内容。';

  @override
  String get clipboardNothingApplied => '还没有内容写入本机剪贴板。';

  @override
  String get clipboardNeedsGroup => '剪贴板同步只在设备组内进行，本机还没有加入任何设备组。';

  @override
  String get clipboardPeersHeader => '可共享剪贴板的设备';

  @override
  String get clipboardPeersHint => '只有勾选的设备会收到本机复制的内容，本机也只会应用它们发来的内容。';

  @override
  String get clipboardPeersEmpty => '还没有已连接的设备；等附近设备自动出现后，再回来勾选要共享剪贴板的设备。';

  @override
  String get clipboardNoteBoth => '在本机复制的内容会发给组内设备，组内发来的内容会替换本机剪贴板。';

  @override
  String get clipboardNoteApplyOnly =>
      '这个平台只允许应用在窗口显示时读取剪贴板，所以本机复制的内容只有在窗口处于前台时才会发出；组内发来的内容随时可以写入。';

  @override
  String get clipboardNoteOriginateOnly => '在本机复制的内容会发给组内设备；这个平台无法把收到的内容写入剪贴板。';

  @override
  String get clipboardNoteNone => '这个平台不允许本应用读写剪贴板，两个方向都不行。';

  @override
  String entryFrom(String origin, String when) {
    return '来自 $origin · $when';
  }

  @override
  String get apply => '写入剪贴板';

  @override
  String get settingsThisDevice => '本机';

  @override
  String get settingsWhereThingsGo => '存放位置';

  @override
  String get settingsNotices => '提示';

  @override
  String get settingsWindowAndStartup => '窗口与启动';

  @override
  String get settingsStartWithWindows => '开机自启动';

  @override
  String get settingsStartWithWindowsOn => '登录系统后自动运行。';

  @override
  String get settingsStartWithWindowsOff => '需要手动启动。';

  @override
  String get settingsCloseButton => '点击关闭按钮时';

  @override
  String get settingsCloseToTray => '最小化到托盘';

  @override
  String get settingsCloseQuit => '直接退出';

  @override
  String get settingsCloseToTrayHint => '窗口隐藏，程序继续在后台运行，仍能接收内容。';

  @override
  String get settingsCloseQuitHint => '关闭窗口就结束程序。';

  @override
  String get settingsUpdate => '更新检查';

  @override
  String get settingsPeriodicUpdateTitle => '后台定期检查更新';

  @override
  String get settingsPeriodicUpdateOn => '程序会自己询问是否有更新版本。';

  @override
  String get settingsPeriodicUpdateOff => '只在手动点「检查更新」时询问。';

  @override
  String get settingsUpdateFrequency => '检查频率';

  @override
  String get settingsUpdateHint =>
      '每次检查仅向 GitHub 询问发布版本，不发送本机任何内容；关闭后仍保留启动时的一次检查。';

  @override
  String get updateIntervalHourly => '每 1 小时';

  @override
  String get updateIntervalSixHours => '每 6 小时';

  @override
  String get updateIntervalDaily => '每天';

  @override
  String get updateIntervalThreeDays => '每 3 天';

  @override
  String get factAlias => '名称';

  @override
  String get factFingerprint => '指纹';

  @override
  String get renameThisDevice => '重命名本机';

  @override
  String get factIdentity => '身份';

  @override
  String get notStoredOnThisDevice => '未保存在本机';

  @override
  String get noIdentityHint =>
      '本机没有可保存身份的位置，因此身份只存在于内存中：功能可用，但重启后需要重新发现其他设备并自动建立连接。';

  @override
  String get factReceivedFiles => '接收的文件';

  @override
  String get noDefaultFolder => '没有默认文件夹';

  @override
  String get nothingWentWrong => '一切正常。';

  @override
  String get aboutDescription =>
      '竹叶局域网传输在你自己的设备之间，通过局域网传送文本、文件和剪贴板内容。没有服务器、没有账号、也没有云端：所有传送都只在本网络内。唯一与外界通信的是向 GitHub 询问发布版本（启动时一次，之后按你在设置里选择的频率），不发送任何内容。';

  @override
  String aboutVersion(String version) {
    return '版本 $version';
  }

  @override
  String get aboutCheckForUpdates => '检查更新';

  @override
  String get aboutChecking => '正在检查…';

  @override
  String get aboutUpToDate => '已是最新版本。';

  @override
  String aboutUpdateAvailable(String version) {
    return '有新版本 $version。';
  }

  @override
  String get aboutUpdateNotes => '更新日志';

  @override
  String get aboutOpenDownload => '打开下载页';

  @override
  String get aboutWebsite => '官网';

  @override
  String get aboutOpenWebsite => '打开官网';

  @override
  String get aboutNoRelease => '还没有发布过任何版本，暂时无从比较本机这版。';

  @override
  String get aboutUnreachable => '连不上更新服务器。请检查网络，或手动下载新版本。';

  @override
  String get aboutHowToUpgrade =>
      '升级方式：退出程序，下载新版压缩包，解压后覆盖本目录即可。程序只在这个文件夹和 %APPDATA%\\LocalTransfer（本机身份，不要动）里留东西。';

  @override
  String get aboutUpdate => '更新';

  @override
  String get aboutUpdateDownloading => '正在下载';

  @override
  String get aboutUpdateVerifying => '正在校验下载内容…';

  @override
  String get aboutUpdateStaging => '正在解压…';

  @override
  String get aboutUpdateInstalling => '正在打开系统安装器…';

  @override
  String get aboutUpdateFailedTitle => '更新没有完成';

  @override
  String get aboutUpdateInstallHint =>
      '点「更新」就行：程序把更新包取到本目录下的 update 文件夹、按发布方公布的校验值核一遍，然后自动关闭、更新并重新打开，不再多问一句。做不了的时候，旁边那个按钮会打开手动下载的页面。';

  @override
  String get aboutUpdateInstallHintAndroid =>
      '点「更新」：程序把 APK 下载到应用自己的目录，按发布方公布的校验值核一遍，然后直接交给系统安装器。第一次安装时，系统可能会先让你允许本应用安装未知应用。';

  @override
  String get aboutUpdateReady => '更新包已就绪。再点一次「更新」即可安装，不用重新下载。';

  @override
  String get aboutUpdateReadyAndroid => '安装包已就绪。再点一次「更新」即可打开系统安装器，不用重新下载。';

  @override
  String get aboutHowToUpgradeAndroid =>
      '升级方式：点「更新」获取并校验 APK，再交给系统安装器；也可以打开下载页手动下载。';

  @override
  String get updateFailureUnsupported => '这个平台不能自己替换，请手动下载新版本。';

  @override
  String get updateFailureNoAsset => '这个版本没有带本机需要的那个文件，请手动下载。';

  @override
  String get updateFailureNoDigest => '这个版本没有公布校验值，装上之前没法核对，请手动下载。';

  @override
  String get updateFailureNotWritable => '程序所在的目录不可写。请手动下载新版本，解压后覆盖本目录。';

  @override
  String get updateFailureDownload => '下载没有完成。请检查网络后重试。';

  @override
  String get updateFailureChecksum => '下载到的内容与发布方公布的不一致，已经丢弃。';

  @override
  String get updateFailureUnpack => '下载到了，但解压失败。可以重试，或手动下载新版本。';

  @override
  String get updateFailureHandover => '上一次替换没有完成。请手动下载新版本，解压后覆盖本目录。';

  @override
  String get updateFailurePermission =>
      '还没有获得「安装未知应用」权限。请在系统设置里允许本应用安装未知应用，然后回来再点一次。';

  @override
  String get updateFailureInstaller => '系统安装器没有打开。请重试，或打开下载页手动安装 APK。';

  @override
  String get myCardTroubleshooting => '故障排查';

  @override
  String get myCardTroubleshootingSummary => '网络诊断和常见解决方案';

  @override
  String get shareByLinkEmpty => '还没有分享的链接。点击上方按钮选择文件，或把文件直接拖到这里。';

  @override
  String get troubleshootingTitle => '故障排查';

  @override
  String get troubleshootingDiagnostics => '诊断检查';

  @override
  String get troubleshootingNetworkCheck => '网络连接';

  @override
  String get troubleshootingNetworkCheckDesc => '检查设备是否已连接到网络';

  @override
  String get troubleshootingFirewallCheck => '防火墙设置';

  @override
  String get troubleshootingFirewallCheckDesc => '确保应用已被防火墙允许';

  @override
  String get troubleshootingPortCheck => '端口可用性';

  @override
  String get troubleshootingPortCheckDesc => '验证所需端口未被阻止';

  @override
  String get troubleshootingVpnCheck => 'VPN干扰';

  @override
  String get troubleshootingVpnCheckDesc => '检查VPN是否影响局域网发现';

  @override
  String get troubleshootingSolutions => '常见解决方案';

  @override
  String get troubleshootingManualIp => '手动输入IP地址';

  @override
  String get troubleshootingManualIpDesc => '在对话列表搜索框右侧的+号按钮中手动输入IP地址';

  @override
  String get troubleshootingFirewall => '防火墙配置';

  @override
  String get troubleshootingFirewallDesc => '在Windows防火墙设置中允许本应用';

  @override
  String get troubleshootingRestart => '重启应用';

  @override
  String get troubleshootingRestartDesc => '关闭并重新打开应用程序';

  @override
  String get troubleshootingStatusOk => '正常';

  @override
  String get troubleshootingStatusWarning => '警告';

  @override
  String get troubleshootingStatusError => '发现问题';

  @override
  String get troubleshootingStatusUnsupported => '不适用';

  @override
  String get troubleshootingChecking => '检查中…';

  @override
  String get troubleshootingRecheck => '重新检查';

  @override
  String troubleshootingNetworkOk(int count) {
    return '检测到 $count 个网络接口';
  }

  @override
  String get troubleshootingNetworkNone => '未检测到可用的网络接口';

  @override
  String troubleshootingPortListening(
    String session,
    String pairing,
    String discovery,
    String link,
  ) {
    return '会话 $session · 配对 $pairing · 发现 UDP $discovery · 短链 TCP $link';
  }

  @override
  String get troubleshootingPortFallbackNote =>
      '备用端口仍可通过发现功能正常工作；直接按默认端口拨号将无法连通。';

  @override
  String troubleshootingLinkPortFallback(String port) {
    return '短链分享当前使用备用端口 TCP $port，请确认防火墙已放行该端口。';
  }

  @override
  String troubleshootingLinkPortIdle(String port) {
    return '短链分享尚未启动，下次分享将尝试 TCP $port。';
  }

  @override
  String get troubleshootingFirewallOpen => '入站规则已放行本应用所需端口';

  @override
  String troubleshootingFirewallBlocked(String missing) {
    return '没有覆盖以下端口的入站放行规则：$missing';
  }

  @override
  String get troubleshootingFirewallUnknown => '无法确定防火墙状态';

  @override
  String get troubleshootingFirewallUnsupported => '仅 Windows 需要此检查';

  @override
  String get troubleshootingOpenFirewallPorts => '放开防火墙端口';

  @override
  String get troubleshootingFirewallNotNeeded => '所需端口未被阻止';

  @override
  String get troubleshootingOpeningFirewall => '等待管理员授权…';

  @override
  String get troubleshootingFirewallOpened => '已添加防火墙规则';

  @override
  String get troubleshootingFirewallCancelled => '已取消';

  @override
  String get troubleshootingFirewallFailed => '无法添加规则，请手动放行端口';

  @override
  String get firewallOfferTitle => 'Windows 防火墙正在阻止连接';

  @override
  String firewallOfferBody(String missing) {
    return '没有入站放行规则覆盖：$missing。其他设备将无法发现或连接本机。现在放行吗？（需要一次管理员授权）';
  }

  @override
  String get firewallOfferAllow => '允许入站连接';

  @override
  String get firewallOfferLater => '暂不';

  @override
  String get troubleshootingVpnNone => '未检测到 VPN 或虚拟网卡';

  @override
  String troubleshootingVpnFound(String names) {
    return '检测到疑似 VPN 或虚拟网卡：$names';
  }

  @override
  String get railUpdate => '更新';

  @override
  String get railUpdateRunning => '更新中';

  @override
  String railUpdatePercent(int percent) {
    return '$percent%';
  }

  @override
  String get aliasHelper => '其他设备上显示的名称';

  @override
  String get cancel => '取消';

  @override
  String get close => '关闭';

  @override
  String get save => '保存';

  @override
  String get manualAddressTitle => '按地址连接设备';

  @override
  String get fieldAddress => '地址';

  @override
  String get addressHelper => '用于自动发现不到的设备';

  @override
  String get fieldPort => '端口';

  @override
  String get portIsANumber => '端口必须是数字。';

  @override
  String get manualAddressNote =>
      '事先并不知道这台设备的任何信息，因此要靠连接握手来证明它属于同一个设备组；属于其他设备组的会被拒绝。';

  @override
  String get connectByAddress => '按 IP 连接';

  @override
  String get connectByAddressTitle => '按 IP 连接';

  @override
  String get fieldIpAddress => 'IP 地址';

  @override
  String get connectByAddressNote =>
      '会先向这个地址探测。已经在本设备组里的设备会直接连接；其他设备会先自动配对，再建立会话。';

  @override
  String get openConversation => '打开会话';

  @override
  String get conversationEmpty => '还没有收发过内容。文字和图片会直接送达，文件需要对方确认后才会接收。';

  @override
  String get messageHint => '输入要发送的文字';

  @override
  String get send => '发送';

  @override
  String get removeAttachment => '移除';

  @override
  String get conversationListEmpty => '还没有对话。附近运行本程序的设备被发现后，会自动建立连接并出现在这里。';

  @override
  String get searchConversations => '搜索对话内容';

  @override
  String get conversationSearchEmpty => '没有找到匹配的对话或消息。';

  @override
  String get clearSearch => '清除搜索';

  @override
  String get clearConversation => '清空聊天记录';

  @override
  String get clearConversationConfirmTitle => '清空聊天记录？';

  @override
  String get clearConversationConfirmBody =>
      '这个对话里的文字、文件和图片记录都会从本机清除，无法撤销。剪贴板记录不受影响。';

  @override
  String get clearConversationConfirmAction => '清空';

  @override
  String get deleteConversation => '删除';

  @override
  String get deleteConversationConfirmTitle => '删除对话？';

  @override
  String get deleteConversationConfirmBody =>
      '会忘记这台设备及其配对权限、关闭连接、清除聊天与剪贴板记录和未发送草稿。你收到或发送的文件不会删除，系统剪贴板当前内容保留。';

  @override
  String get editRemark => '修改备注';

  @override
  String get remarkFieldLabel => '备注';

  @override
  String get remarkHelper => '只在本机显示，代替对方自报的名称或地址，对方看不到。留空即清除。';

  @override
  String get conversationPickOne => '从左边选一个对话，或等待附近设备自动连接。';

  @override
  String conversationUnread(int count) {
    return '[$count]';
  }

  @override
  String sendFileTitle(String peer) {
    return '发送文件给 $peer';
  }

  @override
  String get fieldPath => '路径';

  @override
  String get pathHelper => '粘贴或输入一个文件路径';

  @override
  String get noFileBrowserNote =>
      '这个版本还没有文件选择器：它不带任何插件，而为每个平台各写一个原生对话框是另一件事。目前只能用路径。';

  @override
  String noSuchFile(String path) {
    return '\"$path\" 这里没有文件。';
  }

  @override
  String get fieldFolder => '文件夹';

  @override
  String get folderHelper => '不存在时会自动创建';

  @override
  String get folderRequired => '必须指定一个文件夹：不能让随传输过来的文件名替我们决定保存到哪里。';

  @override
  String get folderNote => '随传输一起过来的文件名不能信任：它只能命名这个文件夹里的文件，跳不出去。';

  @override
  String get acceptIntoFolder => '接收并保存到此文件夹';

  @override
  String get browseFolder => '选择文件夹…';

  @override
  String get changeIncomingFolder => '更改…';

  @override
  String get incomingFolderHint => '以后收到的文件默认保存在这里；每次接收时仍然可以另选一个文件夹。';

  @override
  String get incomingFolderUnset => '每次接收时都会问你保存在哪里。';

  @override
  String get folderNotSaved => '未保存 —— 按回车，或点开别处，就会记下这个文件夹。';

  @override
  String get myPageTitle => '我的';

  @override
  String get myCardDevices => '设备';

  @override
  String myCardDevicesSummary(int count) {
    return '已知设备：$count 台';
  }

  @override
  String get myCardClipboard => '剪贴板';

  @override
  String get myCardClipboardSummary => '同步已开启';

  @override
  String get myCardClipboardSummaryDisabled => '同步已关闭';

  @override
  String get myCardScreenshot => '截图';

  @override
  String get myCardScreenshotSummaryEnabled => '已开启 · 全局快捷键可用';

  @override
  String get myCardScreenshotSummaryDisabled => '已关闭';

  @override
  String get screenshotHotkeyUnavailable => '该快捷键不可用或已被占用';

  @override
  String get myCardSettings => '设置';

  @override
  String get myCardSettingsSummary => '接收文件夹已设置';

  @override
  String get myCardSettingsSummaryUnset => '接收文件夹未设置';

  @override
  String get myCardAbout => '关于';

  @override
  String myCardAboutSummary(String version) {
    return '版本 $version';
  }

  @override
  String myCardAboutSummaryUpdate(String version) {
    return '版本 $version · 有新版本';
  }

  @override
  String get myCardFeedback => '反馈问题或建议';

  @override
  String get myCardFeedbackSummary => 'QQ交流群';

  @override
  String get myViewDetails => '查看详情';

  @override
  String get myCardDevTools => '开发者工具箱';

  @override
  String get myCardDevToolsSummary => '编解码、哈希、时间戳等实用工具';

  @override
  String get devtoolsTitle => '开发者工具箱';

  @override
  String get devtoolsInput => '输入';

  @override
  String get devtoolsOutput => '输出';

  @override
  String get devtoolsOutputEmpty => '输出会显示在这里';

  @override
  String get devtoolsCopied => '已复制';

  @override
  String get devtoolsEncode => '编码';

  @override
  String get devtoolsDecode => '解码';

  @override
  String get devtoolsFormat => '格式化';

  @override
  String get devtoolsMinify => '压缩';

  @override
  String get devtoolsGenerate => '生成';

  @override
  String get devtoolsToolBase64 => 'Base64';

  @override
  String get devtoolsToolUrl => 'URL 编解码';

  @override
  String get devtoolsToolJson => 'JSON';

  @override
  String get devtoolsToolXml => 'XML';

  @override
  String get devtoolsToolHash => '哈希计算';

  @override
  String get devtoolsToolUuid => 'UUID';

  @override
  String get devtoolsToolTimestamp => '时间戳';

  @override
  String get devtoolsToolCron => 'Cron';

  @override
  String get devtoolsToolColor => '颜色转换';

  @override
  String get devtoolsToolWordCount => '字数统计';

  @override
  String get devtoolsToolPassword => '密码生成器';

  @override
  String get devtoolsToolRegex => '正则表达式';

  @override
  String get devtoolsToolDiff => '文本差异';

  @override
  String get devtoolsToolQr => '二维码';

  @override
  String get devtoolsToolHttp => 'HTTP';

  @override
  String get devtoolsTimestampHint => 'Unix 时间戳或 ISO 8601 时间';

  @override
  String get devtoolsTimestampUnixSeconds => 'Unix 秒';

  @override
  String get devtoolsTimestampUnixMillis => 'Unix 毫秒';

  @override
  String get devtoolsTimestampIsoUtc => 'ISO 8601（UTC）';

  @override
  String get devtoolsTimestampIsoLocal => '本地时间';

  @override
  String get devtoolsColorHint => '#RGB、#RRGGBB 或 rgb(r, g, b)';

  @override
  String get devtoolsColorHex => 'HEX';

  @override
  String get devtoolsColorRgb => 'RGB';

  @override
  String get devtoolsColorHsl => 'HSL';

  @override
  String get devtoolsPasswordLength => '长度';

  @override
  String get devtoolsPasswordUpper => '大写字母';

  @override
  String get devtoolsPasswordLower => '小写字母';

  @override
  String get devtoolsPasswordDigits => '数字';

  @override
  String get devtoolsPasswordSymbols => '符号';

  @override
  String get devtoolsPasswordGenerate => '生成';

  @override
  String get devtoolsRegexPattern => '正则表达式';

  @override
  String get devtoolsRegexTestText => '测试文本';

  @override
  String get devtoolsRegexCaseSensitive => '区分大小写';

  @override
  String get devtoolsRegexMultiLine => '多行';

  @override
  String get devtoolsRegexDotAll => '点号匹配换行';

  @override
  String get devtoolsRegexUnicode => 'Unicode';

  @override
  String devtoolsRegexMatchCount(int count) {
    return '$count 个匹配';
  }

  @override
  String get devtoolsRegexNoMatches => '无匹配';

  @override
  String get devtoolsStatsCharacters => '字符数';

  @override
  String get devtoolsStatsNoWhitespace => '字符数（不含空白）';

  @override
  String get devtoolsStatsWords => '单词数';

  @override
  String get devtoolsStatsLines => '行数';

  @override
  String get devtoolsStatsBytes => '字节数（UTF-8）';

  @override
  String get devtoolsQrHint => '用手机相机扫码打开';

  @override
  String get devtoolsQrTooLong => '内容过长，无法生成二维码——请缩短文本';

  @override
  String get devtoolsRegexTimedOut => '表达式耗时过长——请换一个更简单的';

  @override
  String devtoolsRegexTruncated(int kept, int total) {
    return '共 $total 条匹配，仅保留前 $kept 条——复制按钮复制的正是这些';
  }

  @override
  String get devtoolsCopyFailed => '复制失败';

  @override
  String get devtoolsOutputTruncated => '输出过长仅显示开头部分，完整内容请复制';

  @override
  String get devtoolsErrorNotBase64 => '不是合法的 Base64';

  @override
  String get devtoolsErrorBadUrlEncoding => 'URL 编码无效';

  @override
  String get devtoolsErrorNotJson => '不是合法的 JSON';

  @override
  String get devtoolsErrorJsonTooComplex => 'JSON 格式有效，但嵌套深度超出本工具可处理的范围';

  @override
  String get devtoolsErrorBadPattern => '正则表达式无效';

  @override
  String get devtoolsErrorPasswordOptions => '当前选项无法生成密码';

  @override
  String get devtoolsErrorTimestamp => '无法识别的时间戳';

  @override
  String get devtoolsErrorColor => '无法识别的颜色';

  @override
  String get back => '返回';

  @override
  String get devtoolsQrSaved => '二维码已保存';

  @override
  String get devtoolsQrSaveFailed => '无法保存二维码';

  @override
  String get devtoolsErrorNotXml => '不是合法的 XML';

  @override
  String get devtoolsErrorXmlTooComplex => 'XML 格式有效，但嵌套层级超出本工具可处理的范围';

  @override
  String get devtoolsErrorBadCron => '不是合法的 Cron 表达式';

  @override
  String get devtoolsErrorDiffTooLarge => '文本过多无法对比——每侧最多 1500 行';

  @override
  String devtoolsErrorHttpFailed(String detail) {
    return '请求失败：$detail';
  }

  @override
  String get devtoolsDiffBefore => '原文';

  @override
  String get devtoolsDiffAfter => '新文';

  @override
  String get devtoolsCronExpression => 'Cron 表达式';

  @override
  String get devtoolsCronNextRun => '下次运行';

  @override
  String get devtoolsCronNoRuns => '未来 10 年内没有运行时间';

  @override
  String get devtoolsHttpUrl => 'URL';

  @override
  String get devtoolsHttpHeaders => '请求头——每行一个，Name: value';

  @override
  String get devtoolsHttpBody => '请求体';

  @override
  String get devtoolsHttpSend => '发送';

  @override
  String get devtoolsHttpSending => '发送中…';

  @override
  String get devtoolsHttpTruncated => '响应超过 5 MB，已截断';

  @override
  String get devtoolsHttpHeadersTruncated => '响应头过多，仅显示前面部分';

  @override
  String get devtoolsHttpCharsetFallback =>
      '响应声明了本工具无法解码的字符集，正文按 UTF-8 显示，字符可能显示异常';

  @override
  String get devtoolsHttpResponse => '响应';

  @override
  String get devtoolsHttpCancel => '取消';

  @override
  String get devtoolsCopyAll => '复制全部';

  @override
  String get settingsBubbles => '消息气泡';

  @override
  String get bubbleSkinMine => '我发出的气泡';

  @override
  String get bubbleSkinTheirs => '我收到的气泡';

  @override
  String get bubbleSkinCurrentDefault => '主题配色';

  @override
  String get bubbleSkinPickerTitle => '气泡皮肤';

  @override
  String get bubbleSkinSampleMessage => '这是一条消息的样子';

  @override
  String get bubbleSkinSectionDefault => '默认';

  @override
  String get bubbleSkinSectionGradients => '渐变';

  @override
  String get bubbleSkinSectionPictures => '内置图片';

  @override
  String get bubbleSkinCustomGradient => '自定义渐变';

  @override
  String get bubbleSkinChoosePicture => '从文件选择图片…';

  @override
  String get bubbleSkinInkDark => '深色文字';

  @override
  String get bubbleSkinInkLight => '浅色文字';

  @override
  String get bubbleSkinScrimNone => '不压暗';

  @override
  String get bubbleSkinScrimLight => '轻度压暗';

  @override
  String get bubbleSkinScrimHeavy => '重度压暗';

  @override
  String get bubbleSkinDirectionHorizontal => '水平';

  @override
  String get bubbleSkinDirectionVertical => '垂直';

  @override
  String get bubbleSkinDirectionDiagonal => '对角线';

  @override
  String get bubbleSkinAddColour => '添加颜色';

  @override
  String get bubbleSkinRemoveColour => '删除颜色';

  @override
  String get bubbleSkinUseThis => '使用此皮肤';

  @override
  String get bubbleSkinDone => '完成';

  @override
  String get bubbleSkinCustomLabel => '自定义';

  @override
  String get bubbleSkinBadFormat => '这个文件不能当气泡图片 —— 请用 PNG、JPG、WebP 或 BMP。';

  @override
  String get bubbleSkinImportFailed => '图片没能复制进应用目录，因此没有保存。';

  @override
  String get bubbleSkinImageUnavailable => '图片不可用';

  @override
  String get bubbleSkinImageRules =>
      '图片会按居中裁剪填满气泡，所以重要内容请放在画面中央、四周留出余量——短消息的气泡矮，长消息的气泡高。宽度 512 像素以上才够清晰；超过约 2 MB 没有收益。复杂背景会让文字难读，可以用压暗选项保证可读性。支持 PNG、JPG、WebP、BMP，不支持 GIF。应用会保存自己的副本，移动或删除原图都不影响。';

  @override
  String get bubbleSkinPresetBamboo => '竹青';

  @override
  String get bubbleSkinPresetAurora => '晨雾';

  @override
  String get bubbleSkinPresetSakura => '樱粉';

  @override
  String get bubbleSkinPresetHoney => '蜜糖';

  @override
  String get bubbleSkinPresetMeadow => '午后';

  @override
  String get bubbleSkinPresetDusk => '暮色';

  @override
  String get bubbleSkinPresetMint => '薄荷';

  @override
  String get bubbleSkinPresetDuskPhoto => '暮色照片';

  @override
  String get bubbleSkinPresetOcean => '海洋';

  @override
  String get bubbleSkinPresetGraphite => '石墨';

  @override
  String get bubbleSkinPresetApricot => '杏橙';

  @override
  String get bubbleSkinPresetLilac => '丁香';

  @override
  String get aiLoadFailed => 'AI 配置读取失败';

  @override
  String get aiPageHint => '供应商及其密钥只保存在本设备上，不会与设备组共享。网关默认仅监听本机，可切换到局域网。';

  @override
  String get aiCopied => '已复制';

  @override
  String get aiCopyFailed => '复制失败——剪贴板拒绝了写入';

  @override
  String get aiNavGateway => '网关';

  @override
  String get aiSectionProviders => '供应商';

  @override
  String get aiAddProvider => '添加供应商';

  @override
  String get aiProviderCustom => '自定义端点';

  @override
  String get aiProviderGroupCloud => '云端服务';

  @override
  String get aiProviderGroupLocal => '本地运行';

  @override
  String get aiProviderGroupCustom => '自定义';

  @override
  String get aiProviderName => '名称';

  @override
  String get aiProviderApiKey => 'API 密钥';

  @override
  String get aiProviderApiKeyHint => '加密保存在本设备；本地模型可留空';

  @override
  String get aiProviderProxy => '代理';

  @override
  String get aiProviderProxyHint =>
      '仅本供应商使用的 HTTP 代理，例如 http://127.0.0.1:7890——留空直连';

  @override
  String get aiProviderModels => '模型';

  @override
  String aiProviderModelCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已启用 $count 个模型',
    );
    return '$_temp0';
  }

  @override
  String get aiKindPreset => '预设';

  @override
  String get aiKindCustom => '自定义';

  @override
  String get aiKindBuiltin => '内置免费';

  @override
  String get aiKindLocal => '本地';

  @override
  String get aiEditProvider => '供应商';

  @override
  String get aiEndpointHint => '基础地址，例如 https://api.example.com/v1';

  @override
  String get aiFetchModels => '获取模型列表';

  @override
  String get aiFetchEmpty => '供应商没有返回模型';

  @override
  String aiFetchAdded(int count) {
    return '新增 $count 个模型';
  }

  @override
  String get aiFetchNoFree => '没有可添加的免费模型';

  @override
  String get aiModelFree => '免费';

  @override
  String get aiTestConnection => '测试连通';

  @override
  String aiConnectionOk(int count) {
    return '连接正常——供应商报告 $count 个模型';
  }

  @override
  String get aiProtocolOpenaiChat => 'OpenAI Chat';

  @override
  String get aiProtocolOpenaiResponses => 'OpenAI Responses';

  @override
  String get aiProtocolAnthropic => 'Anthropic Messages';

  @override
  String get aiProtocolGemini => 'Gemini';

  @override
  String get aiSectionGroups => '路由组';

  @override
  String get aiAddGroup => '添加路由组';

  @override
  String get aiEditGroup => '路由组';

  @override
  String get aiGroupName => '名称';

  @override
  String get aiGroupMembers => '成员，按顺序尝试';

  @override
  String get aiGroupEmpty => '还没有成员——至少添加一个模型或路由组。';

  @override
  String get aiGroupsEmpty => '还没有路由组。';

  @override
  String aiGroupMemberCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个成员',
    );
    return '$_temp0';
  }

  @override
  String get aiAddMember => '添加成员';

  @override
  String get aiMoveUp => '上移';

  @override
  String get aiMoveDown => '下移';

  @override
  String get aiGatewayTitle => '本地 AI 网关';

  @override
  String get aiGatewayOn => '本机的 OpenAI 兼容工具可以使用已启用的模型';

  @override
  String get aiGatewayOff => '本地工具无法访问已配置的供应商';

  @override
  String get aiGatewayEndpoint => '端点';

  @override
  String get aiGatewayKeys => '网关密钥';

  @override
  String get aiGatewayKeyAdd => '添加网关密钥';

  @override
  String get aiGatewayKeyNameHint => '密钥名称（如：笔记本）';

  @override
  String get aiGatewayKeySecretHint => '自定义密钥（可选）';

  @override
  String get aiGatewayKeyCreate => '创建';

  @override
  String get aiGatewayKeyCancel => '取消';

  @override
  String aiGatewayKeyUsage(int requests, String tokens) {
    return '$requests 次请求 · $tokens token';
  }

  @override
  String get aiGatewayKeyDuplicate => '该密钥已存在';

  @override
  String get aiGatewayKeyReveal => '显示密钥';

  @override
  String get aiGatewayKeyHide => '隐藏密钥';

  @override
  String get aiDeleteKeyTitle => '删除网关密钥？';

  @override
  String get aiDeleteKeyBody => '使用该密钥的客户端会立即失去访问权限。最后一个密钥无法删除。';

  @override
  String get aiGatewayNotListening => '已配置，但当前未在监听';

  @override
  String get aiGatewayNotListeningHint =>
      '网关已启用但绑定失败——请检查端口是否被占用，然后把网关关掉再打开（或重启应用）。';

  @override
  String get aiGatewayHint => '把 OpenAI 兼容客户端的地址指向此端点，并把网关密钥作为 API 密钥。';

  @override
  String get aiGatewayScope => '监听范围';

  @override
  String get aiGatewayScopeLoopback => '仅本机';

  @override
  String get aiGatewayScopeLan => '局域网';

  @override
  String get aiGatewayLanEndpoint => '局域网端点';

  @override
  String get aiGatewayLanHint =>
      '局域网模式会通过明文 HTTP 响应所有网卡，网络内任何拿到网关密钥的设备都能使用已配置的供应商。请妥善保管密钥，并仅在可信网络中启用。';

  @override
  String get aiGatewayLanConfirmTitle => '在局域网中开放网关？';

  @override
  String get aiGatewayLanConfirmBody =>
      '局域网模式将监听所有网卡并以明文 HTTP 提供服务——网关密钥可能在网络中被窃听。仅在可信网络中启用。';

  @override
  String get aiGatewayLanConfirmAction => '启用';

  @override
  String get aiGatewayKeysCorrupt => '网关密钥文件已损坏，无法读取——在文件修复前现有密钥不可用。';

  @override
  String get aiRoutingTitle => '路由';

  @override
  String get aiRoutingSource => 'Agent';

  @override
  String get aiRoutingGateway => '网关';

  @override
  String aiRoutingCooling(int seconds) {
    return '冷却中 ${seconds}s';
  }

  @override
  String get aiRoutingFailed => '上次请求失败';

  @override
  String get aiRoutingAnswering => '回答中…';

  @override
  String aiRoutingLiveAnswering(String stats) {
    return '回答中… · $stats';
  }

  @override
  String aiRoutingLiveTokens(String tokens) {
    return '≈$tokens token';
  }

  @override
  String aiRoutingLiveRate(String rate) {
    return '≈$rate token/s';
  }

  @override
  String get aiRoutingEmpty => '还没有供应商。';

  @override
  String aiRoutingMoreProviders(int count) {
    return '另有 $count 个供应商在请求';
  }

  @override
  String get aiRequestsTitle => '请求记录';

  @override
  String get aiRequestsWindow => '最近 7 天';

  @override
  String get aiRequestsLive => '实时';

  @override
  String get aiRequestsLiveWindow => '最近 3 小时';

  @override
  String get aiRequestsAll => '所有历史';

  @override
  String get aiRequestsEmpty => '暂无请求记录。';

  @override
  String aiLogSeconds(String value) {
    return '$value秒';
  }

  @override
  String aiLogMetrics(
    String duration,
    String ttft,
    String tokens,
    String percent,
    String speed,
  ) {
    return '$duration · 首字耗时 $ttft · $tokens token · 缓存 $percent · $speed token/秒';
  }

  @override
  String get aiLogInputUncached => '输入（未缓存）';

  @override
  String get aiLogOutput => '输出';

  @override
  String get aiLogCacheRead => '缓存读取';

  @override
  String get aiLogCacheWrite => '缓存写入';

  @override
  String get aiDeleteProviderTitle => '删除供应商？';

  @override
  String get aiDeleteProviderBody => '供应商的密钥和模型将被删除，所有指向它的路由组成员也会被一并清除。';

  @override
  String get aiDeleteGroupTitle => '删除路由组？';

  @override
  String get aiDeleteGroupBody =>
      '该路由组将从 /v1/models 中消失。把它列为成员的其他路由组会保留该引用，但将无法再解析。';

  @override
  String get kindGroup => '群聊';

  @override
  String get kindGroupCtl => '群更新';

  @override
  String get refusalGroupUnavailable => '该群在本设备上已不可用。';

  @override
  String get newGroup => '发起群聊';

  @override
  String get createGroupTitle => '发起群聊';

  @override
  String get fieldGroupName => '群名称';

  @override
  String get groupNameHint => '所有成员都能看到';

  @override
  String get groupNameRequired => '请填写群名称。';

  @override
  String get groupMembersField => '成员';

  @override
  String get groupMembersHint => '设备组内的设备';

  @override
  String get groupNoMembers => '至少选择一台其他设备。';

  @override
  String get groupNoCandidates => '设备组里还没有其他设备。';

  @override
  String get groupCreate => '创建';

  @override
  String groupMembersSummary(int total, int online) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: '$total 台设备',
    );
    return '$_temp0 · $online 台在线';
  }

  @override
  String get groupDissolvedBadge => '已解散';

  @override
  String get groupReadOnly => '群聊已解散，历史消息仍可查看，但不能再发送。';

  @override
  String get groupRename => '重命名群聊';

  @override
  String get groupManageMembers => '管理成员';

  @override
  String get groupAddMembers => '添加成员';

  @override
  String get groupRemoveMember => '移出群聊';

  @override
  String get groupDissolve => '解散群聊';

  @override
  String get groupDissolveConfirmTitle => '解散群聊？';

  @override
  String get groupDissolveConfirmBody => '群聊对所有成员结束，各设备上的历史记录仍保留，且不能再发送消息。';

  @override
  String get groupDissolveConfirmAction => '解散';

  @override
  String get groupLeave => '退出群聊';

  @override
  String get groupLeaveConfirmTitle => '退出群聊？';

  @override
  String get groupLeaveConfirmBody => '退出后将不再收到群聊消息，也不能再发送。创建者可以将你重新加入。';

  @override
  String get groupLeaveConfirmAction => '退出';

  @override
  String get deleteGroupConfirmTitle => '删除群聊？';

  @override
  String get deleteGroupConfirmBody => '群聊及其历史仅从本设备删除，其他成员不受影响。';

  @override
  String get groupEventCreate => '群聊已创建';

  @override
  String get groupEventRename => '群聊已重命名';

  @override
  String groupEventAdd(String name) {
    return '$name 加入了群聊';
  }

  @override
  String groupEventRemove(String name) {
    return '$name 被移出了群聊';
  }

  @override
  String get groupEventDissolve => '群聊已解散';

  @override
  String groupEventLeave(String name) {
    return '$name 已退出群聊';
  }

  @override
  String get sysQueueFull => '部分排队消息已丢弃——等待发送的消息过多。';

  @override
  String get sysSendFailed => '一条排队消息未能送达。';

  @override
  String get messageGroupQueued => '排队中';

  @override
  String get messageGroupQueuedHint => '等待成员上线后发送';

  @override
  String groupOwedMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '正在送达给其余 $count 位成员',
    );
    return '$_temp0';
  }

  @override
  String get mentionedYou => '提到了你';

  @override
  String get groupMembersTitle => '成员';

  @override
  String get groupMemberSelf => '本机';

  @override
  String get groupMemberCreator => '群主';

  @override
  String groupMemberRemoveConfirm(String name) {
    return '将 $name 移出群聊？';
  }

  @override
  String groupRemoveMemberTooltip(String name) {
    return '将 $name 移出群聊';
  }

  @override
  String groupAddMemberTooltip(String name) {
    return '将 $name 加入群聊';
  }

  @override
  String get aiPolishTooltip => 'AI 美化';

  @override
  String get aiPolishNoRuntime => '本机尚未配置 AI';

  @override
  String get aiPolishNoModel => '没有可用的 AI 模型';

  @override
  String aiPolishFailed(String error) {
    return '美化失败：$error';
  }

  @override
  String get aiPolishPreviewTitle => '美化预览';

  @override
  String get aiPolishReplace => '替换';

  @override
  String get aiPolishDiscarded => '会话已不在前台，美化结果未应用';

  @override
  String get aiSectionSettings => '设置';

  @override
  String get aiDefaultModel => '默认模型';

  @override
  String get aiDefaultModelAuto => '自动';

  @override
  String get aiDefaultModelHint =>
      '应用内 AI 功能（如美化消息草稿）默认使用的模型。「自动」优先使用路由组，其次第一个可用模型。';

  @override
  String get aiPolishPromptTitle => '美化提示词';

  @override
  String get aiPolishPromptHint => '每次美化请求携带的系统提示词。留空使用内置默认提示词。';
}
