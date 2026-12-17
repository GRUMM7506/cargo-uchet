import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  static const fileName = 'cargo_uchet.db';
  static const version = 6;

  static Future<String> path() async => p.join(await getDatabasesPath(), fileName);

  static Future<Database> open() async {
    return openDatabase(
      await path(),
      version: version,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, v) async {
        await _createV1(db);
        await _upgradeTo2(db);
        await _upgradeTo3(db);
        await _upgradeTo4(db);
        await _upgradeTo5(db);
        await _upgradeTo6(db);
      },
      onUpgrade: (db, from, to) async {
        if (from < 2) await _upgradeTo2(db);
        if (from < 3) await _upgradeTo3(db);
        if (from < 4) await _upgradeTo4(db);
        if (from < 5) await _upgradeTo5(db);
        if (from < 6) await _upgradeTo6(db);
      },
    );
  }

  static Future<void> _createV1(Database db) async {
    await db.execute('''
      CREATE TABLE clients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT NOT NULL DEFAULT '',
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_id INTEGER NOT NULL REFERENCES clients(id) ON DELETE CASCADE,
        description TEXT NOT NULL DEFAULT '',
        weight_kg REAL,
        quantity INTEGER,
        amount_cents INTEGER NOT NULL,
        accepted_at TEXT NOT NULL,
        done_at TEXT,
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_id INTEGER NOT NULL REFERENCES clients(id) ON DELETE CASCADE,
        order_id INTEGER REFERENCES orders(id) ON DELETE SET NULL,
        amount_cents INTEGER NOT NULL,
        paid_at TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE expenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        category TEXT NOT NULL,
        amount_cents INTEGER NOT NULL,
        spent_at TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('CREATE INDEX idx_orders_client ON orders(client_id)');
    await db.execute('CREATE INDEX idx_payments_client ON payments(client_id)');
  }

  /// v2: тарифы (цена за кг / шт), трек-код, доплата, личная цена клиента, настройки.
  static Future<void> _upgradeTo2(Database db) async {
    await db.execute("ALTER TABLE orders ADD COLUMN pricing TEXT NOT NULL DEFAULT 'fixed'");
    await db.execute('ALTER TABLE orders ADD COLUMN rate_cents INTEGER');
    await db.execute('ALTER TABLE orders ADD COLUMN extra_cents INTEGER NOT NULL DEFAULT 0');
    await db.execute("ALTER TABLE orders ADD COLUMN code TEXT NOT NULL DEFAULT ''");
    await db.execute('ALTER TABLE clients ADD COLUMN rate_kg_cents INTEGER');
    await db.execute('CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
  }

  /// v3: залог, срок сдачи, фото у заказов и клиентов.
  /// (Поля веса и тарифов из v2 остаются в базе, но больше не используются.)
  static Future<void> _upgradeTo3(Database db) async {
    await db.execute('ALTER TABLE orders ADD COLUMN deposit_cents INTEGER NOT NULL DEFAULT 0');
    await db.execute('ALTER TABLE orders ADD COLUMN deposit_at TEXT');
    await db.execute('ALTER TABLE orders ADD COLUMN due_at TEXT');
    await db.execute('ALTER TABLE orders ADD COLUMN photo TEXT');
    await db.execute('ALTER TABLE clients ADD COLUMN photo TEXT');
  }

  /// v4: валюты у сумм и история курсов.
  static Future<void> _upgradeTo4(Database db) async {
    await db.execute("ALTER TABLE orders ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD'");
    await db.execute("ALTER TABLE payments ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD'");
    await db.execute('ALTER TABLE payments ADD COLUMN apply_currency TEXT');
    await db.execute('ALTER TABLE payments ADD COLUMN apply_cents INTEGER');
    await db.execute("ALTER TABLE expenses ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD'");
    await db.execute('''
      CREATE TABLE IF NOT EXISTS rates (
        date TEXT NOT NULL,
        code TEXT NOT NULL,
        per_usd REAL NOT NULL,
        manual INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (date, code)
      )''');
  }

  /// v5: личные вложения владельца в компанию.
  static Future<void> _upgradeTo5(Database db) async {
    await db.execute('ALTER TABLE expenses ADD COLUMN is_investment INTEGER NOT NULL DEFAULT 0');
  }

  /// v6: инвестиции владельца как отдельные записи, не расходы.
  static Future<void> _upgradeTo6(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS investments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        currency TEXT NOT NULL DEFAULT 'USD',
        amount_cents INTEGER NOT NULL,
        invested_at TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      INSERT INTO investments (currency, amount_cents, invested_at, note)
      SELECT currency, amount_cents, spent_at, note
      FROM expenses
      WHERE is_investment = 1
    ''');
    await db.execute('DELETE FROM expenses WHERE is_investment = 1');
  }

  /// Проверяет, что файл — наша база (для восстановления из копии).
  static Future<bool> isValidBackup(String filePath) async {
    Database? db;
    try {
      db = await openDatabase(filePath, readOnly: true, singleInstance: false);
      final rows = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final names = rows.map((r) => r['name']).toSet();
      final v = await db.getVersion();
      return v >= 1 && v <= version &&
          names.containsAll(['clients', 'orders', 'payments', 'expenses',
            if (v >= 6) 'investments']);
    } catch (_) {
      return false;
    } finally {
      await db?.close();
    }
  }
}
