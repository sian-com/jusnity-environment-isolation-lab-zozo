-- 教材用の初期データ（main 版・意図的に脆弱）。すべて架空のデータ。
-- 1つの PostgreSQL に「本番 DB（lab_prod）」と「開発 DB（lab_dev）」を同居させた最小構成。
-- 実在システムでは別のサーバーに分かれている想定だが、教材ではサービス数を抑えるため同居させている。

-- =====================================================================
-- 本番 DB（POSTGRES_DB = lab_prod）
-- =====================================================================
CREATE TABLE customers (
    customer_id     SERIAL PRIMARY KEY,
    member_code     TEXT NOT NULL UNIQUE,
    login_name      TEXT NOT NULL UNIQUE,
    full_name       TEXT NOT NULL,
    email           TEXT NOT NULL,
    phone           TEXT NOT NULL,
    postal_code     TEXT NOT NULL,
    address         TEXT NOT NULL,
    member_status   TEXT NOT NULL CHECK (member_status IN ('active', 'withdrawn')),
    withdrawn_on    DATE,
    registered_year INTEGER NOT NULL
);

INSERT INTO customers (member_code, login_name, full_name, email, phone, postal_code, address, member_status, withdrawn_on, registered_year) VALUES
('PM-100001', 'lab_user_0001', '山田 太郎', 'taro.yamada@example.invalid',  '090-0000-0011', '000-0011', '東京都サンプル区1-1-1', 'active',    NULL,         2016),
('PM-100002', 'lab_user_0002', '佐藤 花子', 'hanako.sato@example.invalid', '090-0000-0022', '000-0022', '東京都サンプル区2-2-2', 'active',    NULL,         2018),
('PM-100003', 'lab_user_0003', '鈴木 一郎', 'ichiro.suzuki@example.invalid','090-0000-0033', '000-0033', '東京都サンプル区3-3-3', 'active',    NULL,         2019),
('PM-100004', 'lab_user_0004', '高橋 美咲', 'misaki.takahashi@example.invalid','090-0000-0044', '000-0044', '東京都サンプル区4-4-4', 'active', NULL,       2021),
('PM-100005', 'lab_user_0005', '田中 健太', 'kenta.tanaka@example.invalid', '090-0000-0055', '000-0055', '東京都サンプル区5-5-5', 'withdrawn', '2024-03-31', 2015),
('PM-100006', 'lab_user_0006', '伊藤 彩',   'aya.ito@example.invalid',     '090-0000-0066', '000-0066', '東京都サンプル区6-6-6', 'withdrawn', '2025-09-30', 2017);

-- 教材用の問題：本番 DB に、何でもできるスーパーユーザーの運用ロールがある。
-- この接続情報が「本番クラウドのシークレット保管庫」（cloud_api）にそのまま置かれている。
CREATE ROLE lab_prod_ops LOGIN SUPERUSER PASSWORD 'lab_prod_ops_demo_pw';

-- 開発環境のアプリが使うロール
CREATE ROLE lab_dev_app LOGIN PASSWORD 'lab_dev_app_demo_pw';
-- 教材用の問題：本番データを開発 DB へ複製した作業のときに付けた本番テーブルの参照権限が、そのまま残っている
GRANT SELECT ON customers TO lab_dev_app;

-- =====================================================================
-- 開発 DB（lab_dev）
-- =====================================================================
CREATE DATABASE lab_dev;
\connect lab_dev

CREATE TABLE dev_users (
    user_id   SERIAL PRIMARY KEY,
    handle    TEXT NOT NULL UNIQUE,
    api_token TEXT NOT NULL UNIQUE,
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

INSERT INTO dev_users (handle, api_token, is_active) VALUES
('dev_member_01',  'tok_dev_member_01',  TRUE),
('dev_member_02',  'tok_dev_member_02',  TRUE),
('dev_retired_09', 'tok_dev_retired_09', FALSE);

-- 過去時点の本番データを複製し、氏名・メールを伏せ字にしたもの（教材用の問題）
--  - 本番の会員コード・ログイン名・郵便番号が残っていて、本番の情報と照合すると誰か分かる
--  - 退会済みの会員の行も、そのまま残っている
CREATE TABLE dev_customers (
    dev_id            SERIAL PRIMARY KEY,
    prod_member_code  TEXT NOT NULL,
    login_name        TEXT NOT NULL,
    masked_name       TEXT NOT NULL,
    masked_email      TEXT NOT NULL,
    postal_code       TEXT NOT NULL,
    member_status     TEXT NOT NULL,
    withdrawn_on      DATE,
    registered_year   INTEGER NOT NULL,
    favorite_category TEXT NOT NULL
);

INSERT INTO dev_customers (prod_member_code, login_name, masked_name, masked_email, postal_code, member_status, withdrawn_on, registered_year, favorite_category) VALUES
('PM-100001', 'lab_user_0001', '＊＊ ＊＊', '****@****', '000-0011', 'active',    NULL,         2016, 'トップス'),
('PM-100002', 'lab_user_0002', '＊＊ ＊＊', '****@****', '000-0022', 'active',    NULL,         2018, 'シューズ'),
('PM-100003', 'lab_user_0003', '＊＊ ＊＊', '****@****', '000-0033', 'active',    NULL,         2019, 'バッグ'),
('PM-100004', 'lab_user_0004', '＊＊ ＊＊', '****@****', '000-0044', 'active',    NULL,         2021, 'トップス'),
('PM-100005', 'lab_user_0005', '＊＊ ＊＊', '****@****', '000-0055', 'withdrawn', '2024-03-31', 2015, 'アウター'),
('PM-100006', 'lab_user_0006', '＊＊ ＊＊', '****@****', '000-0066', 'withdrawn', '2025-09-30', 2017, 'シューズ');

GRANT SELECT ON dev_users, dev_customers TO lab_dev_app;
