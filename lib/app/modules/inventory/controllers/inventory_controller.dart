import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:share_plus/share_plus.dart';
import 'package:restic_movil/app/data/models/inventory_item_model.dart';
import 'package:restic_movil/app/data/models/stock_movement_model.dart';import 'package:restic_movil/app/data/repositories/inventory_repository.dart';
import 'package:restic_movil/app/data/services/storage_service.dart';
import 'package:restic_movil/app/modules/inventory/views/widgets/associated_products_dialog.dart';
import 'package:restic_movil/app/modules/inventory/views/widgets/inventory_item_form_dialog.dart';
import 'package:restic_movil/app/modules/inventory/views/widgets/manual_movement_dialog.dart';
import 'package:restic_movil/core/utils/animations/loading_charging.dart';
import 'package:restic_movil/core/utils/helpers/exception_handler.dart';
import 'package:restic_movil/core/utils/modals/modal_error.dart';
import 'package:restic_movil/core/utils/modals/modal_info.dart';

class InventoryController extends GetxController {
  final InventoryRepository _inventoryRepository;
  final StorageService _storageService = Get.find<StorageService>();

  InventoryController(this._inventoryRepository);

  static const int _pageSize = 100;

  final RxInt selectedTab = 0.obs;
  final RxList<InventoryItemModel> items = <InventoryItemModel>[].obs;
  final RxList<InventoryItemModel> alerts = <InventoryItemModel>[].obs;
  final RxList<StockMovementModel> movements = <StockMovementModel>[].obs;
  final RxBool canEdit = false.obs;

  // Paginacion de movimientos (backend page/size).
  final RxInt movementsPage = 0.obs;
  final RxBool movementsHasMore = false.obs;
  final RxInt movementsTotal = 0.obs;
  final RxBool isLoadingMore = false.obs;

  final RxString filterInventoryItemId = ''.obs;
  final RxString filterType = ''.obs;
  final RxString filterPreset = 'today'.obs;
  final Rxn<DateTime> filterFromDate = Rxn<DateTime>();
  final Rxn<DateTime> filterToDate = Rxn<DateTime>();
  final RxBool hasActiveFilters = false.obs;
  final isExportingItems = false.obs;
  final isExportingMovements = false.obs;

  final FormGroup itemForm = FormGroup({
    'name': FormControl<String>(validators: [Validators.required]),
    'unit': FormControl<String>(value: 'UNIT', validators: [Validators.required]),
    'currentStock': FormControl<double>(value: 0.0, validators: [Validators.required, Validators.min(0)]),
    'minStock': FormControl<double>(value: 0.0, validators: [Validators.required, Validators.min(0)]),
  });

  final FormGroup movementForm = FormGroup({
    'inventoryItemId': FormControl<String>(validators: [Validators.required]),
    'type': FormControl<String>(value: 'PURCHASE', validators: [Validators.required]),
    'quantity': FormControl<double>(value: 0.0, validators: [Validators.required, Validators.min(0.001)]),
    'notes': FormControl<String>(),
  });

  @override
  void onReady() {
    super.onReady();
    _loadPermissions();
    loadAll();
  }

  /// Carga en paralelo insumos, alertas y la primera pagina de movimientos
  /// (rango "Hoy" por defecto) para renderizar el modulo.
  Future<void> loadAll() async {
    filterInventoryItemId.value = '';
    filterType.value = '';
    _applyPresetDates('today');
    hasActiveFilters.value = false;

    Get.showOverlay(
      loadingWidget: const LoadingCharging(),
      asyncFunction: () async {
        try {
          final results = await Future.wait([
            _inventoryRepository.getItems(),
            _inventoryRepository.getAlerts(),
            _fetchMovementsPage(0, append: false),
          ]);
          items.assignAll(results[0] as List<InventoryItemModel>);
          alerts.assignAll(results[1] as List<InventoryItemModel>);
        } catch (e) {
          final message = ExceptionHandler.extractMessage(e);
          Get.dialog(ModalError(message: message));
        }
      },
    );
  }

  /// Recarga insumos + alertas + movimientos respetando los filtros activos
  /// (se usa tras crear/editar/eliminar para no resetear el contexto del usuario).
  Future<void> _refreshAll() async {
    try {
      final results = await Future.wait([
        _inventoryRepository.getItems(),
        _inventoryRepository.getAlerts(),
        _fetchMovementsPage(0, append: false),
      ]);
      items.assignAll(results[0] as List<InventoryItemModel>);
      alerts.assignAll(results[1] as List<InventoryItemModel>);
      _updateHasActiveFilters();
    } catch (e) {
      final message = ExceptionHandler.extractMessage(e);
      Get.dialog(ModalError(message: message));
    }
  }

