import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../core/api_client.dart';
import '../../models/music_models.dart';
import '../../models/search_extras.dart';
import '../../services/identify_service.dart';
import '../../services/music_api.dart';
import '../../services/network_monitor.dart';
import '../../services/search_history_service.dart';
import '../../services/search_ui_settings.dart';
import '../widgets/artwork.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_search_field.dart';
import '../widgets/app_section.dart';
import '../widgets/desktop_song_table_row.dart';
import '../widgets/horizontal_wheel_scroll.dart';
import '../widgets/mini_player.dart';
import '../widgets/song_action_sheets.dart' show toggleLikeWithFeedback;
import '../widgets/toast.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../keyboard_focus_guard.dart';
import '../player/song_tap_handler.dart';
import 'artist_detail_page.dart';
import 'artist_list_page.dart';
import 'identify_page.dart';
import 'playlist_detail_page.dart';
import 'dart:math' as math;
import '../form_factor.dart';
import 'search_song_results.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.initialQuery,
    this.embedded = false,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 进入后立即搜索的关键词（桌面顶栏提交 / 移动端深链）。
  final String? initialQuery;

  /// 桌面内容区嵌入模式：顶栏已持有搜索框，本页不再展示页内搜索条
  /// 与取消按钮，只保留结果与类型切换。
  final bool embedded;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

