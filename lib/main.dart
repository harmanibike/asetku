import 'package:flutter/material.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'portfolio_math.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AsetkuApp());
}

String rupiah(num value) => NumberFormat.currency(locale: 'id_ID', symbol: 'Rp ', decimalDigits: 0).format(value);

int parseNominal(String text) => int.tryParse(text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;

class RupiahInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return const TextEditingValue(text: '');
    final formatted = NumberFormat.decimalPattern('id_ID').format(int.parse(digits));
    return TextEditingValue(text: formatted, selection: TextSelection.collapsed(offset: formatted.length));
  }
}

class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();
  Database? _db;
  Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getDatabasesPath();
    _db = await openDatabase(p.join(dir, 'asetku.db'), version: 6, onCreate: (db, version) async {
      await db.execute('CREATE TABLE assets (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, category TEXT NOT NULL, cost REAL NOT NULL, value REAL NOT NULL, created_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE debts (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, amount REAL NOT NULL, created_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE snapshots (id INTEGER PRIMARY KEY AUTOINCREMENT, assets REAL NOT NULL, debts REAL NOT NULL, net_worth REAL NOT NULL, recorded_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE asset_transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, units REAL NOT NULL, unit_price REAL NOT NULL, fee REAL NOT NULL DEFAULT 0, transaction_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE market_prices (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL UNIQUE, unit_price REAL NOT NULL, source TEXT NOT NULL, updated_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE investment_income (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, gross_amount REAL NOT NULL, tax REAL NOT NULL DEFAULT 0, received_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE investment_expenses (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, amount REAL NOT NULL, expense_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)');
      await db.execute('CREATE TABLE cash_movements (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, amount REAL NOT NULL, movement_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)');
    }, onUpgrade: (db, oldVersion, newVersion) async { if (oldVersion < 2) await db.execute('CREATE TABLE asset_transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, units REAL NOT NULL, unit_price REAL NOT NULL, fee REAL NOT NULL DEFAULT 0, transaction_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)'); if (oldVersion < 3) await db.execute('CREATE TABLE market_prices (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL UNIQUE, unit_price REAL NOT NULL, source TEXT NOT NULL, updated_at TEXT NOT NULL)'); if (oldVersion < 4) await db.execute('CREATE TABLE investment_income (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, gross_amount REAL NOT NULL, tax REAL NOT NULL DEFAULT 0, received_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)'); if (oldVersion < 5) await db.execute('CREATE TABLE investment_expenses (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL, type TEXT NOT NULL, amount REAL NOT NULL, expense_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)'); if (oldVersion < 6) await db.execute('CREATE TABLE cash_movements (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, amount REAL NOT NULL, movement_date TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL)'); });
    return _db!;
  }
  Future<List<Map<String, Object?>>> list(String table) async => (await db).query(table, orderBy: 'id DESC');
  Future<List<Map<String, Object?>>> cashMovements() async => (await db).query('cash_movements', orderBy: 'movement_date DESC, id DESC');
  Future<void> addCashMovement(String type, double amount, DateTime date, {String note = ''}) async {
    if (!['opening', 'deposit', 'withdrawal'].contains(type) || !amount.isFinite || amount <= 0) throw ArgumentError('Jenis atau nominal arus kas tidak valid.');
    final d = await db;
    if (type == 'opening' && (await d.query('cash_movements', columns: ['id'], where: 'type = ?', whereArgs: ['opening'], limit: 1)).isNotEmpty) throw ArgumentError('Saldo awal sudah dicatat. Edit catatan saldo awal yang ada.');
    await d.insert('cash_movements', {'type': type, 'amount': amount, 'movement_date': date.toIso8601String(), 'note': note, 'created_at': DateTime.now().toIso8601String()});
  }
  Future<void> updateCashMovement(int id, String type, double amount, DateTime date, {String note = ''}) async {
    if (!['opening', 'deposit', 'withdrawal'].contains(type) || !amount.isFinite || amount <= 0) throw ArgumentError('Jenis atau nominal arus kas tidak valid.');
    final d = await db;
    if (type == 'opening' && (await d.query('cash_movements', columns: ['id'], where: 'type = ? AND id != ?', whereArgs: ['opening', id], limit: 1)).isNotEmpty) throw ArgumentError('Saldo awal sudah dicatat pada baris lain.');
    await d.update('cash_movements', {'type': type, 'amount': amount, 'movement_date': date.toIso8601String(), 'note': note}, where: 'id = ?', whereArgs: [id]);
  }
  Future<void> deleteCashMovement(int id) async => (await db).delete('cash_movements', where: 'id = ?', whereArgs: [id]);
  Future<Map<String, Object?>> cashReconciliation() async {
    final d = await db;
    final movements = await d.query('cash_movements', orderBy: 'movement_date ASC, id ASC');
    double externalIn = 0, withdrawals = 0, buyOut = 0, sellIn = 0, incomeIn = 0, expensesOut = 0;
    for (final row in movements) {
      final amount = (row['amount'] as num).toDouble();
      if (row['type'] == 'opening' || row['type'] == 'deposit') externalIn += amount;
      else withdrawals += amount;
    }
    final trades = await d.query('asset_transactions');
    for (final row in trades) {
      final gross = (row['units'] as num).toDouble() * (row['unit_price'] as num).toDouble();
      final fee = (row['fee'] as num).toDouble();
      if (row['type'] == 'buy') buyOut += gross + fee; else sellIn += gross - fee;
    }
    final income = await d.query('investment_income');
    for (final row in income) incomeIn += (row['gross_amount'] as num).toDouble() - (row['tax'] as num).toDouble();
    final expenses = await d.query('investment_expenses');
    for (final row in expenses) expensesOut += (row['amount'] as num).toDouble();
    final balance = calculateInvestmentCashBalance(
      openingAndDeposits: externalIn,
      withdrawals: withdrawals,
      purchases: buyOut,
      sales: sellIn,
      netIncome: incomeIn,
      expenses: expensesOut,
    );
    return {'external_in': externalIn, 'withdrawals': withdrawals, 'buy_out': buyOut, 'sell_in': sellIn, 'income_in': incomeIn, 'expenses_out': expensesOut, 'balance': balance, 'movements': movements, 'trade_count': trades.length, 'income_count': income.length, 'expense_count': expenses.length};
  }
  Future<void> addAsset(String name, String category, double cost, double value) async { await (await db).insert('assets', {'name': name, 'category': category, 'cost': cost, 'value': value, 'created_at': DateTime.now().toIso8601String()}); }
  Future<void> updateAsset(int id, String name, String category, double cost, double value) async {
    await (await db).update('assets', {'name': name, 'category': category, 'cost': cost, 'value': value}, where: 'id = ?', whereArgs: [id]);
  }
  Future<void> addDebt(String name, double amount) async { await (await db).insert('debts', {'name': name, 'amount': amount, 'created_at': DateTime.now().toIso8601String()}); }
  Future<void> updateDebt(int id, String name, double amount) async {
    await (await db).update('debts', {'name': name, 'amount': amount}, where: 'id = ?', whereArgs: [id]);
  }
  Future<void> addTransaction(int assetId, PortfolioTransaction tx, {String note = ''}) async {
    final d = await db;
    await d.transaction((txn) async {
      final asset = await txn.query('assets', columns: ['id'], where: 'id = ?', whereArgs: [assetId], limit: 1);
      if (asset.isEmpty) throw ArgumentError('Aset tidak ditemukan.');
      final rows = await txn.query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
      // Validate against the full chronological ledger after insertion.
      // Checking only the current balance incorrectly rejects valid backdated
      // sales when later sales have already reduced today's position.
      await txn.insert('asset_transactions', {'asset_id': assetId, 'type': tx.type, 'units': tx.units, 'unit_price': tx.unitPrice, 'fee': tx.fee, 'transaction_date': (tx.date ?? DateTime.now()).toIso8601String(), 'note': note, 'created_at': DateTime.now().toIso8601String()});
      final updatedRows = await txn.query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
      final position = calculatePosition(updatedRows.map((r) => PortfolioTransaction(type: r['type'] as String, units: (r['units'] as num).toDouble(), unitPrice: (r['unit_price'] as num).toDouble(), fee: (r['fee'] as num).toDouble(), date: DateTime.parse(r['transaction_date'] as String))));
      final market = await txn.query('market_prices', where: 'asset_id = ?', whereArgs: [assetId], limit: 1);
      final updates = <String, Object?>{'cost': position.costBasis};
      if (market.isNotEmpty) updates['value'] = position.units > 0 ? position.units * (market.first['unit_price'] as num).toDouble() : 0;
      await txn.update('assets', updates, where: 'id = ?', whereArgs: [assetId]);
    });
  }
  Future<void> updateTransaction(int assetId, int transactionId, PortfolioTransaction tx, {String note = ''}) async {
    final d = await db;
    await d.transaction((txn) async {
      final existing = await txn.query('asset_transactions', columns: ['id'], where: 'id = ? AND asset_id = ?', whereArgs: [transactionId, assetId], limit: 1);
      if (existing.isEmpty) throw ArgumentError('Transaksi tidak ditemukan.');
      await txn.update('asset_transactions', {
        'type': tx.type, 'units': tx.units, 'unit_price': tx.unitPrice,
        'fee': tx.fee, 'transaction_date': (tx.date ?? DateTime.now()).toIso8601String(), 'note': note,
      }, where: 'id = ? AND asset_id = ?', whereArgs: [transactionId, assetId]);
      final rows = await txn.query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
      final position = calculatePosition(rows.map((r) => PortfolioTransaction(type: r['type'] as String, units: (r['units'] as num).toDouble(), unitPrice: (r['unit_price'] as num).toDouble(), fee: (r['fee'] as num).toDouble(), date: DateTime.parse(r['transaction_date'] as String))));
      final market = await txn.query('market_prices', where: 'asset_id = ?', whereArgs: [assetId], limit: 1);
      final updates = <String, Object?>{'cost': position.costBasis};
      if (market.isNotEmpty) updates['value'] = position.units > 0 ? position.units * (market.first['unit_price'] as num).toDouble() : 0;
      await txn.update('assets', updates, where: 'id = ?', whereArgs: [assetId]);
    });
  }
  Future<void> deleteTransaction(int assetId, int transactionId) async {
    final d = await db;
    await d.transaction((txn) async {
      final existing = await txn.query('asset_transactions', columns: ['id'], where: 'id = ? AND asset_id = ?', whereArgs: [transactionId, assetId], limit: 1);
      if (existing.isEmpty) throw ArgumentError('Transaksi tidak ditemukan.');
      await txn.delete('asset_transactions', where: 'id = ? AND asset_id = ?', whereArgs: [transactionId, assetId]);
      final rows = await txn.query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
      final position = calculatePosition(rows.map((r) => PortfolioTransaction(type: r['type'] as String, units: (r['units'] as num).toDouble(), unitPrice: (r['unit_price'] as num).toDouble(), fee: (r['fee'] as num).toDouble(), date: DateTime.parse(r['transaction_date'] as String))));
      final market = await txn.query('market_prices', where: 'asset_id = ?', whereArgs: [assetId], limit: 1);
      final updates = <String, Object?>{'cost': position.costBasis};
      if (market.isNotEmpty) updates['value'] = position.units > 0 ? position.units * (market.first['unit_price'] as num).toDouble() : 0;
      await txn.update('assets', updates, where: 'id = ?', whereArgs: [assetId]);
    });
  }
  Future<List<Map<String, Object?>>> transactionsForAsset(int assetId) async => (await db).query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date DESC, id DESC');
  Future<List<Map<String, Object?>>> incomeForAsset(int assetId) async => (await db).query('investment_income', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'received_date DESC, id DESC');
  Future<void> addInvestmentIncome(int assetId, String type, double gross, double tax, DateTime date, {String note = ''}) async {
    if (!['dividend', 'coupon'].contains(type) || !gross.isFinite || !tax.isFinite || gross <= 0 || tax < 0 || tax > gross) {
      throw ArgumentError('Nominal pendapatan atau pajak tidak valid.');
    }
    final d = await db;
    final asset = await d.query('assets', columns: ['id'], where: 'id = ?', whereArgs: [assetId], limit: 1);
    if (asset.isEmpty) throw ArgumentError('Aset tidak ditemukan.');
    await d.insert('investment_income', {'asset_id': assetId, 'type': type, 'gross_amount': gross, 'tax': tax, 'received_date': date.toIso8601String(), 'note': note, 'created_at': DateTime.now().toIso8601String()});
  }
  Future<void> updateInvestmentIncome(int id, int assetId, String type, double gross, double tax, DateTime date, {String note = ''}) async {
    if (!['dividend', 'coupon'].contains(type) || !gross.isFinite || !tax.isFinite || gross <= 0 || tax < 0 || tax > gross) {
      throw ArgumentError('Nominal pendapatan atau pajak tidak valid.');
    }
    await (await db).update('investment_income', {'type': type, 'gross_amount': gross, 'tax': tax, 'received_date': date.toIso8601String(), 'note': note}, where: 'id = ? AND asset_id = ?', whereArgs: [id, assetId]);
  }
  Future<void> deleteInvestmentIncome(int id, int assetId) async => (await db).delete('investment_income', where: 'id = ? AND asset_id = ?', whereArgs: [id, assetId]);
  Future<List<Map<String, Object?>>> expensesForAsset(int assetId) async => (await db).query('investment_expenses', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'expense_date DESC, id DESC');
  Future<void> addInvestmentExpense(int assetId, String type, double amount, DateTime date, {String note = ''}) async {
    if (!['admin', 'custody', 'tax', 'other'].contains(type) || !amount.isFinite || amount <= 0) throw ArgumentError('Jenis atau nominal biaya tidak valid.');
    final d = await db;
    final asset = await d.query('assets', columns: ['id'], where: 'id = ?', whereArgs: [assetId], limit: 1);
    if (asset.isEmpty) throw ArgumentError('Aset tidak ditemukan.');
    await d.insert('investment_expenses', {'asset_id': assetId, 'type': type, 'amount': amount, 'expense_date': date.toIso8601String(), 'note': note, 'created_at': DateTime.now().toIso8601String()});
  }
  Future<void> updateInvestmentExpense(int id, int assetId, String type, double amount, DateTime date, {String note = ''}) async {
    if (!['admin', 'custody', 'tax', 'other'].contains(type) || !amount.isFinite || amount <= 0) throw ArgumentError('Jenis atau nominal biaya tidak valid.');
    await (await db).update('investment_expenses', {'type': type, 'amount': amount, 'expense_date': date.toIso8601String(), 'note': note}, where: 'id = ? AND asset_id = ?', whereArgs: [id, assetId]);
  }
  Future<void> deleteInvestmentExpense(int id, int assetId) async => (await db).delete('investment_expenses', where: 'id = ? AND asset_id = ?', whereArgs: [id, assetId]);
  Future<Map<String, Object?>?> marketPriceForAsset(int assetId) async { final rows = await (await db).query('market_prices', where: 'asset_id = ?', whereArgs: [assetId], limit: 1); return rows.isEmpty ? null : rows.first; }
  Future<void> saveMarketPrice(int assetId, double price, {String source = 'manual'}) async {
    if (!price.isFinite || price < 0) throw ArgumentError('Harga pasar tidak valid.');
    final d = await db;
    await d.transaction((txn) async {
      final asset = await txn.query('assets', columns: ['id'], where: 'id = ?', whereArgs: [assetId], limit: 1);
      if (asset.isEmpty) throw ArgumentError('Aset tidak ditemukan.');
      await txn.insert('market_prices', {'asset_id': assetId, 'unit_price': price, 'source': source, 'updated_at': DateTime.now().toIso8601String()}, conflictAlgorithm: ConflictAlgorithm.replace);
      final rows = await txn.query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
      final position = calculatePosition(rows.map((r) => PortfolioTransaction(type: r['type'] as String, units: (r['units'] as num).toDouble(), unitPrice: (r['unit_price'] as num).toDouble(), fee: (r['fee'] as num).toDouble(), date: DateTime.parse(r['transaction_date'] as String))));
      if (rows.isNotEmpty) await txn.update('assets', {'value': position.units > 0 ? position.units * price : 0}, where: 'id = ?', whereArgs: [assetId]);
    });
  }
  Future<PortfolioPosition> positionForAsset(int assetId) async {
    final rows = await (await db).query('asset_transactions', where: 'asset_id = ?', whereArgs: [assetId], orderBy: 'transaction_date ASC, id ASC');
    return calculatePosition(rows.map((r) => PortfolioTransaction(type: r['type'] as String, units: (r['units'] as num).toDouble(), unitPrice: (r['unit_price'] as num).toDouble(), fee: (r['fee'] as num).toDouble(), date: DateTime.parse(r['transaction_date'] as String))));
  }
  Future<void> delete(String table, int id) async {
    final d = await db;
    if (table == 'assets') { await d.delete('asset_transactions', where: 'asset_id = ?', whereArgs: [id]); await d.delete('investment_income', where: 'asset_id = ?', whereArgs: [id]); await d.delete('investment_expenses', where: 'asset_id = ?', whereArgs: [id]); await d.delete('market_prices', where: 'asset_id = ?', whereArgs: [id]); await d.delete('assets', where: 'id = ?', whereArgs: [id]); }
    if (table == 'debts') await d.delete('debts', where: 'id = ?', whereArgs: [id]);
  }
  Future<Map<String, Object?>> exportBackup() async {
    final d = await db;
    final assets = await d.query('assets', orderBy: 'id ASC');
    final debts = await d.query('debts', orderBy: 'id ASC');
    final snapshots = await d.query('snapshots', orderBy: 'id ASC');
    final transactions = await d.query('asset_transactions', orderBy: 'id ASC');
    final marketPrices = await d.query('market_prices', orderBy: 'id ASC');
    final investmentIncome = await d.query('investment_income', orderBy: 'id ASC');
    final investmentExpenses = await d.query('investment_expenses', orderBy: 'id ASC');
    final cashMovements = await d.query('cash_movements', orderBy: 'id ASC');
    return {
      'app': 'Asetku',
      'schema_version': 6,
      'exported_at': DateTime.now().toIso8601String(),
      'assets': assets,
      'debts': debts,
      'snapshots': snapshots,
      'asset_transactions': transactions,
      'market_prices': marketPrices,
      'investment_income': investmentIncome,
      'investment_expenses': investmentExpenses,
      'cash_movements': cashMovements,
    };
  }

  Future<void> restoreBackup(Map<String, dynamic> backup) async {
    if (backup['app'] != 'Asetku' || backup['schema_version'] is! int ||
        (backup['schema_version'] as int) < 1 ||
        (backup['schema_version'] as int) > 6) {
      throw const FormatException('File bukan backup Asetku yang didukung.');
    }
    List<Map<String, Object?>> rows(String key) {
      final value = backup[key] ?? <dynamic>[];
      if (value is! List) throw FormatException('Data $key tidak valid.');
      return value.map((item) {
        if (item is! Map) throw FormatException('Baris $key tidak valid.');
        return Map<String, Object?>.from(item);
      }).toList();
    }
    final assets = rows('assets');
    final debts = rows('debts');
    final snapshots = rows('snapshots');
    final transactions = rows('asset_transactions');
    final marketPrices = rows('market_prices');
    final investmentIncome = rows('investment_income');
    final investmentExpenses = rows('investment_expenses');
    final cashMovements = rows('cash_movements');
    for (final row in snapshots) {
      if (row['id'] is! num || row['assets'] is! num || row['debts'] is! num || row['net_worth'] is! num || row['recorded_at'] is! String) {
        throw const FormatException('Isi riwayat kekayaan tidak valid.');
      }
    }
    final marketPriceAssetIds = <Object?>{};
    for (final row in assets) {
      if (row['id'] is! num || row['name'] is! String ||
          row['category'] is! String || row['cost'] is! num ||
          row['value'] is! num || row['created_at'] is! String) {
        throw const FormatException('Isi data aset tidak lengkap.');
      }
    }
    for (final row in debts) {
      if (row['id'] is! num || row['name'] is! String ||
          row['amount'] is! num || row['created_at'] is! String) {
        throw const FormatException('Isi data utang tidak lengkap.');
      }
    }
    for (final row in transactions) {
      if (row['id'] is! num || row['asset_id'] is! num ||
          row['type'] is! String || !['buy', 'sell'].contains(row['type']) ||
          row['units'] is! num || (row['units'] as num) <= 0 ||
          row['unit_price'] is! num || (row['unit_price'] as num) < 0 ||
          row['fee'] is! num || (row['fee'] as num) < 0 ||
          row['transaction_date'] is! String ||
          row['note'] is! String || row['created_at'] is! String) {
        throw const FormatException('Isi riwayat transaksi tidak lengkap.');
      }
    }
    for (final row in investmentIncome) {
      if (row['id'] is! num || row['asset_id'] is! num ||
          row['type'] is! String || !['dividend', 'coupon'].contains(row['type']) ||
          row['gross_amount'] is! num || (row['gross_amount'] as num) <= 0 ||
          row['tax'] is! num || (row['tax'] as num) < 0 ||
          (row['tax'] as num) > (row['gross_amount'] as num) ||
          row['received_date'] is! String || row['note'] is! String ||
          row['created_at'] is! String) {
        throw const FormatException('Data pendapatan investasi tidak valid.');
      }
    }
    for (final row in investmentExpenses) {
      if (row['id'] is! num || row['asset_id'] is! num ||
          row['type'] is! String || !['admin', 'custody', 'tax', 'other'].contains(row['type']) ||
          row['amount'] is! num || (row['amount'] as num) <= 0 ||
          row['expense_date'] is! String || row['note'] is! String ||
          row['created_at'] is! String) {
        throw const FormatException('Data biaya investasi tidak valid.');
      }
    }
    for (final row in cashMovements) {
      if (row['id'] is! num || row['type'] is! String ||
          !['opening', 'deposit', 'withdrawal'].contains(row['type']) ||
          row['amount'] is! num || (row['amount'] as num) <= 0 ||
          row['movement_date'] is! String || row['note'] is! String ||
          row['created_at'] is! String) {
        throw const FormatException('Data arus kas tidak valid.');
      }
    }
    final assetIds = assets.map((row) => row['id']).toSet();
    for (final row in investmentIncome) {
      if (!assetIds.contains(row['asset_id'])) throw const FormatException('Pendapatan investasi merujuk aset yang tidak tersedia.');
    }
    for (final row in investmentExpenses) {
      if (!assetIds.contains(row['asset_id'])) throw const FormatException('Biaya investasi merujuk aset yang tidak tersedia.');
    }
    for (final row in transactions) {
      if (!assetIds.contains(row['asset_id'])) {
        throw const FormatException('Riwayat transaksi merujuk aset yang tidak tersedia.');
      }
    }
    // Validate each restored portfolio in chronological order before
    // replacing any existing local data. This prevents a malformed backup
    // (for example, a sale before the first purchase) from breaking reports.
    final transactionsByAsset = <int, List<Map<String, Object?>>>{};
    for (final row in transactions) {
      final assetId = (row['asset_id'] as num).toInt();
      transactionsByAsset.putIfAbsent(assetId, () => []).add(row);
    }
    for (final entry in transactionsByAsset.entries) {
      final ordered = entry.value
        ..sort((a, b) {
          final byDate = (a['transaction_date'] as String)
              .compareTo(b['transaction_date'] as String);
          return byDate != 0
              ? byDate
              : (a['id'] as num).compareTo(b['id'] as num);
        });
      try {
        calculatePosition(ordered.map((row) => PortfolioTransaction(
          type: row['type'] as String,
          units: (row['units'] as num).toDouble(),
          unitPrice: (row['unit_price'] as num).toDouble(),
          fee: (row['fee'] as num).toDouble(),
          date: DateTime.parse(row['transaction_date'] as String),
        )));
      } on ArgumentError catch (error) {
        throw FormatException(
          'Urutan transaksi pada aset ID ${entry.key} tidak valid: ${error.message}',
        );
      } on FormatException {
        throw FormatException(
          'Tanggal transaksi pada aset ID ${entry.key} tidak valid.',
        );
      }
    }
    for (final row in marketPrices) {
      if (row['id'] is! num || row['asset_id'] is! num || !assetIds.contains(row['asset_id']) || row['unit_price'] is! num || (row['unit_price'] as num) < 0 || row['source'] is! String || row['updated_at'] is! String || !marketPriceAssetIds.add(row['asset_id'])) {
        throw const FormatException('Data harga pasar tidak valid atau duplikat.');
      }
    }
    final d = await db;
    await d.transaction((txn) async {
      await txn.delete('asset_transactions');
      await txn.delete('investment_income');
      await txn.delete('investment_expenses');
      await txn.delete('cash_movements');
      await txn.delete('market_prices');
      await txn.delete('snapshots');
      await txn.delete('debts');
      await txn.delete('assets');
      for (final row in assets) {
        await txn.insert('assets', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in debts) {
        await txn.insert('debts', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in snapshots) {
        await txn.insert('snapshots', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in transactions) {
        await txn.insert('asset_transactions', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in marketPrices) {
        await txn.insert('market_prices', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in investmentIncome) {
        await txn.insert('investment_income', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in investmentExpenses) {
        await txn.insert('investment_expenses', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final row in cashMovements) {
        await txn.insert('cash_movements', row, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<Map<String, Object?>> portfolioReport() async {
    final d = await db;
    final assets = await d.query('assets', orderBy: 'value DESC');
    final transactions = await d.rawQuery('SELECT t.*, a.name AS asset_name FROM asset_transactions t INNER JOIN assets a ON a.id = t.asset_id ORDER BY t.transaction_date DESC, t.id DESC');
    final incomeRows = await d.rawQuery('SELECT i.*, a.name AS asset_name FROM investment_income i INNER JOIN assets a ON a.id = i.asset_id ORDER BY i.received_date DESC, i.id DESC');
    final expenseRows = await d.rawQuery('SELECT e.*, a.name AS asset_name FROM investment_expenses e INNER JOIN assets a ON a.id = e.asset_id ORDER BY e.expense_date DESC, e.id DESC');
    final grouped = <int, List<Map<String, Object?>>>{};
    for (final row in transactions) {
      final id = row['asset_id'] as int;
      grouped.putIfAbsent(id, () => []).add(row);
    }
    var realized = 0.0;
    var buyFees = 0.0;
    var sellFees = 0.0;
    var buyCount = 0;
    var sellCount = 0;
    var portfolioValue = 0.0;
    var portfolioCost = 0.0;
    var dividendGross = 0.0;
    var couponGross = 0.0;
    var incomeTax = 0.0;
    final incomeByAsset = <int, Map<String, double>>{};
    var adminExpenses = 0.0;
    var custodyExpenses = 0.0;
    var taxExpenses = 0.0;
    var otherExpenses = 0.0;
    final expensesByAsset = <int, Map<String, double>>{};
    for (final row in expenseRows) {
      final assetId = row['asset_id'] as int;
      final type = row['type'] as String;
      final amount = (row['amount'] as num).toDouble();
      if (type == 'admin') adminExpenses += amount;
      else if (type == 'custody') custodyExpenses += amount;
      else if (type == 'tax') taxExpenses += amount;
      else otherExpenses += amount;
      final totals = expensesByAsset.putIfAbsent(assetId, () => {'admin': 0, 'custody': 0, 'tax': 0, 'other': 0, 'total': 0});
      totals[type] = (totals[type] ?? 0) + amount;
      totals['total'] = (totals['total'] ?? 0) + amount;
    }
    for (final row in incomeRows) {
      final assetId = row['asset_id'] as int;
      final totals = incomeByAsset.putIfAbsent(assetId, () => {'dividend': 0, 'coupon': 0, 'tax': 0, 'net': 0});
      final gross = (row['gross_amount'] as num).toDouble();
      final tax = (row['tax'] as num).toDouble();
      if (row['type'] == 'dividend') dividendGross += gross; else couponGross += gross;
      incomeTax += tax;
      totals[row['type'] as String] = (totals[row['type'] as String] ?? 0) + gross;
      totals['tax'] = (totals['tax'] ?? 0) + tax;
      totals['net'] = (totals['net'] ?? 0) + gross - tax;
    }
    final assetResults = <Map<String, Object?>>[];
    for (final asset in assets) {
      final id = asset['id'] as int;
      final rows = grouped[id] ?? <Map<String, Object?>>[];
      rows.sort((a, b) {
        final byDate = (a['transaction_date'] as String).compareTo(b['transaction_date'] as String);
        return byDate != 0 ? byDate : (a['id'] as int).compareTo(b['id'] as int);
      });
      if (rows.isEmpty && !incomeByAsset.containsKey(id) && !expensesByAsset.containsKey(id)) continue;
      final position = calculatePosition(rows.map((r) => PortfolioTransaction(
        type: r['type'] as String,
        units: (r['units'] as num).toDouble(),
        unitPrice: (r['unit_price'] as num).toDouble(),
        fee: (r['fee'] as num).toDouble(),
        date: DateTime.parse(r['transaction_date'] as String),
      )));
      final value = (asset['value'] as num).toDouble();
      final unrealized = rows.isEmpty ? 0.0 : value - position.costBasis;
      final assetRealized = position.realizedProfitLoss;
      realized += assetRealized;
      buyFees += position.totalBuyFees;
      sellFees += position.totalSellFees;
      buyCount += rows.where((r) => r['type'] == 'buy').length;
      sellCount += rows.where((r) => r['type'] == 'sell').length;
      if (rows.isNotEmpty) {
        portfolioValue += value;
        portfolioCost += position.costBasis;
      }
      assetResults.add({
        'id': id,
        'name': asset['name'],
        'category': asset['category'],
        'realized': assetRealized,
        'unrealized': unrealized,
        'total_pnl': assetRealized + unrealized + (incomeByAsset[id]?['net'] ?? 0) - (expensesByAsset[id]?['total'] ?? 0),
        'dividend_income': incomeByAsset[id]?['dividend'] ?? 0,
        'coupon_income': incomeByAsset[id]?['coupon'] ?? 0,
        'income_tax': incomeByAsset[id]?['tax'] ?? 0,
        'net_income': incomeByAsset[id]?['net'] ?? 0,
        'admin_expenses': expensesByAsset[id]?['admin'] ?? 0,
        'custody_expenses': expensesByAsset[id]?['custody'] ?? 0,
        'tax_expenses': expensesByAsset[id]?['tax'] ?? 0,
        'other_expenses': expensesByAsset[id]?['other'] ?? 0,
        'investment_expenses': expensesByAsset[id]?['total'] ?? 0,
        'units': position.units,
        'cost': position.costBasis,
        'value': value,
      });
    }
    final totalValue = assets.fold<double>(0, (sum, r) => sum + (r['value'] as num).toDouble());
    final totalCost = assets.fold<double>(0, (sum, r) => sum + (r['cost'] as num).toDouble());
    final debts = await d.rawQuery('SELECT COALESCE(SUM(amount),0) AS total FROM debts');
    final totalDebts = (debts.first['total'] as num).toDouble();
    final unrealized = portfolioValue - portfolioCost;
    final cash = await cashReconciliation();
    return {
      'asset_value': totalValue,
      'asset_cost': totalCost,
      'portfolio_value': portfolioValue,
      'portfolio_cost': portfolioCost,
      'unrealized': unrealized,
      'realized': realized,
      'total_pnl': realized + unrealized + dividendGross + couponGross - incomeTax - adminExpenses - custodyExpenses - taxExpenses - otherExpenses,
      'dividend_gross': dividendGross,
      'coupon_gross': couponGross,
      'income_tax': incomeTax,
      'net_income': dividendGross + couponGross - incomeTax,
      'income_count': incomeRows.length,
      'all_income': incomeRows,
      'admin_expenses': adminExpenses,
      'custody_expenses': custodyExpenses,
      'tax_expenses': taxExpenses,
      'other_expenses': otherExpenses,
      'total_expenses': adminExpenses + custodyExpenses + taxExpenses + otherExpenses,
      'expense_count': expenseRows.length,
      'all_expenses': expenseRows,
      'buy_fees': buyFees,
      'sell_fees': sellFees,
      'fees': buyFees + sellFees,
      'buy_count': buyCount,
      'sell_count': sellCount,
      'transaction_count': buyCount + sellCount,
      'debts': totalDebts,
      'net_worth': totalValue - totalDebts,
      'assets': assetResults,
      'all_transactions': transactions,
      'cash_balance': cash['balance'],
      'cash_external_in': cash['external_in'],
      'cash_withdrawals': cash['withdrawals'],
      'cash_buy_out': cash['buy_out'],
      'cash_sell_in': cash['sell_in'],
      'cash_income_in': cash['income_in'],
      'cash_expenses_out': cash['expenses_out'],
      'all_cash_movements': cash['movements'],
    };
  }

  Future<List<Map<String, Object?>>> allocation() async {
    final d = await db;
    return d.rawQuery('SELECT category, SUM(value) AS total FROM assets GROUP BY category HAVING SUM(value) > 0 ORDER BY total DESC');
  }

  Future<List<Map<String, Object?>>> netWorthHistory() async {
    final d = await db;
    return d.query('snapshots', orderBy: 'recorded_at ASC', limit: 30);
  }

  Future<List<Object>> dashboardData() async {
    final summary = await totals();
    final categories = await allocation();
    final history = await netWorthHistory();
    return <Object>[summary, categories, history];
  }

  Future<Map<String, double>> totals() async {
    final d = await db;
    final a = await d.rawQuery('SELECT COALESCE(SUM(value),0) total, COALESCE(SUM(cost),0) cost FROM assets');
    final b = await d.rawQuery('SELECT COALESCE(SUM(amount),0) total FROM debts');
    final assets = (a.first['total'] as num).toDouble();
    final cost = (a.first['cost'] as num).toDouble();
    final debts = (b.first['total'] as num).toDouble();
    final now = DateTime.now();
    final latest = await d.query('snapshots', orderBy: 'recorded_at DESC', limit: 1);
    final lastDate = latest.isEmpty ? null : DateTime.tryParse(latest.first['recorded_at'] as String);
    if (lastDate == null || lastDate.year != now.year || lastDate.month != now.month || lastDate.day != now.day) {
      await d.insert('snapshots', {'assets': assets, 'debts': debts, 'net_worth': assets - debts, 'recorded_at': now.toIso8601String()});
    }
    return {'assets': assets, 'cost': cost, 'debts': debts, 'net': assets - debts, 'pnl': assets - cost};
  }
}

class AsetkuApp extends StatelessWidget {
  const AsetkuApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Asetku', debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1769AA)), scaffoldBackgroundColor: const Color(0xFFF5F7FA)),
    home: const MainScreen(),
  );
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});
  @override
  State<MainScreen> createState() => _MainScreenState();
}
class _MainScreenState extends State<MainScreen> {
  int tab = 0;
  int refresh = 0;
  void changed() => setState(() => refresh++);
  @override
  Widget build(BuildContext context) {
    final pages = [
      Dashboard(key: ValueKey('home$refresh'), changed: changed),
      Records(key: ValueKey('assets$refresh'), table: 'assets', changed: changed),
      Records(key: ValueKey('debts$refresh'), table: 'debts', changed: changed),
      const PortfolioReportPage(),
      const CashFlowPage(),
      const SettingsPage(),
    ];
    return Scaffold(
      appBar: AppBar(title: const Row(children: [Icon(Icons.account_balance_wallet, color: Color(0xFF1769AA)), SizedBox(width: 9), Text('Asetku', style: TextStyle(fontWeight: FontWeight.w800))])),
      body: IndexedStack(index: tab, children: pages),
      bottomNavigationBar: NavigationBar(selectedIndex: tab, onDestinationSelected: (v) => setState(() => tab = v), destinations: const [
        NavigationDestination(icon: Icon(Icons.dashboard_outlined), label: 'Ringkasan'),
        NavigationDestination(icon: Icon(Icons.pie_chart_outline), label: 'Aset'),
        NavigationDestination(icon: Icon(Icons.credit_card_outlined), label: 'Utang'),
        NavigationDestination(icon: Icon(Icons.assessment_outlined), label: 'Laporan'),
        NavigationDestination(icon: Icon(Icons.account_balance_outlined), label: 'Arus kas'),
        NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Pengaturan'),
      ]),
    );
  }
}

class Dashboard extends StatelessWidget {
  const Dashboard({super.key, required this.changed});
  final VoidCallback changed;
  @override
  Widget build(BuildContext context) => FutureBuilder<List<Object>>(
    future: LocalDb.instance.dashboardData(),
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final t = snapshot.data![0] as Map<String, double>;
      final categories = snapshot.data![1] as List<Map<String, Object?>>;
      final history = snapshot.data![2] as List<Map<String, Object?>>;
      final assets = t['assets']!;
      final debts = t['debts']!;
      final net = t['net']!;
      final pnl = t['pnl']!;
      final historyValues = history.map((r) => (r['net_worth'] as num).toDouble()).toList();
      return RefreshIndicator(onRefresh: () async => changed(), child: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Ringkasan kekayaan', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(color: const Color(0xFF1769AA), borderRadius: BorderRadius.circular(18)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Kekayaan bersih', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 8),
          Text(rupiah(net), style: const TextStyle(color: Colors.white, fontSize: 27, fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          Text('Total aset: ' + rupiah(assets), style: const TextStyle(color: Colors.white)),
        ])),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: Metric(title: 'Total aset', value: rupiah(assets), icon: Icons.savings_outlined)),
          const SizedBox(width: 10),
          Expanded(child: Metric(title: 'Total utang', value: rupiah(debts), icon: Icons.credit_card_outlined)),
        ]),
        const SizedBox(height: 10),
        Metric(title: 'Untung / rugi belum terealisasi', value: rupiah(pnl), icon: Icons.trending_up),
        const SizedBox(height: 18),
        const Text('Alokasi aset', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (categories.isEmpty)
          const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Alokasi akan muncul setelah aset ditambahkan.')))
        else
          Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: categories.map((row) {
            final total = (row['total'] as num).toDouble();
            final ratio = assets <= 0 ? 0.0 : (total / assets).clamp(0.0, 1.0).toDouble();
            return Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [Expanded(child: Text(row['category'] as String, style: const TextStyle(fontWeight: FontWeight.w600))), Text('${(ratio * 100).toStringAsFixed(1)}%  •  ${rupiah(total)}', style: const TextStyle(fontSize: 11))]),
              const SizedBox(height: 5),
              ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(value: ratio, minHeight: 8, backgroundColor: const Color(0xFFE8EDF3))),
            ]));
          }).toList()))),
        const SizedBox(height: 18),
        const Text('Riwayat kekayaan bersih', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: historyValues.length < 2
          ? const Text('Grafik akan terbentuk dari catatan harian. Buka ringkasan pada hari berbeda untuk merekam perkembangan.')
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(height: 150, width: double.infinity, child: CustomPaint(painter: NetWorthChartPainter(historyValues))),
              const SizedBox(height: 8),
              Text('Terakhir: ${rupiah(historyValues.last)}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('${history.length} catatan terakhir', style: const TextStyle(fontSize: 11, color: Color(0xFF667085))),
            ]))),
        const SizedBox(height: 20),
        const Text('Mulai mencatat', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: FilledButton.icon(onPressed: () => assetDialog(context, changed), icon: const Icon(Icons.add), label: const Text('Tambah aset'))),
          const SizedBox(width: 10),
          Expanded(child: OutlinedButton.icon(onPressed: () => debtDialog(context, changed), icon: const Icon(Icons.add), label: const Text('Tambah utang'))),
        ]),
        const SizedBox(height: 18),
        const Text('Aplikasi gratis tanpa akun dan lisensi. Data utama disimpan di perangkat dan dapat digunakan offline.', style: TextStyle(color: Color(0xFF667085), height: 1.4)),
      ]));
    },
  );
}

