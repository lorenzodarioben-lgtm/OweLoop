import 'package:flutter/foundation.dart';
import '../../../core/operations/history_page.dart';

import '../data/settlements_repository.dart';
import '../domain/settlement_models.dart';
import '../errors/settlements_error_mapper.dart';
import 'settlements_state.dart';

class SettlementHistoryController extends ChangeNotifier {
  SettlementHistoryController({
    required this.groupId,
    required this.currencyCode,
    required this.repository,
  });

  final String groupId;
  final String currencyCode;
  final SettlementsRepository repository;
  SettlementHistoryState _state = const SettlementHistoryState.loading();
  bool _isDisposed = false;

  /// Raised by every load, and by [clear] and [dispose], so that only the
  /// latest load's result is used.
  int _loadGeneration = 0;

  /// Raised by [clear] and [dispose] only. A load must not drop the result of
  /// a void in flight.
  int _sessionGeneration = 0;
  HistoryCursor? _next;
  bool _isLoadingMore = false;
  bool _isVoidInFlight = false;

  /// The latest void, if it failed. Its message outlives the reload that
  /// follows, until the user acts again or the history lists the settlement as
  /// voided, whoever voided it.
  ({String settlementId, String message})? _failedVoid;
  SettlementHistoryFilter _filter = const SettlementHistoryFilter();

  SettlementHistoryState get state => _state;

  Future<void> filter(SettlementHistoryFilter filter) async {
    _filter = filter;
    _next = null;
    _setState(
      SettlementHistoryState(
        status: SettlementHistoryStatus.loading,
        voidingSettlementId: _state.voidingSettlementId,
      ),
    );
    await load();
  }

  /// Loads the first page at the user's request.
  Future<void> load() {
    _failedVoid = null;
    return _load();
  }

  Future<void> refresh() => load();

  /// Loads again after a change the user did not ask to see, such as a new
  /// settlement. Keeps as many rows as are shown or being loaded, and the
  /// message of a failed void.
  Future<void> reload() =>
      _load(atLeast: _state.settlements.length + (_isLoadingMore ? 1 : 0));

  /// Once a void has its outcome, the load that shows it ends the void.
  String? get _voidingSettlementId =>
      _isVoidInFlight ? _state.voidingSettlementId : null;

  Future<void> _load({int atLeast = 0}) async {
    final generation = ++_loadGeneration;
    final isFirst =
        _state.status == SettlementHistoryStatus.loading &&
        _state.settlements.isEmpty;
    _setState(
      _state.copyWith(
        isRefreshing: !isFirst,
        errorMessage: _failedVoid?.message,
        clearErrorMessage: _failedVoid == null,
      ),
    );
    try {
      final source = repository;
      final settlements = <SettlementRecord>[];
      HistoryCursor? next;
      do {
        final page = source is PagedSettlementsRepository
            ? await source.loadSettlementPage(
                groupId: groupId,
                currencyCode: currencyCode,
                before: next,
                filter: _filter,
              )
            : HistoryPage(
                items: await source.loadGroupSettlements(
                  groupId: groupId,
                  currencyCode: currencyCode,
                ),
              );
        if (generation != _loadGeneration) return;
        final ids = settlements.map((entry) => entry.id).toSet();
        settlements.addAll(
          page.items.where((entry) => !ids.contains(entry.id)),
        );
        next = page.next;
      } while (next != null && settlements.length < atLeast);
      _next = next;
      _isLoadingMore = false;
      if (settlements.any(
        (entry) => entry.isVoided && entry.id == _failedVoid?.settlementId,
      )) {
        _failedVoid = null;
      }
      _setState(
        SettlementHistoryState(
          status: SettlementHistoryStatus.ready,
          settlements: settlements,
          errorMessage: _failedVoid?.message,
          hasMore: next != null,
          voidingSettlementId: _voidingSettlementId,
        ),
      );
    } catch (error) {
      if (generation != _loadGeneration) return;
      _isLoadingMore = false;
      _setState(
        SettlementHistoryState(
          status: SettlementHistoryStatus.error,
          settlements: _state.settlements,
          errorMessage:
              _failedVoid?.message ?? SettlementsErrorMapper.messageFor(error),
          hasMore: _state.hasMore,
          voidingSettlementId: _voidingSettlementId,
        ),
      );
    }
  }

