-- Запрос №5 из ЛР5: исходный вариант.

SET search_path TO transport_card;

EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS)
WITH operation_months AS (
    SELECT
        operation.card_id,
        date_trunc('month', operation.operation_at) AS report_month,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'deposit'
              AND operation.status = 'completed'
        ), 0) AS deposit_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'withdrawal'
              AND operation.status = 'completed'
        ), 0) AS withdrawal_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'refund'
              AND operation.status = 'completed'
        ), 0) AS refund_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'adjustment'
              AND operation.status = 'completed'
        ), 0) AS adjustment_amount,
        COALESCE(SUM(operation.amount) FILTER (
            WHERE operation.operation_type = 'compensation'
              AND operation.status = 'completed'
        ), 0) AS compensation_amount
    FROM e13_balance_operation AS operation
    WHERE operation.operation_at >= TIMESTAMPTZ '2026-07-01 00:00:00+03'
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
card_months AS (
    SELECT card_id, report_month FROM operation_months
    UNION
    SELECT card_id, report_month FROM appeal_months
),
monthly_balance AS (
    SELECT
        month.card_id,
        month.report_month,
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
    FROM card_months AS month
    LEFT JOIN operation_months AS operation
        ON operation.card_id = month.card_id
       AND operation.report_month = month.report_month
    LEFT JOIN appeal_months AS appeal
        ON appeal.card_id = month.card_id
       AND appeal.report_month = month.report_month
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

