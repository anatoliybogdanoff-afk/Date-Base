-- Позитивные, негативные и граничные тесты ЛР6.
SET search_path TO transport_card;

-- ==========================================================
-- ТРИГГЕР 1: повторные валидации
-- ==========================================================

-- Позитивный сценарий: новое событие успешно вставляется.
INSERT INTO e9_validation (
    card_id, validator_id, card_product_id, benefit_id,
    result, charged_amount, validated_at,
    device_event_number, received_at
)
SELECT
    card.card_id,
    1,
    card_product.card_product_id,
    NULL,
    'accepted',
    70.00,
    TIMESTAMPTZ '2026-11-30 09:00:00+03',
    910001,
    TIMESTAMPTZ '2026-11-30 09:00:05+03'
FROM e2_card AS card
JOIN e6_card_product AS card_product
    ON card_product.card_id = card.card_id
JOIN e5_tariff_product AS product
    ON product.tariff_product_id = card_product.tariff_product_id
WHERE card.card_number = 'LAB6-REGULAR'
  AND product.product_name = 'ЛР6: обычный тариф 10 поездок';

-- Негативный сценарий: точный повтор запрещается.
DO $$
BEGIN
    INSERT INTO e9_validation (
        card_id, validator_id, card_product_id, benefit_id,
        result, charged_amount, validated_at,
        device_event_number, received_at
    )
    SELECT
        card.card_id, 1, card_product.card_product_id, NULL,
        'accepted', 70.00,
        TIMESTAMPTZ '2026-11-30 09:00:00+03',
        910001,
        TIMESTAMPTZ '2026-11-30 09:00:05+03'
    FROM e2_card AS card
    JOIN e6_card_product AS card_product
        ON card_product.card_id = card.card_id
    JOIN e5_tariff_product AS product
        ON product.tariff_product_id = card_product.tariff_product_id
    WHERE card.card_number = 'LAB6-REGULAR'
      AND product.product_name = 'ЛР6: обычный тариф 10 поездок';

    RAISE EXCEPTION 'ТЕСТ НЕ ПРОЙДЕН: повтор был вставлен';
EXCEPTION
    WHEN unique_violation THEN
        RAISE NOTICE 'ТЕСТ ПРОЙДЕН: повторное событие отклонено: %', SQLERRM;
END;
$$;

-- Конфликт: тот же номер события, но другое содержимое.
DO $$
BEGIN
    INSERT INTO e9_validation (
        card_id, validator_id, card_product_id, benefit_id,
        result, charged_amount, validated_at,
        device_event_number, received_at
    )
    SELECT
        card.card_id, 1, card_product.card_product_id, NULL,
        'accepted', 55.00,
        TIMESTAMPTZ '2026-11-30 09:01:00+03',
        910001,
        TIMESTAMPTZ '2026-11-30 09:01:05+03'
    FROM e2_card AS card
    JOIN e6_card_product AS card_product
        ON card_product.card_id = card.card_id
    JOIN e5_tariff_product AS product
        ON product.tariff_product_id = card_product.tariff_product_id
    WHERE card.card_number = 'LAB6-REGULAR'
      AND product.product_name = 'ЛР6: обычный тариф 10 поездок';

    RAISE EXCEPTION 'ТЕСТ НЕ ПРОЙДЕН: конфликт был вставлен';
EXCEPTION
    WHEN unique_violation THEN
        RAISE NOTICE 'ТЕСТ ПРОЙДЕН: конфликт обнаружен: %', SQLERRM;
END;
$$;

-- Множественная вставка: разные номера событий проходят вместе.
INSERT INTO e9_validation (
    card_id, validator_id, card_product_id, benefit_id,
    result, charged_amount, validated_at,
    device_event_number, received_at
)
SELECT
    card.card_id,
    1,
    card_product.card_product_id,
    NULL,
    'accepted',
    70.00,
    event_time,
    event_number,
    event_time + INTERVAL '5 seconds'
FROM e2_card AS card
JOIN e6_card_product AS card_product
    ON card_product.card_id = card.card_id
JOIN e5_tariff_product AS product
    ON product.tariff_product_id = card_product.tariff_product_id
CROSS JOIN (VALUES
    (910002::BIGINT, TIMESTAMPTZ '2026-11-30 09:10:00+03'),
    (910003::BIGINT, TIMESTAMPTZ '2026-11-30 09:20:00+03')
) AS events(event_number, event_time)
WHERE card.card_number = 'LAB6-REGULAR'
  AND product.product_name = 'ЛР6: обычный тариф 10 поездок';


-- ==========================================================
-- ТРИГГЕР 2: льготный тариф
-- ==========================================================

-- Позитивный сценарий: действующая студенческая льгота.
INSERT INTO e9_validation (
    card_id, validator_id, card_product_id, benefit_id,
    result, charged_amount, validated_at,
    device_event_number, received_at
)
SELECT
    card.card_id,
    1,
    card_product.card_product_id,
    benefit.benefit_id,
    'accepted',
    0,
    TIMESTAMPTZ '2026-06-01 10:00:00+03',
    920001,
    TIMESTAMPTZ '2026-06-01 10:00:05+03'
