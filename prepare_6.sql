-- Лабораторная работа 6.
-- Подготовка схемы для триггеров и процедур.
-- Выполнять после lab4/sql/01_schema.sql и lab4/sql/02_initial_data.sql.

BEGIN;

SET search_path TO transport_card;

-- Поля номера события и времени поступления использовались в ЛР5.
-- IF NOT EXISTS позволяет запускать этот файл и после prepare_for_5.sql.
ALTER TABLE e9_validation
    ADD COLUMN IF NOT EXISTS device_event_number BIGINT,
    ADD COLUMN IF NOT EXISTS received_at TIMESTAMPTZ;

WITH numbered AS (
    SELECT
        validation_id,
        ROW_NUMBER() OVER (
            PARTITION BY validator_id
            ORDER BY validated_at, validation_id
        ) AS event_number
    FROM e9_validation
)
UPDATE e9_validation AS validation
SET
    device_event_number = numbered.event_number,
    received_at = validation.validated_at
FROM numbered
WHERE numbered.validation_id = validation.validation_id
  AND (
      validation.device_event_number IS NULL
      OR validation.received_at IS NULL
  );

ALTER TABLE e9_validation
    ALTER COLUMN device_event_number SET NOT NULL,
    ALTER COLUMN received_at SET NOT NULL,
    DROP CONSTRAINT IF EXISTS ck_e9_event_number,
    DROP CONSTRAINT IF EXISTS ck_e9_received_after_validation;

ALTER TABLE e9_validation
    ADD CONSTRAINT ck_e9_event_number
        CHECK (device_event_number > 0),
    ADD CONSTRAINT ck_e9_received_after_validation
        CHECK (received_at >= validated_at);

CREATE INDEX IF NOT EXISTS ix_e9_validator_event
    ON e9_validation (validator_id, device_event_number);

-- Базовая стоимость нужна для пересчёта стоимости пересадок.
ALTER TABLE e10_trip
    ADD COLUMN IF NOT EXISTS base_fare NUMERIC(12, 2);

UPDATE e10_trip AS trip
SET base_fare = validation.charged_amount
FROM e9_validation AS validation
WHERE validation.validation_id = trip.validation_id
  AND trip.base_fare IS NULL;

ALTER TABLE e10_trip
    ALTER COLUMN base_fare SET NOT NULL,
    DROP CONSTRAINT IF EXISTS ck_e10_base_fare;

ALTER TABLE e10_trip
    ADD CONSTRAINT ck_e10_base_fare CHECK (base_fare >= 0);

-- Признак льготного тарифа и требуемый вид льготы.
ALTER TABLE e5_tariff_product
    ADD COLUMN IF NOT EXISTS requires_benefit BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS required_benefit_type VARCHAR(50);

ALTER TABLE e5_tariff_product
    DROP CONSTRAINT IF EXISTS ck_e5_required_benefit_type;

ALTER TABLE e5_tariff_product
    ADD CONSTRAINT ck_e5_required_benefit_type CHECK (
        (requires_benefit = FALSE)
        OR (
            required_benefit_type IS NOT NULL
            AND btrim(required_benefit_type) <> ''
        )
    );

-- Дополнительные параметры правил пересадок из ЛР5.
ALTER TABLE e7_transport_object
    ADD COLUMN IF NOT EXISTS route_code VARCHAR(30);

UPDATE e7_transport_object
SET route_code = object_code
WHERE route_code IS NULL;

ALTER TABLE e7_transport_object
    ALTER COLUMN route_code SET NOT NULL;

ALTER TABLE e11_transfer_rule
    ADD COLUMN IF NOT EXISTS max_transfer_minutes INTEGER,
    ADD COLUMN IF NOT EXISTS allowed_object_type VARCHAR(50),
    ADD COLUMN IF NOT EXISTS allowed_route_code VARCHAR(30);

UPDATE e11_transfer_rule
SET max_transfer_minutes = 90
WHERE max_transfer_minutes IS NULL;

ALTER TABLE e11_transfer_rule
    ALTER COLUMN max_transfer_minutes SET NOT NULL,
    DROP CONSTRAINT IF EXISTS ck_e11_max_transfer_minutes;

ALTER TABLE e11_transfer_rule
    ADD CONSTRAINT ck_e11_max_transfer_minutes
        CHECK (max_transfer_minutes > 0);

-- Корректировка пересадок хранится отдельной операцией.
-- Для adjustment поле amount является знаковым:
-- положительное значение возвращает деньги, отрицательное списывает.
ALTER TABLE e13_balance_operation
    ADD COLUMN IF NOT EXISTS source_scope VARCHAR(200),
    ADD COLUMN IF NOT EXISTS source_key VARCHAR(250);

ALTER TABLE e13_balance_operation
    DROP CONSTRAINT IF EXISTS ck_e13_operation_type,
    DROP CONSTRAINT IF EXISTS ck_e13_operation_amount;

ALTER TABLE e13_balance_operation
    ADD CONSTRAINT ck_e13_operation_type CHECK (
        operation_type IN (
            'deposit',
            'withdrawal',
            'compensation',
            'refund',
            'adjustment'
        )
    ),
    ADD CONSTRAINT ck_e13_operation_amount CHECK (
        (operation_type = 'adjustment' AND amount <> 0)
        OR
        (operation_type <> 'adjustment' AND amount > 0)
    );

CREATE UNIQUE INDEX IF NOT EXISTS ux_e13_adjustment_source_key
    ON e13_balance_operation (source_key)
    WHERE operation_type = 'adjustment'
      AND source_key IS NOT NULL;

-- Состояние последнего пересчёта обеспечивает идемпотентность:
-- повторный вызов с теми же событиями ничего не создаёт.
CREATE TABLE IF NOT EXISTS lab6_transfer_recalc_state (
    card_id BIGINT NOT NULL,
    period_start TIMESTAMPTZ NOT NULL,
    period_end TIMESTAMPTZ NOT NULL,
    composition_hash VARCHAR(32) NOT NULL,
    applied_correction NUMERIC(12, 2) NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pk_lab6_transfer_recalc_state
        PRIMARY KEY (card_id, period_start, period_end),
    CONSTRAINT fk_lab6_transfer_recalc_card FOREIGN KEY (card_id)
        REFERENCES e2_card (card_id)
        ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT ck_lab6_transfer_recalc_period
        CHECK (period_end > period_start)
);

COMMIT;