  /// Aplica la pagina solicitada de movimientos al estado.
  Future<void> _fetchMovementsPage(int page, {required bool append}) async {
    final result = await _inventoryRepository.getMovementsPaged(
      inventoryItemId: filterInventoryItemId.value.isEmpty ? null : filterInventoryItemId.value,
      type: filterType.value.isEmpty ? null : filterType.value,
      fromDate: _dateParam(filterFromDate.value, endOfDay: false),
      toDate: _dateParam(filterToDate.value, endOfDay: true),
      page: page,
      size: _pageSize,
    );
    final mapped = result.items;
    if (append) {
      movements.addAll(mapped);
    } else {
      movements.assignAll(mapped);
      movementsPage.value = page;
    }
    movementsHasMore.value = result.hasNext;
    movementsTotal.value = result.total;
  }

  /// Carga movimientos (pagina 0) con los filtros activos actuales.
  Future<void> loadMovements() async {
    try {
      await _fetchMovementsPage(0, append: false);
      _updateHasActiveFilters();
    } catch (e) {
      final message = ExceptionHandler.extractMessage(e);
      Get.dialog(ModalError(message: message));
    }
  }

  /// Carga la siguiente pagina y agrega los resultados al final de la lista.
  Future<void> loadMore() async {
    if (!movementsHasMore.value || isLoadingMore.value) return;
    isLoadingMore.value = true;
    try {
      await _fetchMovementsPage(movementsPage.value + 1, append: true);
      movementsPage.value = movementsPage.value + 1;
    } catch (e) {
      final message = ExceptionHandler.extractMessage(e);
      Get.dialog(ModalError(message: message));
    } finally {
      isLoadingMore.value = false;
    }
  }

  /// Convierte una fecha a ISO con hora explicita: el backend rechaza date-only
  /// (fromDate 00:00:00, toDate 23:59:59 para cubrir el dia completo).
  String? _dateParam(DateTime? date, {required bool endOfDay}) {
    if (date == null) return null;
    final normalized = DateTime(date.year, date.month, date.day, endOfDay ? 23 : 0, endOfDay ? 59 : 0, endOfDay ? 59 : 0);
    final two = (int v) => v.toString().padLeft(2, '0');
    return '${normalized.year}-${two(normalized.month)}-${two(normalized.day)}'
        'T${two(normalized.hour)}:${two(normalized.minute)}:${two(normalized.second)}';
  }

  void _applyPresetDates(String preset) {
    filterPreset.value = preset;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (preset == 'all') {
      filterFromDate.value = null;
      filterToDate.value = null;
    } else if (preset == 'today') {
      filterFromDate.value = today;
      filterToDate.value = today;
    } else {
      final days = preset == 'week' ? 6 : 29;
      filterFromDate.value = today.subtract(Duration(days: days));
      filterToDate.value = today;
    }
  }

  void _updateHasActiveFilters() {
    hasActiveFilters.value =
        filterInventoryItemId.value.isNotEmpty ||
        filterType.value.isNotEmpty ||
        filterPreset.value != 'today';
  }

  void setFilterInventoryItem(String? value) {
    filterInventoryItemId.value = value ?? '';
    loadMovements();
  }

  void setFilterType(String? value) {
    filterType.value = value ?? '';
    loadMovements();
  }

  /// Chips de rango rapido: today / week / month / all.
  void setPreset(String preset) {
    _applyPresetDates(preset);
    loadMovements();
  }

  Future<void> setDateRange(DateTime? from, DateTime? to) async {
    filterFromDate.value = from;
    filterToDate.value = to;
    filterPreset.value = 'custom';
    loadMovements();
  }

  void clearFilters() {
    filterInventoryItemId.value = '';
    filterType.value = '';
    _applyPresetDates('today');
    loadMovements();
  }

  /// Carga roles del usuario para habilitar o deshabilitar acciones de escritura.
  Future<void> _loadPermissions() async {
    final user = await _storageService.getUser();
    final roles = user?.roles ?? [];
    canEdit.value = roles.contains('SUPER') || roles.contains('ADMINISTRADOR');
  }

  /// Prepara y abre el formulario de insumo para crear o editar.
  Future<void> openItemForm({InventoryItemModel? item}) async {
    itemForm.reset();
    itemForm.control('name').value = item?.name ?? '';
    itemForm.control('unit').value = item?.unit ?? 'UNIT';
    itemForm.control('currentStock').value = item?.currentStock ?? 0;
    itemForm.control('minStock').value = item?.minStock ?? 0;

    await Get.dialog(InventoryItemFormDialog(controller: this, item: item));
  }

  /// Guarda el insumo en backend y refresca listas para mantener la UI consistente.
  Future<void> saveItem({String? itemId}) async {
    if (itemForm.invalid) {
      itemForm.markAllAsTouched();
      return;
    }

    final Map<String, dynamic> data = {
      'name': itemForm.control('name').value,
      'unit': itemForm.control('unit').value,
      'minStock': itemForm.control('minStock').value,
    };

    if (itemId == null) {
      data['currentStock'] = itemForm.control('currentStock').value;
    }

    Get.showOverlay(
      loadingWidget: const LoadingCharging(),
      asyncFunction: () async {
        try {
          if (itemId == null) {
            await _inventoryRepository.createItem(data);
          } else {
            await _inventoryRepository.updateItem(itemId, data);
          }
          await _refreshAll();
          Get.back();
          Get.dialog(
            ModalInfo(
              title: 'Operacion Exitosa',
              message: itemId == null
                  ? 'Insumo creado correctamente.'
                  : 'Insumo actualizado correctamente.',
            ),
          );
        } catch (e) {
          final message = ExceptionHandler.extractMessage(e);
          Get.dialog(ModalError(message: message));
        }
      },
    );
  }

