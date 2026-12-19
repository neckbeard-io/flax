// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Japanese (`ja`).
class AppLocalizationsJa extends AppLocalizations {
  AppLocalizationsJa([String locale = 'ja']) : super(locale);

  @override
  String get appName => 'Flax';

  @override
  String get connectToMusicServer => '音楽サーバーに接続';

  @override
  String get serverName => 'サーバー名';

  @override
  String get serverNameHint => 'マイサーバー';

  @override
  String get serverUrl => 'サーバーURL';

  @override
  String get serverUrlHint => 'https://music.example.com';

  @override
  String get username => 'ユーザー名';

  @override
  String get password => 'パスワード';

  @override
  String get connect => '接続';

  @override
  String get connecting => '接続中...';

  @override
  String get required => '必須';

  @override
  String get enterValidUrl => 'http(s):// を含む有効なURLを入力してください';

  @override
  String get language => '言語';

  @override
  String get systemDefault => 'システムデフォルト';

  @override
  String get navAlbums => 'アルバム';

  @override
  String get navArtists => 'アーティスト';

  @override
  String get navPlaylists => 'プレイリスト';

  @override
  String get navDownloads => 'ダウンロード';

  @override
  String get navSettings => '設定';

  @override
  String get navSearch => '検索';

  @override
  String get settingsTitle => '設定';

  @override
  String get appearance => '外観とインターフェース';

  @override
  String get theme => 'テーマ';

  @override
  String get themeMode => 'ライトまたはダーク';

  @override
  String get themeSystem => 'システム';

  @override
  String get themeLight => 'ライト';

  @override
  String get themeDark => 'ダーク';

  @override
  String get amoledBlack => 'AMOLED ピュアブラック';

  @override
  String get amoledBlackSubtitle => 'すべてのダークテーマの背景を純黒にします（OLED 画面向け）';

  @override
  String get colorTheme => 'カラーテーマ';

  @override
  String get colorThemeHint => 'どのテーマにもライト版とダーク版があります';

  @override
  String get themePaletteDevice => 'デバイス';

  @override
  String get themePaletteDeviceDescription => '壁紙またはアクセントカラー';

  @override
  String get themePaletteFlax => 'Flax';

  @override
  String get themePaletteFlaxDescription => 'クラシックなバイオレット';

  @override
  String get themePaletteAlbum => 'アルバム';

  @override
  String get themePaletteAlbumDescription => '再生中のジャケットに合わせた色';

  @override
  String get themePaletteEvergreen => 'エバーグリーン';

  @override
  String get themePaletteEvergreenDescription => '森の緑、夜も昼も';

  @override
  String get themePaletteNord => 'Nord';

  @override
  String get themePaletteNordDescription => '北極のような落ち着いたブルー';

  @override
  String get themePaletteCatppuccin => 'Catppuccin';

  @override
  String get themePaletteCatppuccinDescription => 'やわらかなパステル';

  @override
  String get themePaletteDracula => 'Dracula';

  @override
  String get themePaletteDraculaDescription => 'チャコールに紫とピンク';

  @override
  String get themePaletteGruvbox => 'Gruvbox';

  @override
  String get themePaletteGruvboxDescription => 'レトロで温かみのあるブラウンとオレンジ';

  @override
  String get themePaletteSynthwave => 'Synthwave';

  @override
  String get themePaletteSynthwaveDescription => 'ネオンのマゼンタとシアン';

  @override
  String get audioAndPlayback => 'オーディオと再生';

  @override
  String get storageAndCaching => 'ストレージとキャッシュ';

  @override
  String get networkAndStreaming => 'ネットワークとストリーミング';

  @override
  String get aboutAndSystem => '情報とシステム';

  @override
  String get nowPlaying => '再生中';

  @override
  String get queue => '再生キュー';

  @override
  String get play => '再生';

  @override
  String get pause => '一時停止';

  @override
  String get next => '次へ';

  @override
  String get previous => '前へ';

  @override
  String get cancel => 'キャンセル';

  @override
  String get save => '保存';

  @override
  String get delete => '削除';

  @override
  String get done => '完了';

  @override
  String get retry => '再試行';

  @override
  String get error => 'エラー';

  @override
  String trackCount(int count) {
    return '$count曲';
  }

  @override
  String albumCount(int count) {
    return '$countアルバム';
  }

  @override
  String get untrustedCertificate =>
      'サーバーの証明書は信頼されていません。自己署名証明書であるか、誰かが通信を傍受している可能性があります。このサーバーが自己署名証明書を使用していることが分かっている場合にのみ続行してください。';

