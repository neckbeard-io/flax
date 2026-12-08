import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:meta/meta.dart';
import 'package:flax/core/logging/app_logger.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/genres.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/music_backend.dart';
import 'package:flax/services/network/certificate_trust.dart';

class SubsonicClient implements MusicBackend {
  final Server server;
  final String? customBaseUrl;
  final Dio _dio;

  /// Whether [_dio] was made here rather than passed in, so that [tryPing]
  /// can make another like it.
  final bool _ownsDio;

  /// Called with the endpoint name before every API request. The app uses it to
  /// log requests made while offline is forced, which should never happen.
  final void Function(String endpoint)? onRequest;

  /// Completes once launch has chosen between the local and remote address.
  /// Every request waits for it (#170).
  final Future<void> Function()? targetChosen;

  /// The address to send a request to right now, read as it is sent; null
  /// for this instance's own. Work started before a switch, such as a sync at
  /// launch, then moves to the chosen address instead of staying behind.
  final String? Function()? currentBaseUrl;

  /// How long a request may take in total, unless its options say otherwise.
  /// Null for [withoutRequestLimit]'s client.
  final Duration? requestLimit;

  /// The total limit for requests something waits on: a screen, startup, the
  /// player. It keeps a hung request from holding any of them up.
  static const defaultRequestLimit = Duration(seconds: 15);

  static const String _apiVersion = '1.16.1';
  static const String _clientName = 'flax';

  SubsonicClient({
    required this.server,
    this.customBaseUrl,
    Dio? dio,
    this.onRequest,
    this.requestLimit = defaultRequestLimit,
    this.targetChosen,
    this.currentBaseUrl,
  }) : _dio = dio ?? _createDefaultDio(server),
       _ownsDio = dio == null;

  SubsonicClient._sharing(SubsonicClient source, {required this.requestLimit})
    : server = source.server,
      customBaseUrl = source.customBaseUrl,
      onRequest = source.onRequest,
      targetChosen = source.targetChosen,
      currentBaseUrl = source.currentBaseUrl,
      _dio = source._dio,
      _ownsDio = source._ownsDio;

  /// A client for background work, which nothing waits on: the same server,
  /// connections and certificate rule, but no total limit per request.
  ///
  /// A large response that is still arriving is left to finish. The 15s limit
  /// cut off the starred sync at launch while the server was answering (#169).
  /// dio's connect and receive timeouts still end a request that cannot
  /// connect, or that stops sending.
  SubsonicClient withoutRequestLimit() =>
      SubsonicClient._sharing(this, requestLimit: null);

  String get baseUrl => _trimmed(customBaseUrl ?? server.baseUrl);

  static String _trimmed(String base) =>
      base.endsWith('/') ? base.substring(0, base.length - 1) : base;

  /// Waits for launch's choice of address. Callers that time a request
  /// themselves start their clock after this, so the wait never counts.
  Future<void> whenTargetChosen() => targetChosen?.call() ?? Future.value();