class NetWorthChartPainter extends CustomPainter {
  NetWorthChartPainter(this.values);
  final List<double> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.width <= 0 || size.height <= 0) return;
    final minValue = values.reduce((a, b) => a < b ? a : b);
    final maxValue = values.reduce((a, b) => a > b ? a : b);
    final range = maxValue - minValue;
    final line = Paint()..color = const Color(0xFF1769AA)..strokeWidth = 2.5..style = PaintingStyle.stroke..strokeCap = StrokeCap.round;
    final grid = Paint()..color = const Color(0xFFE8EDF3)..strokeWidth = 1;
    for (var i = 0; i < 4; i++) {
      final y = size.height * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final normalized = range == 0 ? 0.5 : (values[i] - minValue) / range;
      final y = size.height - normalized * (size.height - 12) - 6;
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, line);
    final dot = Paint()..color = const Color(0xFF1769AA);
    final lastY = size.height - (range == 0 ? 0.5 : (values.last - minValue) / range) * (size.height - 12) - 6;
    canvas.drawCircle(Offset(size.width, lastY), 4, dot);
  }

  @override
  bool shouldRepaint(covariant NetWorthChartPainter oldDelegate) => oldDelegate.values != values;
}

class Metric extends StatelessWidget {
  const Metric({super.key, required this.title, required this.value, required this.icon});
  final String title, value;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(14), child: Row(children: [
    Icon(icon, color: const Color(0xFF1769AA)), const SizedBox(width: 10),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 11, color: Color(0xFF667085))),
      const SizedBox(height: 4), Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
    ])),
  ])));
}

