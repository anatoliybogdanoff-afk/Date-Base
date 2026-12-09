-- Лабораторная работа 6.
-- Два триггера и две хранимые процедуры.

BEGIN;

SET search_path TO transport_card;

-- ============================================================
-- ТРИГГЕР 1. Контроль повторных валидаций
-- ============================================================

CREATE OR REPLACE FUNCTION trg_check_duplicate_validation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_existing e9_validation%ROWTYPE;
    v_lock_key BIGINT;
BEGIN
    -- Один и тот же идентификатор события нельзя одновременно
    -- обработать в двух сеансах. Транзакционная advisory-блокировка
    -- снимается автоматически при COMMIT или ROLLBACK.
    v_lock_key := hashtextextended(
        NEW.validator_id::TEXT || ':' || NEW.device_event_number::TEXT,
        0
    );
    PERFORM pg_advisory_xact_lock(v_lock_key);

    SELECT validation.*
    INTO v_existing
    FROM e9_validation AS validation
    WHERE validation.validator_id = NEW.validator_id
      AND validation.device_event_number = NEW.device_event_number
    ORDER BY validation.validation_id
    LIMIT 1;

    IF FOUND THEN
        IF v_existing.card_id IS NOT DISTINCT FROM NEW.card_id
           AND v_existing.card_product_id IS NOT DISTINCT FROM NEW.card_product_id
           AND v_existing.benefit_id IS NOT DISTINCT FROM NEW.benefit_id
           AND v_existing.result IS NOT DISTINCT FROM NEW.result
           AND v_existing.charged_amount IS NOT DISTINCT FROM NEW.charged_amount
           AND v_existing.validated_at IS NOT DISTINCT FROM NEW.validated_at THEN
            RAISE EXCEPTION USING
                ERRCODE = '23505',
                MESSAGE = format(
                    'Повторное событие валидатора: validator_id=%s, event_number=%s, validation_id=%s',
                    NEW.validator_id,
                    NEW.device_event_number,
                    v_existing.validation_id
                );
        ELSE
            RAISE EXCEPTION USING
                ERRCODE = '23505',
                MESSAGE = format(
                    'Конфликт содержимого события: validator_id=%s, event_number=%s, конфликтующая validation_id=%s',
                    NEW.validator_id,
                    NEW.device_event_number,
                    v_existing.validation_id
                );
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tr_e9_check_duplicate_validation ON e9_validation;

CREATE TRIGGER tr_e9_check_duplicate_validation
BEFORE INSERT ON e9_validation
FOR EACH ROW
EXECUTE FUNCTION trg_check_duplicate_validation();


-- ============================================================
-- ТРИГГЕР 2. Контроль использования льготных тарифов
-- ============================================================

CREATE OR REPLACE FUNCTION trg_check_benefit_tariff()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_owner_id BIGINT;
    v_requires_benefit BOOLEAN;
    v_required_benefit_type VARCHAR(50);
    v_product_status VARCHAR(20);
    v_card_product_status VARCHAR(20);
    v_activated_at TIMESTAMPTZ;
    v_expires_at TIMESTAMPTZ;
    v_benefit e4_benefit%ROWTYPE;
