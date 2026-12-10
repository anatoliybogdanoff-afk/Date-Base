-- Запрос №3 после оптимизации.
-- Изменения:
-- 1) индекс начинается со started_at, по которому задан диапазон;
-- 2) из построчной части исключён лишний JOIN e5_tariff_product;
-- 3) product_name добавляется после агрегации;
-- 4) COUNT(DISTINCT trip_id) заменён COUNT(*), так как ограничения
--    схемы гарантируют не более одной строки на trip_id.

SET search_path TO transport_card;

CREATE INDEX IF NOT EXISTS ix_lab7_trip_started_cover
    ON e10_trip (started_at, validation_id)
    INCLUDE (trip_id, card_id, ended_at, base_fare);

CREATE INDEX IF NOT EXISTS ix_lab7_validation_join_cover
    ON e9_validation (validation_id, card_id)
    INCLUDE (card_product_id, validator_id, charged_amount);

ANALYZE e10_trip;
ANALYZE e9_validation;
ANALYZE e12_transfer_chain_trip;
ANALYZE e12_transfer_chain;

EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS)
WITH trip_details AS MATERIALIZED (
    SELECT
        card_product.tariff_product_id,
        date_trunc('month', trip.started_at) AS report_month,
        trip.trip_id,
        composition.transfer_chain_id,
        validation.charged_amount,
        trip.base_fare,
        CASE
            WHEN composition.transfer_chain_id IS NULL THEN FALSE
            WHEN relation.tariff_product_id IS NULL THEN FALSE
            WHEN trip.started_at < chain.started_at THEN FALSE
            WHEN chain.ended_at IS NOT NULL
                 AND trip.started_at > chain.ended_at THEN FALSE
            WHEN trip.started_at < rule.starts_at THEN FALSE
            WHEN rule.ends_at IS NOT NULL
                 AND trip.started_at > rule.ends_at THEN FALSE
            WHEN relation.start_date > trip.started_at::DATE THEN FALSE
            WHEN relation.end_date IS NOT NULL
                 AND relation.end_date < trip.started_at::DATE THEN FALSE
            WHEN COALESCE(chain.ended_at, trip.ended_at, trip.started_at)
                 > chain.started_at
                    + make_interval(mins => rule.max_transfer_minutes)
                THEN FALSE
            WHEN rule.allowed_object_type IS NOT NULL
                 AND object.object_type <> rule.allowed_object_type THEN FALSE
            WHEN rule.allowed_route_code IS NOT NULL
                 AND object.route_code <> rule.allowed_route_code THEN FALSE
            ELSE TRUE
        END AS valid_transfer
    FROM e10_trip AS trip
    JOIN e9_validation AS validation
        ON validation.validation_id = trip.validation_id
       AND validation.card_id = trip.card_id
    JOIN e6_card_product AS card_product
        ON card_product.card_product_id = validation.card_product_id
       AND card_product.card_id = validation.card_id
    JOIN e8_validator AS validator
        ON validator.validator_id = validation.validator_id
    JOIN e7_transport_object AS object
        ON object.transport_object_id = validator.transport_object_id
    LEFT JOIN e12_transfer_chain_trip AS composition
        ON composition.trip_id = trip.trip_id
    LEFT JOIN e12_transfer_chain AS chain
        ON chain.transfer_chain_id = composition.transfer_chain_id
    LEFT JOIN e11_transfer_rule AS rule
        ON rule.transfer_rule_id = chain.transfer_rule_id
    LEFT JOIN e17_tariff_product_transfer_rule AS relation
        ON relation.tariff_product_id = card_product.tariff_product_id
       AND relation.transfer_rule_id = chain.transfer_rule_id
    WHERE trip.started_at >= TIMESTAMPTZ '2026-07-01 00:00:00+03'
      AND trip.started_at <  TIMESTAMPTZ '2027-01-01 00:00:00+03'
),
monthly_trip_statistics AS (
    SELECT
        details.tariff_product_id,
        details.report_month,
        COUNT(*) AS trip_count,
        COALESCE(SUM(details.charged_amount), 0) AS charged_amount,
        COALESCE(SUM(GREATEST(
            details.base_fare - details.charged_amount,
            0
        )), 0) AS saved_amount,
        ROUND(
            100.0 * COUNT(*) FILTER (
                WHERE details.valid_transfer
            ) / NULLIF(COUNT(*), 0),
            2
        ) AS transfer_trip_percentage
    FROM trip_details AS details
    GROUP BY details.tariff_product_id, details.report_month
),
chain_details AS (
    SELECT
        details.tariff_product_id,
        MIN(details.report_month) AS report_month,
        details.transfer_chain_id,
        COUNT(*) AS validation_count,
        BOOL_AND(details.valid_transfer) AS valid_chain
    FROM trip_details AS details
    WHERE details.transfer_chain_id IS NOT NULL
    GROUP BY details.tariff_product_id, details.transfer_chain_id
),
monthly_chain_statistics AS (
    SELECT
        chain.tariff_product_id,
        chain.report_month,
        COUNT(*) FILTER (
            WHERE chain.valid_chain
        ) AS transfer_chain_count,
        ROUND(AVG(chain.validation_count) FILTER (
            WHERE chain.valid_chain
        ), 2) AS average_validations_in_chain
    FROM chain_details AS chain
    GROUP BY chain.tariff_product_id, chain.report_month
),
monthly_statistics AS (
    SELECT
        trips.tariff_product_id,
        product.product_name,
        trips.report_month,
        trips.trip_count,
        trips.charged_amount,
        trips.saved_amount,
        trips.transfer_trip_percentage,
        COALESCE(chains.transfer_chain_count, 0) AS transfer_chain_count,
        chains.average_validations_in_chain
    FROM monthly_trip_statistics AS trips
    JOIN e5_tariff_product AS product
        ON product.tariff_product_id = trips.tariff_product_id
    LEFT JOIN monthly_chain_statistics AS chains
        ON chains.tariff_product_id = trips.tariff_product_id
       AND chains.report_month = trips.report_month
),
with_previous_month AS (
    SELECT
        statistics.*,
        LAG(statistics.transfer_trip_percentage) OVER (
            PARTITION BY statistics.tariff_product_id
            ORDER BY statistics.report_month
        ) AS previous_transfer_trip_percentage
    FROM monthly_statistics AS statistics
)
SELECT
    previous.*,
    previous.transfer_trip_percentage
        - previous.previous_transfer_trip_percentage
        AS transfer_share_change,
    SUM(previous.saved_amount) OVER (
        PARTITION BY previous.tariff_product_id
        ORDER BY previous.report_month
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ) AS saved_amount_for_three_rows
FROM with_previous_month AS previous
ORDER BY previous.tariff_product_id, previous.report_month;