class PortfolioReportPage extends StatefulWidget {
  const PortfolioReportPage({super.key});
  @override
  State<PortfolioReportPage> createState() => _PortfolioReportPageState();
}

class _PortfolioReportPageState extends State<PortfolioReportPage> {
  int period = 0;

  DateTime? get periodStart {
    final now = DateTime.now();
    if (period == 30) return now.subtract(const Duration(days: 30));
    if (period == 90) return now.subtract(const Duration(days: 90));
    if (period == 365) return DateTime(now.year, 1, 1);
    return null;
  }

  List<Map<String, Object?>> filteredTransactions(List<Map<String, Object?>> rows) {
    final start = periodStart;
    if (start == null) return rows;
    return rows.where((row) {
      final date = DateTime.tryParse(row['transaction_date'] as String);
      return date != null && !date.isBefore(start);
    }).toList();
  }

  String csvCell(Object? value) {
    final valueText = value?.toString() ?? '';
    return '"${valueText.replaceAll('"', '""')}"';
  }

  Future<void> exportCsv(BuildContext context, Map<String, Object?> report,
      List<Map<String, Object?>> transactions) async {
    final rows = <List<Object?>>[
      ['LAPORAN ASETKU'],
      ['Diekspor', DateFormat('dd-MM-yyyy HH:mm').format(DateTime.now())],
      ['Periode transaksi', period == 0 ? 'Semua' : period == 365 ? 'Tahun berjalan' : '$period hari terakhir'],
      [],
      ['RINGKASAN KEKAYAAN (SEPANJANG WAKTU)'],
      ['Total nilai aset', report['asset_value']],
      ['Total modal aset', report['asset_cost']],
      ['Total utang', report['debts']],
      ['Kekayaan bersih', report['net_worth']],
      ['Laba/rugi terealisasi', report['realized']],
      ['Estimasi nilai portofolio investasi', report['portfolio_value']],
      ['Modal tersisa portofolio investasi', report['portfolio_cost']],
      ['Laba/rugi belum terealisasi', report['unrealized']],
      ['Dividen bruto', report['dividend_gross']],
      ['Kupon bruto', report['coupon_gross']],
      ['Pajak pendapatan investasi', report['income_tax']],
      ['Pendapatan investasi bersih', report['net_income']],
      ['Biaya administrasi', report['admin_expenses']],
      ['Biaya kustodian', report['custody_expenses']],
      ['Pajak investasi lainnya', report['tax_expenses']],
      ['Biaya investasi lainnya', report['other_expenses']],
      ['Total biaya investasi terpisah', report['total_expenses']],
      ['Total hasil investasi setelah biaya', report['total_pnl']],
      ['Estimasi saldo kas investasi', report['cash_balance']],
      ['Saldo awal + setoran kas', report['cash_external_in']],
      ['Penarikan kas', report['cash_withdrawals']],
      ['Arus kas pembelian', report['cash_buy_out']],
      ['Arus kas penjualan bersih', report['cash_sell_in']],
      ['Arus kas pendapatan bersih', report['cash_income_in']],
      ['Arus kas biaya investasi', report['cash_expenses_out']],
      ['Biaya beli', report['buy_fees']],
      ['Biaya jual', report['sell_fees']],
      [],
      [],
      ['RIWAYAT PENDAPATAN INVESTASI'],
      ['Tanggal', 'Aset', 'Jenis', 'Bruto', 'Pajak', 'Bersih', 'Catatan'],
      ...((report['all_income'] as List<Map<String, Object?>>).map((i) => [i['received_date'], i['asset_name'], i['type'] == 'dividend' ? 'Dividen' : 'Kupon', i['gross_amount'], i['tax'], (i['gross_amount'] as num) - (i['tax'] as num), i['note']])),
      [],
      ['RIWAYAT BIAYA INVESTASI'],
      ['Tanggal', 'Aset', 'Jenis biaya', 'Jumlah', 'Catatan'],
      ...((report['all_expenses'] as List<Map<String, Object?>>).map((e) => [e['expense_date'], e['asset_name'], e['type'] == 'admin' ? 'Administrasi' : e['type'] == 'custody' ? 'Kustodian' : e['type'] == 'tax' ? 'Pajak lainnya' : 'Lainnya', e['amount'], e['note']])),
      [],
      ['RIWAYAT SALDO AWAL / SETORAN / PENARIKAN'],
      ['Tanggal', 'Jenis', 'Nominal', 'Catatan'],
      ...((report['all_cash_movements'] as List<Map<String, Object?>>).map((m) => [m['movement_date'], m['type'] == 'opening' ? 'Saldo awal' : m['type'] == 'deposit' ? 'Setoran' : 'Penarikan', m['amount'], m['note']])),
      [],
      ['RIWAYAT TRANSAKSI'],
      ['Tanggal', 'Aset', 'Jenis', 'Unit', 'Harga per unit', 'Biaya', 'Nilai transaksi', 'Catatan'],
    ];
    for (final tx in transactions) {
      final units = (tx['units'] as num).toDouble();
      final price = (tx['unit_price'] as num).toDouble();
      rows.add([tx['transaction_date'], tx['asset_name'], tx['type'] == 'buy' ? 'Beli' : 'Jual',
        units, price, tx['fee'], units * price, tx['note']]);
    }
    final csv = rows.map((row) => row.map(csvCell).join(';')).join('\r\n');
    final bytes = Uint8List.fromList(utf8.encode('\uFEFF$csv'));
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Ekspor laporan Asetku',
        fileName: 'asetku_laporan_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.csv',
        type: FileType.custom,
        allowedExtensions: ['csv'],
        bytes: bytes,
      );
      if (path != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Laporan CSV berhasil disimpan.')));
      }
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal mengekspor laporan: $e')));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, Object?>>(
    future: LocalDb.instance.portfolioReport(),
    builder: (context, snapshot) {
      if (snapshot.hasError) return Center(child: Text('Gagal memuat laporan: ${snapshot.error}'));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final r = snapshot.data!;
      final assetRows = r['assets'] as List<Map<String, Object?>>;
      final allTransactions = r['all_transactions'] as List<Map<String, Object?>>;
      final allIncome = r['all_income'] as List<Map<String, Object?>>;
      final allExpenses = r['all_expenses'] as List<Map<String, Object?>>;
      final recent = filteredTransactions(allTransactions);
      final realized = (r['realized'] as num).toDouble();
      final unrealized = (r['unrealized'] as num).toDouble();
      final fees = (r['fees'] as num).toDouble();
      final netIncome = (r['net_income'] as num).toDouble();
      final totalExpenses = (r['total_expenses'] as num).toDouble();
      return ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Laporan portofolio', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text('Ringkasan kinerja sepanjang waktu; filter berlaku untuk daftar dan ekspor transaksi.', style: TextStyle(color: Colors.grey.shade700)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DropdownButtonFormField<int>(
            value: period,
            decoration: const InputDecoration(labelText: 'Periode transaksi', border: OutlineInputBorder(), isDense: true),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Semua transaksi')),
              DropdownMenuItem(value: 30, child: Text('30 hari terakhir')),
              DropdownMenuItem(value: 90, child: Text('90 hari terakhir')),
              DropdownMenuItem(value: 365, child: Text('Tahun berjalan')),
            ],
            onChanged: (value) => setState(() => period = value ?? 0),
          )),
          const SizedBox(width: 8),
          IconButton.filledTonal(tooltip: 'Ekspor CSV',
            onPressed: () => exportCsv(context, r, recent),
            icon: const Icon(Icons.file_download_outlined)),
        ]),
        const SizedBox(height: 14),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Kekayaan bersih', style: TextStyle(color: Colors.black54)),
          const SizedBox(height: 5),
          Text(rupiah(r['net_worth'] as num), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Color(0xFF1769AA))),
          const Divider(height: 22),
          positionLine('Total nilai aset', rupiah(r['asset_value'] as num)),
          positionLine('Total modal aset', rupiah(r['asset_cost'] as num)),
          positionLine('Total utang', rupiah(r['debts'] as num)),
        ]))),
        const SizedBox(height: 10),
        const Text('Kinerja investasi • sepanjang waktu', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: Metric(title: 'Laba/rugi terealisasi', value: rupiah(realized), icon: Icons.check_circle_outline)),
          const SizedBox(width: 10),
          Expanded(child: Metric(title: 'Laba/rugi belum terealisasi', value: rupiah(unrealized), icon: Icons.trending_up)),
        ]),
        const SizedBox(height: 8),
        Metric(title: 'Pendapatan dividen & kupon bersih', value: rupiah(netIncome), icon: Icons.payments_outlined),
        const SizedBox(height: 8),
        Metric(title: 'Biaya administrasi, kustodian & lainnya', value: rupiah(totalExpenses), icon: Icons.receipt_long_outlined),
        const SizedBox(height: 8),
        Metric(title: 'Total hasil investasi setelah biaya', value: rupiah(r['total_pnl'] as num), icon: Icons.account_balance_wallet_outlined),
        const SizedBox(height: 8),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
          positionLine('Biaya beli', rupiah(r['buy_fees'] as num)),
          positionLine('Biaya jual', rupiah(r['sell_fees'] as num)),
          const Divider(),
          positionLine('Total biaya transaksi', rupiah(fees)),
          positionLine('Jumlah transaksi beli', (r['buy_count'] as int).toString()),
          positionLine('Jumlah transaksi jual', (r['sell_count'] as int).toString()),
        ]))),
        const SizedBox(height: 16),
        const Text('Kinerja per aset • sepanjang waktu', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (assetRows.isEmpty)
          const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Belum ada transaksi investasi.')))
        else
          ...assetRows.map((a) => Card(child: ListTile(
            title: Text(a['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text('${a['category']} • ${(a['units'] as num).toStringAsFixed(6)} unit\nTerealisasi: ${rupiah(a['realized'] as num)} • Belum terealisasi: ${rupiah(a['unrealized'] as num)}\nPendapatan bersih: ${rupiah(a['net_income'] as num)} • Biaya terpisah: ${rupiah(a['investment_expenses'] as num)}'),
            isThreeLine: true,
            trailing: Text(rupiah(a['total_pnl'] as num), style: TextStyle(fontWeight: FontWeight.w700, color: (a['total_pnl'] as num) >= 0 ? Colors.green : Colors.red)),
          ))),
        const SizedBox(height: 16),
        const Text('Pendapatan dividen & kupon', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (allIncome.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Belum ada pendapatan investasi yang dicatat.')))
        else ...allIncome.take(100).map((i) { final date = DateTime.tryParse(i['received_date'] as String); final net = (i['gross_amount'] as num) - (i['tax'] as num); return Card(child: ListTile(dense: true, leading: Icon(i['type'] == 'dividend' ? Icons.payments_outlined : Icons.account_balance_outlined), title: Text('${i['type'] == 'dividend' ? 'Dividen' : 'Kupon'} • ${i['asset_name']}'), subtitle: Text('${date == null ? '-' : DateFormat('dd MMM yyyy').format(date)} • Bruto ${rupiah(i['gross_amount'] as num)} • Pajak ${rupiah(i['tax'] as num)}'), trailing: Text(rupiah(net), style: const TextStyle(fontWeight: FontWeight.w700)))); }),
        const SizedBox(height: 16),
        const Text('Biaya investasi', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (allExpenses.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Belum ada biaya administrasi atau kustodian yang dicatat.')))
        else ...allExpenses.take(100).map((e) => ListTile(dense: true, title: Text(e['type'] == 'admin' ? 'Administrasi' : e['type'] == 'custody' ? 'Kustodian' : e['type'] == 'tax' ? 'Pajak lainnya' : 'Biaya lainnya'), subtitle: Text('${e['asset_name']} • ${DateFormat('dd MMM yyyy').format(DateTime.parse(e['expense_date'] as String))}'), trailing: Text('-${rupiah(e['amount'] as num)}'))),
        const SizedBox(height: 16),
        Text('Transaksi (${recent.length})', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (recent.isEmpty)
          const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Tidak ada transaksi pada periode ini.')))
        else
          ...recent.take(100).map((tx) {
            final buy = tx['type'] == 'buy';
            final date = DateTime.tryParse(tx['transaction_date'] as String);
            final amount = (tx['units'] as num) * (tx['unit_price'] as num);
            return Card(child: ListTile(
              dense: true,
              leading: Icon(buy ? Icons.south_west : Icons.north_east, color: buy ? Colors.green : Colors.red),
              title: Text('${buy ? 'Beli' : 'Jual'} • ${tx['asset_name']} • ${tx['units']} unit'),
              subtitle: Text('${date == null ? '-' : DateFormat('dd MMM yyyy').format(date)} • ${tx['note']}'),
              trailing: Text(rupiah(amount), style: const TextStyle(fontWeight: FontWeight.w700)),
            ));
          }),
        if (recent.length > 100)
          Padding(padding: const EdgeInsets.all(8), child: Text('Menampilkan 100 dari ${recent.length} transaksi. Ekspor CSV memuat semuanya.')),
        const SizedBox(height: 80),
      ]);
    },
  );
}

class Records extends StatelessWidget {
  const Records({super.key, required this.table, required this.changed});
  final String table;
  final VoidCallback changed;
  @override
  Widget build(BuildContext context) {
    final isAsset = table == 'assets';
    return FutureBuilder<List<Map<String, Object?>>>(
      future: LocalDb.instance.list(table),
      builder: (context, snapshot) {
        final rows = snapshot.data ?? [];
        return Scaffold(backgroundColor: Colors.transparent,
          floatingActionButton: FloatingActionButton.extended(onPressed: () => isAsset ? assetDialog(context, changed) : debtDialog(context, changed), icon: const Icon(Icons.add), label: Text(isAsset ? 'Tambah aset' : 'Tambah utang')),
          body: !snapshot.hasData ? const Center(child: CircularProgressIndicator()) : rows.isEmpty
            ? Center(child: Text(isAsset ? 'Belum ada aset. Tambahkan aset pertama.' : 'Belum ada utang.'))
            : ListView.builder(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), itemCount: rows.length, itemBuilder: (context, i) {
              final row = rows[i];
              final amount = row[isAsset ? 'value' : 'amount'] as num;
              final subtitle = isAsset ? (row['category'] as String) + ' • Modal ' + rupiah(row['cost'] as num) : 'Kewajiban';
              return Card(child: ListTile(
                leading: CircleAvatar(child: Icon(isAsset ? Icons.account_balance_wallet_outlined : Icons.credit_card_outlined)),
                onTap: isAsset && ['Emas', 'Saham', 'Reksadana', 'Obligasi & SBN', 'Crypto'].contains(row['category']) ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => AssetDetailPage(asset: row, changed: changed))) : null,
                title: Text(row['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(subtitle), trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(rupiah(amount), style: const TextStyle(fontWeight: FontWeight.w700)),
                  PopupMenuButton<String>(
                    onSelected: (v) async {
                      if (v == 'edit') {
                        if (isAsset) {
                          await assetDialog(context, changed, existing: row);
                        } else {
                          await debtDialog(context, changed, existing: row);
                        }
                      } else if (v == 'delete') {
                        final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                          title: const Text('Hapus data?'),
                          content: Text('Data "${row['name']}" akan dihapus dari perangkat.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
                            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
                          ],
                        ));
                        if (confirm == true) {
                          await LocalDb.instance.delete(table, row['id'] as int);
                          changed();
                        }
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('Edit')),
                      PopupMenuItem(value: 'delete', child: Text('Hapus')),
                    ],
                  ),
                ]),
              ));
            }),
        );
      },
    );
  }
}

