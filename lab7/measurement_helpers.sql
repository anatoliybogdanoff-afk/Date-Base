-- Вспомогательные запросы для заполнения отчёта.

SET search_path TO transport_card;

-- Число строк и объём основных таблиц.
SELECT
    statistics.relname AS table_name,
    statistics.n_live_tup AS estimated_rows,
    pg_size_pretty(pg_relation_size(statistics.relid)) AS table_size,
    pg_size_pretty(pg_indexes_size(statistics.relid)) AS indexes_size,
    pg_size_pretty(pg_total_relation_size(statistics.relid)) AS total_size
FROM pg_stat_user_tables AS statistics
WHERE statistics.schemaname = 'transport_card'
  AND statistics.relname IN (
      'e9_validation',
      'e10_trip',
      'e12_transfer_chain',
      'e12_transfer_chain_trip',
      'e13_balance_operation',
      'e14_appeal'
  )
ORDER BY statistics.relname;

-- Какие индексы созданы для ЛР7 и сколько места они занимают.
SELECT
    index_name.relname AS index_name,
    table_name.relname AS table_name,
    pg_size_pretty(pg_relation_size(index_name.oid)) AS index_size,
    pg_get_indexdef(index_name.oid) AS index_definition
FROM pg_class AS index_name
JOIN pg_index AS index_data
    ON index_data.indexrelid = index_name.oid
JOIN pg_class AS table_name
    ON table_name.oid = index_data.indrelid
JOIN pg_namespace AS namespace
    ON namespace.oid = table_name.relnamespace
WHERE namespace.nspname = 'transport_card'
  AND index_name.relname LIKE 'ix_lab7_%'
ORDER BY index_name.relname;

-- Оценка актуальности статистики планировщика.
SELECT
    relname,
    last_analyze,
    last_autoanalyze,
    n_live_tup,
    n_dead_tup
FROM pg_stat_user_tables
WHERE schemaname = 'transport_card'
ORDER BY relname;

