// Copyright 2026 QuickDesk Authors
#pragma once
#include <QDateTime>
#include <QHash>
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

// The server applies PUTs in arrival order. Keep one upload in flight and
// consult the host for its latest code when that upload finishes.
class AccessCodeSync {
public:
    enum class Result { Ignored, Changed, Failed, Synced };

    quint64 begin(const QString& deviceId, const QString& code)
    {
        if (deviceId.isEmpty() || code.isEmpty() ||
            (deviceId == m_deviceId && (m_uploading || code == m_code))) {
            return 0;
        }
        m_deviceId = deviceId;
        m_code = code;
        m_uploading = true;
        return ++m_request;
    }

    Result finish(quint64 request, const QString& deviceId, const QString& currentCode, bool success)
    {
        if (!m_uploading || request != m_request) {
            return Result::Ignored;
        }
        m_uploading = false;
        if (deviceId != m_deviceId || currentCode.isEmpty()) {
            reset();
            return Result::Ignored;
        }
        if (currentCode != m_code) {
            m_code.clear();
            return Result::Changed;
        }
        if (!success) {
            m_code.clear();
            return Result::Failed;
        }
        return Result::Synced;
    }

    // A restarted host can re-announce the same device while its previous
    // PUT is still pending. Reconfirm the code without allowing a second PUT.
    void hostReattached()
    {
        m_code.clear();
    }

    void reset()
    {
        m_uploading = false;
        m_deviceId.clear();
        m_code.clear();
    }

private:
    quint64 m_request = 0;
    bool m_uploading = false;
    QString m_deviceId;
    QString m_code;
};

// A renewal belongs to a single native connection, never to a device. Only
// the original request can be renewed, and only before its first auth_ok.
class PendingSignalRequests {
public:
    void remember(QJsonObject request)
    {
        const auto id = request.value("connectionId").toString();
        const auto code = request.value("accessCode").toString();
        const auto token = request.take("signalToken").toString();
        // Invitations and access grants share QDI1. LAN credentials must
        // never be submitted to the cloud access-code endpoint.
        if (id.isEmpty() || code.isEmpty() || token.isEmpty() || code.startsWith("QDI1-") ||
            code.startsWith("QDL1-") || code.startsWith("QDT1-") || token.startsWith("QDL1-")) {
            return;
        }
        m_requests.insert(id, request);
    }

    QJsonObject onState(const QString& id, const QString& state, const QString& error)
    {
        if (state == "failed" && error == "AUTH_INVALID") {
            return m_requests.take(id);
        }
        if (state == "connected" || state == "failed" || state == "disconnected") {
            remove(id);
        }
        return {};
    }

    void clear() { m_requests.clear(); }
    void remove(const QString& id) { m_requests.remove(id); }

private:
    QHash<QString, QJsonObject> m_requests;
};

inline QString signalVerificationError(int status, const QString& code)
{
    if (code == "SESSION_CHANGED" || code == "INVALID_CODE" || code == "ACCESS_CODE_DISABLED" ||
        code == "HOST_OFFLINE" || code == "PRESENCE_UNAVAILABLE" || code == "SERVICE_UNAVAILABLE" ||
        code == "RATE_LIMITED" || code == "TOO_MANY_ATTEMPTS" || code == "FORBIDDEN") {
        return code;
    }
    if (status == 0) {
        return QStringLiteral("NETWORK_ERROR");
    }
    if (status == 503) {
        return QStringLiteral("SERVICE_UNAVAILABLE");
    }
    return QStringLiteral("AUTH_INVALID");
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
