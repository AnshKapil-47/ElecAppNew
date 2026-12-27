import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/voter.dart';
import '../models/ward_schema.dart';
import 'voter_repository.dart';

/// State of the search screen: query, filters, results, paging.
///
/// * Typing is debounced; filter changes search immediately.
/// * Every new search bumps a generation number; a result that comes back for
///   an older generation is thrown away, so slow old searches can never
///   overwrite newer ones or append to the wrong list.
/// * Results come [pageSize] at a time; call [loadMore] near the list end.
/// * With [paged] (a whole Vidhan Sabha AC) only ONE page is kept in memory and
///   the user turns pages with [goToPage].
/// * The controller is tied to the dataset that was open when it was created.
///   If another dataset is opened meanwhile its results are ignored.
class VoterSearchController extends ChangeNotifier {
  VoterSearchController(
    this.repository, {
    this.pageSize = 50,
    this.debounce = const Duration(milliseconds: 450),
    this.maxLoaded = 10000,
    this.paged = false,
  }) : _datasetId = repository.dataset?.id;

  final VoterRepository repository;
  final int pageSize;
  final Duration debounce;

  /// Most results kept in memory (~1 KB each). Beyond this the user is asked
  /// to narrow the search instead of scrolling through lakhs of rows.
  final int maxLoaded;

  /// Numbered pages instead of one growing list.
  final bool paged;
  final String? _datasetId;

  String _query = '';
  String _query2 = '';
  bool _twoBoxes = false;
  final Map<String, Object> _filters = {};
  List<Voter> _items = const [];
  int? _total;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _page = 0;
  Object? _error;

  int _generation = 0;
  Timer? _timer;
  bool _resultsFiltered = false;

  /// The search whose results are on screen. More of them must come from the SAME
  /// search, even while the user is already typing the next one.
  ({String query, String? query2, Map<String, Object?> filters}) _shown =
      (query: '', query2: null, filters: const {});
  bool _disposed = false;

  String get query => _query;
  String get query2 => _query2;

  /// Passed to the repository: null = one box (every searchable column).
  String? get _q2 => _twoBoxes ? _query2 : null;

  /// Two-box search: [query] = name box, [query2] = house no / relative /
  /// voter ID box. Call before [start].
  void useTwoBoxes() => _twoBoxes = true;
  Map<String, Object> get filters => Map.unmodifiable(_filters);
  bool get hasActiveSearch =>
      _query.trim().isNotEmpty || _query2.trim().isNotEmpty || _filters.isNotEmpty;

  /// True when the results on screen came from a search with text or filters
  /// (unlike [hasActiveSearch], this does not change while still typing).
  bool get resultsFiltered => _resultsFiltered;
  List<Voter> get items => _items;

  /// Number of matches; null until the count query has finished.
  int? get total => _total;

  /// A new search (first page) is running.
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;

  /// The page on screen, from 0 ([paged] only).
  int get page => _page;

  /// Number of pages; null until the count query has finished.
  int? get pageCount => _total == null ? null : (_total! + pageSize - 1) ~/ pageSize;

  /// More results exist but the [maxLoaded] limit was reached.
  bool get capped =>
      !paged &&
      _items.length >= maxLoaded && (_total == null || _total! > _items.length);
  Object? get error => _error;

  bool get _stale => _disposed || repository.dataset?.id != _datasetId;

  /// Runs the first search (no debounce). Call once when the screen opens.
  Future<void> start() => _run();

  /// The search text changed; searches after the debounce delay.
  void onQueryChanged(String text) {
    if (text == _query) return;
    _query = text;
    _timer?.cancel();
    _timer = Timer(debounce, _run);
  }

  /// The second search box changed; searches after the debounce delay.
  void onQuery2Changed(String text) {
    if (text == _query2) return;
    _query2 = text;
    _timer?.cancel();
    _timer = Timer(debounce, _run);
  }

  /// Search right now (keyboard "search" key), skipping the debounce.
  void submit() {
    _timer?.cancel();
    _run();
  }