class AssetDetailPage extends StatefulWidget {
  const AssetDetailPage({super.key, required this.asset, required this.changed});
  final Map<String, Object?> asset;
  final VoidCallback changed;
  @override State<AssetDetailPage> createState() => _AssetDetailPageState();
}
class _AssetDetailPageState extends State<AssetDetailPage> {
  int revision = 0;
  @override Widget build(BuildContext context) {
    final id = widget.asset['id'] as int;
    return Scaffold(appBar: AppBar(title: Text(widget.asset['name'] as String)),
      floatingActionButton: FloatingActionButton.extended(onPressed: () async { await transactionDialog(context, id); if (mounted) setState(() => revision++); widget.changed(); }, icon: const Icon(Icons.add), label: const Text('Transaksi')),
      body: FutureBuilder<List<Object?>>(key: ValueKey(revision), future: Future.wait<Object?>([LocalDb.instance.positionForAsset(id), LocalDb.instance.transactionsForAsset(id), LocalDb.instance.marketPriceForAsset(id), LocalDb.instance.incomeForAsset(id), LocalDb.instance.expensesForAsset(id)]), builder: (context, s) {
        if (!s.hasData) return const Center(child: CircularProgressIndicator());
        final p = s.data![0] as PortfolioPosition; final rows = s.data![1] as List<Map<String, Object?>>; final market = s.data![2] as Map<String, Object?>?; final income = s.data![3] as List<Map<String, Object?>>; final expenses = s.data![4] as List<Map<String, Object?>>;
        return ListView(padding: const EdgeInsets.all(16), children: [
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Posisi investasi', style: TextStyle(fontWeight: FontWeight.w800)),
            positionLine('Jumlah unit', p.units.toStringAsFixed(6)), positionLine('Harga rata-rata', rupiah(p.averageCost)), positionLine('Modal tersisa', rupiah(p.costBasis)), positionLine('Laba/rugi terealisasi', rupiah(p.realizedProfitLoss)),
            if (market != null) positionLine('Harga pasar terakhir', rupiah(market['unit_price'] as num)),
            if (market != null) positionLine('Nilai estimasi', rupiah(p.units * (market['unit_price'] as num))),
            if (market != null) positionLine('Sumber / diperbarui', '${market['source']} • ${DateFormat('dd MMM yyyy HH:mm').format(DateTime.parse(market['updated_at'] as String))}'),
          ]))),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () async { await marketPriceDialog(context, id); if (mounted) setState(() => revision++); widget.changed(); }, icon: const Icon(Icons.price_change_outlined), label: const Text('Perbarui harga pasar manual')),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () async { await investmentIncomeDialog(context, id); if (mounted) setState(() => revision++); widget.changed(); }, icon: const Icon(Icons.add_card_outlined), label: const Text('Catat dividen / kupon')),
          const SizedBox(height: 12), const Text('Riwayat pendapatan', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          if (income.isEmpty) const Text('Belum ada dividen atau kupon.'),
          ...income.map((i) => incomeHistoryTile(context, id, i, () { if (mounted) setState(() => revision++); widget.changed(); })),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () async { await investmentExpenseDialog(context, id); if (mounted) setState(() => revision++); widget.changed(); }, icon: const Icon(Icons.receipt_long_outlined), label: const Text('Catat biaya administrasi / kustodian')),
          const SizedBox(height: 12), const Text('Riwayat biaya investasi', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          if (expenses.isEmpty) const Text('Belum ada biaya investasi.'),
          ...expenses.map((e) => expenseHistoryTile(context, id, e, () { if (mounted) setState(() => revision++); widget.changed(); })),
          const SizedBox(height: 12), const Text('Riwayat transaksi', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          if (rows.isEmpty) const Text('Belum ada transaksi beli atau jual.'),
          ...rows.map((r) { final buy = r['type'] == 'buy'; return Card(child: ListTile(
            leading: Icon(buy ? Icons.south_west : Icons.north_east, color: buy ? Colors.green : Colors.red),
            title: Text((buy ? 'Beli ' : 'Jual ') + r['units'].toString()),
            subtitle: Text(DateFormat('dd MMM yyyy').format(DateTime.parse(r['transaction_date'] as String)) + ' • ' + (r['note'] as String)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(rupiah((r['units'] as num) * (r['unit_price'] as num))),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  final transactionId = r['id'] as int;
                  if (v == 'edit') {
                    await transactionDialog(context, id, existing: r);
                  } else if (v == 'delete') {
                    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                      title: const Text('Hapus transaksi?'),
                      content: const Text('Transaksi ini akan dihapus. Riwayat setelahnya akan dihitung ulang.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
                        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
                      ],
                    ));
                    if (confirm == true) {
                      try {
                        await LocalDb.instance.deleteTransaction(id, transactionId);
                        if (mounted) setState(() => revision++);
                        widget.changed();
                      } catch (e) {
                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('ArgumentError: ', ''))));
                      }
                    }
                  }
                  if (v == 'edit' && mounted) { setState(() => revision++); widget.changed(); }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'delete', child: Text('Hapus')),
                ],
              ),
            ]),
          )); }),
          const SizedBox(height: 80),
        ]);
      }));
  }
}

