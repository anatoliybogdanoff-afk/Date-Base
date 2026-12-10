-- Лабораторная работа 7.
-- Воспроизводимый набор данных для анализа планов выполнения.
-- Выполнять после файлов ЛР4 и ЛР5.

SET search_path TO transport_card;

BEGIN;

-- Возвращаем базу в исходное состояние перед повторным экспериментом.
-- Иначе «план до оптимизации» случайно использует индексы прошлого запуска.
DROP INDEX IF EXISTS ix_lab7_trip_started_cover;
DROP INDEX IF EXISTS ix_lab7_validation_join_cover;
DROP INDEX IF EXISTS ix_lab7_operation_completed_period;
DROP INDEX IF EXISTS ix_lab7_appeal_period_card;
DROP INDEX IF EXISTS ix_lab7_operation_at_demo;
DROP INDEX IF EXISTS ix_lab7_product_status_demo;

-- Старые продукты связываем с правилом «90 минут», если связь отсутствует.
INSERT INTO e17_tariff_product_transfer_rule (
    tariff_product_id,
    transfer_rule_id,
    start_date,
    end_date
)
SELECT
    product.tariff_product_id,
    rule.transfer_rule_id,
    DATE '2024-01-01',
    NULL
FROM e5_tariff_product AS product
CROSS JOIN e11_transfer_rule AS rule
WHERE rule.rule_name = '90 минут'
ON CONFLICT (tariff_product_id, transfer_rule_id) DO NOTHING;

-- Небольшая карта соответствия нужна, чтобы равномерно распределить
-- новые поездки по существующим картам и тарифным продуктам.
CREATE TEMP TABLE lab7_card_product_map ON COMMIT DROP AS
SELECT
    ROW_NUMBER() OVER (ORDER BY card_product.card_product_id) AS position_no,
    COUNT(*) OVER () AS position_count,
    card_product.card_product_id,
    card_product.card_id,
    card_product.tariff_product_id
FROM e6_card_product AS card_product;

-- Пользовательские триггеры из ЛР6 не нужны во время массовой
-- технической загрузки. Ограничения PK/FK при этом продолжают работать.
ALTER TABLE e9_validation DISABLE TRIGGER USER;

-- 200 000 успешных валидаций за период 2024–2027 гг.
-- Соседние события относятся к одной карте: затем они образуют цепочку.
INSERT INTO e9_validation (
    validation_id,
    card_id,
    validator_id,
    card_product_id,
    benefit_id,
    result,
    charged_amount,
    validated_at,
    device_event_number,
    received_at
) OVERRIDING SYSTEM VALUE
SELECT
    7000000 + event_no,
    map.card_id,
    1 + ((event_no - 1) % 4),
    map.card_product_id,
    NULL,
    'accepted',
    CASE WHEN event_no % 2 = 1 THEN 70.00 ELSE 0.00 END,
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + event_no * INTERVAL '8 minutes',
    7000000 + event_no,
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + event_no * INTERVAL '8 minutes'
        + INTERVAL '5 seconds'
FROM generate_series(1, 200000) AS series(event_no)
JOIN lab7_card_product_map AS map
  ON map.position_no = 1 + (((event_no - 1) / 2) % map.position_count)
ON CONFLICT (validation_id) DO NOTHING;

ALTER TABLE e9_validation ENABLE TRIGGER USER;

-- Для каждой принятой валидации создаётся поездка.
INSERT INTO e10_trip (
    trip_id,
    card_id,
    validation_id,
    started_at,
    ended_at,
    base_fare
) OVERRIDING SYSTEM VALUE
SELECT
    7100000 + event_no,
    map.card_id,
    7000000 + event_no,
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + event_no * INTERVAL '8 minutes',
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + event_no * INTERVAL '8 minutes'
        + INTERVAL '20 minutes',
    70.00
FROM generate_series(1, 200000) AS series(event_no)
JOIN lab7_card_product_map AS map
  ON map.position_no = 1 + (((event_no - 1) / 2) % map.position_count)
ON CONFLICT (trip_id) DO NOTHING;

-- Каждая пара соседних поездок образует пересадочную цепочку.
INSERT INTO e12_transfer_chain (
    transfer_chain_id,
    card_id,
    transfer_rule_id,
    started_at,
    ended_at
) OVERRIDING SYSTEM VALUE
SELECT
    7200000 + pair_no,
    map.card_id,
    rule.transfer_rule_id,
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + (pair_no * 2 - 1) * INTERVAL '8 minutes',
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + (pair_no * 2) * INTERVAL '8 minutes'
        + INTERVAL '20 minutes'
FROM generate_series(1, 100000) AS series(pair_no)
JOIN lab7_card_product_map AS map
  ON map.position_no = 1 + ((pair_no - 1) % map.position_count)
CROSS JOIN LATERAL (
    SELECT transfer_rule_id
    FROM e11_transfer_rule
    WHERE rule_name = '90 минут'
    LIMIT 1
) AS rule
ON CONFLICT (transfer_chain_id) DO NOTHING;