  static Dio _createDefaultDio(Server server) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.maxConnectionsPerHost = 16;
        client.idleTimeout = const Duration(seconds: 60);
        client.badCertificateCallback = (cert, host, port) =>
            acceptsAnyCertificate(server, host, port);
        return client;
      },
    );
    return dio;
  }

  // ── Auth helpers ──────────────────────────────────────────────────────

  Map<String, String> _authParams({String? salt}) {
    salt ??= _generateSalt();
    // Subsonic token auth: t = md5(password + salt), s = salt
    // server.tokenHash stores the raw password for token generation
    final token = md5
        .convert(utf8.encode('${server.tokenHash}$salt'))
        .toString();
    return {
      'u': server.username,
      't': token,
      's': salt,
      'v': _apiVersion,
      'c': _clientName,
      'f': 'json',
    };
  }

  /// A salt fixed per server, for URLs that are also cache keys.
  ///
  /// Every API request gets a fresh salt, which is right for them. Cover art
  /// URLs are different: the media session, Android Auto and the platform image
  /// caches all key on the URL, and a fresh salt made every cover URL unique —
  /// so none of those caches could ever hit, and the car fetched every cover
  /// from the server again, offline included. Reusing a salt reveals nothing
  /// new: the token in the URL is already as good as the password for this
  /// server.
  String get _stableSalt => md5
      .convert(utf8.encode('flax-cover:${server.id}'))
      .toString()
      .substring(0, 16);

  String _generateSalt() {
    final rand = Random.secure();
    return List.generate(16, (_) => rand.nextInt(36).toRadixString(36)).join();
  }

  /// [limit] as a log reads it: whole seconds, or milliseconds below one.
  @visibleForTesting
  static String describeLimit(Duration? limit) {
    if (limit == null) return 'no limit';
    return limit.inMilliseconds % 1000 == 0
        ? '${limit.inSeconds}s'
        : '${limit.inMilliseconds}ms';
  }

  Future<Map<String, dynamic>> _get(
    String endpoint, [
    Map<String, dynamic>? extra,
    Options? options,
    Dio? via,
  ]) async {
    await whenTargetChosen();
    final current = currentBaseUrl?.call();
    final base = current == null ? baseUrl : _trimmed(current);
    final params = <String, dynamic>{..._authParams()};
    if (extra != null) params.addAll(extra);

    onRequest?.call(endpoint);
    AppLogger.d('Subsonic', () => 'GET $endpoint: ${extra ?? const {}}');

    final limit =
        options?.receiveTimeout ?? options?.connectTimeout ?? requestLimit;
    var request = (via ?? _dio).get<Map<String, dynamic>>(
      '$base/rest/$endpoint',
      queryParameters: params,
      options: options,
    );
    if (limit != null) {
      request = request.timeout(
        limit,
        onTimeout: () => throw DioException(
          requestOptions: RequestOptions(path: '$base/rest/$endpoint'),
          type: DioExceptionType.connectionTimeout,
          error: 'Connection timed out',
          message: '$endpoint took longer than ${describeLimit(limit)}',
        ),
      );
    }
    final Response<Map<String, dynamic>> response;
    try {
      response = await request;
    } on DioException catch (e) {
      // dio's own timeouts say neither the endpoint nor the limit, and the
      // log kept only "DioException [connection timeout]: null".
      final timedOut = switch (e.type) {
        DioExceptionType.connectionTimeout when e.message == null =>
          'no connection within ${describeLimit(e.requestOptions.connectTimeout)}',
        DioExceptionType.receiveTimeout =>
          'no data for ${describeLimit(e.requestOptions.receiveTimeout)}',
        DioExceptionType.sendTimeout =>
          'send took longer than ${describeLimit(e.requestOptions.sendTimeout)}',
        _ => null,
      };
      if (timedOut == null) rethrow;
      throw e.copyWith(message: '$endpoint: $timedOut');
    }

    final body = response.data!;
    final subResponse = body['subsonic-response'] as Map<String, dynamic>;

    if (subResponse['status'] != 'ok') {
      final error = subResponse['error'] as Map<String, dynamic>?;
      AppLogger.w(
        'Subsonic',
        'Subsonic error from $endpoint: code=${error?['code']}, message=${error?['message']}',
      );
      throw SubsonicException(
        code: error?['code'] as int? ?? 0,
        message: error?['message'] as String? ?? 'Unknown error',
      );
    }

    return subResponse;
  }

  // ── Connection ────────────────────────────────────────────────────────

  @override
  Future<bool> ping() async {
    await _get('ping');
    return true;
  }

  /// What [tryPing] reports when the server's certificate isn't trusted.
  static const untrustedCertificateMessage =
      "The server's certificate isn't trusted.";

  /// Whether [e] failed because the server's certificate isn't trusted:
  /// self-signed, expired, or issued for another name. Dio reports these as an
  /// unknown error around the failed handshake, which once reached the user
  /// as "Network error: unknown".
  static bool isUntrustedCertificate(DioException e) {
    final error = e.error;
    return e.type == DioExceptionType.badCertificate ||
        error is CertificateException ||
        (error is HandshakeException &&
            '${error.osError?.message}'.contains('CERTIFICATE_VERIFY_FAILED'));
  }

  /// Asks the server whether it is there, on a connection of its own.
  ///
  /// Not one from the pool: a pooled connection that the server or the
  /// network has quietly dropped fails whatever is sent on it, which says
  /// nothing about the server. That is the question a ping is asked whenever
  /// a request has failed, so it cannot be answered on the connections the
  /// failure came from.
  Future<String?> tryPing({Duration? timeout}) async {
    final effectiveTimeout = timeout ?? const Duration(seconds: 3);
    await whenTargetChosen();
    final dio = _ownsDio ? _createDefaultDio(server) : _dio;
    try {
      final options = Options(
        connectTimeout: effectiveTimeout,
        sendTimeout: effectiveTimeout,
        receiveTimeout: effectiveTimeout,
      );
      await _get('ping', null, options, dio).timeout(
        effectiveTimeout,
        onTimeout: () => throw DioException(
          requestOptions: RequestOptions(path: '$baseUrl/rest/ping'),
          type: DioExceptionType.connectionTimeout,
          error: 'Connection timed out (${effectiveTimeout.inSeconds}s)',
        ),
      );
      return null;
    } on DioException catch (e) {
      if (isUntrustedCertificate(e)) return untrustedCertificateMessage;
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return 'Connection timed out. Check the server URL and your network.';
      }
      if (e.type == DioExceptionType.connectionError) {
        return 'Could not reach server. Check the URL ($baseUrl).';
      }
      if (e.response?.statusCode == 404) {
        return 'Server returned 404. Is this a Navidrome/Subsonic server?';
      }
      if (e.response?.statusCode == 401 || e.response?.statusCode == 403) {
        return 'Authentication failed (HTTP ${e.response?.statusCode}).';
      }
      if (e.response != null) {
        return 'Server returned HTTP ${e.response?.statusCode}.';
      }
      return 'Network error: ${e.message ?? e.type.name}';
    } on SubsonicException catch (e) {
      if (e.code == 40) {
        return 'Wrong username or password.';
      }
      if (e.code == 41) {
        return 'Token authentication not supported. Check server version.';
      }
      if (e.code == 50) {
        return 'User is not authorized. Check permissions in Navidrome.';
      }
      return 'Server error: ${e.message} (code ${e.code})';
    } on FormatException catch (_) {
      return 'Unexpected response format. Is this a Subsonic-compatible server?';
    } catch (e) {
      return 'Unexpected error: $e';
    } finally {
      if (!identical(dio, _dio)) dio.close(force: true);
    }
  }

  @override
  Future<Map<String, int>> getOpenSubsonicExtensions() async {
    try {
      final data = await _get('getOpenSubsonicExtensions');
      final extensions = data['openSubsonicExtensions'] as List<dynamic>? ?? [];
      return {
        for (final ext in extensions)
          (ext as Map<String, dynamic>)['name']
              as String: ext['versions'] is List
              ? ((ext['versions'] as List).last as int)
              : 1,
      };
    } catch (_) {
      return {};
    }
  }

  /// Retrieves server identification, versioning, and OpenSubsonic capabilities.
  Future<SubsonicServerInfo> getServerInfo({Duration? timeout}) async {
    try {
      final options = timeout != null
          ? Options(
              connectTimeout: timeout,
              sendTimeout: timeout,
              receiveTimeout: timeout,
            )
          : null;
      final pingData = await _get('ping', null, options);
      final extensions = await getOpenSubsonicExtensions();
      return SubsonicServerInfo(
        apiVersion: pingData['version'] as String? ?? _apiVersion,
        serverType: pingData['type'] as String?,
        serverVersion: pingData['serverVersion'] as String?,
        openSubsonic: pingData['openSubsonic'] == true,
        extensions: extensions,
      );
    } catch (_) {
      return const SubsonicServerInfo(apiVersion: _apiVersion);
    }
  }

  // ── Browsing ──────────────────────────────────────────────────────────

  @override
  Future<List<Artist>> getArtists() async {
    final data = await _get('getArtists');
    final artists = <Artist>[];
    final indexes =
        (data['artists'] as Map<String, dynamic>)['index'] as List<dynamic>? ??
        [];
    for (final index in indexes) {
      final artistList =
          (index as Map<String, dynamic>)['artist'] as List<dynamic>? ?? [];
      for (final a in artistList) {
        artists.add(_parseArtist(a as Map<String, dynamic>));
      }
    }
    return artists;
  }

  @override
  Future<Artist> getArtist(String id) async {
    final data = await _get('getArtist', {'id': id});
    return _parseArtist(data['artist'] as Map<String, dynamic>);
  }

  @override
  Future<List<Album>> getArtistAlbums(String artistId) async {
    final data = await _get('getArtist', {'id': artistId});
    final artist = data['artist'] as Map<String, dynamic>;
    final albums = artist['album'] as List<dynamic>? ?? [];
    return albums
        .map((a) => _parseAlbum(a as Map<String, dynamic>))
        // Subsonic includes artistId on each album, but not every server does.
        // Stamping it guarantees the rows are reachable by the artist query.
        .map((a) => a.artistId == null ? a.copyWith(artistId: artistId) : a)
        .toList();
  }

  @override
  Future<Album> getAlbum(String id) async {
    final data = await _get('getAlbum', {'id': id});
    return _parseAlbum(data['album'] as Map<String, dynamic>);
  }

  @override
  Future<List<Song>> getAlbumSongs(String albumId) async {
    final data = await _get('getAlbum', {'id': albumId});
    final album = data['album'] as Map<String, dynamic>;
    final songs = album['song'] as List<dynamic>? ?? [];
    return songs.map((s) => _parseSong(s as Map<String, dynamic>)).toList();
  }

  @override
  Future<Song> getSong(String id) async {
    final data = await _get('getSong', {'id': id});
    return _parseSong(data['song'] as Map<String, dynamic>);
  }

  @override
  Future<List<String>> getGenres() async {
    final data = await _get('getGenres');
    final genres =
        (data['genres'] as Map<String, dynamic>)['genre'] as List<dynamic>? ??
        [];
    return genres
        .map((g) => (g as Map<String, dynamic>)['value'] as String)
        .toList();
  }

  // ── Album lists ───────────────────────────────────────────────────────

  @override
  Future<List<Album>> getAlbumList(
    AlbumListType type, {
    int offset = 0,
    int count = 20,
    int? fromYear,
    int? toYear,
    String? genre,
  }) async {
    final params = <String, dynamic>{
      'type': type.apiValue,
      'offset': offset,
      'size': count,
    };
    if (fromYear != null) params['fromYear'] = fromYear;
    if (toYear != null) params['toYear'] = toYear;
    if (genre != null) params['genre'] = genre;

    final data = await _get('getAlbumList2', params);
    final list =
        (data['albumList2'] as Map<String, dynamic>)['album']
            as List<dynamic>? ??
        [];
    return list.map((a) => _parseAlbum(a as Map<String, dynamic>)).toList();
  }

  // ── Search ────────────────────────────────────────────────────────────

  @override
  Future<SearchResult> search(
    String query, {
    int artistCount = 20,
    int albumCount = 20,
    int songCount = 20,
  }) async {
    final data = await _get('search3', {
      'query': query,
      'artistCount': artistCount,
      'albumCount': albumCount,
      'songCount': songCount,
    });

    final result = data['searchResult3'] as Map<String, dynamic>;

    return SearchResult(
      artists: (result['artist'] as List<dynamic>? ?? [])
          .cast<Map<String, dynamic>>()
          .where(hasSearchableAlbums)
          .map(_parseArtist)
          .toList(),
      albums: (result['album'] as List<dynamic>? ?? [])
          .map((a) => _parseAlbum(a as Map<String, dynamic>))
          .toList(),
      songs: (result['song'] as List<dynamic>? ?? [])
          .map((s) => _parseSong(s as Map<String, dynamic>))
          .toList(),
    );
  }

  // ── Media URIs ────────────────────────────────────────────────────────

  @override
  Uri getStreamUri(String songId, {int? maxBitRate, String? format}) {
    final params = <String, String>{..._authParams(), 'id': songId};
    if (maxBitRate != null) params['maxBitRate'] = maxBitRate.toString();
    if (format != null) params['format'] = format;

    return Uri.parse('$baseUrl/rest/stream').replace(queryParameters: params);
  }

  @override
  Uri getDownloadUri(String songId) {
    final params = <String, String>{..._authParams(), 'id': songId};
    return Uri.parse('$baseUrl/rest/download').replace(queryParameters: params);
  }

  @override
  Uri getCoverArtUri(String id, {int? size}) {
    // Stable across calls so the URL can serve as a cache key — see
    // [_stableSalt].
    final params = <String, String>{
      ..._authParams(salt: _stableSalt),
      'id': id,
    };
    if (size != null) params['size'] = size.toString();

    return Uri.parse(
      '$baseUrl/rest/getCoverArt',
    ).replace(queryParameters: params);
  }

  // ── Lyrics ────────────────────────────────────────────────────────────

  @override
  Future<String?> getLyrics({String? artist, String? title}) async {
    final params = <String, dynamic>{};
    if (artist != null) params['artist'] = artist;
    if (title != null) params['title'] = title;

    final data = await _get('getLyrics', params);
    final lyrics = data['lyrics'] as Map<String, dynamic>?;
    return lyrics?['value'] as String?;
  }

  /// Time-synced lyrics via the OpenSubsonic `songLyrics` extension.
  ///
  /// Servers without the extension answer with an error rather than an empty
  /// list, so a failure here means "no lyrics", not "broken" — the caller can
  /// still fall back to [getLyrics].
  @override
  Future<Lyrics?> getSongLyrics(String songId) async {
    try {
      final data = await _get('getLyricsBySongId', {'id': songId});
      return Lyrics.fromLyricsList(data['lyricsList'] as Map<String, dynamic>?);
    } catch (_) {
      return null;
    }
  }

  // ── Annotations ───────────────────────────────────────────────────────

  @override
  Future<void> star({String? id, String? albumId, String? artistId}) async {
    final params = <String, dynamic>{};
    if (id != null) params['id'] = id;
    if (albumId != null) params['albumId'] = albumId;
    if (artistId != null) params['artistId'] = artistId;
    await _get('star', params);
  }

  @override
  Future<void> unstar({String? id, String? albumId, String? artistId}) async {
    final params = <String, dynamic>{};
    if (id != null) params['id'] = id;
    if (albumId != null) params['albumId'] = albumId;
    if (artistId != null) params['artistId'] = artistId;
    await _get('unstar', params);
  }

  @override
  Future<SearchResult> getStarred() async {
    final data = await _get('getStarred2');
    final starred = data['starred2'] as Map<String, dynamic>? ?? const {};
    return SearchResult(
      artists: (starred['artist'] as List<dynamic>? ?? [])
          .map((a) => _parseArtist(a as Map<String, dynamic>))
          .toList(),
      albums: (starred['album'] as List<dynamic>? ?? [])
          .map((a) => _parseAlbum(a as Map<String, dynamic>))
          .toList(),
      songs: (starred['song'] as List<dynamic>? ?? [])
          .map((s) => _parseSong(s as Map<String, dynamic>))
          .toList(),
    );
  }

  @override
  Future<void> setRating(String id, int rating) async {
    await _get('setRating', {'id': id, 'rating': rating});
  }

  @override
  Future<void> scrobble(
    String id, {
    bool submission = true,
    DateTime? time,
  }) async {
    final params = <String, dynamic>{'id': id, 'submission': submission};
    if (time != null) {
      params['time'] = time.millisecondsSinceEpoch;
    }
    await _get('scrobble', params);
  }

  // ── Playlists ─────────────────────────────────────────────────────────

  @override
  Future<List<Playlist>> getPlaylists() async {
    final data = await _get('getPlaylists');
    final list =
        (data['playlists'] as Map<String, dynamic>)['playlist']
            as List<dynamic>? ??
        [];
    return list.map((p) => _parsePlaylist(p as Map<String, dynamic>)).toList();
  }

  @override
  Future<Playlist> getPlaylist(String id) async {
    final data = await _get('getPlaylist', {'id': id});
    return _parsePlaylist(data['playlist'] as Map<String, dynamic>);
  }

  @override
  Future<List<Song>> getPlaylistSongs(String playlistId) async {
    final data = await _get('getPlaylist', {'id': playlistId});
    final playlist = data['playlist'] as Map<String, dynamic>;
    final entries = playlist['entry'] as List<dynamic>? ?? [];
    return entries.map((s) => _parseSong(s as Map<String, dynamic>)).toList();
  }

  @override
  Future<void> createPlaylist({
    required String name,
    List<String>? songIds,
  }) async {
    final params = <String, dynamic>{'name': name};
    if (songIds != null && songIds.isNotEmpty) {
      params['songId'] = songIds;
    }
    await _get('createPlaylist', params);
  }

  @override
  Future<void> updatePlaylist(
    String id, {
    String? name,
    String? comment,
    bool? public,
    List<String>? songIdsToAdd,
    List<int>? songIndexesToRemove,
  }) async {
    final params = <String, dynamic>{'playlistId': id};
    if (name != null) params['name'] = name;
    if (comment != null) params['comment'] = comment;
    if (public != null) params['public'] = public;
    if (songIdsToAdd != null) params['songIdToAdd'] = songIdsToAdd;
    if (songIndexesToRemove != null) {
      params['songIndexToRemove'] = songIndexesToRemove;
    }
    await _get('updatePlaylist', params);
  }

  @override
  Future<void> deletePlaylist(String id) async {
    await _get('deletePlaylist', {'id': id});
  }

  // ── Play queue ────────────────────────────────────────────────────────

  @override
  Future<void> savePlayQueue(
    List<String> songIds,
    String currentId,
    int positionMs,
  ) async {
    await _get('savePlayQueue', {
      'id': songIds,
      'current': currentId,
      'position': positionMs,
    });
  }

  @override
  Future<PlayQueue?> getPlayQueue() async {
    try {
      final data = await _get('getPlayQueue', {});
      final pq = data['playQueue'] as Map<String, dynamic>?;
      if (pq == null) return null;

      final entries = pq['entry'] as List<dynamic>? ?? [];
      final songs = entries
          .map((e) => _parseSong(e as Map<String, dynamic>))
          .toList();

      if (songs.isEmpty) return null;

      return PlayQueue(
        songs: songs,
        currentId: pq['current'] as String?,
        positionMs: (pq['position'] as num?)?.toInt() ?? 0,
        changed: DateTime.tryParse(pq['changed'] as String? ?? ''),
        changedBy: pq['changedBy'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  // ── Artist info ───────────────────────────────────────────────────────

  @override
  Future<Map<String, dynamic>?> getScanStatus() async {
    try {
      final data = await _get('getScanStatus');
      return data['scanStatus'] as Map<String, dynamic>?;
    } catch (_) {
      // Not every Subsonic server implements this. Null means "no answer", and
      // the caller falls back to time-based staleness.
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> getArtistInfo(String id) async {
    try {
      final data = await _get('getArtistInfo2', {'id': id, 'count': 12});
      return data['artistInfo2'] as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  Future<ArtistInfo?> getArtistInfoParsed(String id) async {
    final raw = await getArtistInfo(id);
    if (raw == null) return null;

    final similar = <SimilarArtist>[];
    final similarList = raw['similarArtist'] as List<dynamic>? ?? [];
    for (final s in similarList) {
      final m = s as Map<String, dynamic>;
      similar.add(
        SimilarArtist(
          id: m['id'] as String,
          name: m['name'] as String? ?? '',
          coverArtId:
              m['coverArt'] as String? ?? m['artistImageUrl'] as String?,
          albumCount: m['albumCount'] as int?,
        ),
      );
    }

    return ArtistInfo(
      biography: raw['biography'] as String?,
      musicBrainzId: raw['musicBrainzId'] as String?,
      lastFmUrl: raw['lastFmUrl'] as String?,
      smallImageUrl: raw['smallImageUrl'] as String?,
      mediumImageUrl: raw['mediumImageUrl'] as String?,
      largeImageUrl: raw['largeImageUrl'] as String?,
      similarArtists: similar,
    );
  }

  // ── Similar / Top songs ───────────────────────────────────────────────

  @override
  Future<List<Song>> getSimilarSongs(String id, {int count = 50}) async {
    final data = await _get('getSimilarSongs2', {'id': id, 'count': count});
    final songs =
        (data['similarSongs2'] as Map<String, dynamic>)['song']
            as List<dynamic>? ??
        [];
    return songs.map((s) => _parseSong(s as Map<String, dynamic>)).toList();
  }

  /// Sends [artistId] as `id` beside the name when given. Navidrome's
  /// `topSongsByArtistId` extension matches on it, so artists sharing a name
  /// are not mixed together; other servers ignore the parameter and match on
  /// the name as before.
  @override
  Future<List<Song>> getTopSongs(
    String artistName, {
    int count = 50,
    String? artistId,
  }) async {
    final data = await _get('getTopSongs', {
      'artist': artistName,
      'count': count,
      'id': ?artistId,
    });
    final songs =
        (data['topSongs'] as Map<String, dynamic>)['song'] as List<dynamic>? ??
        [];
    return songs.map((s) => _parseSong(s as Map<String, dynamic>)).toList();
  }

  // ── Random songs ──────────────────────────────────────────────────────

  @override
  Future<List<Song>> getRandomSongs({int count = 20, String? genre}) async {
    final params = <String, dynamic>{'size': count};
    if (genre != null) params['genre'] = genre;
    final data = await _get('getRandomSongs', params);
    final songs =
        (data['randomSongs'] as Map<String, dynamic>)['song']
            as List<dynamic>? ??
        [];
    return songs.map((s) => _parseSong(s as Map<String, dynamic>)).toList();
  }

  // ── Parsers ───────────────────────────────────────────────────────────

  /// Whether a search hit is an artist worth listing.
  ///
  /// Navidrome's search3 matches credit participants as well as album artists —
  /// songwriters, session performers, alternate legal names — so searching "liz"
  /// returned Lizzo alongside ten people with no music in the library, including
  /// "Melissa \"Lizzo\" Jefferson", her songwriting credit. Its browse index has
  /// none of them: of 1286 artists there, zero have no albums. Filtering to match
  /// therefore hides nothing that browsing could otherwise reach.
  ///
  /// A missing albumCount is kept rather than dropped. Navidrome always sends it,
  /// but a Subsonic server that omits the field would otherwise have every artist
  /// filtered out of its search results.
  @visibleForTesting
  static bool hasSearchableAlbums(Map<String, dynamic> json) {
    final count = json['albumCount'] as int?;
    return count == null || count > 0;
  }

  Artist _parseArtist(Map<String, dynamic> json) {
    return Artist(
      id: json['id'] as String,
      serverId: server.id,
      name: json['name'] as String? ?? '',
      sortName: json['sortName'] as String?,
      coverArtId:
          json['coverArt'] as String? ?? json['artistImageUrl'] as String?,
      albumCount: json['albumCount'] as int? ?? 0,
      starred: json['starred'] != null,
      starredAt: json['starred'] != null
          ? DateTime.tryParse(json['starred'] as String)
          : null,
      userRating: json['userRating'] as int?,
      musicBrainzId: json['musicBrainzId'] as String?,
    );
  }

  Album _parseAlbum(Map<String, dynamic> json) {
    return Album(
      id: json['id'] as String,
      serverId: server.id,
      artistId: json['artistId'] as String?,
      name: json['name'] as String? ?? json['title'] as String? ?? '',
      artistName: json['artist'] as String?,
      coverArtId: json['coverArt'] as String?,
      songCount: json['songCount'] as int? ?? 0,
      duration: json['duration'] as int? ?? 0,
      year: json['year'] as int?,
      genre: json['genre'] as String?,
      genres: parseGenres(json),
      starred: json['starred'] != null,
      starredAt: json['starred'] != null
          ? DateTime.tryParse(json['starred'] as String)
          : null,
      userRating: json['userRating'] as int?,
      created: json['created'] != null
          ? DateTime.tryParse(json['created'] as String)
          : null,
      musicBrainzId: json['musicBrainzId'] as String?,
      releaseTypes: parseReleaseTypes(json),
      isCompilation: json['isCompilation'] as bool?,
    );
  }

  Song _parseSong(Map<String, dynamic> json) {
    return Song(
      id: json['id'] as String,
      serverId: server.id,
      albumId: json['albumId'] as String?,
      artistId: json['artistId'] as String?,
      title: json['title'] as String? ?? '',
      artistName: json['artist'] as String?,
      albumName: json['album'] as String?,
      coverArtId: json['coverArt'] as String?,
      duration: json['duration'] as int? ?? 0,
      track: json['track'] as int?,
      discNumber: json['discNumber'] as int?,
      year: json['year'] as int?,
      genre: json['genre'] as String?,
      genres: parseGenres(json),
      bitRate: json['bitRate'] as int?,
      bitDepth: json['bitDepth'] as int?,
      sampleRate: json['samplingRate'] as int?,
      channelCount: json['channelCount'] as int?,
      suffix: json['suffix'] as String?,
      contentType: json['contentType'] as String?,
      size: json['size'] as int?,
      starred: json['starred'] != null,
      starredAt: json['starred'] != null
          ? DateTime.tryParse(json['starred'] as String)
          : null,
      userRating: json['userRating'] as int?,
      playCount: json['playCount'] as int? ?? 0,
      replayGainTrackGain: _toDouble(
        (json['replayGain'] as Map<String, dynamic>?)?['trackGain'],
      ),
      replayGainTrackPeak: _toDouble(
        (json['replayGain'] as Map<String, dynamic>?)?['trackPeak'],
      ),
      replayGainAlbumGain: _toDouble(
        (json['replayGain'] as Map<String, dynamic>?)?['albumGain'],
      ),
      replayGainAlbumPeak: _toDouble(
        (json['replayGain'] as Map<String, dynamic>?)?['albumPeak'],
      ),
    );
  }

  /// Every genre an album or a track carries.
  ///
  /// OpenSubsonic's `genres` (`[{"name": "Rock"}, …]`) is the full list; the
  /// plain `genre` is only its first entry, and the whole story on a server
  /// without the extension. Null when the response mentions neither, so a thin
  /// record never overwrites a stored list with an empty one.
  @visibleForTesting
  static List<String>? parseGenres(Map<String, dynamic> json) {
    final list = json['genres'];
    if (list is List) {
      return normalizeGenres(
        list.map((g) => g is Map ? g['name'] : g).whereType<String>(),
      );
    }
    final single = json['genre'];
    if (single is String) return genresFromSingle(single);
    return null;
  }

  /// An album's OpenSubsonic `releaseTypes`, trimmed, lowercased and without
  /// duplicates or empty entries. Null when the response has none to give, so
  /// a server without the field leaves the types unknown rather than empty.
  @visibleForTesting
  static List<String>? parseReleaseTypes(Map<String, dynamic> json) {
    final list = json['releaseTypes'];
    if (list is! List) return null;
    final types = <String>[];
    for (final entry in list.whereType<String>()) {
      final type = entry.trim().toLowerCase();
      if (type.isNotEmpty && !types.contains(type)) types.add(type);
    }
    return types;
  }

  static double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  Playlist _parsePlaylist(Map<String, dynamic> json) {
    return Playlist(
      id: json['id'] as String,
      serverId: server.id,
      name: json['name'] as String? ?? '',
      comment: json['comment'] as String?,
      songCount: json['songCount'] as int? ?? 0,
      duration: json['duration'] as int? ?? 0,
      public: json['public'] as bool? ?? false,
      ownerId: json['owner'] as String?,
      created: json['created'] != null
          ? DateTime.tryParse(json['created'] as String)
          : null,
      changed: json['changed'] != null
          ? DateTime.tryParse(json['changed'] as String)
          : null,
      coverArtId: json['coverArt'] as String?,
    );
  }
}

class SubsonicException implements Exception {
  final int code;
  final String message;

  const SubsonicException({required this.code, required this.message});

  @override
  String toString() => 'SubsonicException($code): $message';
}

/// Structured server versioning, brand information, and extension capabilities.
class SubsonicServerInfo {
  final String apiVersion;
  final String? serverType;
  final String? serverVersion;
  final bool openSubsonic;
  final Map<String, int> extensions;

  const SubsonicServerInfo({
    required this.apiVersion,
    this.serverType,
    this.serverVersion,
    this.openSubsonic = false,
    this.extensions = const {},
  });
}