Widget incomeHistoryTile(BuildContext context, int assetId, Map<String, Object?> row, VoidCallback changed) {
  final net = (row['gross_amount'] as num) - (row['tax'] as num);
  return Card(child: ListTile(
    title: Text(row['type'] == 'dividend' ? 'Dividen' : 'Kupon obligasi / SBN'),
    subtitle: Text('${DateFormat('dd MMM yyyy').format(DateTime.parse(row['received_date'] as String))} • Bruto ${rupiah(row['gross_amount'] as num)} • Pajak ${rupiah(row['tax'] as num)}'),
    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
      Text(rupiah(net)),
      PopupMenuButton<String>(
        onSelected: (value) async {
          if (value == 'edit') {
            await investmentIncomeDialog(context, assetId, existing: row);
          } else {
            final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
              title: const Text('Hapus pendapatan?'),
              content: const Text('Catatan pendapatan ini akan dihapus.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
              ],
            ));
            if (confirm == true) await LocalDb.instance.deleteInvestmentIncome(row['id'] as int, assetId);
          }
          changed();
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'edit', child: Text('Edit')),
          PopupMenuItem(value: 'delete', child: Text('Hapus')),
        ],
      ),
    ]),
  ));
}

Widget expenseHistoryTile(BuildContext context, int assetId, Map<String, Object?> row, VoidCallback changed) {
  final type = row['type'] as String;
  final title = type == 'admin' ? 'Administrasi' : type == 'custody' ? 'Kustodian' : type == 'tax' ? 'Pajak lainnya' : 'Biaya lainnya';
  return Card(child: ListTile(
    title: Text(title),
    subtitle: Text('${DateFormat('dd MMM yyyy').format(DateTime.parse(row['expense_date'] as String))} • ${row['note']}'),
    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
      Text('-${rupiah(row['amount'] as num)}'),
      PopupMenuButton<String>(
        onSelected: (value) async {
          if (value == 'edit') {
            await investmentExpenseDialog(context, assetId, existing: row);
          } else {
            final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
              title: const Text('Hapus biaya?'),
              content: const Text('Catatan biaya ini akan dihapus.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
              ],
            ));
            if (confirm == true) await LocalDb.instance.deleteInvestmentExpense(row['id'] as int, assetId);
          }
          changed();
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'edit', child: Text('Edit')),
          PopupMenuItem(value: 'delete', child: Text('Hapus')),
        ],
      ),
    ]),
  ));
}