  @override
  String get addWithoutVerifying => '検証せずに追加';

  @override
  String get serverConnectionTitle => 'サーバー接続';

  @override
  String get noServerFound => 'サーバーが見つかりません';

  @override
  String get localLanBadge => 'ローカルLAN';

  @override
  String get remoteBadge => 'リモート';

  @override
  String activeUrl(String url) {
    return '使用中のURL: $url';
  }

  @override
  String connectedWifi(String ssid) {
    return '接続中のWi-Fi: $ssid';
  }

  @override
  String get statusConnectedLocal => 'ローカルネットワーク経由で直接接続しています';

  @override
  String statusConnectedLocalOn(String ssid) {
    return 'ローカルネットワーク経由で直接接続しています（$ssid）';
  }

  @override
  String get statusLocalUnreachableFallback =>
      'ローカルエンドポイントに接続できません。外部URL経由で接続しています。';

  @override
  String get statusLocalUnreachable => 'ローカルエンドポイントに接続できません';

  @override
  String get securitySection => 'セキュリティ';

  @override
  String get verifyCertificates => '証明書を検証';

  @override
  String get verifyCertificatesSubtitle =>
      'オフにすると、あなたとサーバーの間のネットワーク上の誰もが、パスワードと通信内容を読み取れるようになります。自己署名証明書のサーバーの場合にのみオフにしてください。';

  @override
  String get localNetworkTarget => 'ローカルネットワーク接続先';

  @override
  String get localNetworkTargetDescription =>
      '自宅のWi-Fiでは、リクエストをサーバーに直接送ります。ヘアピンNAT、CGNAT、帯域制限を回避できます。';

  @override
  String get enableLocalEndpoint => 'ローカルLANエンドポイントを有効にする';

  @override
  String get enableLocalEndpointSubtitle => '自宅のWi-FiではローカルIPで接続します';

  @override
  String get localEndpointSettings => 'ローカルエンドポイントの設定';

  @override
  String get localHostLabel => 'ローカルIP / ホスト名';

  @override
  String get portLabel => 'ポート';

  @override
  String resolvedLocalUrl(String url) {
    return '解決されたローカルURL: $url';
  }

  @override
  String get testLocalConnection => 'ローカル接続をテスト';

  @override
  String get testEnterHost => '有効なIPアドレスまたはホスト名を入力してください';

  @override
  String get testInvalidEndpoint => 'エンドポイントの設定が無効です';

  @override
  String testConnected(int ms) {
    return '接続に成功しました（$ms ms）';
  }

  @override
  String testUnreachable(String url) {
    return '$url に接続できません。サーバーのIP、ポート、Wi-Fi接続を確認してください。';
  }

  @override
  String get targetWifiNetworks => '対象のWi-Fiネットワーク（SSID）';

  @override
  String get targetWifiNetworksDescription =>
      'このローカルIPに接続できるWi-Fiネットワーク名を指定します。空の場合は、どのWi-Fiやイーサネットでも自動的にローカル接続先を試します。';

  @override
  String addCurrentWifi(String ssid) {
    return '現在のWi-Fiを追加: 「$ssid」';
  }

  @override
  String get refreshWifiName => 'Wi-Fi名を更新';

  @override
  String get detectCurrentWifi => '現在のWi-Fiを検出';

  @override
  String get noSsidsConfigured =>
      'SSIDが設定されていません。すべてのWi-Fiとイーサネットでローカルへの直接接続を試みます。';

  @override
  String get addSsidManually => 'Wi-Fi SSIDを手動で追加';

  @override
  String get addSsidHint => '例: MyHomeNetwork_5G';

  @override
  String get addSsid => 'SSIDを追加';

  @override
  String get failoverAndProbing => 'フェイルオーバーと接続確認';

  @override
  String get automaticFailover => '外部URLへ自動でフェイルオーバー';

  @override
  String get automaticFailoverSubtitle =>
      '一致するWi-Fiでローカルエンドポイントに接続できない場合、サーバーの外部URLにシームレスに切り替えます';

  @override
  String get probeTimeout => '接続確認のタイムアウト';

  @override
  String probeTimeoutSubtitle(int ms) {
    return 'ローカルエンドポイント確認時の最大待ち時間: $ms ms';
  }

  @override
  String get serversAndConnection => 'サーバーと接続';

  @override
  String serverOnLocalLan(String url) {
    return 'ローカルLAN（$url）';
  }