  /// Desactiva un insumo y vuelve a consultar informacion del inventario.
  Future<void> deleteItem(String id) async {
    Get.dialog(
      ModalInfo(
        title: 'Confirmacion',
        message: '¿Está seguro de eliminar este insumo?',
        buttonText: 'Eliminar',
        icon: Icons.warning_amber_rounded,
        iconColor: const Color(0xFFB71C1C),
        onClose: () async {
          Get.back();
          Get.showOverlay(
            loadingWidget: const LoadingCharging(),
            asyncFunction: () async {
              try {
                await _inventoryRepository.deleteItem(id);
                await _refreshAll();
                Get.dialog(
                  const ModalInfo(
                    title: 'Exito',
                    message: 'Insumo eliminado correctamente.',
                  ),
                );
              } catch (e) {
                final message = ExceptionHandler.extractMessage(e);
                Get.dialog(ModalError(message: message));
              }
            },
          );
        },
      ),
    );
  }

  /// Consulta los productos asociados a un insumo y muestra un modal con la informacion.
  Future<void> showAssociatedProducts(InventoryItemModel item) async {
    Get.showOverlay(
      loadingWidget: const LoadingCharging(),
      asyncFunction: () async {
        try {
          final products = await _inventoryRepository.getAssociatedProducts(item.id!);
          Get.dialog(
            AssociatedProductsDialog(item: item, products: products),
          );
        } catch (e) {
          final message = ExceptionHandler.extractMessage(e);
          Get.dialog(ModalError(message: message));
        }
      },
    );
  }

  /// Prepara y abre el formulario de movimiento manual de stock.
  Future<void> openManualMovementForm() async {
    movementForm.reset();
    movementForm.control('type').value = 'PURCHASE';
    movementForm.control('quantity').value = 0.0;
    movementForm.control('notes').value = '';
    if (items.isNotEmpty) {
      movementForm.control('inventoryItemId').value = items.first.id;
    }

    await Get.dialog(ManualMovementDialog(controller: this));
  }

  /// Registra un movimiento manual y refresca insumos, alertas e historial.
  Future<void> saveManualMovement() async {
    if (movementForm.invalid) {
      movementForm.markAllAsTouched();
      return;
    }

    final data = {
      'inventoryItemId': movementForm.control('inventoryItemId').value,
      'type': movementForm.control('type').value,
      'quantity': movementForm.control('quantity').value,
      'notes': movementForm.control('notes').value,
    };

    Get.showOverlay(
      loadingWidget: const LoadingCharging(),
      asyncFunction: () async {
        try {
          await _inventoryRepository.createManualMovement(data);
          await _refreshAll();
          Get.back();
          Get.dialog(
            const ModalInfo(
              title: 'Operacion Exitosa',
              message: 'Movimiento de inventario registrado.',
            ),
          );
        } catch (e) {
          final message = ExceptionHandler.extractMessage(e);
          Get.dialog(ModalError(message: message));
        }
      },
    );
  }

  Future<void> exportItemsCsv() async {
    if (items.isEmpty) return;
    isExportingItems.value = true;
    try {
      final bytes = await _inventoryRepository.downloadItemsCsv();

      final dir = await getTemporaryDirectory();
      final filename = 'insumos-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv';
      final file = File('${dir.path}/$filename');
      await file.writeAsBytes(bytes);

      await Share.shareXFiles(
        [XFile(file.path)],
        text: 'Reporte de insumos',
      );
    } catch (e) {
      final message = ExceptionHandler.extractMessage(e);
      Get.dialog(ModalError(message: message));
    } finally {
      isExportingItems.value = false;
    }
  }

  Future<void> exportMovementsCsv() async {
    if (movements.isEmpty) return;
    isExportingMovements.value = true;
    try {
      final fromDateStr = _dateParam(filterFromDate.value, endOfDay: false);
      final toDateStr = _dateParam(filterToDate.value, endOfDay: true);

      final bytes = await _inventoryRepository.downloadMovementsCsv(
        inventoryItemId: filterInventoryItemId.value.isEmpty ? null : filterInventoryItemId.value,
        type: filterType.value.isEmpty ? null : filterType.value,
        fromDate: fromDateStr,
        toDate: toDateStr,
      );

      final dir = await getTemporaryDirectory();
      final filename = 'movimientos-inventario-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv';
      final file = File('${dir.path}/$filename');
      await file.writeAsBytes(bytes);

      await Share.shareXFiles(
        [XFile(file.path)],
        text: 'Reporte de movimientos de inventario',
      );
    } catch (e) {
      final message = ExceptionHandler.extractMessage(e);
      Get.dialog(ModalError(message: message));
    } finally {
      isExportingMovements.value = false;
    }
  }
}