Widget positionLine(String a, String b) => Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(children: [Expanded(child: Text(a)), Text(b, style: const TextStyle(fontWeight: FontWeight.w700))]));
Future<void> marketPriceDialog(BuildContext context, int assetId) async {
  final existing = await LocalDb.instance.marketPriceForAsset(assetId);
  final controller = TextEditingController(text: existing == null ? '' : NumberFormat.decimalPattern('id_ID').format((existing['unit_price'] as num).round()));
  final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: const Text('Perbarui harga pasar'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Masukkan harga per unit. Jika sudah ada transaksi beli/jual, nilai aset dihitung dari jumlah unit × harga ini.'),
      TextField(controller: controller, autofocus: true, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Harga per unit (Rp)')),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
      FilledButton(onPressed: () { if (parseNominal(controller.text) <= 0) { ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Harga harus lebih dari nol.'))); return; } Navigator.pop(ctx, true); }, child: const Text('Simpan')),
    ],
  ));
  if (ok == true) await LocalDb.instance.saveMarketPrice(assetId, parseNominal(controller.text).toDouble());
  controller.dispose();
}



Future<void> investmentExpenseDialog(BuildContext context, int assetId, {Map<String, Object?>? existing}) async {
  final editing = existing != null;
  final amount = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['amount'] as num).round()) : '');
  final note = TextEditingController(text: editing ? existing['note'] as String : '');
  DateTime expenseDate = editing ? DateTime.parse(existing['expense_date'] as String) : DateTime.now();
  String type = editing ? existing['type'] as String : 'admin';
  final form = GlobalKey<FormState>();
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
    title: Text(editing ? 'Edit biaya investasi' : 'Catat biaya investasi'),
    content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      DropdownButtonFormField<String>(value: type, decoration: const InputDecoration(labelText: 'Jenis biaya'), items: const [DropdownMenuItem(value: 'admin', child: Text('Administrasi')), DropdownMenuItem(value: 'custody', child: Text('Kustodian')), DropdownMenuItem(value: 'tax', child: Text('Pajak investasi lainnya')), DropdownMenuItem(value: 'other', child: Text('Lainnya'))], onChanged: (v) => setLocal(() => type = v ?? type)),
      OutlinedButton.icon(onPressed: () async { final selected = await showDatePicker(context: ctx, initialDate: expenseDate.isAfter(DateTime.now()) ? DateTime.now() : expenseDate, firstDate: DateTime(1900), lastDate: DateTime.now()); if (selected != null) setLocal(() => expenseDate = selected); }, icon: const Icon(Icons.calendar_today_outlined), label: Text('Tanggal biaya: ${DateFormat('dd MMM yyyy').format(expenseDate)}')),
      TextFormField(controller: amount, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Jumlah biaya (Rp)'), validator: (v) => parseNominal(v ?? '') <= 0 ? 'Jumlah biaya wajib lebih dari nol' : null),
      TextField(controller: note, decoration: const InputDecoration(labelText: 'Keterangan (opsional)')),
      const SizedBox(height: 6),
      const Text('Biaya ini dicatat terpisah dan tidak mengubah HPP. Jangan masukkan pajak dividen/kupon di sini karena sudah dicatat pada formulir pendapatan.', style: TextStyle(fontSize: 12)),
    ]))),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(ctx, true); }, child: const Text('Simpan'))],
  )));
  if (ok == true) {
    try {
      if (editing) await LocalDb.instance.updateInvestmentExpense(existing['id'] as int, assetId, type, parseNominal(amount.text).toDouble(), expenseDate, note: note.text.trim());
      else await LocalDb.instance.addInvestmentExpense(assetId, type, parseNominal(amount.text).toDouble(), expenseDate, note: note.text.trim());
    } catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('ArgumentError: ', '')))); }
  }
  amount.dispose(); note.dispose();
}