BEGIN
    -- Отклонённая валидация может не иметь выбранного продукта.
    IF NEW.card_product_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT
        card.owner_id,
        product.requires_benefit,
        product.required_benefit_type,
        product.status,
        card_product.status,
        card_product.activated_at,
        card_product.expires_at
    INTO
        v_owner_id,
        v_requires_benefit,
        v_required_benefit_type,
        v_product_status,
        v_card_product_status,
        v_activated_at,
        v_expires_at
    FROM e6_card_product AS card_product
    JOIN e5_tariff_product AS product
        ON product.tariff_product_id = card_product.tariff_product_id
    JOIN e2_card AS card
        ON card.card_id = card_product.card_id
    WHERE card_product.card_product_id = NEW.card_product_id
      AND card_product.card_id = NEW.card_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Тарифный продукт % не принадлежит карте %',
            NEW.card_product_id,
            NEW.card_id;
    END IF;

    -- Обычный тариф не требует проверки льготы.
    IF NOT v_requires_benefit THEN
        RETURN NEW;
    END IF;

    IF v_product_status <> 'active' THEN
        RAISE EXCEPTION
            'Льготный тарифный продукт архивирован или недействителен';
    END IF;

    IF v_card_product_status <> 'active' THEN
        RAISE EXCEPTION
            'Льготный продукт карты имеет статус %, требуется active',
            v_card_product_status;
    END IF;

    IF NEW.validated_at < v_activated_at THEN
        RAISE EXCEPTION
            'Тарифный продукт ещё не активирован на момент поездки';
    END IF;

    IF NEW.validated_at > v_expires_at THEN
        RAISE EXCEPTION
            'Срок действия тарифного продукта истёк на момент поездки';
    END IF;

    IF v_owner_id IS NULL THEN
        RAISE EXCEPTION
            'Льготный тариф нельзя использовать для карты без владельца';
    END IF;

    IF NEW.benefit_id IS NULL THEN
        RAISE EXCEPTION
            'Для льготного тарифа требуется льгота типа %',
            v_required_benefit_type;
    END IF;

    SELECT benefit.*
    INTO v_benefit
    FROM e4_benefit AS benefit
    WHERE benefit.benefit_id = NEW.benefit_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Льгота % не найдена', NEW.benefit_id;
    END IF;

    IF v_benefit.owner_id <> v_owner_id THEN
        RAISE EXCEPTION
            'Льгота % принадлежит другому владельцу',
            NEW.benefit_id;
    END IF;

    IF v_benefit.benefit_type <> v_required_benefit_type THEN
        RAISE EXCEPTION
            'Неверный тип льготы: требуется %, передан %',
            v_required_benefit_type,
            v_benefit.benefit_type;
    END IF;

    IF NEW.validated_at::DATE < v_benefit.start_date THEN
        RAISE EXCEPTION 'Льгота ещё не действует на момент поездки';
    END IF;

    IF v_benefit.end_date IS NOT NULL
       AND NEW.validated_at::DATE > v_benefit.end_date THEN
        RAISE EXCEPTION 'Срок действия льготы истёк на момент поездки';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tr_e9_check_benefit_tariff ON e9_validation;

CREATE TRIGGER tr_e9_check_benefit_tariff
BEFORE INSERT OR UPDATE OF card_id, card_product_id, benefit_id, validated_at
ON e9_validation
FOR EACH ROW
EXECUTE FUNCTION trg_check_benefit_tariff();


-- ============================================================
-- ПРОЦЕДУРА 1. Обработка пакета валидаций
--
-- Формат p_events:
-- [
--   {
--     "event_number": 101,
--     "card_number": "T0000000002",
--     "validated_at": "2026-12-01T10:00:00+03",
--     "received_at": "2026-12-01T10:00:05+03"
--   }
-- ]
-- ============================================================