  Future<void> loadMore() async {
    final source = repository;
    if (_next == null ||
        _state.isRefreshing ||
        source is! PagedSettlementsRepository) {
      return;
    }
    final generation = _loadGeneration;
    _failedVoid = null;
    _isLoadingMore = true;
    _setState(_state.copyWith(isRefreshing: true, clearErrorMessage: true));
    try {
      final page = await source.loadSettlementPage(
        groupId: groupId,
        currencyCode: currencyCode,
        before: _next,
        filter: _filter,
      );
      if (generation != _loadGeneration) return;
      final ids = _state.settlements.map((entry) => entry.id).toSet();
      _next = page.next;
      _isLoadingMore = false;
      _setState(
        _state.copyWith(
          settlements: [
            ..._state.settlements,
            ...page.items.where((entry) => ids.add(entry.id)),
          ],
          hasMore: _next != null,
          isRefreshing: false,
        ),
      );
    } catch (error) {
      if (generation == _loadGeneration) {
        _isLoadingMore = false;
        _setState(
          _state.copyWith(
            isRefreshing: false,
            errorMessage: SettlementsErrorMapper.messageFor(error),
          ),
        );
      }
    }
  }

  /// Voids [settlementId], then loads the history again whatever the outcome:
  /// a request that failed here may still have reached the server.
  ///
  /// Returns whether the balances may have changed. After a failure that is
  /// false only when the new history still shows the settlement active.
  Future<bool> voidSettlement(String settlementId) async {
    if (_state.voidingSettlementId != null) return false;
    final session = _sessionGeneration;
    _failedVoid = null;
    _isVoidInFlight = true;
    _setState(
      _state.copyWith(
        voidingSettlementId: settlementId,
        clearErrorMessage: true,
      ),
    );
    String? failure;
    try {
      await repository.voidSettlement(
        settlementId: settlementId,
        groupId: groupId,
        currencyCode: currencyCode,
      );
    } catch (error) {
      failure = SettlementsErrorMapper.messageFor(error);
    }
    if (session != _sessionGeneration) return false;
    _isVoidInFlight = false;
    _failedVoid = failure == null
        ? null
        : (settlementId: settlementId, message: failure);
    await reload();
    if (session != _sessionGeneration) return false;
    final isStillActive =
        _state.status == SettlementHistoryStatus.ready &&
        !_state.isRefreshing &&
        _state.settlements.any(
          (entry) => entry.id == settlementId && !entry.isVoided,
        );
    return failure == null || !isStillActive;
  }

  void clear() {
    _endSession();
    _next = null;
    _setState(const SettlementHistoryState.loading());
  }

  void _endSession() {
    _loadGeneration += 1;
    _sessionGeneration += 1;
    _failedVoid = null;
  }

  void _setState(SettlementHistoryState state) {
    if (_isDisposed) return;
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _endSession();
    _isDisposed = true;
    super.dispose();
  }
}

class SettlementCreationController extends ChangeNotifier {
  SettlementCreationController(this._repository);

  final SettlementsRepository _repository;
  SettlementCreationState _state = const SettlementCreationState();
  bool _isDisposed = false;
  int _sessionGeneration = 0;

  SettlementCreationState get state => _state;

  Future<SettlementRecord?> record(SettlementCreationInput input) async {
    if (_state.isSubmitting) return null;
    final sessionGeneration = _sessionGeneration;
    _setState(_state.copyWith(isSubmitting: true, clearErrorMessage: true));
    try {
      final settlement = await _repository.recordSettlement(input);
      if (sessionGeneration != _sessionGeneration) return null;
      _setState(const SettlementCreationState());
      return settlement;
    } catch (error) {
      if (sessionGeneration != _sessionGeneration) return null;
      _setState(
        SettlementCreationState(
          errorMessage: SettlementsErrorMapper.messageFor(error),
        ),
      );
      return null;
    }
  }

  void clear() {
    _sessionGeneration += 1;
    _setState(const SettlementCreationState());
  }

  void _setState(SettlementCreationState state) {
    if (_isDisposed) return;
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