  @override
  String get probingLocalEndpoint => 'ローカルエンドポイントを確認中…';

  @override
  String get localUnreachableRemoteFallback => 'ローカル接続不可・リモートに切り替え';

  @override
  String get connectionSettings => '接続設定';

  @override
  String get removeServerTitle => 'サーバーを削除しますか？';

  @override
  String removeServerMessage(String name) {
    return '「$name」を削除しますか？';
  }

  @override
  String get remove => '削除';

  @override
  String get addServer => 'サーバーを追加';

  @override
  String get localTargetDisabled => '無効・リモートURLで接続';

  @override
  String localTargetActive(String url) {
    return '使用中: $url';
  }

  @override
  String localTargetActiveOn(String url, String ssid) {
    return '使用中: $url（「$ssid」）';
  }

  @override
  String get localTargetUnreachable => '接続不可・リモート経由';

  @override
  String localTargetUnreachableOn(String ssid) {
    return '「$ssid」では接続不可・リモート経由';
  }

  @override
  String localTargetAway(String url) {
    return 'リモート: $url・自宅のWi-Fi外';
  }

  @override
  String get shareQueue => 'デバイス間で再生キューを共有';

  @override
  String get shareQueueOn => '再生キューと再生位置をサーバーに保存し、他のデバイスに引き継ぎます';

  @override
  String get shareQueueOff =>
      'このデバイスの再生キューはサーバーに保存されず、他のデバイスのキューに置き換えられることもありません';

  @override
  String get artistEyebrow => 'アーティスト';

  @override
  String get shuffle => 'シャッフル';

  @override
  String get discography => 'ディスコグラフィー';

  @override
  String get releaseGroupAlbums => 'アルバム';

  @override
  String get releaseGroupEpsSingles => 'EP・シングル';

  @override
  String get releaseGroupLive => 'ライブ';

  @override
  String get releaseGroupCompilations => 'コンピレーション';

  @override
  String get releaseGroupOther => 'その他のリリース';

  @override
  String releaseCount(int count) {
    return '$count作品';
  }

  @override
  String releasesDownloaded(int downloaded, int total) {
    return '$total作品中$downloaded作品をダウンロード済み';
  }

  @override
  String get popular => '人気曲';

  @override
  String get similarArtists => '類似アーティスト';

  @override
  String get readMore => '続きを読む';

  @override
  String get aboutEyebrow => '概要';

  @override
  String get viewGrid => 'グリッド';

  @override
  String get viewList => 'リスト';

  @override
  String get columnTitle => 'タイトル';

  @override
  String get columnYear => '年';

  @override
  String get columnTracks => '曲数';

  @override
  String get columnLength => '時間';

  @override
  String get columnRating => '評価';

  @override
  String get androidAutoSettings => 'Android Auto';

  @override
  String get androidAutoTabs => 'タブ';

  @override
  String get androidAutoTabsHint => '最大 4 つまで選択してください。車にはこの順番で表示されます。';

  @override
  String get androidAutoTabRecentlyAdded => '最近追加した項目';

  @override
  String get androidAutoTabFavorites => 'お気に入り';

  @override
  String get audioDevices => 'オーディオデバイス';