/// 酷狗搜索类型。
enum _SearchType { song, artist, album, playlist, comprehensive }

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _debounce;
  StreamSubscription<void>? _hotReloadSub;

  List<SearchHotCategory> _hotCategories = const [];
  // 初始不进骨架态：由 _loadHotKeywords 按开关与在途状态统一置位，
  // 开关关闭时不请求热搜，也就不会出现热搜骨架屏。
  var _hotLoading = false;
  var _hotFailed = false;
  // 与「是否显示骨架」解耦的在途标记：关掉开关时复位 _hotLoading/_hotFailed
  // 以收起骨架与失败重试，但在途请求仍须继续跟踪，避免关→开→关→开重复请求。
  bool _hotInFlight = false;
  List<SearchSuggestGroup> _suggestGroups = const [];
  // 联想请求代际与在途去重：改词/提交/清空都会换代，旧响应不得覆盖新词；
  // 同一关键词已在途时不重复发请求。
  int _suggestSeq = 0;
  bool _suggestInFlight = false;
  String? _suggestPendingKeyword;
  List<Song> _results = const [];
  List<SearchArtistResult> _artistResults = const [];
  List<SearchAlbumResult> _albumResults = const [];
  List<PlaylistSummary> _playlistResults = const [];
  SearchAggregateResult _aggregate = SearchAggregateResult.empty;
  bool _loading = false;
  bool _searched = false;
  // 分页状态（当前 tab 当前关键词）：_page 已加载页数，_hasMore 是否还有
  // 下一页，_loadingMore/_loadMoreError 驱动列表尾部页脚。
  static const int _pageSize = 30;
  int _page = 0;
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _loadMoreError = false;
  // 默认搜索词（/search/default）：仅用于搜索框占位文案，失败静默回退。
  String? _defaultWord;
  // 搜索失败标记：区分"真无结果"与"网络失败"，失败时展示重试入口。
  String? _searchError;
  // 搜索代际守卫：提交/点热门词/切平台/切类型都能并发触发 _search，
  // 慢的旧响应若不识别代际会覆盖新结果（输入框已是 B、列表却是 A 的）。
  int _searchSeq = 0;
  // 上次真正提交搜索的关键词：输入框改成别的词但未提交时，不再把上一轮
  // 结果当成当前结果展示（否则「输入框写着 B、列表还是 A」）。
  String _lastSearchedKeyword = '';
  // 上次输入框文本是否为空：清除按钮/右内边距只依赖"有无文字"，
  // 仅在跨越空/非空边界时才需要整页 setState（见 _onTextChanged）。
  bool _lastTextWasEmpty = true;
  // 输入框焦点态：外层白卡边框据此染 primary，内层强制无边框，
  // 避免主题 focusedBorder 蓝圈和外卡叠成双边框。
  bool _searchFocused = false;
  _SearchType _searchType = _SearchType.song;

  // 搜索历史
  final _historyService = SearchHistoryService();
  final _searchUi = SearchUiSettings.instance;

  /// 是否展示热搜（设置项，默认开启）。关闭时搜索页不请求也不渲染热搜。
  bool get _showHotSearch => _searchUi.showHotSearch.value;
  List<String> _searchHistory = const [];
  bool _historyExpanded = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChanged);
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      _controller.text = initial;
      _lastTextWasEmpty = false;
    }
    // 嵌入模式由顶栏负责聚焦与浮层；独立页仍自动聚焦。
    if (!widget.embedded) {
      _focusNode.requestFocus();
    }
    _searchUi.showHotSearch.addListener(_onShowHotSearchChanged);
    _loadHotKeywords();
    _loadSearchHistory();
    _loadDefaultWord();
    _controller.addListener(_onTextChanged);
    // 热搜加载失败停留空白时，网络恢复后自动重载（开关关闭时不得偷偷请求）。
    _hotReloadSub = NetworkMonitor.instance.onConnectivityRestored.listen((_) {
      if (mounted && _showHotSearch && _hotFailed) _loadHotKeywords();
    });
    if (initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search(initial);
      });
    }
  }

  void _handleFocusChanged() {
    if (!mounted) return;
    final focused = _focusNode.hasFocus;
    if (focused != _searchFocused) {
      setState(() => _searchFocused = focused);
    }
  }

  void _onShowHotSearchChanged() {
    if (!mounted) return;
    if (_showHotSearch) {
      // 重新打开：复位 UI 态并真正拉取热搜（在途或已有缓存由 _loadHotKeywords
      // 去重，不会重复发请求，也不会永久停在骨架屏）。
      setState(() {
        _hotFailed = false;
        if (_hotInFlight) _hotLoading = true;
      });
      _loadHotKeywords();
    } else {
      // 关闭开关：复位骨架与失败态，重新打开时可重新拉取。
      setState(() {
        _hotLoading = false;
        _hotFailed = false;
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _hotReloadSub?.cancel();
    _searchUi.showHotSearch.removeListener(_onShowHotSearchChanged);
    _focusNode.removeListener(_handleFocusChanged);
    _controller.dispose();
    _focusNode.dispose();
    _results = const [];
    _artistResults = const [];
    _albumResults = const [];
    _playlistResults = const [];
    _aggregate = SearchAggregateResult.empty;
    _suggestGroups = const [];
    _hotCategories = const [];
    _searchHistory = const [];
    super.dispose();
  }

  Future<void> _loadHotKeywords() async {
    if (!_showHotSearch || _hotInFlight || _hotCategories.isNotEmpty) return;
    _hotInFlight = true;
    setState(() {
      _hotLoading = true;
      _hotFailed = false;
    });
    try {
      final categories = await widget.api.searchHotKeywords();
      if (mounted) {
        setState(() {
          _hotCategories = categories;
          _hotLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hotLoading = false;
          _hotFailed = true;
        });
      }
    } finally {
      _hotInFlight = false;
    }
  }

  /// 加载本地搜索历史。
  Future<void> _loadSearchHistory() async {
    // initState/onDelete 处为 fire-and-forget 调用，失败不得外溢成未捕获异常。
    try {
      final history = await _historyService.getHistory();
      if (mounted) setState(() => _searchHistory = history);
    } catch (error) {
      debugPrint('[search] 搜索历史加载失败（忽略）: $error');
    }
  }

  /// 默认搜索词：失败/空响应静默回退，不影响搜索页其余功能。
  Future<void> _loadDefaultWord() async {
    try {
      final word = parseSearchDefaultWord(await widget.api.searchDefault());
      if (!mounted || word == null || word.isEmpty) return;
      if (word != _defaultWord) setState(() => _defaultWord = word);
    } catch (error) {
      debugPrint('[search] 默认搜索词加载失败（回退占位文案）: $error');
    }
  }

  /// 搜索框占位文案：拿到默认搜索词时以其填充，否则保持原占位。
  String get _searchFieldHint {
    final word = _defaultWord;
    return word == null || word.isEmpty ? '搜索歌曲、歌手、专辑、歌单' : '搜索 $word';
  }

  String get _carSearchHint {
    final word = _defaultWord;
    return word == null || word.isEmpty ? '搜索歌曲，歌手' : '搜索 $word';
  }

  void _onTextChanged() {
    _debounce?.cancel();
    final text = _controller.text.trim();
    // 只在 UI 依赖文本状态的时刻重建整页：跨越空/非空边界（清除按钮、
    // 无文字时的右内边距显隐）、残留搜索错误需要清除，或「改词后不再展示
    // 上一轮结果」（正文要从结果列表回落联想视图）。连续输入（结果区已回落
    // 后）不重建，避免每个按键重排热搜/结果区；建议词由防抖后的
    // _fetchSuggestions 自行 setState 刷新。
    final crossedEmptyBoundary = text.isEmpty != _lastTextWasEmpty;
    _lastTextWasEmpty = text.isEmpty;
    final showingStaleResults =
        _searched && text.isNotEmpty && text != _lastSearchedKeyword;
    if (crossedEmptyBoundary || _searchError != null || showingStaleResults) {
      setState(() {
        // 文本变化后旧搜索错误不再适用，清除以免对未搜过的词展示"搜索失败"。
        _searchError = null;
        if (text.isEmpty) {
          // 清空输入即取消在途搜索：否则它回来时 seq 仍匹配，会把结果/loading
          // 重新落回 UI（历史上表现为清空后一直转圈或闪回上一轮结果）。
          _searchSeq++;
          _suggestSeq++;
          _suggestInFlight = false;
          _suggestPendingKeyword = null;
          _loading = false;
          _loadingMore = false;
          _loadMoreError = false;
          _hasMore = false;
          _page = 0;
          _suggestGroups = const [];
          _results = const [];
          _artistResults = const [];
          _albumResults = const [];
          _playlistResults = const [];
          _aggregate = SearchAggregateResult.empty;
          _searched = false;
        }
      });
    }
    if (text.isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _fetchSuggestions(text);
    });
  }

  Future<void> _fetchSuggestions(String keywords) async {
    final trimmed = keywords.trim();
    if (trimmed.isEmpty) return;
    // 同一关键词已在途：不重复发请求（重复触发防抖直接复用在途结果）。
    if (_suggestInFlight && _suggestPendingKeyword == trimmed) return;
    final seq = ++_suggestSeq;
    _suggestInFlight = true;
    _suggestPendingKeyword = trimmed;
    var groups = <SearchSuggestGroup>[];
    try {
      final api = widget.api;
      try {
        final raw = await api.searchSuggestRaw(trimmed);
        if (!mounted || seq != _suggestSeq) return;
        groups = parseSearchSuggestGroups(raw);
      } catch (error) {
        // 分组原始响应不可用/解析失败：回退扁平联想（兼容未实现该方法的替身）。
        debugPrint('[search] 分组联想词请求失败（回退扁平联想）: $error');
      }
      if (groups.isEmpty) {
        // 空/失败回退既有扁平联想逻辑（搜索页既有行为）。
        final suggestions = await api.searchSuggest(trimmed);
        if (!mounted || seq != _suggestSeq) return;
        groups = groupsFromFlatSuggestions(suggestions);
      }
    } catch (error) {
      debugPrint('[search] 联想词请求失败（忽略）: $error');
      if (!mounted || seq != _suggestSeq) return;
      groups = const [];
    } finally {
      if (seq == _suggestSeq) {
        _suggestInFlight = false;
        _suggestPendingKeyword = null;
      }
    }
    if (!mounted || seq != _suggestSeq) return;
    // 改词后新请求尚未触发（300ms 防抖窗口内）时，旧词的响应也不能落到新词上。
    if (_controller.text.trim() != trimmed) return;
    // 失败也要收口：改词后（非空→非空）只有这里会触发重建，不 setState 的话
    // 正文会一直停在上一轮的搜索结果/旧联想上，看起来像"输入框 B、列表 A"。
    setState(() => _suggestGroups = groups);
  }

  Future<void> _search(String keywords) async {
    if (keywords.isEmpty) return;
    // 收键盘放在 _search 本体，而不是只放在 _onSubmit：点热搜词
    // （_onKeywordTap）、切平台（_switchPlatform）、切搜索类型
    // （_switchSearchType）与 initialQuery 自动搜都直接调这里，否则这些
    // 路径下键盘不收起、挡住结果列表。
    _focusNode.unfocus();
    _debounce?.cancel();
    final seq = ++_searchSeq;
    _suggestSeq++;
    _suggestInFlight = false;
    _suggestPendingKeyword = null;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _loadMoreError = false;
      _hasMore = false;
      _page = 0;
      _suggestGroups = const [];
      _searched = true;
      _lastSearchedKeyword = keywords.trim();
      _searchError = null;
    });
    var searchSucceeded = false;
    try {
      switch (_searchType) {
        case _SearchType.song:
          final songs = await widget.api.searchSongs(
            keywords,
            page: 1,
            pageSize: _pageSize,
          );
          if (mounted && seq == _searchSeq) {
            setState(() {
              _results = songs;
              _page = 1;
              _hasMore = songs.length >= _pageSize;
            });
          }
        case _SearchType.artist:
          final artists = await _fetchArtistsPage(keywords, 1);
          if (mounted && seq == _searchSeq) {
            setState(() {
              _artistResults = artists;
              _page = 1;
              _hasMore = artists.length >= _pageSize;
            });
          }
        case _SearchType.album:
          final albums = await _fetchAlbumsPage(keywords, 1);
          if (mounted && seq == _searchSeq) {
            setState(() {
              _albumResults = albums;
              _page = 1;
              _hasMore = albums.length >= _pageSize;
            });
          }
        case _SearchType.playlist:
          final playlists = await _fetchPlaylistsPage(keywords, 1);
          if (mounted && seq == _searchSeq) {
            setState(() {
              _playlistResults = playlists;
              _page = 1;
              _hasMore = playlists.length >= _pageSize;
            });
          }
        case _SearchType.comprehensive:
          final result = await _fetchComprehensivePage(keywords, 1);
          if (mounted && seq == _searchSeq) {
            setState(() {
              _aggregate = result;
              _page = 1;
              _hasMore = result.hasMore;
            });
          }
      }
      // 已被更新的搜索取代：不落结果、不记历史、不动 loading
      //（loading 由最新一次搜索的 finally 收口）。
      if (seq != _searchSeq) return;
      searchSucceeded = true;
    } catch (error) {
      debugPrint('[search] 搜索失败: $error');
      if (mounted && seq == _searchSeq) {
        setState(() {
          _results = const [];
          _artistResults = const [];
          _albumResults = const [];
          _playlistResults = const [];
          _aggregate = SearchAggregateResult.empty;
          _page = 0;
          _hasMore = false;
          _loadingMore = false;
          _loadMoreError = false;
          _searchError = error.toString();
        });
      }
    } finally {
      if (mounted && seq == _searchSeq) setState(() => _loading = false);
    }
    // 历史记录与结果展示解耦：写入失败（磁盘满/通道故障）不得把已成功
    // 展示的搜索结果清成"无结果"。
    if (!searchSucceeded || !mounted) return;
    try {
      await _historyService.add(keywords);
      await _loadSearchHistory();
    } catch (error) {
      debugPrint('[search] 搜索历史写入失败（忽略）: $error');
    }
  }

  /// Raw 分类搜索优先 + 既有类型化接口兜底：
  /// - `searchAlbum` / `searchAuthor` / `searchSpecial` 返回上游原始 JSON，
  ///   由 search_extras 容错解析；
  /// - 接口不可用（测试替身未实现）、失败信封或首页解析为空时回退既有
  ///   `searchAlbums` / `searchArtists` / `searchPlaylists`，保证功能兜底。
  Future<List<SearchAlbumResult>> _fetchAlbumsPage(
    String keywords,
    int page,
  ) async {
    try {
      final raw = await widget.api.searchAlbum(keywords, page: page);
      final albums = parseSearchAlbumsRaw(raw);
      if (albums.isNotEmpty || page > 1) return albums;
    } on SearchEnvelopeException {
      // 上游失败信封：区分于空结果，交由失败态 + 重试处理。
      rethrow;
    } on ApiException {
      rethrow;
    } catch (error) {
      debugPrint('[search] Raw 专辑搜索不可用（回退类型化接口）: $error');
    }
    return widget.api.searchAlbums(
      keywords,
      page: page,
      pageSize: _pageSize,
    );
  }

  Future<List<SearchArtistResult>> _fetchArtistsPage(
    String keywords,
    int page,
  ) async {
    try {
      final raw = await widget.api.searchAuthor(keywords, page: page);
      final artists = parseSearchArtistsRaw(raw);
      if (artists.isNotEmpty || page > 1) return artists;
    } on SearchEnvelopeException {
      rethrow;
    } on ApiException {
      rethrow;
    } catch (error) {
      debugPrint('[search] Raw 歌手搜索不可用（回退类型化接口）: $error');
    }
    return widget.api.searchArtists(
      keywords,
      page: page,
      pageSize: _pageSize,
    );
  }

  Future<List<PlaylistSummary>> _fetchPlaylistsPage(
    String keywords,
    int page,
  ) async {
    try {
      final raw = await widget.api.searchSpecial(keywords, page: page);
      final playlists = parseSearchPlaylistsRaw(raw);
      if (playlists.isNotEmpty || page > 1) return playlists;
    } on SearchEnvelopeException {
      rethrow;
    } on ApiException {
      rethrow;
    } catch (error) {
      debugPrint('[search] Raw 歌单搜索不可用（回退类型化接口）: $error');
    }
    return widget.api.searchPlaylists(keywords, page: page);
  }

  /// 综合搜索：首页优先 `searchComplex`（支持翻页），失败或空结果时用
  /// `searchMixed` 兜底补充；两者都失败才向上抛错（UI 展示失败重试）。
  Future<SearchAggregateResult> _fetchComprehensivePage(
    String keywords,
    int page,
  ) async {
    if (page > 1) {
      final raw = await widget.api.searchComplex(
        keywords,
        page: page,
        pageSize: _pageSize,
      );
      return parseSearchAggregate(
        raw,
        page: page,
        pageSize: _pageSize,
        supportsPaging: true,
      );
    }

    SearchAggregateResult? complexResult;
    Object? complexError;
    try {
      final raw = await widget.api.searchComplex(
        keywords,
        page: 1,
        pageSize: _pageSize,
      );
      complexResult = parseSearchAggregate(
        raw,
        page: 1,
        pageSize: _pageSize,
        supportsPaging: true,
      );
      if (!complexResult.isEmpty) return complexResult;
    } catch (error) {
      complexError = error;
    }

    try {
      final raw = await widget.api.searchMixed(keywords);
      final mixed = parseSearchAggregate(
        raw,
        page: 1,
        pageSize: _pageSize,
        supportsPaging: false,
      );
      if (!mixed.isEmpty) return mixed;
      if (complexResult != null) return complexResult;
      // complex 失败 + mixed 成功但为空：保留失败语义（不能降级为空态），
      // 交由失败态 + 重试入口处理。
      throw complexError ?? StateError('综合搜索失败');
    } catch (_) {
      if (complexResult != null) return complexResult;
      throw complexError ?? StateError('综合搜索失败');
    }
  }

  /// 分页加载下一页：整页 loading / 无更多时直接忽略；响应落地前按搜索
  /// 代际 + 当前类型双重校验，避免翻页响应串到新关键词或新 tab。
  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final keyword = _lastSearchedKeyword;
    if (keyword.isEmpty) return;
    final seq = _searchSeq;
    final type = _searchType;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreError = false;
    });
    try {
      switch (type) {
        case _SearchType.song:
          final songs = await widget.api.searchSongs(
            keyword,
            page: nextPage,
            pageSize: _pageSize,
          );
          if (!mounted || seq != _searchSeq || type != _searchType) return;
          setState(() {
            _results = _mergeUnique(_results, songs, _songKey);
            _page = nextPage;
            _hasMore = songs.length >= _pageSize;
          });
        case _SearchType.artist:
          final artists = await _fetchArtistsPage(keyword, nextPage);
          if (!mounted || seq != _searchSeq || type != _searchType) return;
          setState(() {
            _artistResults = _mergeUnique(_artistResults, artists, _artistKey);
            _page = nextPage;
            _hasMore = artists.length >= _pageSize;
          });
        case _SearchType.album:
          final albums = await _fetchAlbumsPage(keyword, nextPage);
          if (!mounted || seq != _searchSeq || type != _searchType) return;
          setState(() {
            _albumResults = _mergeUnique(_albumResults, albums, _albumKey);
            _page = nextPage;
            _hasMore = albums.length >= _pageSize;
          });
        case _SearchType.playlist:
          final playlists = await _fetchPlaylistsPage(keyword, nextPage);
          if (!mounted || seq != _searchSeq || type != _searchType) return;
          setState(() {
            _playlistResults = _mergeUnique(
              _playlistResults,
              playlists,
              _playlistKey,
            );
            _page = nextPage;
            _hasMore = playlists.length >= _pageSize;
          });
        case _SearchType.comprehensive:
          final result = await _fetchComprehensivePage(keyword, nextPage);
          if (!mounted || seq != _searchSeq || type != _searchType) return;
          setState(() {
            _aggregate = _aggregate.merge(result);
            _page = nextPage;
            _hasMore = result.hasMore;
          });
      }
    } catch (error) {
      debugPrint('[search] 加载更多失败: $error');
      if (mounted && seq == _searchSeq && type == _searchType) {
        setState(() => _loadMoreError = true);
      }
    } finally {
      if (mounted && seq == _searchSeq && type == _searchType) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Widget? _buildLoadMoreFooter() {
    if (!_hasMore && !_loadingMore && !_loadMoreError) return null;
    return _SearchLoadMoreFooter(
      loading: _loadingMore,
      failed: _loadMoreError,
      onTap: _loadMore,
    );
  }

  /// 当前 tab 对应的歌曲队列：综合 tab 在 _aggregate.songs，其余在 _results。
  List<Song> get _activeSongQueue => _searchType == _SearchType.comprehensive
      ? _aggregate.songs
      : _results;

  void _onSubmit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    // 组词中的提交（右上角「搜索」按钮 / 桌面搜索胶囊的按钮 / 键盘 Enter 的
    // 兜底）读到的 controller.text 仍是**拼音原文**，直接搜等于把拼音当关键词，
    // 还会被写进搜索历史。键盘 Enter 已在 onEditingComplete 取样裁决，这里再
    // 兜住所有 tap 路径；保持焦点不打断选字，上屏后再点一次即可。
    if (isImeComposingActive(_controller.value)) return;
    _focusNode.unfocus();
    _search(text);
  }

  /// 提交动作发生时输入法是否仍在组词。
  ///
  /// framework 在没有自定义 `onEditingComplete` 时会先 `clearComposing()` +
  /// `unfocus()` 再调 `onSubmitted`，所以「在 onSubmitted 里读 composing」
  /// 恒为空（死守卫）。组词态只能在 `onEditingComplete` 取样。
  var _imeComposingAtEditingComplete = false;

  void _handleEditingComplete() {
    final composing = isImeComposingActive(_controller.value);
    _imeComposingAtEditingComplete = composing;
    // 自定义 onEditingComplete 会跳过 framework 默认的 clearComposing +
    // unfocus：非组词时补回失焦（收起键盘），组词中保留焦点继续选字。
    if (!composing) {
      // 顺带补回 framework 的 clearComposing：合法但折叠的 composing（(0,0)/
      // (n,n)）不算组词，可如果不清理就会永久留在 controller 上（framework
      // 以前会清），下次聚焦时把这段陈旧区间重新发给输入法。
      _controller.clearComposing();
      _focusNode.unfocus();
    }
  }

  /// 键盘提交（Enter）入口：IME 组词期间忽略提交。
  ///
  /// 组词中的 Enter 是"选词"而非"确认"，照常提交会误发搜索
  /// （见 keyboard_focus_guard.dart 的 IME 守卫；纯防御，触屏无风险）。
  void _onSubmitFromKeyboard() {
    if (_imeComposingAtEditingComplete) {
      _imeComposingAtEditingComplete = false;
      return;
    }
    _onSubmit();
  }

  void _onKeywordTap(String keyword) {
    _controller.text = keyword;
    _controller.selection = TextSelection.fromPosition(
      TextPosition(offset: keyword.length),
    );
    _search(keyword);
  }

  void _switchSearchType(_SearchType type) {
    if (_searchType == type) return;
    setState(() {
      _searchType = type;
      _page = 0;
      _hasMore = false;
      _loadingMore = false;
      _loadMoreError = false;
    });
    final text = _controller.text.trim();
    if (text.isNotEmpty && _searched) {
      _search(text);
    }
  }

  void _playSong(Song song) {
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    // 默认只把该曲插入当前播放队列并起播，不打断正在听的歌单（issue #6-3）；
    // 设置里打开「搜索点歌替换播放队列」后才回到旧行为：整页搜索结果当队列。
    // 综合 tab 的歌曲结果在 _aggregate.songs 中，单曲 tab 在 _results 中。
    final queue = _activeSongQueue;
    if (widget.player.searchPlayReplaceQueue) {
      // 防御拷贝：页内结果列表由 state 持有，playSong 会接管并持有队列引用；
      // 拷贝一份，避免播放器队列与页面结果列表共享同一 List（不替换队列的
      // 分支由 playSongKeepingQueue 内部自行拷贝 fallbackQueue，无需重复）。
      unawaited(
        widget.player.playSong(song, queue: List<Song>.of(queue)),
      );
    } else {
      unawaited(
        widget.player.playSongKeepingQueue(song, fallbackQueue: queue),
      );
    }
  }

  /// 打开听歌识曲页：PC 桌面嵌入与车机横屏推入内容区 Navigator（保留
  /// 常驻播放面板/侧边栏），手机竖屏走全屏路由。
  /// 调用点已用 [IdentifyService.isSupported] 把关,不支持平台按钮不渲染。
  /// 入口防抖见 [IdentifyService.tryConsumeEntry]:双击会推出两页抢采集。
  void _openIdentify(BuildContext context) {
    if (!IdentifyService.tryConsumeEntry()) return;
    // 车机横屏与桌面嵌入一样只占内容区：识曲页推入内层 Navigator，
    // 左侧 CarLeftPlayerPanel 常驻可见可操作（推根 Navigator 会盖住它）。
    final size = MediaQuery.sizeOf(context);
    final isCarLandscape =
        size.width > size.height && ThemeController.instance.carModeEnabled;
    final inContentArea = widget.embedded || isCarLandscape;
    Navigator.of(context, rootNavigator: !inContentArea).push(
      MaterialPageRoute<void>(
        fullscreenDialog: !inContentArea,
        builder: (_) => IdentifyPage(
          player: widget.player,
          auth: widget.auth,
          musicApi: widget.api,
        ),
      ),
    );
  }

  void _openArtistList() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistListPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
        ),
      ),
    );
  }

  void _openArtist(Song song) {
    if (song.source != SongSource.kugou) {
      Toast.info('其他平台歌曲暂不支持查看歌手');
      return;
    }
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => const ArtistRef(id: '', name: ''),
    );
    if (artist.name.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
  }

  Widget _buildCarSearchHeader(BuildContext context, ColorScheme colorScheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: [
        IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.arrow_back_ios_new_rounded),
        ),
        const SizedBox(width: 12),
        // 识曲入口对齐移动端搜索页：搜索胶囊左侧的裸图标按钮（isSupported
        // 闸门：不支持平台不渲染）。与胶囊紧邻表达归属，同时和右侧
        // 「搜索」主按钮拉开距离，避免想点搜索时误触识曲。
        if (IdentifyService.isSupported) ...[
          IconButton(
            tooltip: '听歌识曲',
            icon: Icon(
              Icons.graphic_eq_rounded,
              color: colorScheme.primary,
            ),
            onPressed: () => _openIdentify(context),
          ),
          const SizedBox(width: 2),
        ],
        Expanded(
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: isDark
                  ? colorScheme.surfaceContainerHighest
                  : colorScheme.surfaceContainerHighest.withValues(alpha: .54),
              borderRadius: BorderRadius.circular(23),
              border: Border.all(
                color: _searchFocused
                    ? colorScheme.primary.withValues(alpha: .65)
                    : isDark
                        ? colorScheme.outlineVariant.withValues(alpha: .85)
                        : colorScheme.outlineVariant.withValues(alpha: .45),
                width: _searchFocused ? 1.3 : 1,
              ),
            ),
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.search,
              onEditingComplete: _handleEditingComplete,
              onSubmitted: (_) => _onSubmitFromKeyboard(),
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: isDark
                        ? colorScheme.onSurface.withValues(alpha: .92)
                        : null,
                  ),
              decoration: InputDecoration(
                filled: false,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: isDark
                      ? colorScheme.onSurface.withValues(alpha: .92)
                      : colorScheme.onSurfaceVariant,
                ),
                suffixIcon: _controller.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          color: isDark
                              ? colorScheme.onSurface.withValues(alpha: .86)
                              : null,
                        ),
                        onPressed: () {
                          _controller.clear();
                          _focusNode.requestFocus();
                        },
                      )
                    : null,
                hintText: _carSearchHint,
                hintStyle: TextStyle(
                  color: isDark
                      ? colorScheme.onSurface.withValues(alpha: .62)
                      : colorScheme.onSurfaceVariant,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        // 与左侧胶囊等高（46）的 tonal 药丸按钮：无阴影、与搜索框对齐；
        // 深色字落在浅色容器上，换任何种子色（尤其浅色金）对比度都不翻车。
        SizedBox(
          height: 46,
          child: FilledButton.tonal(
            onPressed: _onSubmit,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(23),
              ),
            ),
            child: const Text(
              '搜索',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;
    final colorScheme = Theme.of(context).colorScheme;
    // 车机式搜索栏仅在车机模式开启时使用，普通横屏用标准布局。
    final isCarMode = isLandscape && ThemeController.instance.carModeEnabled;

    if (isCarMode) {
      return Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
            child: Column(
              children: [
                _buildCarSearchHeader(context, colorScheme),
                const SizedBox(height: 16),
                Expanded(
                  child: AnimatedBuilder(
                    animation: widget.auth,
                    builder: (context, _) => _buildBody(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 桌面嵌入模式：顶栏搜索框负责输入，本页只展示返回、关键词与结果。
    if (widget.embedded) {
      final query = _controller.text.trim();
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: AdaptiveContentPadding(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    ),
                    Expanded(
                      child: Text(
                        query.isEmpty ? '搜索' : '搜索“$query”',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: AnimatedBuilder(
                  animation: widget.auth,
                  builder: (context, _) => _buildBody(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        toolbarHeight: 56,
        titleSpacing: 4,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        // 搜索胶囊统一样式唯一来源：见 AppSearchField（与首页同高 36、
        // 同圆角、同底色、同搜索图标与同提示样式，聚焦主色细边框由组件
        // 内部自管，页内不再重复写 Container + TextField）。
        // 胶囊左侧是识曲入口（isSupported 闸门：不支持平台不渲染，
        // 行内只剩胶囊本身，维持原布局）。
        title: Row(
          children: [
            if (IdentifyService.isSupported) ...[
              IconButton(
                // 高度对齐 36 胶囊行：收紧约束与内边距，按钮不撑高标题行。
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                iconSize: 20,
                tooltip: '听歌识曲',
                icon: const Icon(Icons.graphic_eq_rounded),
                onPressed: () => _openIdentify(context),
              ),
              const SizedBox(width: 2),
            ],
            Expanded(
              child: AppSearchField(
                controller: _controller,
                focusNode: _focusNode,
                hintText: _searchFieldHint,
                textInputAction: TextInputAction.search,
                onEditingComplete: _handleEditingComplete,
                onSubmitted: (_) => _onSubmitFromKeyboard(),
              ),
            ),
          ],
        ),
        actions: [
          // 有输入时是「搜索」，清空后变回「取消」（跨空/非空边界时
          // _onTextChanged 会 setState，标签随之切换）。
          TextButton(
            onPressed: _controller.text.trim().isEmpty
                ? () => Navigator.of(context).pop()
                : _onSubmit,
            child: Text(
              _controller.text.trim().isEmpty ? '取消' : '搜索',
              style: TextStyle(
                color: colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: AdaptiveContentPadding(
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: widget.auth,
                builder: (context, _) => _buildBody(context),
              ),
            ),
            // 桌面端内容区已有常驻 DesktopPlayerBar，MiniPlayerSlot 在桌面
            // 形态下不挂载，避免内容区底部叠两层播放条。
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.paddingOf(context).bottom + 10,
              child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final text = _controller.text.trim();

    return Column(
      children: [
        // 搜索类型切换
        if (text.isNotEmpty || _searched)
          _SearchTypeSelector(
            type: _searchType,
            onChanged: _switchSearchType,
          ),
        // 歌手 tab 顶部：歌手分类 / 全部歌手入口（空查询停留在歌手 tab 时也展示）
        if (_searchType == _SearchType.artist)
          _ArtistListEntry(onTap: _openArtistList),
        Expanded(child: _buildContent(context, text)),
      ],
    );
  }

  Widget _buildContent(BuildContext context, String text) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    // 只有「输入框内容仍是上次提交的词」才展示结果；改词未提交时回到联想
    // 视图，避免停留在上一轮结果（上游 c113193）。
    if (_searched && text.isNotEmpty && text == _lastSearchedKeyword) {
      // 搜索失败：与"真无结果"区分，展示错误提示与重试（catch 已清空结果列表）。
      if (_searchError != null) {
        return _SearchErrorView(
          keyword: text,
          onRetry: () => _search(text),
        );
      }
      // 按类型显示结果（列表尾部统一挂分页页脚）
      final footer = _buildLoadMoreFooter();
      switch (_searchType) {
        case _SearchType.song:
          return _results.isEmpty
              ? _EmptyResults(keyword: text)
              : SearchSongResults(
                  songs: _results,
                  onPlay: _playSong,
                  isLiked: (song) => widget.auth.isLiked(song),
                  onLikeTap: (song) =>
                      toggleLikeWithFeedback(widget.auth, song),
                  auth: widget.auth,
                  player: widget.player,
                  onViewArtist: _openArtist,
                  footer: footer,
                );
        case _SearchType.artist:
          return _artistResults.isEmpty
              ? _EmptyResults(keyword: text)
              : _ArtistResults(
                  artists: _artistResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                  footer: footer,
                );
        case _SearchType.album:
          return _albumResults.isEmpty
              ? _EmptyResults(keyword: text)
              : _AlbumResults(
                  albums: _albumResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                  footer: footer,
                );
        case _SearchType.playlist:
          return _playlistResults.isEmpty
              ? _EmptyResults(keyword: text)
              : _PlaylistResults(
                  playlists: _playlistResults,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                  footer: footer,
                );
        case _SearchType.comprehensive:
          return _aggregate.isEmpty
              ? _EmptyResults(keyword: text)
              : _ComprehensiveResults(
                  result: _aggregate,
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                  onPlay: _playSong,
                  isLiked: (song) => widget.auth.isLiked(song),
                  onLikeTap: (song) =>
                      toggleLikeWithFeedback(widget.auth, song),
                  onViewArtist: _openArtist,
                  footer: footer,
                );
      }
    }

    if (text.isEmpty) {
      if (_showHotSearch && _hotLoading) {
        return const _HotSearchSkeleton();
      }

      // 热搜加载失败：给出重试入口，避免面板永久空白。
      if (_showHotSearch && _hotFailed && _hotCategories.isEmpty) {
        return Center(
          child: TextButton.icon(
            onPressed: _loadHotKeywords,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('加载失败，点击重试'),
          ),
        );
      }

      final size = MediaQuery.sizeOf(context);
      final isLandscape = size.width > size.height;
      // 三列热搜布局是车机专属，普通横屏走下面的标准布局。
      final isCarMode = isLandscape && ThemeController.instance.carModeEnabled;

      if (isCarMode) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
          children: [
            if (_searchHistory.isNotEmpty) ...[
              Row(
                children: [
                  Text(
                    '搜索历史',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_searchHistory.length > 6) ...[
                    MouseRegion(
                      cursor: isDesktopFormFactor
                          ? SystemMouseCursors.click
                          : MouseCursor.defer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _historyExpanded = !_historyExpanded),
                        child: Icon(
                          _historyExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  MouseRegion(
                    cursor: isDesktopFormFactor
                        ? SystemMouseCursors.click
                        : MouseCursor.defer,
                    child: GestureDetector(
                      onTap: () async {
                        await _historyService.clear();
                        _loadSearchHistory();
                        if (mounted) {
                          Toast.show('已清空搜索历史', type: ToastType.info);
                        }
                      },
                      child: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: (_historyExpanded
                        ? _searchHistory
                        : _searchHistory.take(6))
                    .map((keyword) {
                  return _HistoryChip(
                    keyword: keyword,
                    onTap: () => _onKeywordTap(keyword),
                    onDelete: () async {
                      await _historyService.remove(keyword);
                      _loadSearchHistory();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 24),
            ],
            if (_showHotSearch && _hotCategories.isNotEmpty) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (
                    var i = 0;
                    i < math.min(3, _hotCategories.length);
                    i++
                  ) ...[
                    Expanded(
                      child: _CarHotSearchColumn(
                        category: _hotCategories[i],
                        onTap: _onKeywordTap,
                      ),
                    ),
                    if (i < math.min(3, _hotCategories.length) - 1)
                      const SizedBox(width: 24),
                  ],
                ],
              ),
            ],
          ],
        );
      }

      // 历史记录 + 热搜面板：统一为白卡圆角设计，与我的页面/首页一致
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final colorScheme = Theme.of(context).colorScheme;
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 160),
        children: [
          if (_searchHistory.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isDark ? Colors.white.withValues(alpha: .06) : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark ? Colors.white.withValues(alpha: .10) : Colors.white.withValues(alpha: .92),
                  width: 1.1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? .18 : .06),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.history_rounded, size: 16, color: colorScheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '搜索历史',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w900,
                                fontSize: 16,
                              ),
                        ),
                      ),
                      if (_searchHistory.length > 6) ...[
                        MouseRegion(
                          cursor: isDesktopFormFactor
                              ? SystemMouseCursors.click
                              : MouseCursor.defer,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _historyExpanded = !_historyExpanded),
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: .08)
                                    : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                _historyExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 16,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      MouseRegion(
                        cursor: isDesktopFormFactor
                            ? SystemMouseCursors.click
                            : MouseCursor.defer,
                        child: GestureDetector(
                          onTap: () async {
                            await _historyService.clear();
                            _loadSearchHistory();
                            if (mounted) {
                              Toast.show('已清空搜索历史', type: ToastType.info);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: isDark ? Colors.white.withValues(alpha: .08) : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.delete_outline_rounded, size: 16, color: colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: (_historyExpanded
                            ? _searchHistory
                            : _searchHistory.take(6))
                        .map((keyword) {
                      return _HistoryChip(
                        keyword: keyword,
                        onTap: () => _onKeywordTap(keyword),
                        onDelete: () async {
                          await _historyService.remove(keyword);
                          _loadSearchHistory();
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (!_showHotSearch || _hotCategories.isEmpty)
            const SizedBox.shrink()
          else
            Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              decoration: BoxDecoration(
                color: isDark ? Colors.white.withValues(alpha: .06) : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark ? Colors.white.withValues(alpha: .10) : Colors.white.withValues(alpha: .92),
                  width: 1.1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? .18 : .06),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: _HotSearchPanel(
                categories: _hotCategories,
                onTap: _onKeywordTap,
              ),
            ),
        ],
      );
    }

    // 联想未返回/为空/请求失败时也渲染这个视图：首行「搜索 <词>」是改词未
    // 提交时的固定入口（上游 c113193）。旧实现只在 _suggestions 非空时渲染，
    // 于是联想为空或失败就落到 SizedBox.shrink()，正文整块空白——用户既
    // 看不到入口也看不到反馈（只能靠键盘回车）。
    return _SuggestionList(
      groups: _suggestGroups,
      keyword: text,
      onTap: _onKeywordTap,
    );
  }
}

class _HotSearchSkeleton extends StatelessWidget {
  const _HotSearchSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 160),
      children: [
        _SkeletonBlock(height: 22, width: 80),
        const SizedBox(height: 14),
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: 6,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, _) =>
                const _SkeletonBlock(height: 32, width: 72, radius: 16),
          ),
        ),
        const SizedBox(height: 22),
        for (var i = 0; i < 10; i++) ...[
          Padding(
            padding: EdgeInsets.only(bottom: i < 9 ? 10 : 0),
            child: Row(
              children: [
                const _SkeletonBlock(height: 16, width: 22),
                const SizedBox(width: 14),
                const Expanded(child: _SkeletonBlock(height: 16)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SkeletonBlock extends StatefulWidget {
  const _SkeletonBlock({this.height = 16, this.width, this.radius = 4});

  final double height;
  final double? width;
  final double radius;

  @override
  State<_SkeletonBlock> createState() => _SkeletonBlockState();
}

class _SkeletonBlockState extends State<_SkeletonBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _animation = Tween(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutSine),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, _) {
        final alpha = isDark
            ? .06 + _animation.value * .08
            : .08 + _animation.value * .10;
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.onSurface.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        );
      },
    );
  }
}

class _HotSearchPanel extends StatefulWidget {
  const _HotSearchPanel({required this.categories, required this.onTap});

  final List<SearchHotCategory> categories;
  final ValueChanged<String> onTap;

  @override
  State<_HotSearchPanel> createState() => _HotSearchPanelState();
}

class _HotSearchPanelState extends State<_HotSearchPanel> {
  late final PageController _pageController = PageController();
  var _page = 0;

  // tab 条滚轨的 controller 由 HorizontalWheelScroll 注入并持有，这里只记
  // 引用供「选中胶囊滚入视野」用；桌面滚轮事件仍挂在该 controller 上，
  // 不受影响。
  ScrollController? _tabScrollController;
  // 轨道（视口）与各胶囊的 key：切页后测量选中胶囊在轨道内的位置。
  final _tabStripKey = GlobalKey();
  var _tabKeys = <GlobalKey>[];

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  // tab 点击 / 左右箭头：翻到指定榜（300ms easeOutCubic）。
  // 横滑由 PageView 自己跟手 + 松手吸附，松手后 onPageChanged 回写 _page，
  // 切页动画由手势驱动，用户一定感知得到，不会再"一闪而过"。
  void _goToPage(int index, int total) {
    final next = index.clamp(0, total - 1);
    if (next == _page) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  /// 切页（横滑 / 箭头 / tab 点击三路同归 onPageChanged）后把选中胶囊滚入
  /// tab 条视野：越界侧留 8px 呼吸边，已完整可见则不动，避免每次切换都
  /// 抖一下。测量用相对轨道盒子的坐标，不受外层页面纵向滚动影响。
  void _revealActiveTab(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 期间又切了页：旧页的滚入作废，由最新一次回调负责。
      if (!mounted || index != _page) return;
      final controller = _tabScrollController;
      if (controller == null || !controller.hasClients) return;
      if (index < 0 || index >= _tabKeys.length) return;
      final tabBox =
          _tabKeys[index].currentContext?.findRenderObject() as RenderBox?;
      final stripBox =
          _tabStripKey.currentContext?.findRenderObject() as RenderBox?;
      if (tabBox == null || stripBox == null) return;
      final position = controller.position;
      final left = tabBox.localToGlobal(Offset.zero, ancestor: stripBox).dx;
      final right = left + tabBox.size.width;
      const margin = 8.0;
      final width = stripBox.size.width;
      double target;
      if (left < margin) {
        target = position.pixels + left - margin;
      } else if (right > width - margin) {
        target = position.pixels + right - width + margin;
      } else {
        return; // 已完整可见
      }
      final clamped = target.clamp(0.0, position.maxScrollExtent);
      if ((clamped - position.pixels).abs() < 0.5) return;
      controller.animateTo(
        clamped,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories;
    if (categories.isEmpty) return const SizedBox.shrink();
    final page = _page.clamp(0, categories.length - 1);
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // 热榜刷新导致分类数变化时，按位置重建胶囊 key 列表。
    if (_tabKeys.length != categories.length) {
      _tabKeys = List.generate(categories.length, (_) => GlobalKey());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.local_fire_department_rounded, size: 16, color: colorScheme.primary),
            ),
            const SizedBox(width: 10),
            Text(
              '热搜',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
            ),
            const Spacer(),
            // 当前榜单计数 + 左右切换箭头：切换方式一目了然，
            // 与 tab 点击、横滑手势三路同走 _goToPage。
            Text(
              '${page + 1} / ${categories.length}',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
            const SizedBox(width: 6),
            _HotPageArrow(
              icon: Icons.chevron_left_rounded,
              enabled: page > 0,
              onTap: () => _goToPage(page - 1, categories.length),
            ),
            const SizedBox(width: 4),
            _HotPageArrow(
              icon: Icons.chevron_right_rounded,
              enabled: page < categories.length - 1,
              onTap: () => _goToPage(page + 1, categories.length),
            ),
          ],
        ),
        const SizedBox(height: 12),
        // 分段胶囊 tab 条：与首页顶部 tab 同一语言，选中态为立体白卡。
        // 胶囊全量构建（Row）而非懒加载 ListView：切页后要按 key 测量选中
        // 胶囊并滚入视野（_revealActiveTab），懒加载会把视口外的胶囊留在
        // 树外无从测量；就 9 个左右的全量构建成本可忽略。
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: .06)
                : colorScheme.surfaceContainerHighest.withValues(alpha: .55),
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox(
            key: _tabStripKey,
            height: 34,
            child: HorizontalWheelScroll(
              builder: (context, controller) {
                _tabScrollController = controller;
                return SingleChildScrollView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < categories.length; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        KeyedSubtree(
                          key: _tabKeys[i],
                          child: _CategoryTab(
                            label: categories[i].name,
                            active: i == page,
                            onTap: () => _goToPage(i, categories.length),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
        // 榜单区锁高 360（约八行半：露出半行暗示榜内可滚），tab 条常驻可见，
        // 切榜时用户始终看得到自己在哪个榜。
        // 之前随内容撑高：榜单一长 tab 就被顶出屏幕，横滑切榜只剩内容一闪，
        // 用户感知不到切换。现在用真 PageView：横滑跟手 + 松手吸附。
        SizedBox(
          height: 360,
          child: HorizontalWheelPageScroll(
            controller: _pageController,
            child: PageView.builder(
              controller: _pageController,
              onPageChanged: (i) {
                setState(() => _page = i);
                // 三路切榜（横滑/箭头/tab 点击）同归这里：选中胶囊滚入
                // tab 条视野，修复"横滑切榜后顶部标题行不动、选中项被
                // 截在轨道外看不见"的问题。
                _revealActiveTab(i);
              },
              itemCount: categories.length,
              itemBuilder: (context, index) {
                return _CategoryKeywordList(
                  keywords: categories[index].keywords,
                  onTap: widget.onTap,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 热搜头部左右切榜小箭头：28 见方圆角，与标题行图标底同一语言。
class _HotPageArrow extends StatelessWidget {
  const _HotPageArrow({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        mouseCursor: enabled
            ? (isDesktopFormFactor ? SystemMouseCursors.click : null)
            : SystemMouseCursors.basic,
        borderRadius: BorderRadius.circular(9),
        onTap: enabled ? onTap : null,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: enabled
                ? colorScheme.primary.withValues(alpha: isDark ? .18 : .10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(
            icon,
            size: 18,
            color: enabled
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant.withValues(alpha: .35),
          ),
        ),
      ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  const _CategoryTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: active
            ? (isDark ? colorScheme.primary.withValues(alpha: .20) : Colors.white)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: active && !isDark
            ? Border.all(color: colorScheme.primary.withValues(alpha: .18), width: 1)
            : null,
        boxShadow: active && !isDark
            ? [BoxShadow(color: Colors.black.withValues(alpha: .06), blurRadius: 8, offset: const Offset(0, 2))]
            : null,
      ),
      child: InkWell(
        mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: active ? colorScheme.primary : colorScheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                  fontSize: 13,
                ),
          ),
        ),
      ),
    );
  }
}

class _CategoryKeywordList extends StatelessWidget {
  const _CategoryKeywordList({required this.keywords, required this.onTap});

  final List<SearchHotKeyword> keywords;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 榜内可滚：父级锁高 360，超出的行在这里滚，tab 条不受影响。
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: keywords.length,
      itemBuilder: (context, index) {
        final item = keywords[index];
        final rank = index + 1;
        return InkWell(
          mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
          onTap: () => onTap(item.keyword),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text(
                        '$rank',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: _rankWeight(rank),
                          color: _rankColor(rank, colorScheme),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        item.keyword,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (rank <= 3 && item.reason != null && item.reason!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: _rankColor(
                            rank,
                            colorScheme,
                          ).withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '热',
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: _rankColor(rank, colorScheme),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
      },
    );
  }

  FontWeight _rankWeight(int rank) {
    return rank <= 3 ? FontWeight.w900 : FontWeight.w600;
  }

  Color _rankColor(int rank, ColorScheme colorScheme) {
    return switch (rank) {
      1 => const Color(0xFFFF2D55),
      2 => const Color(0xFFFF6B35),
      3 => const Color(0xFFFFB020),
      _ => colorScheme.onSurfaceVariant,
    };
  }
}

class _SuggestionList extends StatelessWidget {
  const _SuggestionList({
    required this.groups,
    required this.keyword,
    required this.onTap,
  });

  final List<SearchSuggestGroup> groups;
  final String keyword;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? Colors.white.withValues(alpha: .06) : Colors.white;
    final query = keyword.trim();

    // 真实 /search/suggest 主分组的 RecordDatas 第一条往往就是输入词本身
    // （{"HintInfo":"周杰伦"}），不去重会和首行「搜索 周杰伦」重复成两行；
    // 跨分组再做一次全局去重，避免同一词条在多个分组重复出现。
    final entries = <_SuggestEntry>[];
    final seen = <String>{query};
    for (final group in groups) {
      final items = <String>[];
      for (final raw in group.items) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty || !seen.add(trimmed)) continue;
        items.add(trimmed);
      }
      if (items.isEmpty) continue;
      final label = group.label.trim();
      if (label.isNotEmpty) entries.add(_SuggestHeaderEntry(label));
      for (final item in items) {
        entries.add(_SuggestItemEntry(item));
      }
    }

    Divider divider() => Divider(
      height: 1,
      indent: 52,
      color: colorScheme.outlineVariant.withValues(alpha: .35),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? Colors.white.withValues(alpha: .10) : Colors.white.withValues(alpha: .92),
            width: 1.1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? .18 : .06),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: cardColor,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 6),
            shrinkWrap: true,
            itemCount: entries.length + 1,
            separatorBuilder: (_, index) {
              // 分组标题上下不加分隔线（由标题自身留白分隔）。
              if (index >= entries.length) return const SizedBox.shrink();
              if (entries[index] is _SuggestHeaderEntry) {
                return const SizedBox.shrink();
              }
              if (index > 0 && entries[index - 1] is _SuggestHeaderEntry) {
                return const SizedBox.shrink();
              }
              return divider();
            },
            itemBuilder: (context, index) {
              // 首行固定「搜索 <关键词>」，点击等价于点搜索。
              if (index == 0) {
                return ListTile(
                  mouseCursor:
                      isDesktopFormFactor ? SystemMouseCursors.click : null,
                  dense: true,
                  leading: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.search_rounded, size: 16, color: colorScheme.primary),
                  ),
                  title: Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: '搜索 '),
                        TextSpan(
                          text: query,
                          style: TextStyle(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                  onTap: query.isEmpty ? null : () => onTap(query),
                );
              }
              final entry = entries[index - 1];
              if (entry is _SuggestHeaderEntry) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                  child: AppSectionHeader(title: entry.label),
                );
              }
              final suggestion = (entry as _SuggestItemEntry).text;
              return ListTile(
                mouseCursor:
                    isDesktopFormFactor ? SystemMouseCursors.click : null,
                dense: true,
                leading: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withValues(alpha: isDark ? .18 : .10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.search_rounded, size: 16, color: colorScheme.primary),
                ),
                title: _highlighted(context, suggestion, query),
                onTap: () => onTap(suggestion),
              );
            },
          ),
        ),
      ),
    );
  }

  /// 把联想词里命中输入的部分染成主题色加粗。
  Widget _highlighted(BuildContext context, String text, String query) {
    final colorScheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w600,
      fontSize: 14,
    );
    if (query.isEmpty) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;
    while (start < text.length) {
      final hit = lowerText.indexOf(lowerQuery, start);
      if (hit < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      // 某些字符的大小写映射会改变长度（如 İ → i̇），按 query.length 取
      // 子串可能越界；越界时按原样收口，不让高亮把整条联想崩掉。
      final end = hit + query.length;
      if (hit < start || end > text.length) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (hit > start) {
        spans.add(TextSpan(text: text.substring(start, hit)));
      }
      spans.add(
        TextSpan(
          text: text.substring(hit, end),
          style: TextStyle(
            color: colorScheme.primary,
            fontWeight: FontWeight.w800,
          ),
        ),
      );
      start = end;
    }
    if (spans.isEmpty) spans.add(TextSpan(text: text));
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

sealed class _SuggestEntry {
  const _SuggestEntry();
}

class _SuggestHeaderEntry extends _SuggestEntry {
  const _SuggestHeaderEntry(this.label);

  final String label;
}

class _SuggestItemEntry extends _SuggestEntry {
  const _SuggestItemEntry(this.text);

  final String text;
}

class _EmptyResults extends StatelessWidget {
  const _EmptyResults({required this.keyword});

  final String keyword;

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.search_off_rounded,
      // 空态由歌曲/歌手/专辑/歌单/综合共用，「相关内容」比「歌曲」准确。
      title: '没有找到「$keyword」相关内容',
      subtitle: '换个关键词试试',
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 160),
    );
  }
}

/// 搜索失败视图：空态同版式 + 重试入口。
class _SearchErrorView extends StatelessWidget {
  const _SearchErrorView({required this.keyword, required this.onRetry});

  final String keyword;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return AppErrorView(
      icon: Icons.wifi_off_rounded,
      title: '「$keyword」搜索失败',
      message: '网络开小差了，请检查网络后重试',
      onRetry: onRetry,
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 160),
    );
  }
}

/// 搜索历史标签 Chip。
///
/// 左侧为关键词，右侧带一个删除小图标；整体可点击触发搜索。
class _HistoryChip extends StatelessWidget {
  const _HistoryChip({
    required this.keyword,
    required this.onTap,
    required this.onDelete,
  });

  final String keyword;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: .08) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? Colors.white.withValues(alpha: .10) : colorScheme.outlineVariant.withValues(alpha: .45),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .14 : .05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.only(left: 12, top: 6, bottom: 6, right: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  keyword,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(width: 6),
                MouseRegion(
                  cursor: isDesktopFormFactor
                      ? SystemMouseCursors.click
                      : MouseCursor.defer,
                  child: GestureDetector(
                    onTap: onDelete,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white.withValues(alpha: .10) : colorScheme.surfaceContainerHighest.withValues(alpha: .9),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.close_rounded, size: 12, color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CarHotSearchColumn extends StatelessWidget {
  const _CarHotSearchColumn({required this.category, required this.onTap});

  final SearchHotCategory category;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          category.name,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w900,
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 12),
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: math.min(6, category.keywords.length),
          itemBuilder: (context, index) {
            final item = category.keywords[index];
            final rank = index + 1;
            return InkWell(
              onTap: () => onTap(item.keyword),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(
                        '$rank',
                        style: TextStyle(
                          fontWeight: rank <= 3
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: rank <= 3
                              ? Colors.redAccent
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        item.keyword,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索类型选择器
// ---------------------------------------------------------------------------

class _SearchTypeSelector extends StatelessWidget {
  const _SearchTypeSelector({required this.type, required this.onChanged});

  final _SearchType type;
  final ValueChanged<_SearchType> onChanged;

  static const _labels = {
    _SearchType.song: '歌曲',
    _SearchType.artist: '歌手',
    _SearchType.album: '专辑',
    _SearchType.playlist: '歌单',
    _SearchType.comprehensive: '综合',
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 窄屏/大字号下 5 个类型可横向滚动，避免 Row 溢出。
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
      child: Row(
        children: [
          for (final t in _SearchType.values) ...[
            MouseRegion(
              cursor: isDesktopFormFactor
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              child: GestureDetector(
                onTap: () => onChanged(t),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: type == t
                        ? colorScheme.primary.withValues(alpha: .12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: type == t
                          ? colorScheme.primary.withValues(alpha: .4)
                          : colorScheme.outlineVariant.withValues(alpha: .5),
                    ),
                  ),
                  child: Text(
                    _labels[t]!,
                    style: TextStyle(
                      fontSize: 13,
                      color: type == t
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: type == t
                          ? (isDesktopFormFactor
                              ? FontWeight.w700
                              : FontWeight.w800)
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 歌手分类入口（歌手结果 tab 顶部）
// ---------------------------------------------------------------------------

class _ArtistListEntry extends StatelessWidget {
  const _ArtistListEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: colorScheme.primary.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          key: const ValueKey('artist-list-entry'),
          mouseCursor: isDesktopFormFactor ? SystemMouseCursors.click : null,
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  Icons.groups_2_rounded,
                  size: 20,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '歌手分类 · 全部歌手',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 歌手搜索结果
// ---------------------------------------------------------------------------

class _ArtistResults extends StatelessWidget {
  const _ArtistResults({
    required this.artists,
    required this.api,
    required this.auth,
    required this.player,
    this.footer,
    this.embedded = false,
  });

  final List<SearchArtistResult> artists;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final Widget? footer;

  /// 嵌入综合搜索等外层滚动列表：不自行滚动、不带外边距。
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: embedded
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shrinkWrap: embedded,
      physics: embedded ? const NeverScrollableScrollPhysics() : null,
      itemCount: artists.length + (footer != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= artists.length) return footer!;
        final artist = artists[index];
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ArtistDetailPage(
                  api: api,
                  auth: auth,
                  artist: ArtistRef(id: artist.id, name: artist.name),
                  player: player,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Artwork(
                  url: artist.avatarUrl,
                  size: 52,
                  borderRadius: 26,
                  icon: Icons.person_rounded,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        artist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      if (artist.songCount > 0) ...[
                        const SizedBox(height: 2),
                        Text(
                          '${artist.songCount} 首歌曲',
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                ),
              ],
            ),
          ),
        ),
      );
    },
    );
  }
}

// ---------------------------------------------------------------------------
// 专辑搜索结果
// ---------------------------------------------------------------------------

class _AlbumResults extends StatelessWidget {
  const _AlbumResults({
    required this.albums,
    required this.api,
    required this.auth,
    required this.player,
    this.footer,
    this.embedded = false,
  });

  final List<SearchAlbumResult> albums;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final Widget? footer;

  /// 嵌入综合搜索等外层滚动列表：不自行滚动、不带外边距。
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: embedded
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shrinkWrap: embedded,
      physics: embedded ? const NeverScrollableScrollPhysics() : null,
      itemCount: albums.length + (footer != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= albums.length) return footer!;
        final album = albums[index];
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
            final playlist = PlaylistSummary(
              id: album.albumId,
              title: album.albumName,
              subtitle: album.artistName,
              coverUrl: album.coverUrl,
              // 标记专辑侧 ID，使 isCollectedAlbum/albumId 走专辑分支（/album/songs）。
              sourceListId: album.albumId,
            );
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => PlaylistDetailPage(
                  api: api,
                  auth: auth,
                  player: player,
                  playlist: playlist,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Artwork(url: album.coverUrl, size: 52, borderRadius: 8),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        album.albumName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (album.artistName.isNotEmpty) album.artistName,
                          if (album.songCount > 0) '${album.songCount} 首',
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                ),
              ],
            ),
          ),
        ),
      );
    },
    );
  }
}

// ---------------------------------------------------------------------------
// 歌单搜索结果
// ---------------------------------------------------------------------------

class _PlaylistResults extends StatelessWidget {
  const _PlaylistResults({
    required this.playlists,
    required this.api,
    required this.auth,
    required this.player,
    this.footer,
    this.embedded = false,
  });

  final List<PlaylistSummary> playlists;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final Widget? footer;

  /// 嵌入综合搜索等外层滚动列表：不自行滚动、不带外边距。
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: embedded
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shrinkWrap: embedded,
      physics: embedded ? const NeverScrollableScrollPhysics() : null,
      itemCount: playlists.length + (footer != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= playlists.length) return footer!;
        final playlist = playlists[index];
        final subtitle = [
          if (playlist.subtitle?.isNotEmpty == true) playlist.subtitle!,
          if ((playlist.songCount ?? 0) > 0) '${playlist.songCount} 首',
        ].join(' · ');
        return MouseRegion(
          cursor: isDesktopFormFactor
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PlaylistDetailPage(
                    api: api,
                    auth: auth,
                    player: player,
                    playlist: playlist,
                  ),
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Artwork(url: playlist.coverUrl, size: 52, borderRadius: 8),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          playlist.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// 综合搜索结果
// ---------------------------------------------------------------------------

/// 综合搜索结果：单曲 / 歌手 / 专辑 / 歌单分区展示。
///
/// 歌曲行复用 [SearchSongRow]（移动端单击即播 / 桌面双击播放+右键菜单），
/// 歌手/专辑/歌单分区复用既有结果列表（embedded 模式，不自行滚动），
/// 点击跳转与四类分类 tab 完全一致。
class _ComprehensiveResults extends StatelessWidget {
  const _ComprehensiveResults({
    required this.result,
    required this.api,
    required this.auth,
    required this.player,
    required this.onPlay,
    required this.isLiked,
    required this.onLikeTap,
    required this.onViewArtist,
    this.footer,
  });

  final SearchAggregateResult result;
  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final void Function(Song song) onPlay;
  final bool Function(Song song) isLiked;
  final void Function(Song song) onLikeTap;
  final void Function(Song song) onViewArtist;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDesktop = isDesktopFormFactor;
    final children = <Widget>[];

    Widget sectionHeader(String title, String countText) {
      final horizontal = isDesktop ? 16.0 : 18.0;
      return Padding(
        padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 2),
        child: AppSectionHeader(
          title: title,
          action: Text(
            countText,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    if (result.songs.isNotEmpty) {
      children.add(sectionHeader('单曲', '${result.songs.length} 首'));
      if (isDesktop) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                Container(
                  color: colorScheme.surface,
                  child: const DesktopSongTableHeader(
                    selecting: false,
                    allSelected: false,
                    onToggleSelectAll: null,
                  ),
                ),
                for (var i = 0; i < result.songs.length; i++)
                  SearchSongRow(
                    song: result.songs[i],
                    index: i + 1,
                    onPlay: onPlay,
                    isLiked: isLiked,
                    onLikeTap: onLikeTap,
                    auth: auth,
                    player: player,
                    onViewArtist: onViewArtist,
                  ),
              ],
            ),
          ),
        );
      } else {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Column(
              children: [
                for (final song in result.songs) ...[
                  SearchSongRow(
                    song: song,
                    onPlay: onPlay,
                    isLiked: isLiked,
                    onLikeTap: onLikeTap,
                    auth: auth,
                    player: player,
                    onViewArtist: onViewArtist,
                  ),
                  const SizedBox(height: 2),
                ],
              ],
            ),
          ),
        );
      }
    }

    if (result.artists.isNotEmpty) {
      children.add(sectionHeader('歌手', '${result.artists.length} 位'));
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: _ArtistResults(
            artists: result.artists,
            api: api,
            auth: auth,
            player: player,
            embedded: true,
          ),
        ),
      );
    }

    if (result.albums.isNotEmpty) {
      children.add(sectionHeader('专辑', '${result.albums.length} 张'));
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: _AlbumResults(
            albums: result.albums,
            api: api,
            auth: auth,
            player: player,
            embedded: true,
          ),
        ),
      );
    }

    if (result.playlists.isNotEmpty) {
      children.add(sectionHeader('歌单', '${result.playlists.length} 个'));
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: _PlaylistResults(
            playlists: result.playlists,
            api: api,
            auth: auth,
            player: player,
            embedded: true,
          ),
        ),
      );
    }

    if (footer != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: footer!,
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 160),
      children: children,
    );
  }
}

/// 分页页脚：加载更多 / 加载中 / 失败点击重试。
class _SearchLoadMoreFooter extends StatelessWidget {
  const _SearchLoadMoreFooter({
    required this.loading,
    required this.failed,
    required this.onTap,
  });

  final bool loading;
  final bool failed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: failed
            ? TextButton.icon(
                onPressed: onTap,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('加载失败，点击重试'),
              )
            : TextButton.icon(
                onPressed: onTap,
                icon: const Icon(Icons.expand_more_rounded, size: 18),
                label: const Text('加载更多'),
              ),
      ),
    );
  }
}

String _songKey(Song song) => song.hash.isNotEmpty ? song.hash : song.id;

String _artistKey(SearchArtistResult artist) =>
    artist.id.isNotEmpty ? 'id:${artist.id}' : 'name:${artist.name}';

String _albumKey(SearchAlbumResult album) => album.albumId;

String _playlistKey(PlaylistSummary playlist) => playlist.id;

List<T> _mergeUnique<T>(
  List<T> current,
  List<T> incoming,
  String Function(T item) keyOf,
) {
  final seen = current.map(keyOf).toSet();
  final merged = <T>[...current];
  for (final item in incoming) {
    if (seen.add(keyOf(item))) merged.add(item);
  }
  return merged;
}