  void setFilter(String column, Object? value) {
    if (value == null) {
      if (_filters.remove(column) == null) return;
    } else {
      if (_filters[column] == value) return;
      _filters[column] = value;
    }
    _timer?.cancel();
    _run();
  }

  void clearFilters() {
    if (_filters.isEmpty) return;
    _filters.clear();
    _timer?.cancel();
    _run();
  }

  /// Clears the text and all filters.
  void clearAll() {
    _query = '';
    _query2 = '';
    _filters.clear();
    _timer?.cancel();
    _run();
  }

  /// Retries the current search.
  void retry() {
    _timer?.cancel();
    _run();
  }

  /// Values for a filter dropdown, honouring the search text and the other
  /// active filters.
  Future<List<Object>> distinctValues(String column) =>
      repository.distinctValues(column, query: _query, query2: _q2, filters: _filters);

  /// The same with the text to show (booth number + polling station name).
  Future<List<FilterOption>> filterOptions(String column) =>
      repository.filterOptions(column, query: _query, query2: _q2, filters: _filters);

  Future<void> _run() async {
    final gen = ++_generation;
    _loading = true;
    _loadingMore = false;
    _error = null;
    _notify();

    final query = _query;
    final query2 = _q2;
    final filters = Map<String, Object?>.of(_filters);
    try {
      final page = await repository.search(
          query: query, query2: query2, filters: filters, limit: pageSize);
      if (gen != _generation || _stale) return;
      _items = page;
      _shown = (query: query, query2: query2, filters: filters);
      _page = 0;
      _resultsFiltered = query.trim().isNotEmpty ||
          (query2 ?? '').trim().isNotEmpty ||
          filters.isNotEmpty;
      _hasMore = page.length == pageSize && page.length < maxLoaded;
      _total = null; // "counting…" until the count arrives
      _loading = false;
      _notify();

      final total = await repository.count(
          query: query, query2: query2, filters: filters);
      if (gen != _generation || _stale) return;
      _total = total;
      _hasMore = paged
          ? (_page + 1) * pageSize < total
          : _items.length < total && _items.length < maxLoaded;
      _notify();
    } catch (e) {
      if (gen != _generation || _stale) return;
      _error = e;
      _loading = false;
      _notify();
    }
  }

  /// Loads the next page of the current search, if there is one.
  Future<void> loadMore() async {
    if (paged || _loading || _loadingMore || !_hasMore || _error != null) return;
    final gen = _generation;
    _loadingMore = true;
    _notify();
    try {
      final page = await repository.search(
        query: _shown.query,
        query2: _shown.query2,
        filters: _shown.filters,
        limit: pageSize,
        offset: _items.length,
      );
      if (gen != _generation || _stale) return;
      _items = [..._items, ...page];
      _hasMore = page.length == pageSize &&
          _items.length < maxLoaded &&
          (_total == null || _items.length < _total!);
      _loadingMore = false;
      _notify();
    } catch (e) {
      if (gen != _generation || _stale) return;
      _loadingMore = false;
      _hasMore = false;
      _error = e;
      _notify();
    }
  }

  /// Shows page [page] (from 0) of the current search instead of the one on
  /// screen. If it fails the old page stays, so the user can just tap again.
  Future<void> goToPage(int page) async {
    final last = pageCount == null ? null : pageCount! - 1;
    if (last != null && page > last) page = last;
    if (page < 0) page = 0;
    if (!paged || _loading || _loadingMore || page == _page) return;
    final gen = _generation;
    _loadingMore = true;
    _notify();
    try {
      final items = await repository.search(
        query: _shown.query,
        query2: _shown.query2,
        filters: _shown.filters,
        limit: pageSize,
        offset: page * pageSize,
      );
      if (gen != _generation || _stale) return;
      if (items.isNotEmpty) {
        _items = items;
        _page = page;
      }
      _hasMore = _total == null
          ? items.length == pageSize
          : (_page + 1) * pageSize < _total!;
    } catch (_) {
      if (gen != _generation || _stale) return;
    }
    _loadingMore = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
