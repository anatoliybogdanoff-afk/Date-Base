-- Дополнительное задание: индекс существует, но планировщик его не использует.

SET search_path TO transport_card;

CREATE INDEX IF NOT EXISTS ix_lab7_operation_at_demo
    ON e13_balance_operation (operation_at);

ANALYZE e13_balance_operation;

-- Вариант 1: функция применена к индексированному столбцу.
-- Обычный B-tree хранит operation_at, но не date_trunc(operation_at),
-- поэтому условие несаргируемое и обычно получается Seq Scan.
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(amount)
FROM e13_balance_operation
WHERE date_trunc('month', operation_at)
    = TIMESTAMPTZ '2026-08-01 00:00:00+03';

-- Эквивалентное условие в виде диапазона. Теперь индекс пригоден.
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(amount)
FROM e13_balance_operation
WHERE operation_at >= TIMESTAMPTZ '2026-08-01 00:00:00+03'
  AND operation_at <  TIMESTAMPTZ '2026-09-01 00:00:00+03';

-- Вариант 2: индекс по маленькой таблице также может не использоваться.
-- Прочитать несколько страниц целиком дешевле, чем идти через индекс.
CREATE INDEX IF NOT EXISTS ix_lab7_product_status_demo
    ON e5_tariff_product (status);

ANALYZE e5_tariff_product;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM e5_tariff_product
WHERE status = 'active';

-- Демонстрационные индексы для основной оптимизации не нужны.
DROP INDEX IF EXISTS ix_lab7_operation_at_demo;
DROP INDEX IF EXISTS ix_lab7_product_status_demo;