Future<void> investmentIncomeDialog(BuildContext context, int assetId, {Map<String, Object?>? existing}) async {
  final editing = existing != null;
  final gross = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['gross_amount'] as num).round()) : '');
  final tax = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['tax'] as num).round()) : '0');
  final note = TextEditingController(text: editing ? existing['note'] as String : '');
  DateTime receivedDate = editing ? DateTime.parse(existing['received_date'] as String) : DateTime.now();
  String type = editing ? existing['type'] as String : 'dividend';
  final form = GlobalKey<FormState>();
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
    title: Text(editing ? 'Edit pendapatan investasi' : 'Catat pendapatan investasi'),
    content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      SegmentedButton<String>(segments: const [ButtonSegment(value: 'dividend', label: Text('Dividen')), ButtonSegment(value: 'coupon', label: Text('Kupon'))], selected: {type}, onSelectionChanged: (v) => setLocal(() => type = v.first)),
      OutlinedButton.icon(onPressed: () async { final selected = await showDatePicker(context: ctx, initialDate: receivedDate.isAfter(DateTime.now()) ? DateTime.now() : receivedDate, firstDate: DateTime(1900), lastDate: DateTime.now()); if (selected != null) setLocal(() => receivedDate = selected); }, icon: const Icon(Icons.calendar_today_outlined), label: Text('Tanggal diterima: ${DateFormat('dd MMM yyyy').format(receivedDate)}')),
      TextFormField(controller: gross, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Jumlah bruto (Rp)'), validator: (v) => parseNominal(v ?? '') <= 0 ? 'Jumlah bruto wajib lebih dari nol' : null),
      TextFormField(controller: tax, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Pajak dipotong (Rp)'), validator: (v) => parseNominal(v ?? '') > parseNominal(gross.text) ? 'Pajak tidak boleh melebihi bruto' : null),
      TextField(controller: note, decoration: const InputDecoration(labelText: 'Catatan (opsional)')),
      const SizedBox(height: 6),
      const Text('Pendapatan bersih dihitung otomatis: bruto dikurangi pajak.', style: TextStyle(fontSize: 12)),
    ]))),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(ctx, true); }, child: const Text('Simpan'))],
  )));
  if (ok == true) {
    try {
      if (editing) {
        await LocalDb.instance.updateInvestmentIncome(existing['id'] as int, assetId, type, parseNominal(gross.text).toDouble(), parseNominal(tax.text).toDouble(), receivedDate, note: note.text.trim());
      } else {
        await LocalDb.instance.addInvestmentIncome(assetId, type, parseNominal(gross.text).toDouble(), parseNominal(tax.text).toDouble(), receivedDate, note: note.text.trim());
      }
    }
    catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('ArgumentError: ', '')))); }
  }
  gross.dispose(); tax.dispose(); note.dispose();
}

Future<void> transactionDialog(BuildContext context, int assetId, {Map<String, Object?>? existing}) async {
  final editing = existing != null;
  final units = TextEditingController(text: editing ? (existing['units'] as num).toString() : '');
  final price = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['unit_price'] as num).round()) : '');
  final fee = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['fee'] as num).round()) : '0');
  final note = TextEditingController(text: editing ? existing['note'] as String : '');
  DateTime transactionDate = editing ? DateTime.parse(existing['transaction_date'] as String) : DateTime.now();
  String type = editing ? existing['type'] as String : 'buy';
  final form = GlobalKey<FormState>();
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
    title: Text(editing ? 'Edit transaksi' : 'Catat transaksi'),
    content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      SegmentedButton<String>(segments: const [ButtonSegment(value: 'buy', label: Text('Beli')), ButtonSegment(value: 'sell', label: Text('Jual'))], selected: {type}, onSelectionChanged: (v) => setLocal(() => type = v.first)),
      OutlinedButton.icon(
        icon: const Icon(Icons.calendar_today_outlined),
        label: Text('Tanggal transaksi: ${DateFormat('dd MMM yyyy').format(transactionDate)}'),
        onPressed: () async {
          final selected = await showDatePicker(context: ctx, initialDate: transactionDate.isAfter(DateTime.now()) ? DateTime.now() : transactionDate, firstDate: DateTime(1900), lastDate: DateTime.now(), helpText: 'Pilih tanggal transaksi');
          if (selected != null) setLocal(() => transactionDate = DateTime(selected.year, selected.month, selected.day, transactionDate.hour, transactionDate.minute, transactionDate.second, transactionDate.millisecond, transactionDate.microsecond));
        },
      ),
      TextFormField(controller: units, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Jumlah unit'), validator: (v) => (double.tryParse((v ?? '').replaceAll(',', '.')) ?? 0) <= 0 ? 'Jumlah unit tidak valid' : null),
      TextFormField(controller: price, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Harga per unit (Rp)'), validator: (v) => parseNominal(v ?? '') <= 0 ? 'Harga wajib diisi' : null),
      TextField(controller: fee, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Biaya transaksi (Rp)')),
      TextField(controller: note, decoration: const InputDecoration(labelText: 'Catatan (opsional)')),
    ]))),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(ctx, true); }, child: const Text('Simpan'))],
  )));
  if (ok == true) {
    final tx = PortfolioTransaction(type: type, units: double.parse(units.text.replaceAll(',', '.')), unitPrice: parseNominal(price.text).toDouble(), fee: parseNominal(fee.text).toDouble(), date: transactionDate);
    try {
      if (editing) {
        await LocalDb.instance.updateTransaction(assetId, existing['id'] as int, tx, note: note.text.trim());
      } else {
        await LocalDb.instance.addTransaction(assetId, tx, note: note.text.trim());
      }
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('ArgumentError: ', ''))));
    }
  }
  units.dispose(); price.dispose(); fee.dispose(); note.dispose();
}