INSERT INTO e12_transfer_chain_trip (
    transfer_chain_id,
    trip_id,
    trip_order
)
SELECT
    7200000 + pair_no,
    7100000 + pair_no * 2 - 1,
    1
FROM generate_series(1, 100000) AS series(pair_no)
ON CONFLICT DO NOTHING;

INSERT INTO e12_transfer_chain_trip (
    transfer_chain_id,
    trip_id,
    trip_order
)
SELECT
    7200000 + pair_no,
    7100000 + pair_no * 2,
    2
FROM generate_series(1, 100000) AS series(pair_no)
ON CONFLICT DO NOTHING;

-- Карты и владельцы для финансовых операций и обращений.
CREATE TEMP TABLE lab7_card_map ON COMMIT DROP AS
SELECT
    ROW_NUMBER() OVER (ORDER BY card.card_id) AS position_no,
    COUNT(*) OVER () AS position_count,
    card.card_id,
    card.owner_id
FROM e2_card AS card
WHERE card.owner_id IS NOT NULL;

-- 300 000 финансовых операций. Большая часть завершена,
-- но есть pending/cancelled для проверки частичного индекса.
INSERT INTO e13_balance_operation (
    balance_operation_id,
    card_id,
    operation_type,
    amount,
    operation_at,
    status
) OVERRIDING SYSTEM VALUE
SELECT
    7300000 + operation_no,
    map.card_id,
    CASE operation_no % 5
        WHEN 0 THEN 'deposit'
        WHEN 1 THEN 'withdrawal'
        WHEN 2 THEN 'refund'
        WHEN 3 THEN 'adjustment'
        ELSE 'compensation'
    END,
    CASE operation_no % 6
        WHEN 0 THEN 50.00
        WHEN 1 THEN 70.00
        WHEN 2 THEN 100.00
        WHEN 3 THEN 300.00
        WHEN 4 THEN 500.00
        ELSE 1000.00
    END,
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + operation_no * INTERVAL '5 minutes',
    CASE
        WHEN operation_no % 33 = 0 THEN 'cancelled'
        WHEN operation_no % 20 = 0 THEN 'pending'
        ELSE 'completed'
    END
FROM generate_series(1, 300000) AS series(operation_no)
JOIN lab7_card_map AS map
  ON map.position_no = 1 + ((operation_no - 1) % map.position_count)
ON CONFLICT (balance_operation_id) DO NOTHING;

-- 50 000 обращений. Половина относится к ошибочным списаниям.
INSERT INTO e14_appeal (
    appeal_id,
    owner_id,
    card_id,
    operator_id,
    reason,
    status,
    created_at,
    resolved_at
) OVERRIDING SYSTEM VALUE
SELECT
    7400000 + appeal_no,
    map.owner_id,
    map.card_id,
    NULL,
    CASE
        WHEN appeal_no % 2 = 0
            THEN 'Ошибочное списание стоимости поездки'
        ELSE 'Не читается транспортная карта'
    END,
    'resolved',
    TIMESTAMPTZ '2024-01-01 00:00:00+03'
        + appeal_no * INTERVAL '30 minutes',
    TIMESTAMPTZ '2024-01-02 00:00:00+03'
        + appeal_no * INTERVAL '30 minutes'
FROM generate_series(1, 50000) AS series(appeal_no)
JOIN lab7_card_map AS map
  ON map.position_no = 1 + ((appeal_no - 1) % map.position_count)
ON CONFLICT (appeal_id) DO NOTHING;

-- После ручных identity-значений переводим последовательности вперёд.
SELECT setval(
    pg_get_serial_sequence('e9_validation', 'validation_id'),
    (SELECT MAX(validation_id) FROM e9_validation)
);
SELECT setval(
    pg_get_serial_sequence('e10_trip', 'trip_id'),
    (SELECT MAX(trip_id) FROM e10_trip)
);
SELECT setval(
    pg_get_serial_sequence('e12_transfer_chain', 'transfer_chain_id'),
    (SELECT MAX(transfer_chain_id) FROM e12_transfer_chain)
);
SELECT setval(
    pg_get_serial_sequence('e13_balance_operation', 'balance_operation_id'),
    (SELECT MAX(balance_operation_id) FROM e13_balance_operation)
);
SELECT setval(
    pg_get_serial_sequence('e14_appeal', 'appeal_id'),
    (SELECT MAX(appeal_id) FROM e14_appeal)
);

COMMIT;

ANALYZE;

-- Фактический объём данных для отчёта.
SELECT 'e9_validation' AS table_name, COUNT(*) AS row_count FROM e9_validation
UNION ALL
SELECT 'e10_trip', COUNT(*) FROM e10_trip
UNION ALL
SELECT 'e12_transfer_chain', COUNT(*) FROM e12_transfer_chain
UNION ALL
SELECT 'e12_transfer_chain_trip', COUNT(*) FROM e12_transfer_chain_trip
UNION ALL
SELECT 'e13_balance_operation', COUNT(*) FROM e13_balance_operation
UNION ALL
SELECT 'e14_appeal', COUNT(*) FROM e14_appeal
ORDER BY table_name;

