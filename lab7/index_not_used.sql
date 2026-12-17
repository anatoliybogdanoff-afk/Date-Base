
SET search_path TO transport_card;

CREATE INDEX IF NOT EXISTS ix_lab7_operation_at_demo
    ON e13_balance_operation (operation_at);

ANALYZE e13_balance_operation;

-- Функция применена к индексированному столбцу
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(amount)
FROM e13_balance_operation
WHERE date_trunc('month', operation_at)
    = TIMESTAMPTZ '2026-08-01 00:00:00+03';

-- Эквивалентное условие в виде диапазоне, теперь индекс пригоден
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(amount)
FROM e13_balance_operation
WHERE operation_at >= TIMESTAMPTZ '2026-08-01 00:00:00+03'
  AND operation_at <  TIMESTAMPTZ '2026-09-01 00:00:00+03';

-- Случай, когда индекс по маленькой таблице также может не использоваться
CREATE INDEX IF NOT EXISTS ix_lab7_product_status_demo
    ON e5_tariff_product (status);

ANALYZE e5_tariff_product;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM e5_tariff_product
WHERE status = 'active';

DROP INDEX IF EXISTS ix_lab7_operation_at_demo;
DROP INDEX IF EXISTS ix_lab7_product_status_demo;