class CashFlowPage extends StatefulWidget {
  const CashFlowPage({super.key});
  @override State<CashFlowPage> createState() => _CashFlowPageState();
}
class _CashFlowPageState extends State<CashFlowPage> {
  int revision = 0;
  Future<void> openForm({Map<String, Object?>? existing}) async {
    await cashMovementDialog(context, existing: existing);
    if (mounted) setState(() => revision++);
  }
  @override Widget build(BuildContext context) => FutureBuilder<Map<String, Object?>>(
    key: ValueKey(revision),
    future: LocalDb.instance.cashReconciliation(),
    builder: (context, snapshot) {
      if (snapshot.hasError) return Center(child: Text('Gagal memuat arus kas: ${snapshot.error}'));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final r = snapshot.data!;
      final rows = r['movements'] as List<Map<String, Object?>>;
      final balance = (r['balance'] as num).toDouble();
      return Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(onPressed: () => openForm(), icon: const Icon(Icons.add), label: const Text('Catat kas masuk/keluar')),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), children: [
          const Text('Arus kas investasi', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('Rekonsiliasi kas berdasarkan saldo awal, setoran, penarikan, transaksi beli/jual, pendapatan, dan biaya.', style: TextStyle(color: Colors.grey.shade700)),
          const SizedBox(height: 12),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Estimasi saldo kas investasi', style: TextStyle(color: Colors.black54)),
            const SizedBox(height: 5),
            Text(rupiah(balance), style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800, color: balance >= 0 ? const Color(0xFF1769AA) : Colors.red)),
            const SizedBox(height: 6),
            const Text('Saldo ini dihitung dari seluruh riwayat yang dicatat. Cocokkan dengan saldo rekening/broker sebenarnya.', style: TextStyle(fontSize: 12)),
          ]))),
          if (balance < 0) const Card(color: Color(0xFFFFF1F0), child: Padding(padding: EdgeInsets.all(12), child: Text('Saldo kas terhitung negatif. Periksa apakah saldo awal atau setoran belum dicatat, atau cocokkan tanggal transaksi dan penarikan.', style: TextStyle(color: Color(0xFFB42318))))),
          const SizedBox(height: 10),
          Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
            positionLine('Saldo awal + setoran', rupiah(r['external_in'] as num)),
            positionLine('Penarikan', '-${rupiah(r['withdrawals'] as num)}'),
            const Divider(),
            positionLine('Pembelian + biaya', '-${rupiah(r['buy_out'] as num)}'),
            positionLine('Hasil penjualan bersih', rupiah(r['sell_in'] as num)),
            positionLine('Dividen & kupon bersih', rupiah(r['income_in'] as num)),
            positionLine('Biaya investasi', '-${rupiah(r['expenses_out'] as num)}'),
          ]))),
          const SizedBox(height: 14),
          const Text('Catatan saldo awal, setoran & penarikan', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          const Text('Catat saldo kas yang sudah tersedia saat mulai memakai Asetku sebagai Saldo awal satu kali. Setoran dan penarikan berikutnya dicatat terpisah.'),
          if (rows.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('Belum ada saldo awal, setoran, atau penarikan.'))),
          ...rows.map((row) {
            final type = row['type'] as String;
            final date = DateTime.tryParse(row['movement_date'] as String);
            final title = type == 'opening' ? 'Saldo awal' : type == 'deposit' ? 'Setoran dana' : 'Penarikan dana';
            final positive = type != 'withdrawal';
            return Card(child: ListTile(
              leading: Icon(positive ? Icons.south_west : Icons.north_east, color: positive ? Colors.green : Colors.red),
              title: Text(title),
              subtitle: Text('${date == null ? '-' : DateFormat('dd MMM yyyy').format(date)} • ${row['note']}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${positive ? '+' : '-'}${rupiah(row['amount'] as num)}'),
                PopupMenuButton<String>(onSelected: (v) async {
                  if (v == 'edit') await openForm(existing: row);
                  else {
                    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                      title: const Text('Hapus catatan kas?'),
                      content: const Text('Saldo kas akan dihitung ulang setelah catatan dihapus.'),
                      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus'))],
                    ));
                    if (yes == true) { await LocalDb.instance.deleteCashMovement(row['id'] as int); if (mounted) setState(() => revision++); }
                  }
                }, itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Edit')), PopupMenuItem(value: 'delete', child: Text('Hapus'))]),
              ]),
            ));
          }),
          const SizedBox(height: 12),
          const Card(child: Padding(padding: EdgeInsets.all(12), child: Text('Catatan: aset yang hanya dicatat sebagai nilai manual dan tidak memiliki transaksi beli/jual tidak mengubah saldo kas investasi. Jangan mencatat pembelian atau penjualan dua kali sebagai setoran/penarikan.'))),
        ]),
      );
    },
  );
}

Future<void> cashMovementDialog(BuildContext context, {Map<String, Object?>? existing}) async {
  final editing = existing != null;
  final amount = TextEditingController(text: editing ? NumberFormat.decimalPattern('id_ID').format((existing['amount'] as num).round()) : '');
  final note = TextEditingController(text: editing ? existing['note'] as String : '');
  DateTime date = editing ? DateTime.parse(existing['movement_date'] as String) : DateTime.now();
  String type = editing ? existing['type'] as String : 'deposit';
  final form = GlobalKey<FormState>();
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
    title: Text(editing ? 'Edit catatan kas' : 'Catat saldo awal / setoran / penarikan'),
    content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      DropdownButtonFormField<String>(value: type, decoration: const InputDecoration(labelText: 'Jenis arus kas'), items: const [
        DropdownMenuItem(value: 'opening', child: Text('Saldo awal (satu kali)')),
        DropdownMenuItem(value: 'deposit', child: Text('Setoran dana')),
        DropdownMenuItem(value: 'withdrawal', child: Text('Penarikan dana')),
      ], onChanged: (v) => setLocal(() => type = v ?? type)),
      OutlinedButton.icon(onPressed: () async { final selected = await showDatePicker(context: ctx, initialDate: date.isAfter(DateTime.now()) ? DateTime.now() : date, firstDate: DateTime(1900), lastDate: DateTime.now()); if (selected != null) setLocal(() => date = selected); }, icon: const Icon(Icons.calendar_today_outlined), label: Text('Tanggal: ${DateFormat('dd MMM yyyy').format(date)}')),
      TextFormField(controller: amount, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Nominal (Rp)'), validator: (v) => parseNominal(v ?? '') <= 0 ? 'Nominal harus lebih dari nol' : null),
      TextField(controller: note, decoration: const InputDecoration(labelText: 'Catatan (opsional)')),
      const SizedBox(height: 6),
      const Text('Pembelian, penjualan, pendapatan dan biaya dihitung otomatis dari catatan masing-masing.', style: TextStyle(fontSize: 12)),
    ]))),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(ctx, true); }, child: const Text('Simpan'))],
  )));
  if (ok == true) {
    try {
      if (editing) await LocalDb.instance.updateCashMovement(existing['id'] as int, type, parseNominal(amount.text).toDouble(), date, note: note.text.trim());
      else await LocalDb.instance.addCashMovement(type, parseNominal(amount.text).toDouble(), date, note: note.text.trim());
    } catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('ArgumentError: ', '')))); }
  }
  amount.dispose(); note.dispose();
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  void message(BuildContext context, String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> createBackup(BuildContext context) async {
    try {
      final data = await LocalDb.instance.exportBackup();
      final bytes = Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent('  ').convert(data)));
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Simpan backup Asetku',
        fileName: 'asetku_backup_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (path != null) message(context, 'Backup berhasil disimpan.');
    } catch (e) {
      message(context, 'Gagal membuat backup: $e');
    }
  }

  Future<void> restoreBackup(BuildContext context) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Pilih file backup Asetku',
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.single.bytes;
      if (bytes == null) throw const FormatException('File tidak dapat dibaca.');
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Struktur file backup tidak valid.');
      }
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Pulihkan backup?'),
          content: const Text('Data aset, utang, dan transaksi saat ini akan diganti dengan isi backup. Sebaiknya buat backup terbaru terlebih dahulu.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Pulihkan')),
          ],
        ),
      );
      if (confirm != true || !context.mounted) return;
      await LocalDb.instance.restoreBackup(decoded);
      if (context.mounted) message(context, 'Pemulihan data berhasil.');
    } catch (e) {
      if (context.mounted) message(context, 'Gagal memulihkan backup: $e');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    const Text('Pengaturan', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
    const SizedBox(height: 12),
    const Card(child: ListTile(leading: Icon(Icons.storage_outlined), title: Text('Database lokal'), subtitle: Text('Data tersimpan di perangkat menggunakan SQLite.'))),
    Card(child: ListTile(
      leading: const Icon(Icons.backup_outlined),
      title: const Text('Buat backup JSON'),
      subtitle: const Text('Simpan aset, utang, saldo nilai, dan riwayat transaksi ke file.'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => createBackup(context),
    )),
    Card(child: ListTile(
      leading: const Icon(Icons.restore_outlined),
      title: const Text('Pulihkan backup JSON'),
      subtitle: const Text('Impor file backup dan ganti data lokal setelah konfirmasi.'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => restoreBackup(context),
    )),
    const Card(child: ListTile(leading: Icon(Icons.cloud_off_outlined), title: Text('Mode offline'), subtitle: Text('Pencatatan tetap berjalan tanpa internet.'))),
    const Card(child: ListTile(leading: Icon(Icons.info_outline), title: Text('Tentang Asetku'), subtitle: Text('Gratis • Tanpa akun • Tanpa lisensi'))),
  ]);
}

Future<void> assetDialog(BuildContext context, VoidCallback changed, {Map<String, Object?>? existing}) async {
  final name = TextEditingController(text: existing?['name'] as String? ?? '');
  final cost = TextEditingController(text: existing == null ? '' : NumberFormat.decimalPattern('id_ID').format((existing['cost'] as num).round()));
  final value = TextEditingController(text: existing == null ? '' : NumberFormat.decimalPattern('id_ID').format((existing['value'] as num).round()));
  String category = existing?['category'] as String? ?? 'Kas & Simpanan';
  const categories = ['Emas', 'Saham', 'Reksadana', 'Obligasi & SBN', 'Crypto', 'Kas & Simpanan', 'Properti', 'Kendaraan', 'Aset Lainnya'];
  final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, localSet) => AlertDialog(
    title: Text(existing == null ? 'Tambah aset' : 'Edit aset'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama aset')),
      DropdownButtonFormField<String>(value: category, decoration: const InputDecoration(labelText: 'Kategori'), items: categories.map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(), onChanged: (v) => localSet(() => category = v ?? category)),
      TextField(controller: cost, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Total modal (Rp)')),
      TextField(controller: value, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Nilai saat ini (Rp)')),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
      FilledButton(onPressed: () {
        final modal = parseNominal(cost.text);
        final nilai = parseNominal(value.text);
        if (name.text.trim().isEmpty || nilai <= 0) {
          ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Nama dan nilai aset wajib diisi dengan benar.')));
          return;
        }
        if (modal < 0) return;
        Navigator.pop(ctx, true);
      }, child: const Text('Simpan')),
    ],
  )));
  if (ok == true) {
    final modal = parseNominal(cost.text).toDouble();
    final nilai = parseNominal(value.text).toDouble();
    if (existing == null) {
      await LocalDb.instance.addAsset(name.text.trim(), category, modal, nilai);
    } else {
      await LocalDb.instance.updateAsset(existing['id'] as int, name.text.trim(), category, modal, nilai);
    }
    changed();
  }
  name.dispose(); cost.dispose(); value.dispose();
}

Future<void> debtDialog(BuildContext context, VoidCallback changed, {Map<String, Object?>? existing}) async {
  final name = TextEditingController(text: existing?['name'] as String? ?? '');
  final amount = TextEditingController(text: existing == null ? '' : NumberFormat.decimalPattern('id_ID').format((existing['amount'] as num).round()));
  final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: Text(existing == null ? 'Tambah utang' : 'Edit utang'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama utang / kewajiban')),
      TextField(controller: amount, keyboardType: TextInputType.number, inputFormatters: [RupiahInputFormatter()], decoration: const InputDecoration(labelText: 'Jumlah (Rp)')),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
      FilledButton(onPressed: () {
        if (name.text.trim().isEmpty || parseNominal(amount.text) <= 0) {
          ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Nama dan jumlah utang wajib diisi dengan benar.')));
          return;
        }
        Navigator.pop(ctx, true);
      }, child: const Text('Simpan')),
    ],
  ));
  if (ok == true) {
    final nominal = parseNominal(amount.text).toDouble();
    if (existing == null) {
      await LocalDb.instance.addDebt(name.text.trim(), nominal);
    } else {
      await LocalDb.instance.updateDebt(existing['id'] as int, name.text.trim(), nominal);
    }
    changed();
  }
  name.dispose(); amount.dispose();
}
