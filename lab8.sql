--- Все приеры нкобходио выполнять в двух раздельных окнах, не везде я это отметила, но так и файл для меня был, но просто как инфа

CREATE SCHEMA IF NOT EXISTS lab8_demo;

CREATE TABLE IF NOT EXISTS lab8_demo.cards (
    id integer PRIMARY KEY,
    balance numeric(12,2) NOT NULL CHECK (balance >= 0)
);

CREATE TABLE IF NOT EXISTS lab8_demo.withdrawals (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    card_id integer NOT NULL REFERENCES lab8_demo.cards(id),
    amount numeric(12,2) NOT NULL CHECK (amount > 0)
);

DELETE FROM lab8_demo.withdrawals WHERE card_id IN (81001, 81002);
INSERT INTO lab8_demo.cards (id, balance) VALUES (81001, 100), (81002, 100)
ON CONFLICT (id) DO UPDATE SET balance = EXCLUDED.balance;

------создали тестовые данные




SELECT pg_backend_pid(), current_setting('transaction_isolation');

----гонка т1 чекаем баланс до спсиания
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM lab8_demo.cards WHERE id = 81001;

---гонка т2 - чекаем баланс до списания
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM lab8_demo.cards WHERE id = 81001;

-----записываем первое списание
UPDATE lab8_demo.cards SET balance = 20 WHERE id = 81001;
INSERT INTO lab8_demo.withdrawals (card_id, amount) VALUES (81001, 80);
COMMIT;

---записываем второе списание
UPDATE lab8_demo.cards SET balance = 20 WHERE id = 81001;
INSERT INTO lab8_demo.withdrawals (card_id, amount) VALUES (81001, 80);
COMMIT;

----проверка че получилось 
SELECT c.balance, COALESCE(SUM(w.amount), 0) AS total_withdrawals,
       COUNT(w.id) AS withdrawal_count
FROM lab8_demo.cards AS c
LEFT JOIN lab8_demo.withdrawals AS w ON w.card_id = c.id
WHERE c.id = 81001
GROUP BY c.id, c.balance;


----- сбрасываем старое 
DELETE FROM lab8_demo.withdrawals WHERE card_id = 81001;
UPDATE lab8_demo.cards SET balance = 100 WHERE id = 81001;
-----


---- второй экспериментик - FOR UPDATE - блочи строку карты чтобы вторая транза дождалась первой 
---блочим карточку
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

---пробуем заблочить ту же карту
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

-- выполним списание т1 
UPDATE lab8_demo.cards SET balance = balance - 80
WHERE id = 81001 AND balance >= 80;
INSERT INTO lab8_demo.withdrawals (card_id, amount) VALUES (81001, 80);
COMMIT;

-- t2  SELECT FOR UPDATe завершился

WITH changed AS (
    UPDATE lab8_demo.cards
    SET balance = balance - 80
    WHERE id = 81001 AND balance >= 80
    RETURNING id
)
INSERT INTO lab8_demo.withdrawals (card_id, amount)
SELECT id, 80 FROM changed
RETURNING id, card_id, amount;

COMMIT;

SELECT c.balance, COALESCE(SUM(w.amount), 0) AS total_withdrawals,
       COUNT(w.id) AS withdrawal_count
FROM lab8_demo.cards AS c
LEFT JOIN lab8_demo.withdrawals AS w ON w.card_id = c.id
WHERE c.id = 81001
GROUP BY c.id, c.balance;
---сборсик перед некст экспериментиком
DELETE FROM lab8_demo.withdrawals WHERE card_id = 81001;
UPDATE lab8_demo.cards SET balance = 100 WHERE id = 81001;

BEGIN ISOLATION LEVEL READ COMMITTED;
WITH changed AS (
    UPDATE lab8_demo.cards SET balance = balance - 80
    WHERE id = 81001 AND balance >= 80
    RETURNING id
)
INSERT INTO lab8_demo.withdrawals (card_id, amount)
SELECT id, 80 FROM changed
RETURNING id, card_id, amount;

BEGIN ISOLATION LEVEL READ COMMITTED;
WITH changed AS (
    UPDATE lab8_demo.cards SET balance = balance - 80
    WHERE id = 81001 AND balance >= 80
    RETURNING id
)
INSERT INTO lab8_demo.withdrawals (card_id, amount)
SELECT id, 80 FROM changed
RETURNING id, card_id, amount;

COMMIT;

COMMIT;

SELECT c.balance, COALESCE(SUM(w.amount), 0) AS total_withdrawals,
       COUNT(w.id) AS withdrawal_count
FROM lab8_demo.cards AS c
LEFT JOIN lab8_demo.withdrawals AS w ON w.card_id = c.id
WHERE c.id = 81001
GROUP BY c.id, c.balance;

BEGIN;
SELECT * FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

BEGIN;
SELECT * FROM lab8_demo.cards WHERE id = 81002 FOR UPDATE;

SELECT * FROM lab8_demo.cards WHERE id = 81002 FOR UPDATE;

SELECT * FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

ROLLBACK;

ROLLBACK;

BEGIN;
SELECT * FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

BEGIN;
SELECT * FROM lab8_demo.cards WHERE id = 81001 FOR UPDATE;

SELECT * FROM lab8_demo.cards WHERE id = 81002 FOR UPDATE;
COMMIT;

SELECT * FROM lab8_demo.cards WHERE id = 81002 FOR UPDATE;
COMMIT;