FROM e2_card AS card
JOIN e6_card_product AS card_product
    ON card_product.card_id = card.card_id
JOIN e5_tariff_product AS product
    ON product.tariff_product_id = card_product.tariff_product_id
JOIN e4_benefit AS benefit
    ON benefit.owner_id = card.owner_id
   AND benefit.benefit_type = 'student'
WHERE card.card_number = 'LAB6-BENEFIT'
  AND product.product_name = 'ЛР6: студенческий тариф';

-- Негативный сценарий: льготный тариф без benefit_id.
DO $$
BEGIN
    INSERT INTO e9_validation (
        card_id, validator_id, card_product_id, benefit_id,
        result, charged_amount, validated_at,
        device_event_number, received_at
    )
    SELECT
        card.card_id, 1, card_product.card_product_id, NULL,
        'accepted', 0,
        TIMESTAMPTZ '2026-06-01 11:00:00+03',
        920002,
        TIMESTAMPTZ '2026-06-01 11:00:05+03'
    FROM e2_card AS card
    JOIN e6_card_product AS card_product
        ON card_product.card_id = card.card_id
    JOIN e5_tariff_product AS product
        ON product.tariff_product_id = card_product.tariff_product_id
    WHERE card.card_number = 'LAB6-BENEFIT'
      AND product.product_name = 'ЛР6: студенческий тариф';

    RAISE EXCEPTION 'ТЕСТ НЕ ПРОЙДЕН: тариф принят без льготы';
EXCEPTION
    WHEN raise_exception THEN
        IF SQLERRM LIKE 'ТЕСТ НЕ ПРОЙДЕН:%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'ТЕСТ ПРОЙДЕН: операция без льготы отклонена: %', SQLERRM;
END;
$$;

-- Граница: последний день действия льготы ещё допустим.
INSERT INTO e9_validation (
    card_id, validator_id, card_product_id, benefit_id,
    result, charged_amount, validated_at,
    device_event_number, received_at
)
SELECT
    card.card_id,
    1,
    card_product.card_product_id,
    benefit.benefit_id,
    'accepted',
    0,
    TIMESTAMPTZ '2026-12-31 23:59:00+03',
    920003,
    TIMESTAMPTZ '2026-12-31 23:59:05+03'
FROM e2_card AS card
JOIN e6_card_product AS card_product
    ON card_product.card_id = card.card_id
JOIN e5_tariff_product AS product
    ON product.tariff_product_id = card_product.tariff_product_id
JOIN e4_benefit AS benefit
    ON benefit.owner_id = card.owner_id
   AND benefit.benefit_type = 'student'
WHERE card.card_number = 'LAB6-BENEFIT'
  AND product.product_name = 'ЛР6: студенческий тариф';


-- ==========================================================
-- ПРОЦЕДУРА 1: пакет валидаций
-- ==========================================================

CALL proc_process_validation_batch(
    1,
    '[
      {"event_number":930001,"card_number":"LAB6-REGULAR","validated_at":"2026-12-02T10:00:00+03","received_at":"2026-12-02T10:00:05+03"},
      {"event_number":930001,"card_number":"LAB6-REGULAR","validated_at":"2026-12-02T10:00:00+03","received_at":"2026-12-02T10:00:10+03"},
      {"event_number":930002,"card_number":"UNKNOWN-CARD","validated_at":"2026-12-02T10:10:00+03","received_at":"2026-12-02T10:10:05+03"},
      {"event_number":930003,"card_number":"LAB6-REGULAR","validated_at":"2026-12-02T10:40:00+03","received_at":"2026-12-02T10:40:05+03"},
      {"event_number":930004,"card_number":"LAB6-REGULAR","validated_at":"2026-12-02T12:30:00+03","received_at":"2026-12-02T12:30:05+03"}
    ]'::JSONB,
    0, 0, 0
);
-- Ожидается: processed=3, duplicates=1, rejected=1.

-- Негативный сценарий: неизвестный валидатор.
DO $$
DECLARE
    v_processed INTEGER := 0;
    v_duplicates INTEGER := 0;
    v_rejected INTEGER := 0;
BEGIN
    CALL proc_process_validation_batch(
        999999,
        '[]'::JSONB,
        v_processed,
        v_duplicates,
        v_rejected
    );
    RAISE EXCEPTION 'ТЕСТ НЕ ПРОЙДЕН: неизвестный валидатор принят';
EXCEPTION
    WHEN raise_exception THEN
        IF SQLERRM LIKE 'ТЕСТ НЕ ПРОЙДЕН:%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'ТЕСТ ПРОЙДЕН: неизвестный валидатор отклонён: %', SQLERRM;
END;
$$;


-- ==========================================================
-- ПРОЦЕДУРА 2: пересчёт цепочек
-- ==========================================================

DO $$
DECLARE
    v_card_id BIGINT;
    v_chain_count INTEGER := 0;
    v_adjustment NUMERIC(12, 2) := 0;
