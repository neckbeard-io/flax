// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appName => 'Flax';

  @override
  String get connectToMusicServer => '连接到您的音乐服务器';

  @override
  String get serverName => '服务器名称';

  @override
  String get serverNameHint => '我的服务器';

  @override
  String get serverUrl => '服务器地址';

  @override
  String get serverUrlHint => 'https://music.example.com';

  @override
  String get username => '用户名';

  @override
  String get password => '密码';

  @override
  String get connect => '连接';

  @override
  String get connecting => '正在连接...';

  @override
  String get required => '必填';

  @override
  String get enterValidUrl => '请输入包含 http(s):// 的有效网址';

  @override
  String get language => '语言';

  @override
  String get systemDefault => '系统默认';

  @override
  String get navAlbums => '专辑';

  @override
  String get navArtists => '艺术家';

  @override
  String get navPlaylists => '播放列表';

  @override
  String get navDownloads => '下载';

  @override
  String get navSettings => '设置';

  @override
  String get navSearch => '搜索';

  @override
  String get settingsTitle => '设置';

  @override
  String get appearance => '外观与界面';

  @override
  String get theme => '主题';

  @override
  String get themeMode => '浅色或深色';

  @override
  String get themeSystem => '跟随系统';

  @override
  String get themeLight => '浅色';

  @override
  String get themeDark => '深色';

  @override
  String get amoledBlack => 'AMOLED 纯黑';

  @override
  String get amoledBlackSubtitle => '为所有深色主题使用纯黑背景，适合 OLED 屏幕';

  @override
  String get colorTheme => '颜色主题';

  @override
  String get colorThemeHint => '每个主题都有浅色和深色版本';

  @override
  String get themePaletteDevice => '设备';

  @override
  String get themePaletteDeviceDescription => '您的壁纸或强调色';

  @override
  String get themePaletteFlax => 'Flax';

  @override
  String get themePaletteFlaxDescription => '经典紫罗兰';

  @override
  String get themePaletteAlbum => '专辑';

  @override
  String get themePaletteAlbumDescription => '颜色随正在播放的封面变化';

  @override
  String get themePaletteEvergreen => '常青';

  @override
  String get themePaletteEvergreenDescription => '森林绿，昼夜皆宜';

  @override
  String get themePaletteNord => 'Nord';

  @override
  String get themePaletteNordDescription => '北极般柔和的蓝色';

  @override
  String get themePaletteCatppuccin => 'Catppuccin';

  @override
  String get themePaletteCatppuccinDescription => '柔和的粉彩';

  @override
  String get themePaletteDracula => 'Dracula';

  @override
  String get themePaletteDraculaDescription => '炭灰上的紫与粉';

  @override
  String get themePaletteGruvbox => 'Gruvbox';

  @override
  String get themePaletteGruvboxDescription => '复古暖棕与橙色';

  @override
  String get themePaletteSynthwave => 'Synthwave';

  @override
  String get themePaletteSynthwaveDescription => '霓虹洋红与青色';

  @override
  String get audioAndPlayback => '音频与播放';

  @override
  String get storageAndCaching => '存储与缓存';

  @override
  String get networkAndStreaming => '网络与串流';

  @override
  String get aboutAndSystem => '关于与系统';

  @override
  String get nowPlaying => '正在播放';

  @override
  String get queue => '播放队列';

  @override
  String get play => '播放';

  @override
  String get pause => '暂停';

  @override
  String get next => '下一首';

  @override
  String get previous => '上一首';

  @override
  String get cancel => '取消';

  @override
  String get save => '保存';

  @override
  String get delete => '删除';

  @override
  String get done => '完成';

  @override
  String get retry => '重试';

  @override
  String get error => '错误';

  @override
  String trackCount(int count) {
    return '$count 首曲目';
  }

  @override
  String albumCount(int count) {
    return '$count 张专辑';
  }

  @override
  String get untrustedCertificate =>
      '服务器的证书不受信任。它可能是自签名证书，也可能有人正在拦截连接。只有在您确定此服务器使用自签名证书时才继续。';

  @override
  String get addWithoutVerifying => '跳过验证并添加';

  @override
  String get serverConnectionTitle => '服务器连接';

  @override
  String get noServerFound => '未找到服务器';

  @override
  String get localLanBadge => '本地局域网';

  @override
  String get remoteBadge => '远程';

  @override
  String activeUrl(String url) {
    return '当前网址：$url';
  }

  @override
  String connectedWifi(String ssid) {
    return '已连接的 Wi-Fi：$ssid';
  }

  @override
  String get statusConnectedLocal => '已通过本地网络直接连接';

  @override
  String statusConnectedLocalOn(String ssid) {
    return '已通过本地网络直接连接（$ssid）';
  }

  @override
  String get statusLocalUnreachableFallback => '无法访问本地端点。已改用外部网址。';

  @override
  String get statusLocalUnreachable => '无法访问本地端点';

  @override
  String get securitySection => '安全';

  @override
  String get verifyCertificates => '验证证书';

  @override
  String get verifyCertificatesSubtitle =>
      '关闭后，您与服务器之间网络上的任何人都可以读取您的密码和通信内容。仅适用于使用自签名证书的服务器。';

  @override
  String get localNetworkTarget => '本地网络目标';

  @override
  String get localNetworkTargetDescription =>
      '在家庭 Wi-Fi 网络中将请求直接发送到您的服务器。可绕过 NAT 回环、CGNAT 和带宽限制。';

  @override
  String get enableLocalEndpoint => '启用本地局域网端点';

  @override
  String get enableLocalEndpointSubtitle => '在家庭 Wi-Fi 中通过本地 IP 连接';

  @override
  String get localEndpointSettings => '本地端点设置';

  @override
  String get localHostLabel => '本地 IP / 主机名';

  @override
  String get portLabel => '端口';

  @override
  String resolvedLocalUrl(String url) {
    return '解析后的本地网址：$url';
  }

  @override
  String get testLocalConnection => '测试本地连接';

  @override
  String get testEnterHost => '请输入有效的 IP 地址或主机名';

  @override
  String get testInvalidEndpoint => '端点配置无效';

  @override
  String testConnected(int ms) {
    return '连接成功（$ms ms）';
  }

  @override
  String testUnreachable(String url) {
    return '无法访问 $url。请检查服务器 IP、端口和 Wi-Fi 连接。';
  }

  @override
  String get targetWifiNetworks => '目标 Wi-Fi 网络（SSID）';

  @override
  String get targetWifiNetworksDescription =>
      '指定可以访问此本地 IP 的 Wi-Fi 网络名称。若留空，将在任何 Wi-Fi 或以太网上自动尝试本地目标。';

  @override
  String addCurrentWifi(String ssid) {
    return '添加当前 Wi-Fi：“$ssid”';
  }

  @override
  String get refreshWifiName => '刷新 Wi-Fi 名称';

  @override
  String get detectCurrentWifi => '检测当前 Wi-Fi';

  @override
  String get noSsidsConfigured => '未配置 SSID。将在所有 Wi-Fi 和以太网网络上尝试直接本地连接。';

  @override
  String get addSsidManually => '手动添加 Wi-Fi SSID';

  @override
  String get addSsidHint => '例如 MyHomeNetwork_5G';

  @override
  String get addSsid => '添加 SSID';

  @override
  String get failoverAndProbing => '故障转移与探测';

  @override
  String get automaticFailover => '自动故障转移到外部网址';

  @override
  String get automaticFailoverSubtitle =>
      '如果在匹配的 Wi-Fi 上无法访问本地端点，则无缝回退到服务器的外部网址';

  @override
  String get probeTimeout => '探测超时';

  @override
  String probeTimeoutSubtitle(int ms) {
    return '验证本地端点时的最长等待时间：$ms ms';
  }

  @override
  String get serversAndConnection => '服务器与连接';

  @override
  String serverOnLocalLan(String url) {
    return '本地局域网（$url）';
  }

  @override
  String get probingLocalEndpoint => '正在探测本地端点…';

  @override
  String get localUnreachableRemoteFallback => '本地无法访问 · 已回退到远程';

  @override
  String get connectionSettings => '连接设置';

  @override
  String get removeServerTitle => '移除服务器？';

  @override
  String removeServerMessage(String name) {
    return '移除“$name”？';
  }

  @override
  String get remove => '移除';

  @override
  String get addServer => '添加服务器';

  @override
  String get localTargetDisabled => '已停用 · 通过远程网址连接';

  @override
  String localTargetActive(String url) {
    return '使用中：$url';
  }

  @override
  String localTargetActiveOn(String url, String ssid) {
    return '使用中：$url（“$ssid”）';
  }

  @override
  String get localTargetUnreachable => '无法访问 · 已通过远程连接';

  @override
  String localTargetUnreachableOn(String ssid) {
    return '在“$ssid”上无法访问 · 已通过远程连接';
  }

  @override
  String localTargetAway(String url) {
    return '远程：$url · 不在家庭 Wi-Fi 中';
  }

  @override
  String get shareQueue => '在设备间共享播放队列';

  @override
  String get shareQueueOn => '播放队列和播放位置会保存到服务器，并由您的其他设备接续';

  @override
  String get shareQueueOff => '此设备的播放队列不会保存到服务器，也不会被其他设备的队列替换';

  @override
  String get artistEyebrow => '艺术家';

  @override
  String get shuffle => '随机播放';

  @override
  String get discography => '唱片目录';

  @override
  String get releaseGroupAlbums => '专辑';

  @override
  String get releaseGroupEpsSingles => 'EP 和单曲';

  @override
  String get releaseGroupLive => '现场';

  @override
  String get releaseGroupCompilations => '合辑';

  @override
  String get releaseGroupOther => '其他发行';

  @override
  String releaseCount(int count) {
    return '$count 张唱片';
  }

  @override
  String releasesDownloaded(int downloaded, int total) {
    return '已下载 $downloaded/$total 张唱片';
  }

  @override
  String get popular => '热门歌曲';

  @override
  String get similarArtists => '相似艺术家';

  @override
  String get readMore => '阅读更多';

  @override
  String get aboutEyebrow => '简介';

  @override
  String get viewGrid => '网格';

  @override
  String get viewList => '列表';

  @override
  String get columnTitle => '标题';

  @override
  String get columnYear => '年份';

  @override
  String get columnTracks => '曲目';

  @override
  String get columnLength => '时长';

  @override
  String get columnRating => '评分';

  @override
  String get androidAutoSettings => 'Android Auto';

  @override
  String get androidAutoTabs => '标签页';

  @override
  String get androidAutoTabsHint => '您最多可以选择 4 个。车机会按此顺序显示。';

  @override
  String get androidAutoTabRecentlyAdded => '最近添加';

  @override
  String get androidAutoTabFavorites => '收藏';

  @override
  String get audioDevices => '音频设备';

  @override
  String audioDevicesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个设备',
      zero: '暂无设备',
    );
    return '$_temp0';
  }

  @override
  String get audioDevicesEmpty => '暂无设备。Flax 通过某个输出设备播放后，该设备会显示在这里。';

  @override
  String get audioDeviceConnected => '当前已连接';

  @override
  String audioDeviceLastUsed(String date) {
    return '上次使用：$date';
  }

  @override
  String eqProfileCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个配置',
    );
    return '$_temp0';
  }

  @override
  String get audioDeviceAutoSwitch => '自动切换均衡器';

  @override
  String get audioDeviceAutoSwitchSubtitle => '当此设备成为输出设备时，恢复其默认配置';

  @override
  String get audioDeviceDefaultProfile => '默认配置';

  @override
  String get audioDeviceRename => '重命名设备';

  @override
  String get deviceNameLabel => '名称';

  @override
  String get audioDeviceRenameHelper => '留空则使用系统提供的名称';

  @override
  String get audioDeviceForget => '移除设备';

  @override
  String audioDeviceForgetTitle(String name) {
    return '移除 $name？';
  }

  @override
  String get audioDeviceForgetMessage => '其均衡器配置也会一并删除。下次使用时会重新添加，且不应用均衡器。';

  @override
  String get audioDeviceForgetInUse => '无法移除正在使用的设备';

  @override
  String get forget => '移除';

  @override
  String get rename => '重命名';

  @override
  String get eqOutputDevice => '输出设备';

  @override
  String get eqProfile => '配置';

  @override
  String eqProfileDefaultName(String name) {
    return '$name（默认）';
  }

  @override
  String get eqNoProfile => '无配置';

  @override
  String get eqAutoSwitch => '自动切换';

  @override
  String get eqAutoSwitchTooltip => '当此设备成为输出设备时，切换到其默认配置';

  @override
  String get eqProfileActions => '配置操作';

  @override
  String get eqProfileNew => '新建配置…';

  @override
  String get eqProfileNewHelper => '以当前设置的副本开始。您所做的更改会随时保存到正在使用的配置中。';

  @override
  String get eqProfileRename => '重命名配置…';

  @override
  String get eqProfileMakeDefault => '设为默认';

  @override
  String get eqProfileDelete => '删除配置';

  @override
  String eqProfileDeleteTitle(String name) {
    return '删除 $name？';
  }

  @override
  String get eqProfileNameLabel => '配置名称';

  @override
  String get eqProfileKeepOne => '每个设备至少保留一个配置';

  @override
  String get audioDevicesManage => '管理设备';

  @override
  String get playlistHeading => '播放列表';

  @override
  String get noPlaylists => '此服务器上没有播放列表';

  @override
  String get noCachedPlaylists => '没有已缓存供离线使用的播放列表';

  @override
  String get playlistEmpty => '此播放列表没有曲目';

  @override
  String get noCachedPlaylistTracks => '此播放列表没有已缓存的曲目';

  @override
  String get playlistNotFound => '未找到播放列表';

  @override
  String get cachePlaylistOffline => '缓存播放列表以供离线使用';

  @override
  String get completePlaylistCaching => '完成缓存播放列表';

  @override
  String get removePlaylistFromCache => '从缓存中移除播放列表';

  @override
  String get removeCachedTracks => '移除已缓存的曲目';

  @override
  String get queueNext => '下一首播放';

  @override
  String get queueLast => '最后播放';

  @override
  String cachingPlaylist(String name) {
    return '正在缓存“$name”...';
  }

  @override
  String removedPlaylistFromCache(String name) {
    return '已从离线缓存中移除“$name”';
  }

  @override
  String get navPlaylistsShort => '播放列表';

  @override
  String get unknownAlbum => '未知专辑';

  @override
  String get unknownArtist => '未知艺术家';

  @override
  String queuePosition(int current, int total) {
    return '第 $current 首，共 $total 首';
  }

  @override
  String queueTotalTime(String duration) {
    return '共 $duration';
  }

  @override
  String queueTimeLeft(String duration) {
    return '剩余 $duration';
  }

  @override
  String get queueShowPlaying => '显示正在播放的曲目';

  @override
  String get viewDownloads => '查看下载';

  @override
  String activeDownloadCount(int count) {
    return '$count 项下载正在进行';
  }

  @override
  String get downloadTightTitle => '存储空间即将用尽';

  @override
  String downloadTightBody(String size, int percent) {
    return '此下载需要 $size，完成后您的存储空间将使用 $percent%。';
  }

  @override
  String get downloadAnyway => '仍然下载';

  @override
  String get downloadTooBigTitle => '存储空间不足';

  @override
  String downloadTooBigBody(String size, String usable) {
    return '此下载需要 $size，而 flax 可用空间为 $usable。请释放一些空间后重试。';
  }

  @override
  String get streamedMusicLimit => '流媒体音乐上限';

  @override
  String get streamedMusicLimitDescription =>
      '自动缓存的音乐最多保留多少。最久未播放的会最先移除。您下载的音乐绝不会被移除。';

  @override
  String musicStored(String size) {
    return '$size 音乐';
  }

  @override
  String musicStoredDeviceFull(String size, int percent) {
    return '$size 音乐 · 存储空间已用 $percent%';
  }
}
