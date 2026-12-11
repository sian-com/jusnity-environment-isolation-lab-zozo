-- 教材用の初期データ（solution 版・修正済み）。すべて架空のデータ。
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

-- 層3：シークレット保管庫に置かれていたスーパーユーザーの運用ロール lab_prod_ops は作らない（無効化）。
-- 本番 DB には、アプリ用のスーパーユーザーを置かない。

-- 開発環境のアプリが使うロール（スーパーユーザーではない）
CREATE ROLE lab_dev_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD 'lab_dev_app_demo_pw';
-- 層3：本番 DB には PUBLIC からの接続も開発ロールからの参照も許さない（複製作業の名残の権限を残さない）
REVOKE CONNECT ON DATABASE lab_prod FROM PUBLIC;
REVOKE ALL ON customers FROM PUBLIC;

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

-- 層4：本番の複製ではなく、本番と照合できない架空の開発用データだけを置く
--  - 本番の会員コード・ログイン名・郵便番号の列を持たない（開発用コード DV-xxxx だけ）
--  - 退会済み会員の行は持たない
CREATE TABLE dev_customers (
    dev_id            SERIAL PRIMARY KEY,
    dev_code          TEXT NOT NULL UNIQUE,
    masked_name       TEXT NOT NULL,
    masked_email      TEXT NOT NULL,
    member_status     TEXT NOT NULL CHECK (member_status = 'active'),
    registered_year   INTEGER NOT NULL,
    favorite_category TEXT NOT NULL
);

INSERT INTO dev_customers (dev_code, masked_name, masked_email, member_status, registered_year, favorite_category) VALUES
('DV-0001', '開発 用一', 'dev0001@dev.example.invalid', 'active', 2020, 'トップス'),
('DV-0002', '開発 用二', 'dev0002@dev.example.invalid', 'active', 2020, 'シューズ'),
('DV-0003', '開発 用三', 'dev0003@dev.example.invalid', 'active', 2020, 'バッグ'),
('DV-0004', '開発 用四', 'dev0004@dev.example.invalid', 'active', 2020, 'アウター');

-- 層3：開発 DB も PUBLIC からの接続を閉じ、開発ロールにだけ必要な参照権を付ける
REVOKE CONNECT ON DATABASE lab_dev FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_dev TO lab_dev_app;
GRANT SELECT ON dev_users, dev_customers TO lab_dev_app;