CREATE OR REPLACE PROCEDURE proc_process_validation_batch(
    IN p_validator_id BIGINT,
    IN p_events JSONB,
    INOUT p_processed INTEGER DEFAULT 0,
    INOUT p_duplicates INTEGER DEFAULT 0,
    INOUT p_rejected INTEGER DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_event JSONB;
    v_validator_status VARCHAR(20);
BEGIN
    p_processed := 0;
    p_duplicates := 0;
    p_rejected := 0;

    IF jsonb_typeof(p_events) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'p_events должен быть JSON-массивом';
    END IF;

    SELECT status
    INTO v_validator_status
    FROM e8_validator
    WHERE validator_id = p_validator_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Валидатор % не найден', p_validator_id;
    END IF;

    IF v_validator_status <> 'active' THEN
        RAISE EXCEPTION 'Валидатор % неактивен', p_validator_id;
    END IF;

    FOR v_event IN
        SELECT event.value
        FROM jsonb_array_elements(p_events) AS event(value)
    LOOP
        -- Блок EXCEPTION является под-транзакцией PL/pgSQL.
        -- Если один элемент пакета падает, его INSERT/UPDATE откатываются,
        -- а остальные события продолжают обрабатываться.
        DECLARE
            v_event_number BIGINT;
            v_card_number VARCHAR(20);
            v_validated_at TIMESTAMPTZ;
            v_received_at TIMESTAMPTZ;
            v_card_id BIGINT;
            v_owner_id BIGINT;
            v_balance NUMERIC(12, 2);
            v_card_status VARCHAR(20);
            v_card_product_id BIGINT;
            v_tariff_product_id BIGINT;
            v_price NUMERIC(12, 2);
            v_trip_count INTEGER;
            v_remaining_trip_count INTEGER;
            v_requires_benefit BOOLEAN;
            v_required_benefit_type VARCHAR(50);
            v_benefit_id BIGINT;
            v_fare NUMERIC(12, 2);
            v_validation_id BIGINT;
            v_operation_id BIGINT;
            v_existing_validation_id BIGINT;
            v_existing_card_id BIGINT;
            v_existing_validated_at TIMESTAMPTZ;
        BEGIN
                v_event_number := (v_event ->> 'event_number')::BIGINT;
                v_card_number := v_event ->> 'card_number';
                v_validated_at := (v_event ->> 'validated_at')::TIMESTAMPTZ;
                v_received_at := COALESCE(
                    (v_event ->> 'received_at')::TIMESTAMPTZ,
                    v_validated_at
                );

                IF v_event_number IS NULL OR v_event_number <= 0 THEN
                    RAISE EXCEPTION 'Некорректный event_number';
                END IF;

                IF v_card_number IS NULL OR btrim(v_card_number) = '' THEN
                    RAISE EXCEPTION 'Не указан card_number';
                END IF;

                IF v_received_at < v_validated_at THEN
                    RAISE EXCEPTION
                        'received_at не может быть раньше validated_at';
                END IF;

                PERFORM pg_advisory_xact_lock(
                    hashtextextended(
                        p_validator_id::TEXT || ':' || v_event_number::TEXT,
                        0
                    )
                );

                SELECT validation_id, card_id, validated_at
                INTO
                    v_existing_validation_id,
                    v_existing_card_id,
                    v_existing_validated_at
                FROM e9_validation
                WHERE validator_id = p_validator_id
                  AND device_event_number = v_event_number
                ORDER BY validation_id
                LIMIT 1;

                SELECT
                    card_id,
                    owner_id,
                    current_balance,
                    status
                INTO
                    v_card_id,
                    v_owner_id,
                    v_balance,
                    v_card_status
                FROM e2_card
                WHERE card_number = v_card_number
                FOR UPDATE;

                IF NOT FOUND THEN
                    RAISE EXCEPTION 'Карта % не найдена', v_card_number;
                END IF;

                IF v_existing_validation_id IS NOT NULL THEN
                    IF v_existing_card_id = v_card_id
                       AND v_existing_validated_at = v_validated_at THEN
                        p_duplicates := p_duplicates + 1;
                        CONTINUE;
                    END IF;

                    RAISE EXCEPTION
                        'Конфликт события %, существующая validation_id=%',
                        v_event_number,
                        v_existing_validation_id;
                END IF;

                IF v_card_status <> 'active' THEN
                    RAISE EXCEPTION
                        'Карта % имеет статус %, операция запрещена',
                        v_card_number,
                        v_card_status;
                END IF;

                SELECT
                    card_product.card_product_id,
                    product.tariff_product_id,
                    product.price,
                    product.trip_count,
                    card_product.remaining_trip_count,
                    product.requires_benefit,
                    product.required_benefit_type
                INTO
                    v_card_product_id,
                    v_tariff_product_id,
                    v_price,
                    v_trip_count,
                    v_remaining_trip_count,
                    v_requires_benefit,
                    v_required_benefit_type
                FROM e6_card_product AS card_product
                JOIN e5_tariff_product AS product
                    ON product.tariff_product_id = card_product.tariff_product_id
                WHERE card_product.card_id = v_card_id
                  AND product.status = 'active'
                  AND v_validated_at BETWEEN
                      card_product.activated_at AND card_product.expires_at
                  AND card_product.status = 'active'
                ORDER BY card_product.activated_at DESC,
                         card_product.card_product_id DESC
                LIMIT 1;

                IF NOT FOUND THEN
                    RAISE EXCEPTION
                        'Для карты % нет действующего тарифного продукта',
                        v_card_number;
                END IF;

                v_benefit_id := NULL;

                IF v_requires_benefit THEN
                    IF v_owner_id IS NULL THEN
                        RAISE EXCEPTION
                            'У карты % нет владельца для проверки льготы',
                            v_card_number;
                    END IF;

                    SELECT benefit_id
                    INTO v_benefit_id
                    FROM e4_benefit
                    WHERE owner_id = v_owner_id
                      AND benefit_type = v_required_benefit_type
                      AND v_validated_at::DATE >= start_date
                      AND (
                          end_date IS NULL
                          OR v_validated_at::DATE <= end_date
                      )
                    ORDER BY start_date DESC, benefit_id DESC
                    LIMIT 1;

                    IF NOT FOUND THEN
                        RAISE EXCEPTION
                            'Нет действующей льготы типа %',
                            v_required_benefit_type;
                    END IF;
                END IF;

                IF v_trip_count IS NOT NULL
                   AND COALESCE(v_remaining_trip_count, 0) <= 0 THEN
                    RAISE EXCEPTION 'Лимит поездок тарифного продукта исчерпан';
                END IF;

                v_fare := CASE
                    WHEN v_requires_benefit THEN 0
                    WHEN v_trip_count IS NULL THEN 0
                    ELSE ROUND(v_price / v_trip_count, 2)
                END;

                IF v_balance < v_fare THEN
                    INSERT INTO e9_validation (
                        card_id,
                        validator_id,
                        card_product_id,
                        benefit_id,
                        result,
                        charged_amount,
                        validated_at,
                        device_event_number,
                        received_at
                    ) VALUES (
                        v_card_id,
                        p_validator_id,
                        v_card_product_id,
                        v_benefit_id,
                        'rejected',
                        0,
                        v_validated_at,
                        v_event_number,
                        v_received_at
                    );

                    p_rejected := p_rejected + 1;
                    CONTINUE;
                END IF;

                INSERT INTO e9_validation (
                    card_id,
                    validator_id,
                    card_product_id,
                    benefit_id,
                    result,
                    charged_amount,
                    validated_at,
                    device_event_number,
                    received_at
                ) VALUES (
                    v_card_id,
                    p_validator_id,
                    v_card_product_id,
                    v_benefit_id,
                    'accepted',
                    v_fare,
                    v_validated_at,
                    v_event_number,
                    v_received_at
                )
                RETURNING validation_id INTO v_validation_id;

                INSERT INTO e10_trip (
                    card_id,
                    validation_id,
                    started_at,
                    ended_at,
                    base_fare
                ) VALUES (
                    v_card_id,
                    v_validation_id,
                    v_validated_at,
                    NULL,
                    v_fare
                );

                IF v_trip_count IS NOT NULL THEN
                    UPDATE e6_card_product
                    SET remaining_trip_count = remaining_trip_count - 1,
                        status = CASE
                            WHEN remaining_trip_count - 1 = 0 THEN 'used'
                            ELSE status
                        END
                    WHERE card_product_id = v_card_product_id;
                END IF;

                IF v_fare > 0 THEN
                    UPDATE e2_card
                    SET current_balance = current_balance - v_fare
                    WHERE card_id = v_card_id;

                    INSERT INTO e13_balance_operation (
                        card_id,
                        operation_type,
                        amount,
                        operation_at,
                        status,
                        source_scope,
                        source_key
                    ) VALUES (
                        v_card_id,
                        'withdrawal',
                        v_fare,
                        v_received_at,
                        'completed',
                        'validation',
                        format(
                            'validation:%s:%s',
                            p_validator_id,
                            v_event_number
                        )
                    )
                    RETURNING balance_operation_id INTO v_operation_id;

                    INSERT INTO e18_balance_withdrawal (
                        balance_operation_id,
                        validation_id
                    ) VALUES (
                        v_operation_id,
                        v_validation_id
                    );
                END IF;

                p_processed := p_processed + 1;
        EXCEPTION
            WHEN OTHERS THEN
                -- Изменения только текущего события откатываются.
                p_rejected := p_rejected + 1;
                RAISE NOTICE
                    'Событие отклонено: %, ошибка: %',
                    v_event,
                    SQLERRM;
        END;
    END LOOP;
END;
$$;


-- ============================================================
-- ПРОЦЕДУРА 2. Пересчёт пересадочных цепочек
-- Интервал задаётся как [p_period_start, p_period_end).
-- ============================================================

CREATE OR REPLACE PROCEDURE proc_recalculate_transfer_chains(
    IN p_card_id BIGINT,
    IN p_period_start TIMESTAMPTZ,
    IN p_period_end TIMESTAMPTZ,
    INOUT p_chain_count INTEGER DEFAULT 0,
    INOUT p_adjustment_amount NUMERIC(12, 2) DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_event RECORD;
    v_group RECORD;
    v_state lab6_transfer_recalc_state%ROWTYPE;
    v_group_no INTEGER := 0;
    v_current_rule_id BIGINT := NULL;
    v_chain_started_at TIMESTAMPTZ := NULL;
    v_current_max_minutes INTEGER := NULL;
    v_chain_id BIGINT;
    v_event_count INTEGER;
    v_composition_hash VARCHAR(32);
    v_original_amount NUMERIC(12, 2);
    v_recalculated_amount NUMERIC(12, 2);
    v_desired_correction NUMERIC(12, 2);
    v_previous_correction NUMERIC(12, 2) := 0;
    v_delta NUMERIC(12, 2);
    v_balance NUMERIC(12, 2);
    v_scope VARCHAR(200);
    v_source_key VARCHAR(250);
BEGIN
    p_chain_count := 0;
    p_adjustment_amount := 0;

    IF p_period_start IS NULL
       OR p_period_end IS NULL
       OR p_period_end <= p_period_start THEN
        RAISE EXCEPTION 'Некорректный временной интервал';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM e2_card
        WHERE card_id = p_card_id
    ) THEN
        RAISE EXCEPTION 'Карта % не найдена', p_card_id;
    END IF;

    -- Один пересчёт одной карты выполняется только одним сеансом.
    PERFORM pg_advisory_xact_lock(
        hashtextextended('lab6-transfer:' || p_card_id::TEXT, 0)
    );

    CREATE TEMP TABLE IF NOT EXISTS tmp_lab6_chain_member (
        group_no INTEGER NOT NULL,
        transfer_rule_id BIGINT,
        trip_id BIGINT NOT NULL,
        validation_id BIGINT NOT NULL,
        event_time TIMESTAMPTZ NOT NULL,
        charged_amount NUMERIC(12, 2) NOT NULL,
        base_fare NUMERIC(12, 2) NOT NULL,
        PRIMARY KEY (trip_id)
    ) ON COMMIT DROP;

    TRUNCATE tmp_lab6_chain_member;

    -- Сортировка идёт по validated_at, а не по received_at.
    -- Поэтому поздно поступившее событие попадёт в правильное место цепочки.
    FOR v_event IN
        SELECT
            trip.trip_id,
            validation.validation_id,
            validation.validated_at AS event_time,
            validation.charged_amount,
            trip.base_fare,
            applicable_rule.transfer_rule_id,
            applicable_rule.max_transfer_minutes
        FROM e9_validation AS validation
        JOIN e10_trip AS trip
            ON trip.validation_id = validation.validation_id
           AND trip.card_id = validation.card_id
        JOIN e6_card_product AS card_product
            ON card_product.card_product_id = validation.card_product_id
           AND card_product.card_id = validation.card_id
        JOIN e5_tariff_product AS product
            ON product.tariff_product_id = card_product.tariff_product_id
        JOIN e8_validator AS validator
            ON validator.validator_id = validation.validator_id
        JOIN e7_transport_object AS object
            ON object.transport_object_id = validator.transport_object_id
        LEFT JOIN LATERAL (
            SELECT
                rule.transfer_rule_id,
                rule.max_transfer_minutes
            FROM e17_tariff_product_transfer_rule AS relation
            JOIN e11_transfer_rule AS rule
                ON rule.transfer_rule_id = relation.transfer_rule_id
            WHERE relation.tariff_product_id = product.tariff_product_id
              AND validation.validated_at::DATE >= relation.start_date
              AND (
                  relation.end_date IS NULL
                  OR validation.validated_at::DATE <= relation.end_date
              )
              AND validation.validated_at >= rule.starts_at
              AND (
                  rule.ends_at IS NULL
                  OR validation.validated_at <= rule.ends_at
              )
              AND (
                  rule.allowed_object_type IS NULL
                  OR rule.allowed_object_type = object.object_type
              )
              AND (
                  rule.allowed_route_code IS NULL
                  OR rule.allowed_route_code = object.route_code
              )
            ORDER BY rule.max_transfer_minutes DESC,
                     rule.transfer_rule_id
            LIMIT 1
        ) AS applicable_rule ON TRUE
        WHERE validation.card_id = p_card_id
          AND validation.result = 'accepted'
          AND validation.validated_at >= p_period_start
          AND validation.validated_at < p_period_end
        ORDER BY validation.validated_at, validation.validation_id
    LOOP
        IF v_event.transfer_rule_id IS NULL THEN
            v_group_no := v_group_no + 1;
            v_current_rule_id := NULL;
            v_chain_started_at := NULL;
            v_current_max_minutes := NULL;
        ELSIF v_current_rule_id = v_event.transfer_rule_id
              AND v_chain_started_at IS NOT NULL
              AND v_event.event_time <= v_chain_started_at
                    + make_interval(mins => v_current_max_minutes) THEN
            -- Текущее событие остаётся в существующей цепочке.
            NULL;
        ELSE
            v_group_no := v_group_no + 1;
            v_current_rule_id := v_event.transfer_rule_id;
            v_chain_started_at := v_event.event_time;
            v_current_max_minutes := v_event.max_transfer_minutes;
        END IF;

        INSERT INTO tmp_lab6_chain_member (
            group_no,
            transfer_rule_id,
            trip_id,
            validation_id,
            event_time,
            charged_amount,
            base_fare
        ) VALUES (
            v_group_no,
            v_event.transfer_rule_id,
            v_event.trip_id,
            v_event.validation_id,
            v_event.event_time,
            v_event.charged_amount,
            v_event.base_fare
        );
    END LOOP;

    SELECT COUNT(*)
    INTO v_event_count
    FROM tmp_lab6_chain_member;

    IF v_event_count = 0 THEN
        RAISE EXCEPTION
            'За указанный период нет успешных валидаций с поездками';
    END IF;

    SELECT md5(
        string_agg(
            validation_id::TEXT || ':'
                || group_no::TEXT || ':'
                || COALESCE(transfer_rule_id::TEXT, '-'),
            ',' ORDER BY event_time, validation_id
        )
    )
    INTO v_composition_hash
    FROM tmp_lab6_chain_member;

    WITH ranked AS (
        SELECT
            member.*,
            COUNT(*) OVER (
                PARTITION BY member.group_no
            ) AS group_size,
            ROW_NUMBER() OVER (
                PARTITION BY member.group_no
                ORDER BY member.event_time, member.validation_id
            ) AS position_in_group
        FROM tmp_lab6_chain_member AS member
    )
    SELECT
        COALESCE(SUM(charged_amount), 0),
        COALESCE(SUM(
            CASE
                WHEN transfer_rule_id IS NOT NULL
                     AND group_size >= 2
                    THEN CASE
                        WHEN position_in_group = 1 THEN base_fare
                        ELSE 0
                    END
                ELSE base_fare
            END
        ), 0)
    INTO v_original_amount, v_recalculated_amount
    FROM ranked;

    v_desired_correction :=
        ROUND(v_original_amount - v_recalculated_amount, 2);

    SELECT state.*
    INTO v_state
    FROM lab6_transfer_recalc_state AS state
    WHERE state.card_id = p_card_id
      AND state.period_start = p_period_start
      AND state.period_end = p_period_end
    FOR UPDATE;

    IF FOUND THEN
        v_previous_correction := v_state.applied_correction;

        IF v_state.composition_hash = v_composition_hash
           AND v_state.applied_correction = v_desired_correction THEN
            SELECT COUNT(*)
            INTO p_chain_count
            FROM (
                SELECT group_no
                FROM tmp_lab6_chain_member
                WHERE transfer_rule_id IS NOT NULL
                GROUP BY group_no
                HAVING COUNT(*) >= 2
            ) AS ready_chains;

            p_adjustment_amount := 0;
            RETURN;
        END IF;
    END IF;

    -- Состав изменился: удаляем старые связи для затронутых поездок.
    DELETE FROM e12_transfer_chain AS chain
    WHERE chain.card_id = p_card_id
      AND EXISTS (
          SELECT 1
          FROM e12_transfer_chain_trip AS link
          JOIN tmp_lab6_chain_member AS member
              ON member.trip_id = link.trip_id
          WHERE link.transfer_chain_id = chain.transfer_chain_id
      );

    -- Формируем только настоящие цепочки из двух и более поездок.
    FOR v_group IN
        SELECT
            group_no,
            transfer_rule_id,
            MIN(event_time) AS started_at,
            MAX(event_time) AS ended_at,
            COUNT(*) AS trip_count
        FROM tmp_lab6_chain_member
        WHERE transfer_rule_id IS NOT NULL
        GROUP BY group_no, transfer_rule_id
        HAVING COUNT(*) >= 2
        ORDER BY group_no
    LOOP
        INSERT INTO e12_transfer_chain (
            card_id,
            transfer_rule_id,
            started_at,
            ended_at
        ) VALUES (
            p_card_id,
            v_group.transfer_rule_id,
            v_group.started_at,
            v_group.ended_at
        )
        RETURNING transfer_chain_id INTO v_chain_id;

        INSERT INTO e12_transfer_chain_trip (
            transfer_chain_id,
            trip_id,
            trip_order
        )
        SELECT
            v_chain_id,
            member.trip_id,
            (ROW_NUMBER() OVER (
                ORDER BY member.event_time, member.validation_id
            ))::SMALLINT
        FROM tmp_lab6_chain_member AS member
        WHERE member.group_no = v_group.group_no;

        p_chain_count := p_chain_count + 1;
    END LOOP;

    v_delta := ROUND(
        v_desired_correction - v_previous_correction,
        2
    );

    IF v_delta <> 0 THEN
        SELECT current_balance
        INTO v_balance
        FROM e2_card
        WHERE card_id = p_card_id
        FOR UPDATE;

        IF v_balance + v_delta < 0 THEN
            RAISE EXCEPTION
                'Недостаточно средств для отрицательной корректировки: balance=%, delta=%',
                v_balance,
                v_delta;
        END IF;

        v_scope := format(
            'transfer:%s:%s:%s',
            p_card_id,
            p_period_start,
            p_period_end
        );
        v_source_key := 'lab6:' || md5(
            v_scope || ':'
            || v_composition_hash || ':'
            || v_desired_correction::TEXT || ':'
            || v_previous_correction::TEXT
        );

        INSERT INTO e13_balance_operation (
            card_id,
            operation_type,
            amount,
            operation_at,
            status,
            source_scope,
            source_key
        ) VALUES (
            p_card_id,
            'adjustment',
            v_delta,
            now(),
            'completed',
            v_scope,
            v_source_key
        );

        UPDATE e2_card
        SET current_balance = current_balance + v_delta
        WHERE card_id = p_card_id;

        p_adjustment_amount := v_delta;
    END IF;

    INSERT INTO lab6_transfer_recalc_state (
        card_id,
        period_start,
        period_end,
        composition_hash,
        applied_correction,
        updated_at
    ) VALUES (
        p_card_id,
        p_period_start,
        p_period_end,
        v_composition_hash,
        v_desired_correction,
        now()
    )
    ON CONFLICT (card_id, period_start, period_end)
    DO UPDATE SET
        composition_hash = EXCLUDED.composition_hash,
        applied_correction = EXCLUDED.applied_correction,
        updated_at = EXCLUDED.updated_at;
END;
$$;

COMMIT;