BEGIN
    SELECT card_id INTO v_card_id
    FROM e2_card
    WHERE card_number = 'LAB6-REGULAR';

    CALL proc_recalculate_transfer_chains(
        v_card_id,
        TIMESTAMPTZ '2026-12-02 00:00:00+03',
        TIMESTAMPTZ '2026-12-03 00:00:00+03',
        v_chain_count,
        v_adjustment
    );

    RAISE NOTICE 'Первый пересчёт: chains=%, adjustment=%',
        v_chain_count, v_adjustment;
END;
$$;
-- Ожидается: chains=1, adjustment=70.00.

-- Повторный вызов не создаёт ещё одну корректировку.
DO $$
DECLARE
    v_card_id BIGINT;
    v_chain_count INTEGER := 0;
    v_adjustment NUMERIC(12, 2) := 0;
BEGIN
    SELECT card_id INTO v_card_id
    FROM e2_card
    WHERE card_number = 'LAB6-REGULAR';

    CALL proc_recalculate_transfer_chains(
        v_card_id,
        TIMESTAMPTZ '2026-12-02 00:00:00+03',
        TIMESTAMPTZ '2026-12-03 00:00:00+03',
        v_chain_count,
        v_adjustment
    );

    RAISE NOTICE 'Повторный пересчёт: chains=%, adjustment=%',
        v_chain_count, v_adjustment;
END;
$$;
-- Ожидается: adjustment=0.00.

-- Поздно поступившее событие: validated_at=10:20, received_at=13:00.
CALL proc_process_validation_batch(
    1,
    '[
      {"event_number":930005,"card_number":"LAB6-REGULAR","validated_at":"2026-12-02T10:20:00+03","received_at":"2026-12-02T13:00:00+03"}
    ]'::JSONB,
    0, 0, 0
);

DO $$
DECLARE
    v_card_id BIGINT;
    v_chain_count INTEGER := 0;
    v_adjustment NUMERIC(12, 2) := 0;
BEGIN
    SELECT card_id INTO v_card_id
    FROM e2_card
    WHERE card_number = 'LAB6-REGULAR';

    CALL proc_recalculate_transfer_chains(
        v_card_id,
        TIMESTAMPTZ '2026-12-02 00:00:00+03',
        TIMESTAMPTZ '2026-12-03 00:00:00+03',
        v_chain_count,
        v_adjustment
    );

    RAISE NOTICE 'После позднего события: chains=%, adjustment=%',
        v_chain_count, v_adjustment;
END;
$$;
-- Ожидается: chains=1, новая adjustment=70.00.

-- Негативный сценарий: конец интервала раньше начала.
DO $$
DECLARE
    v_card_id BIGINT;
    v_chain_count INTEGER := 0;
    v_adjustment NUMERIC(12, 2) := 0;
BEGIN
    SELECT card_id INTO v_card_id
    FROM e2_card
    WHERE card_number = 'LAB6-REGULAR';

    CALL proc_recalculate_transfer_chains(
        v_card_id,
        TIMESTAMPTZ '2026-12-03 00:00:00+03',
        TIMESTAMPTZ '2026-12-02 00:00:00+03',
        v_chain_count,
        v_adjustment
    );
    RAISE EXCEPTION 'ТЕСТ НЕ ПРОЙДЕН: неверный интервал принят';
EXCEPTION
    WHEN raise_exception THEN
        IF SQLERRM LIKE 'ТЕСТ НЕ ПРОЙДЕН:%' THEN
            RAISE;
        END IF;
        RAISE NOTICE 'ТЕСТ ПРОЙДЕН: неверный интервал отклонён: %', SQLERRM;
END;
$$;

-- Итоговые данные для скриншотов отчёта.
SELECT
    validation.validation_id,
    validation.validator_id,
    validation.device_event_number,
    card.card_number,
    validation.result,
    validation.charged_amount,
    validation.validated_at,
    validation.received_at
FROM e9_validation AS validation
JOIN e2_card AS card ON card.card_id = validation.card_id
WHERE card.card_number LIKE 'LAB6-%'
ORDER BY validation.validated_at, validation.validation_id;

SELECT
    operation.balance_operation_id,
    card.card_number,
    operation.operation_type,
    operation.amount,
    operation.operation_at,
    operation.source_scope,
    operation.source_key
FROM e13_balance_operation AS operation
JOIN e2_card AS card ON card.card_id = operation.card_id
WHERE card.card_number LIKE 'LAB6-%'
ORDER BY operation.balance_operation_id;

SELECT
    chain.transfer_chain_id,
    chain.card_id,
    chain.transfer_rule_id,
    chain.started_at,
    chain.ended_at,
    link.trip_id,
    link.trip_order
FROM e12_transfer_chain AS chain
JOIN e12_transfer_chain_trip AS link
    ON link.transfer_chain_id = chain.transfer_chain_id
JOIN e2_card AS card ON card.card_id = chain.card_id
WHERE card.card_number = 'LAB6-REGULAR'
ORDER BY chain.transfer_chain_id, link.trip_order;
