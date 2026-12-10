-- Запрос №5 после оптимизации.
-- Изменения:
-- 1) частичные покрывающие индексы содержат только нужные строки;
-- 2) условие status='completed' перенесено из FILTER в WHERE;
-- 3) UNION и два последующих LEFT JOIN заменены одним FULL JOIN.

SET search_path TO transport_card;

CREATE INDEX IF NOT EXISTS ix_lab7_operation_completed_period
    ON e13_balance_operation (operation_at, card_id)
    INCLUDE (operation_type, amount)
    WHERE status = 'completed';

CREATE INDEX IF NOT EXISTS ix_lab7_appeal_period_card
    ON e14_appeal (created_at, card_id)
    INCLUDE (reason)
    WHERE card_id IS NOT NULL;

ANALYZE e13_balance_operation;
ANALYZE e14_appeal;
ANALYZE e2_card;

EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS)
WITH operation_months AS (
    SELECT
        operation.card_id,
        date_trunc('month', operation.operation_at) AS report_month,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'deposit'
        ), 0) AS deposit_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'withdrawal'
        ), 0) AS withdrawal_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'refund'
        ), 0) AS refund_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'adjustment'
        ), 0) AS adjustment_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'compensation'
        ), 0) AS compensation_amount
    FROM e13_balance_operation AS operation
    WHERE operation.status = 'completed'
      AND operation.operation_at >= TIMESTAMPTZ '2026-07-01 00:00:00+03'
      AND operation.operation_at <  TIMESTAMPTZ '2027-01-01 00:00:00+03'
    GROUP BY
        operation.card_id,
        date_trunc('month', operation.operation_at)
),
appeal_months AS (
    SELECT
        appeal.card_id,
        date_trunc('month', appeal.created_at) AS report_month,
        COUNT(*) FILTER (
            WHERE appeal.reason ILIKE '%ошиб%спис%'
               OR appeal.reason ILIKE '%incorrect%charg%'
        ) AS incorrect_charge_appeal_count
    FROM e14_appeal AS appeal
    WHERE appeal.card_id IS NOT NULL
      AND appeal.created_at >= TIMESTAMPTZ '2026-07-01 00:00:00+03'
      AND appeal.created_at <  TIMESTAMPTZ '2027-01-01 00:00:00+03'
    GROUP BY
        appeal.card_id,
        date_trunc('month', appeal.created_at)
),
monthly_balance AS (
    SELECT
        COALESCE(operation.card_id, appeal.card_id) AS card_id,
        COALESCE(operation.report_month, appeal.report_month)
            AS report_month,
        COALESCE(operation.deposit_amount, 0) AS deposit_amount,
        COALESCE(operation.withdrawal_amount, 0) AS withdrawal_amount,
        COALESCE(operation.refund_amount, 0) AS refund_amount,
        COALESCE(operation.adjustment_amount, 0) AS adjustment_amount,
        COALESCE(operation.compensation_amount, 0) AS compensation_amount,
        COALESCE(appeal.incorrect_charge_appeal_count, 0)
            AS incorrect_charge_appeal_count,
        COALESCE(operation.deposit_amount, 0)
            - COALESCE(operation.withdrawal_amount, 0)
            + COALESCE(operation.refund_amount, 0)
            + COALESCE(operation.adjustment_amount, 0)
            + COALESCE(operation.compensation_amount, 0)
            AS monthly_balance_change,
        ROUND(
            100.0 * COALESCE(operation.compensation_amount, 0)
            / NULLIF(COALESCE(operation.withdrawal_amount, 0), 0),
            2
        ) AS compensated_withdrawal_percentage
    FROM operation_months AS operation
    FULL JOIN appeal_months AS appeal
        ON appeal.card_id = operation.card_id
       AND appeal.report_month = operation.report_month
),
balance_dynamics AS (
    SELECT
        monthly.*,
        SUM(monthly.monthly_balance_change) OVER (
            PARTITION BY monthly.card_id
            ORDER BY monthly.report_month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS calculated_balance,
        LAG(monthly.monthly_balance_change) OVER (
            PARTITION BY monthly.card_id
            ORDER BY monthly.report_month
        ) AS previous_month_change
    FROM monthly_balance AS monthly
)
SELECT
    card.card_number,
    dynamics.*,
    dynamics.monthly_balance_change
        - dynamics.previous_month_change
        AS change_from_previous_month
FROM balance_dynamics AS dynamics
JOIN e2_card AS card
    ON card.card_id = dynamics.card_id
WHERE dynamics.calculated_balance < 0
   OR dynamics.compensation_amount
        > dynamics.withdrawal_amount * 0.10
ORDER BY dynamics.card_id, dynamics.report_month;

