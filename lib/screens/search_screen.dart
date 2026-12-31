import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        FilteringTextInputFormatter,
        LengthLimitingTextInputFormatter,
        SystemUiOverlayStyle;

import '../l10n/app_text.dart';
import '../models/column_config.dart';
import '../models/voter.dart';
import '../models/ward_schema.dart';
import '../services/app_services.dart';
import '../services/voter_repository.dart';
import '../services/voice_clean.dart';
import '../services/voice_input.dart';
import '../services/voter_search_controller.dart';
import '../widgets/branding.dart';
import '../widgets/filter_value_sheet.dart';
import '../widgets/formatters.dart';
import '../widgets/voter_tile.dart';
import '../widgets/whatsapp_action.dart';
import 'booth_results_screen.dart';
import 'family_screen.dart';
import 'login_screen.dart';
import 'navigation.dart';
import 'printer_setup_screen.dart';
import 'slip_screen.dart';
import 'voter_detail_screen.dart';

/// Search the open dataset: debounced search box, filter chips, paged results.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final VoterSearchController _search;
  final _text = TextEditingController();
  final _text2 = TextEditingController();
  int? _sendingRow;
  final _nameFocus = FocusNode();
  final _detailFocus = FocusNode();
  bool _voiceAvailable = false;
  bool _listening = false;
  VoiceLanguage _lang = VoiceLanguage.native;
  final _scroll = ScrollController();
  bool _started = false;

  /// Text of the active booth filter (number + polling station name).
  final Map<String, String> _labels = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final repo = AppScope.of(context).repository;
    // A whole Vidhan Sabha AC (lakhs of voters): numbered pages of 25.
    _search = (repo.paged
        ? VoterSearchController(repo, pageSize: 25, paged: true)
        : VoterSearchController(repo))
      ..useTwoBoxes()
      ..addListener(_onChanged);
    _scroll.addListener(_onScroll);
    _search.start();
    _loadSearchPrefs();
  }

  /// Voice availability, voice language and the similar-sounding switch.
  Future<void> _loadSearchPrefs() async {
    final s = AppScope.of(context);
    final available = await s.voice.isAvailable();
    final lang = await s.searchSettings.loadLanguage();
    final fuzzy = await s.searchSettings.loadFuzzy();
    if (!mounted) return;
    final changed = s.repository.fuzzy != fuzzy;
    s.repository.fuzzy = fuzzy;
    setState(() {
      _voiceAvailable = available;
      _lang = lang;
    });
    if (changed) _search.retry();
  }

  void _toggleLang() {
    final next = _lang == VoiceLanguage.english
        ? VoiceLanguage.native
        : VoiceLanguage.english;
    setState(() => _lang = next);
    AppScope.of(context).searchSettings.saveLanguage(next);
  }

  /// Speaks into a box: the heard text is cleaned (EPIC / numbers), put into the right box
  /// and searched at once.
  Future<void> _voice(VoiceTarget box) async {
    if (_listening) return;
    final s = AppScope.of(context);
    setState(() => _listening = true);
    final r = await s.voiceRunner.run(_lang);
    if (!mounted) return;
    setState(() => _listening = false);
    if (voiceNeedsHelp(r.outcome)) {
      await _voiceHelp(box);
      return;
    }
    if (r.outcome != VoiceOutcome.ok) {
      final msg = voiceMessage(r.outcome);
      if (msg != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              key: const ValueKey('voice-message'),
              content: Text(msg),
              duration: const Duration(seconds: 8),
            ),
          );
      }
      return;
    }
    final q = cleanVoiceText(r.text, box);
    setState(() {
      if (q.target == VoiceTarget.detail) {
        if (box == VoiceTarget.name) {
          _text.clear(); // the code was spoken into box 1: it moves to box 2
          _search.onQueryChanged('');
        }
        _text2.text = q.text;
        _search.onQuery2Changed(q.text);
      } else {
        _text.text = q.text;
        _search.onQueryChanged(q.text);
      }
    });
    _search.submit();
  }

  /// Voice did not work on this phone (every recogniser failed): the fixes, in both languages.
  Future<void> _voiceHelp(VoiceTarget box) async {
    final s = AppScope.of(context);
    Future<void> open(Future<bool> Function() f) async {
      final ok = await f();
      if (!ok && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Could not open that page on this phone.'),
            ),
          );
      }
    }

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('voice-help'),
        title: Text('${tr.voiceHelpTitle}\nVoice search is not working'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${tr.voiceHelpTry}\nTry one of these:',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              for (final (key, icon, native, en) in [
                (
                  'voice-fix-mic',
                  Icons.mic_none,
                  tr.voiceFixMic,
                  'Allow Microphone for the Google app',
                ),
                (
                  'voice-fix-offline',
                  Icons.download,
                  tr.voiceFixOffline,
                  'Download the offline ${tr.englishName}/English voice pack',
                ),
                (
                  'voice-fix-update',
                  Icons.system_update,
                  tr.voiceFixUpdate,
                  'Update the Google app',
                ),
                (
                  'voice-fix-keyboard',
                  Icons.keyboard_voice,
                  tr.voiceFixKeyboard,
                  'Or use the keyboard mic',
                ),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: OutlinedButton.icon(
                    key: ValueKey(key),
                    icon: Icon(icon, size: 20),
                    label: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '$native\n$en',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      minimumSize: const Size.fromHeight(52),
                    ),
                    onPressed: () => Navigator.pop(ctx, key),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('voice-help-close'),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'voice-fix-mic':
        await open(s.voice.openGoogleAppSettings);
      case 'voice-fix-offline':
        await open(s.voice.openVoiceSettings);
      case 'voice-fix-update':
        await open(s.voice.openGoogleAppStore);
      case 'voice-fix-keyboard':
        // the keyboard opens; its own mic (Gboard voice typing) works without our app
        (box == VoiceTarget.name ? _nameFocus : _detailFocus).requestFocus();
    }
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    _detailFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    _text.dispose();
    _text2.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // A short list may not scroll at all; keep loading until it fills.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scroll.hasClients &&
          _scroll.position.maxScrollExtent == 0) {
        _search.loadMore();
      }
    });
  }

  Future<void> _goToPage(int page) async {
    await _search.goToPage(page);
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _askPage() async {
    final count = _search.pageCount;
    if (count == null) return;
    var text = '';
    final page = await showDialog<int>(
      context: context,
      builder: (ctx) {
        void go() => Navigator.pop(ctx, int.tryParse(text));
        return AlertDialog(
          title: Text('${tr.pageNumber} / Go to page'),
          content: TextField(
            key: const ValueKey('page-input'),
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            decoration: InputDecoration(hintText: '1 – ${formatCount(count)}'),
            onChanged: (v) => text = v,
            onSubmitted: (_) => go(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: go, child: const Text('Go')),
          ],
        );
      },
    );
    if (page != null && mounted) await _goToPage(page - 1);
  }

  /// First / previous / "page 3 of 32,000" / next / last, under the list.
  Widget _pager() {
    final s = _search;
    final count = s.pageCount;
    final busy = s.loading || s.loadingMore;
    Widget button(String key, String tip, IconData icon, int? page) =>
        IconButton(
          key: ValueKey(key),
          tooltip: tip,
          icon: Icon(icon),
          onPressed: busy || page == null ? null : () => _goToPage(page),
        );
    final back = s.page > 0;
    return Material(
      elevation: 6,
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            button('page-first', 'First page', Icons.first_page, back ? 0 : null),
            button('page-prev', 'Previous page', Icons.chevron_left,
                back ? s.page - 1 : null),
            Expanded(
              child: TextButton(
                key: const ValueKey('page-number'),
                onPressed: busy || count == null ? null : _askPage,
                child: Text(
                  '${tr.page} ${formatCount(s.page + 1)}'
                  '${count == null ? '' : ' / ${formatCount(count)}'}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            button('page-next', 'Next page', Icons.chevron_right,
                s.hasMore ? s.page + 1 : null),
            button('page-last', 'Last page', Icons.last_page,
                s.hasMore && count != null ? count - 1 : null),
          ],
        ),
      ),
    );
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 600) _search.loadMore();
  }

  Future<void> _pickFilter(ColumnConfig c) async {
    final options = _search.filterOptions(c.columnName);
    final picked = await FilterValueSheet.show(
      context,
      title: c.label,
      values: options,
      selected: _search.filters[c.columnName],
    );
    if (picked == null) return; // dismissed
    if (identical(picked, FilterValueSheet.all)) {
      _labels.remove(c.columnName);
      _search.setFilter(c.columnName, null);
      return;
    }
    for (final o in await options) {
      if ('${o.value}' == '$picked') _labels[c.columnName] = o.label;
    }
    _search.setFilter(c.columnName, picked);
  }

  Future<void> _pickAgeGroup() async {
    final current = _search.filters[VoterRepository.ageGroupFilter];
    final picked = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Age group', style: TextStyle(fontSize: 20)),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.clear_all),
              title: const Text('All'),
              selected: current == null,
              onTap: () => Navigator.pop(ctx, FilterValueSheet.all),
            ),
            for (final g in ageGroups)
              ListTile(
                key: ValueKey('age-${g.key}'),
                title: Text(g.label),
                selected: current == g.key,
                trailing: current == g.key ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, g.key),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    _search.setFilter(
      VoterRepository.ageGroupFilter,
      identical(picked, FilterValueSheet.all) ? null : picked,
    );
  }

  Future<void> _confirmLogout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Logout?'),
        content: const Text(
          'You will need your mobile number and password to open the data again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Logout'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final services = AppScope.of(context);
    await services.slipOutput.cleanUp();
    await services.auth.logout();
    if (!mounted) return;
    goToRoot(context, const LoginScreen());
  }

  Future<void> _openFilters() async {
    final repo = AppScope.of(context).repository;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => AnimatedBuilder(
        animation: _search,
        builder: (ctx, _) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('Filters', style: TextStyle(fontSize: 20)),
                    ),
                    TextButton(
                      key: const ValueKey('filters-clear'),
                      onPressed: _otherFilterCount == 0
                          ? null
                          : () {
                              for (final c in repo.filterableColumns) {
                                if (c.columnName != _genderColumn) {
                                  _labels.remove(c.columnName);
                                  _search.setFilter(c.columnName, null);
                                }
                              }
                              _search.setFilter(
                                VoterRepository.ageGroupFilter,
                                null,
                              );
                              _search.setFilter(
                                VoterRepository.hasMobileFilter,
                                null,
                              );
                            },
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              ),
              for (final c in repo.filterableColumns)
                if (c.columnName != _genderColumn) _filterTile(c),
              _ageTile(),
              _mobileTile(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterTile(ColumnConfig c) {
    final value = _search.filters[c.columnName];
    final on = value != null;
    return ListTile(
      key: ValueKey('filter-${c.columnName}'),
      title: Text(c.label),
      subtitle: Text(on ? (_labels[c.columnName] ?? '$value') : 'All'),
      selected: on,
      trailing: on
          ? IconButton(
              tooltip: 'Clear ${c.label}',
              icon: const Icon(Icons.close),
              onPressed: () {
                _labels.remove(c.columnName);
                _search.setFilter(c.columnName, null);
              },
            )
          : const Icon(Icons.chevron_right),
      onTap: () => _pickFilter(c),
    );
  }

  Widget _mobileTile() {
    final on = _search.filters[VoterRepository.hasMobileFilter] == true;
    return SwitchListTile(
      key: const ValueKey('filter-has-mobile'),
      title: Text('${tr.hasPhone} / Has phone'),
      subtitle: const Text('Only voters with a mobile number'),
      value: on,
      onChanged: (v) =>
          _search.setFilter(VoterRepository.hasMobileFilter, v ? true : null),
    );
  }

  Widget _ageTile() {
    final g = ageGroupByKey(_search.filters[VoterRepository.ageGroupFilter]);
    return ListTile(
      key: const ValueKey('filter-age-group'),
      title: const Text('Age group'),
      subtitle: Text(g?.label ?? 'All'),
      selected: g != null,
      trailing: g != null
          ? IconButton(
              tooltip: 'Clear age group',
              icon: const Icon(Icons.close),
              onPressed: () =>
                  _search.setFilter(VoterRepository.ageGroupFilter, null),
            )
          : const Icon(Icons.chevron_right),
      onTap: _pickAgeGroup,
    );
  }

  /// Gender is the cycling button under the search boxes, so the filter sheet skips it.
  static const _genderColumn = 'gender';

  /// The words of the `gender` column: the build wrote them in the app's language.
  static final _male = tr.genderMale;
  static final _female = tr.genderFemale;

  int get _otherFilterCount =>
      _search.filters.keys.where((k) => k != _genderColumn).length;

  // ---- the action buttons of a card

  Future<void> _push(Widget screen) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _whatsApp(Voter voter) async {
    if (_sendingRow != null) return;
    final services = AppScope.of(context);
    setState(() => _sendingRow = voter.rowId);
    try {
      final info = await services.mobiles.lookup(voter);
      if (!mounted) return;
      final number = info.number;
      if (number == null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Add a mobile number first (open the voter).'),
            ),
          );
        return;
      }
      await sendWhatsAppSlip(context, voter, number);
    } catch (_) {
      // numbers are an extra: a failed lookup just does nothing
    } finally {
      if (mounted) setState(() => _sendingRow = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final repo = services.repository;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final onPrimary = scheme.onPrimary;
    final gender = _search.filters[_genderColumn];
    final voters = repo.meta.voterCount;
    final ward = repo.meta.wardNo;
    final ac = repo.meta.acNo;
    final headline = [
      if (ac.isNotEmpty)
        '${tr.assembly} $ac ${repo.meta.acName}'.trim()
      else if (ward.isNotEmpty)
        '${tr.ward} $ward',
      if (voters > 0) '${formatCount(voters)} ${tr.voters} / Voters',
    ].join(' • ');
    final symbol = services.slipDesign.symbol;

    return Scaffold(
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value:
            ThemeData.estimateBrightnessForColor(scheme.primary) ==
                Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Column(
          children: [
            // Coloured header: photo, ward + voter count, symbol, search boxes, chips.
            Container(
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(26),
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 4, 0),
                      child: Row(
                        children: [
                          LogoAvatar(
                            name: services.customer.displayName,
                            bytes: services.logo,
                            radius: 21,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  headline.isEmpty
                                      ? services.customer.displayName
                                      : headline,
                                  key: const ValueKey('header-title'),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    height: 1.2,
                                    fontWeight: FontWeight.w800,
                                    color: onPrimary,
                                  ),
                                ),
                                Text(
                                  services.customer.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: onPrimary.withValues(alpha: 0.9),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (symbol != null)
                            Container(
                              key: const ValueKey('header-symbol'),
                              width: 40,
                              height: 40,
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.all(5),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                              ),
                              child: ClipOval(
                                child: Image.memory(
                                  symbol,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          IconButton(
                            key: const ValueKey('open-printer'),
                            tooltip: 'Printer settings',
                            color: onPrimary,
                            icon: const Icon(Icons.print_outlined),
                            onPressed: () async {
                              await _push(const PrinterSetupScreen());
                              if (mounted) {
                                _loadSearchPrefs(); // search settings may have changed
                              }
                            },
                          ),
                          IconButton(
                            tooltip: 'Logout',
                            color: onPrimary,
                            icon: const Icon(Icons.logout),
                            onPressed: _confirmLogout,
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: _SearchBox(
                        fieldKey: const ValueKey('search-name'),
                        controller: _text,
                        hint: '${tr.hintName} / Name',
                        icon: Icons.person_search,
                        focusNode: _nameFocus,
                        voice: _voiceBar(VoiceTarget.name),
                        onChanged: (v) {
                          _search.onQueryChanged(v);
                          setState(() {});
                        },
                        onSubmitted: (_) => _search.submit(),
                        onClear: () {
                          _text.clear();
                          _search.onQueryChanged('');
                          _search.submit();
                          setState(() {});
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: _SearchBox(
                        fieldKey: const ValueKey('search-detail'),
                        controller: _text2,
                        hint: '${tr.hintDetail} / EPIC',
                        icon: Icons.home_outlined,
                        focusNode: _detailFocus,
                        voice: _voiceBar(VoiceTarget.detail),
                        onChanged: (v) {
                          _search.onQuery2Changed(v);
                          setState(() {});
                        },
                        onSubmitted: (_) => _search.submit(),
                        onClear: () {
                          _text2.clear();
                          _search.onQuery2Changed('');
                          _search.submit();
                          setState(() {});
                        },
                      ),
                    ),
                    SizedBox(
                      height: 50,
                      child: ListView(
                        key: const ValueKey('filter-row'),
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
                            child: _genderButton(gender),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ActionChip(
                              key: const ValueKey('open-filters'),
                              avatar: const Icon(
                                Icons.tune,
                                size: 18,
                                color: Colors.black,
                              ),
                              label: Text(
                                _otherFilterCount == 0
                                    ? 'Filters'
                                    : 'Filters ($_otherFilterCount)',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: _openFilters,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 14),
                            child: ActionChip(
                              key: const ValueKey('booth-results'),
                              avatar: const Icon(
                                Icons.how_to_vote_outlined,
                                size: 18,
                                color: Colors.black,
                              ),
                              label: Text(
                                '${tr.boothResults} / Booth results',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const BoothResultsScreen(),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 2),
                  ],
                ),
              ),
            ),
            SizedBox(
              height: 3,
              child: _search.loading || (_search.paged && _search.loadingMore)
                  ? const LinearProgressIndicator()
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 16, 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _countText(),
                  key: const ValueKey('count'),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(
              child: _body(
                repo.titleColumn,
                repo.subtitleColumn,
                repo.familyColumn,
              ),
            ),
            if (_search.paged && (_search.page > 0 || _search.hasMore)) _pager(),
          ],
        ),
      ),
    );
  }

  /// The "हिं / EN" (or "ਪੰ / EN") toggle and the mic of a box; null when this phone has no voice input.
  _VoiceBar? _voiceBar(VoiceTarget box) => !_voiceAvailable
      ? null
      : _VoiceBar(
          language: _lang.short,
          listening: _listening,
          onLanguage: _toggleLang,
          onMic: () => _voice(box),
          boxKey: box == VoiceTarget.name ? 'name' : 'detail',
        );

  /// ONE button that cycles All -> Male -> Female -> All on every tap (the `gender` filter).
  Widget _genderButton(Object? gender) {
    final (icon, label) = gender == _male
        ? (Icons.male, '$_male / Male')
        : gender == _female
            ? (Icons.female, '$_female / Female')
            : (Icons.people_alt_outlined, '${tr.genderAll} / All');
    return ActionChip(
      key: const ValueKey('gender-button'),
      avatar: Icon(icon, size: 20, color: Colors.black),
      label: Text(label,
          style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700)),
      onPressed: () => _search.setFilter(
        _genderColumn,
        gender == _male
            ? _female
            : gender == _female
                ? null
                : _male,
      ),
    );
  }

  String _countText() {
    final n = _search.total;
    if (_search.error != null) return '';
    if (n == null) {
      return _search.items.isEmpty && !_search.loading ? '' : 'Counting…';
    }
    return '${formatCount(n)} ${tr.votersFound} / ${n == 1 ? 'voter' : 'voters'} found';
  }

  Widget _body(
    String? titleColumn,
    String? subtitleColumn,
    String? familyColumn,
  ) {
    final s = _search;
    if (s.error != null && s.items.isEmpty) {
      return _Message(
        icon: Icons.error_outline,
        title: 'Could not search',
        detail: '${s.error}',
        action: FilledButton(
          onPressed: s.retry,
          child: const Text('Try again'),
        ),
      );
    }
    if (s.items.isEmpty) {
      if (s.loading) return const Center(child: CircularProgressIndicator());
      return _Message(
        icon: Icons.search_off,
        title: s.resultsFiltered
            ? 'No voters found'
            : 'This dataset has no voters',
        detail: s.resultsFiltered
            ? 'Try fewer or different words, or clear the filters.'
            : null,
        action: s.resultsFiltered
            ? OutlinedButton(
                onPressed: () {
                  _text.clear();
                  _text2.clear();
                  s.clearAll();
                },
                child: const Text('Clear search and filters'),
              )
            : null,
      );
    }
    return ListView.builder(
      key: const ValueKey('results'),
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(top: 2, bottom: 16),
      itemCount:
          s.items.length +
          (!s.paged && (s.loadingMore || s.hasMore || s.capped) ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= s.items.length && s.capped) {
          return Padding(
            key: const ValueKey('capped'),
            padding: const EdgeInsets.all(16),
            child: Text(
              'Showing the first ${formatCount(s.items.length)} results. '
              'Type more words or use the filters to narrow the search.',
              textAlign: TextAlign.center,
            ),
          );
        }
        if (i >= s.items.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final voter = s.items[i];
        final hasFamily =
            familyColumn != null && voter.text(familyColumn).isNotEmpty;
        return VoterTile(
          key: ValueKey('tile-${voter.rowId}'),
          voter: voter,
          titleColumn: titleColumn,
          subtitleColumn: subtitleColumn,
          onTap: () => _push(VoterDetailScreen(voter: voter)),
          onPrint: () => _push(SlipScreen(voters: [voter], autoPrint: true)),
          onSlip: () => _push(SlipScreen(voters: [voter])),
          onFamily: hasFamily ? () => _push(FamilyScreen(voter: voter)) : null,
          onWhatsApp: () => _whatsApp(voter),
          whatsAppBusy: _sendingRow == voter.rowId,
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    this.detail,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            if (detail != null) ...[
              const SizedBox(height: 4),
              Text(detail!, textAlign: TextAlign.center),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// A white rounded search box on the coloured header.
class _SearchBox extends StatelessWidget {
  const _SearchBox({
    required this.fieldKey,
    required this.controller,
    required this.hint,
    required this.icon,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
    this.voice,
    this.focusNode,
  });

  final _VoiceBar? voice;
  final FocusNode? focusNode;
  final Key fieldKey;
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    focusNode: focusNode,
    textInputAction: TextInputAction.search,
    enableIMEPersonalizedLearning: false,
    enableSuggestions: false,
    autocorrect: false,
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      hintText: hint,
      prefixIcon: Icon(icon),
      suffixIcon: (voice == null && controller.text.isEmpty)
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (voice != null) voice!.build(context),
                if (controller.text.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close),
                    onPressed: onClear,
                  ),
              ],
            ),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 13),
    ),
  );
}

/// "हिं / EN" language toggle + mic button, shown inside a search box.
class _VoiceBar {
  const _VoiceBar({
    required this.language,
    required this.listening,
    required this.onLanguage,
    required this.onMic,
    required this.boxKey,
  });
  final String language;
  final bool listening;
  final VoidCallback onLanguage;
  final VoidCallback onMic;
  final String boxKey;

  Widget build(BuildContext context) {
    final color = readableOn(
      Theme.of(context).colorScheme.primary,
      Colors.white,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: ValueKey('voice-lang-$boxKey'),
          onTap: onLanguage,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              border: Border.all(color: color.withValues(alpha: 0.6)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              language,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ),
        IconButton(
          key: ValueKey('voice-mic-$boxKey'),
          tooltip: 'Voice search',
          visualDensity: VisualDensity.compact,
          icon: listening
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              : Icon(Icons.mic, color: color),
          onPressed: listening ? null : onMic,
        ),
      ],
    );
  }
}
