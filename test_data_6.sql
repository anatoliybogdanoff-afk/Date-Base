-- Тестовые данные для ЛР6. Выполнять после 00 и 01.

BEGIN;
SET search_path TO transport_card;

INSERT INTO e1_card_owner (
    passport_data, full_name, phone_number, email
) VALUES (
    'LAB6-PASS-001', 'Тестовый владелец ЛР6', '+79990006601',
    'lab6.owner@example.ru'
)
ON CONFLICT (passport_data) DO NOTHING;

INSERT INTO e2_card (
    card_number, owner_id, issue_date, validity_period_days,
    current_balance, status
)
SELECT
    'LAB6-REGULAR', owner_id, DATE '2026-01-01', 1825,
    1000.00, 'active'
FROM e1_card_owner
WHERE passport_data = 'LAB6-PASS-001'
ON CONFLICT (card_number) DO NOTHING;

INSERT INTO e2_card (
    card_number, owner_id, issue_date, validity_period_days,
    current_balance, status
)
SELECT
    'LAB6-BENEFIT', owner_id, DATE '2026-01-01', 1825,
    1000.00, 'active'
FROM e1_card_owner
WHERE passport_data = 'LAB6-PASS-001'
ON CONFLICT (card_number) DO NOTHING;

INSERT INTO e4_benefit (
    owner_id, benefit_type, assignment_basis, start_date, end_date
)
SELECT
    owner_id, 'student', 'Тестовая льгота ЛР6',
    DATE '2026-01-01', DATE '2026-12-31'
FROM e1_card_owner AS owner
WHERE owner.passport_data = 'LAB6-PASS-001'
  AND NOT EXISTS (
      SELECT 1
      FROM e4_benefit AS benefit
      WHERE benefit.owner_id = owner.owner_id
        AND benefit.benefit_type = 'student'
        AND benefit.assignment_basis = 'Тестовая льгота ЛР6'
  );

INSERT INTO e5_tariff_product (
    product_name, trip_count, price, status,
    requires_benefit, required_benefit_type
) VALUES (
    'ЛР6: обычный тариф 10 поездок', 10, 700.00, 'active',
    FALSE, NULL
)
ON CONFLICT (product_name) DO NOTHING;

INSERT INTO e5_tariff_product (
    product_name, trip_count, price, status,
    requires_benefit, required_benefit_type
) VALUES (
    'ЛР6: студенческий тариф', 10, 0.00, 'active',
    TRUE, 'student'
)
ON CONFLICT (product_name) DO NOTHING;

INSERT INTO e6_card_product (
    card_id, tariff_product_id, activated_at, expires_at,
    remaining_trip_count, status
)
SELECT
    card.card_id,
    product.tariff_product_id,
    TIMESTAMPTZ '2026-01-01 00:00:00+03',
    TIMESTAMPTZ '2027-01-01 00:00:00+03',
    10,
    'active'
FROM e2_card AS card
CROSS JOIN e5_tariff_product AS product
WHERE card.card_number = 'LAB6-REGULAR'
  AND product.product_name = 'ЛР6: обычный тариф 10 поездок'
ON CONFLICT (card_id, tariff_product_id, activated_at) DO NOTHING;

INSERT INTO e6_card_product (
    card_id, tariff_product_id, activated_at, expires_at,
    remaining_trip_count, status
)
SELECT
    card.card_id,
    product.tariff_product_id,
    TIMESTAMPTZ '2026-01-01 00:00:00+03',
    TIMESTAMPTZ '2027-01-01 00:00:00+03',
    10,
    'active'
FROM e2_card AS card
CROSS JOIN e5_tariff_product AS product
WHERE card.card_number = 'LAB6-BENEFIT'
  AND product.product_name = 'ЛР6: студенческий тариф'
ON CONFLICT (card_id, tariff_product_id, activated_at) DO NOTHING;

-- Обычный тестовый тариф поддерживает правило «90 минут».
INSERT INTO e17_tariff_product_transfer_rule (
    tariff_product_id, transfer_rule_id, start_date, end_date
)
SELECT
    product.tariff_product_id,
    rule.transfer_rule_id,
    DATE '2026-01-01',
    NULL
FROM e5_tariff_product AS product
CROSS JOIN e11_transfer_rule AS rule
WHERE product.product_name = 'ЛР6: обычный тариф 10 поездок'
  AND rule.rule_name = '90 минут'
ON CONFLICT (tariff_product_id, transfer_rule_id) DO NOTHING;

COMMIT;