  @override
  String audioDevicesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 台のデバイス',
      zero: 'デバイスはまだありません',
    );
    return '$_temp0';
  }

  @override
  String get audioDevicesEmpty => 'デバイスはまだありません。Flax で再生すると、使用中の出力先がここに追加されます。';

  @override
  String get audioDeviceConnected => '接続中';

  @override
  String audioDeviceLastUsed(String date) {
    return '最終使用: $date';
  }

  @override
  String eqProfileCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 個のプロファイル',
    );
    return '$_temp0';
  }

  @override
  String get audioDeviceAutoSwitch => 'EQ を自動で切り替える';

  @override
  String get audioDeviceAutoSwitchSubtitle => 'このデバイスが出力先になると既定のプロファイルを復元します';

  @override
  String get audioDeviceDefaultProfile => '既定のプロファイル';

  @override
  String get audioDeviceRename => 'デバイス名を変更';

  @override
  String get deviceNameLabel => '名前';

  @override
  String get audioDeviceRenameHelper => 'システムの名前を使う場合は空欄にしてください';

  @override
  String get audioDeviceForget => 'デバイスを削除';

  @override
  String audioDeviceForgetTitle(String name) {
    return '$name を削除しますか？';
  }

  @override
  String get audioDeviceForgetMessage =>
      'EQ プロファイルも削除されます。次回使用時に、EQ なしの状態で再び追加されます。';

  @override
  String get audioDeviceForgetInUse => '使用中のデバイスは削除できません';

  @override
  String get forget => '削除';

  @override
  String get rename => '名前を変更';

  @override
  String get eqOutputDevice => '出力デバイス';

  @override
  String get eqProfile => 'プロファイル';

  @override
  String eqProfileDefaultName(String name) {
    return '$name（既定）';
  }

  @override
  String get eqNoProfile => 'プロファイルなし';

  @override
  String get eqAutoSwitch => '自動切り替え';

  @override
  String get eqAutoSwitchTooltip => 'このデバイスが出力先になったら既定のプロファイルに切り替えます';

  @override
  String get eqProfileActions => 'プロファイルの操作';

  @override
  String get eqProfileNew => '新しいプロファイル…';

  @override
  String get eqProfileNewHelper => '現在の設定のコピーから始まります。変更は使用中のプロファイルにその都度保存されます。';

  @override
  String get eqProfileRename => 'プロファイル名を変更…';

  @override
  String get eqProfileMakeDefault => '既定に設定';

  @override
  String get eqProfileDelete => 'プロファイルを削除';

  @override
  String eqProfileDeleteTitle(String name) {
    return '$name を削除しますか？';
  }

  @override
  String get eqProfileNameLabel => 'プロファイル名';

  @override
  String get eqProfileKeepOne => 'デバイスには少なくとも 1 つのプロファイルが必要です';

  @override
  String get audioDevicesManage => 'デバイスを管理';

  @override
  String get playlistHeading => 'プレイリスト';

  @override
  String get noPlaylists => 'このサーバーにプレイリストはありません';

  @override
  String get noCachedPlaylists => 'オフライン用にキャッシュされたプレイリストはありません';

  @override
  String get playlistEmpty => 'このプレイリストに曲はありません';

  @override
  String get noCachedPlaylistTracks => 'このプレイリストにキャッシュ済みの曲はありません';

  @override
  String get playlistNotFound => 'プレイリストが見つかりません';

  @override
  String get cachePlaylistOffline => 'プレイリストをオフライン用にキャッシュ';

  @override
  String get completePlaylistCaching => 'プレイリストのキャッシュを完了';

  @override
  String get removePlaylistFromCache => 'プレイリストをキャッシュから削除';

  @override
  String get removeCachedTracks => 'キャッシュ済みの曲を削除';

  @override
  String get queueNext => '次に再生';

  @override
  String get queueLast => '最後に再生';

  @override
  String cachingPlaylist(String name) {
    return '「$name」をキャッシュしています...';
  }

  @override
  String removedPlaylistFromCache(String name) {
    return '「$name」をオフラインキャッシュから削除しました';
  }

  @override
  String get navPlaylistsShort => 'プレイリスト';

  @override
  String get unknownAlbum => '不明なアルバム';

  @override
  String get unknownArtist => '不明なアーティスト';

  @override
  String queuePosition(int current, int total) {
    return '$total曲中$current曲目';
  }

  @override
  String queueTotalTime(String duration) {
    return '合計 $duration';
  }

  @override
  String queueTimeLeft(String duration) {
    return '残り $duration';
  }

  @override
  String get queueShowPlaying => '再生中の曲を表示';

  @override
  String get viewDownloads => 'ダウンロードを表示';

  @override
  String activeDownloadCount(int count) {
    return '$count件のダウンロードを実行中';
  }

  @override
  String get downloadTightTitle => 'ストレージの空きがわずかです';

  @override
  String downloadTightBody(String size, int percent) {
    return 'このダウンロードには$sizeが必要で、ストレージの使用率が$percent%になります。';
  }

  @override
  String get downloadAnyway => 'それでもダウンロード';

  @override
  String get downloadTooBigTitle => 'ストレージの空きが足りません';

  @override
  String downloadTooBigBody(String size, String usable) {
    return 'このダウンロードには$sizeが必要ですが、flaxが使えるのは$usableです。空き容量を増やしてから、もう一度お試しください。';
  }

  @override
  String get streamedMusicLimit => 'ストリーミング曲の上限';

  @override
  String get streamedMusicLimitDescription =>
      '自動キャッシュした曲を保存しておく容量です。長く再生していない曲から削除されます。ダウンロードした曲は削除されません。';

  @override
  String musicStored(String size) {
    return '音楽 $size';
  }

  @override
  String musicStoredDeviceFull(String size, int percent) {
    return '音楽 $size · ストレージ使用率 $percent%';
  }
}
