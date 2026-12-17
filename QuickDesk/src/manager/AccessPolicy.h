// Copyright 2026 QuickDesk Authors
#pragma once
#include <QDateTime>
#include <QJsonObject>
#include <QRegularExpression>

namespace quickdesk::access {

inline bool validDevice(const QString& id)
{
    static const QRegularExpression pattern(QStringLiteral("^[0-9]{9}$"));
    return pattern.match(id).hasMatch();
}

inline bool validRole(const QString& role)
{
    return role == "view" || role == "control" || role == "file";
}

inline bool validPassword(const QString& password)
{
    const int bytes = password.toUtf8().size();
    return bytes >= 10 && bytes <= 72 && !password.startsWith("QDI1-") &&
           !password.startsWith("QDL1-") && password.contains(QRegularExpression("\\p{L}")) &&
           password.contains(QRegularExpression("\\p{Nd}")) && !password.contains(QRegularExpression("\\p{Cc}"));
}

// Only an explicit incompatibility can select the legacy account path.
// Never infer an older server from a timeout, a negative grant or missing data.
enum class Support { Unknown, Legacy, Offline, Restricted, Ready };

inline Support support(int status, const QJsonObject& reply)
{
    if ((status == 404 || status == 405 || status == 501) && reply.value("code").toString().isEmpty()) {
        return Support::Legacy;
    }
    if (status != 200 || reply.value("version").toInt() != 2 || !reply.value("online").isBool()) {
        return Support::Unknown;
    }
    if (!reply.value("online").toBool()) {
        return Support::Offline;
    }
    if (reply.value("host_supported").toBool()) {
        return Support::Ready;
    }
    if (reply.value("legacy_host").toBool() && reply.value("access_code_enabled").toBool()) {
        return Support::Legacy;
    }
    return Support::Restricted;
}

// The previous desktop generation understood invitations but could not
// establish an owner proof. Keep account capability independent of roles.
inline bool legacyOwner(int status, const QJsonObject& reply)
{
    if (status == 200 && reply.contains("legacy_account")) {
        return reply.value("version").toInt() == 2 && reply.value("online").toBool() &&
               reply.value("access_code_enabled").toBool() && reply.value("legacy_account").toBool();
    }
    return support(status, reply) == Support::Legacy;
}

inline bool validGrant(const QJsonObject& result, const QString& role)
{
    static const QRegularExpression ticket(QStringLiteral("^QDI1-[a-f0-9]{26}$"));
    return validRole(role) && result.value("invite_role").toString() == role &&
           !result.value("signal_token").toString().isEmpty() &&
           ticket.match(result.value("session_code").toString()).hasMatch();
}

// The wall starts in preview even when a later explicit takeover is
// authorized. A files-only grant cannot supply pixels to the wall.
inline QString wallCeiling(const QString& role)
{
    return role == "control" || role == "view" ? role : QString();
}

inline bool canGrant(const QString& ceiling, const QString& requested)
{
    return validRole(requested) && (ceiling == "control" || ceiling == requested);
}

} // namespace quickdesk::access
