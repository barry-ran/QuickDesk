// Copyright 2026 QuickDesk Authors
#pragma once
#include <QJsonObject>
#include <QString>
#include <functional>

namespace quickdesk::access {

// Use only on a worker thread. The opaque key binds the credential to a
// server, local account and remote device. The OS binds it to this user.
QString vaultKey(const QString& server, uint account, const QString& device);
QJsonObject readTrust(const QString& key);
bool writeTrust(const QString& key, const QJsonObject& credential);
bool forgetTrust(const QString& key);

// A copy of these operations can be passed safely to a vault worker.
struct TrustStore {
    std::function<QJsonObject(const QString&)> read = readTrust;
    std::function<bool(const QString&, const QJsonObject&)> write = writeTrust;
    std::function<bool(const QString&)> remove = forgetTrust;
};

} // namespace quickdesk::access
