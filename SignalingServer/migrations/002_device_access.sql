-- 现有数据库升级。保留已配置的设备访问码，独立安全密码和人工确认默认未启用。
ALTER TABLE devices
    ADD COLUMN IF NOT EXISTS security_hash VARCHAR(128) NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS access_code_disabled BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS allow_requests BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS access_epoch VARCHAR(36) NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS verified_owner BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS access_upgraded BOOLEAN NOT NULL DEFAULT FALSE;

UPDATE devices SET access_upgraded = TRUE
WHERE verified_owner <> 0 OR security_hash <> '' OR access_code_disabled OR allow_requests;
