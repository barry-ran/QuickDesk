// Copyright 2026 QuickDesk Authors
#ifndef QUICKDESK_MANAGER_LANVERIFIEDHANDOFF_H
#define QUICKDESK_MANAGER_LANVERIFIEDHANDOFF_H

#include <QDeadlineTimer>
#include <QString>
#include <utility>

namespace quickdesk {

// A controller-thread handoff, not the lifetime of the Host's LAN ticket.
class LanVerifiedHandoff final {
public:
    struct Connection {
        QString accessCode;
        QString signalToken;
        QString serverUrl;
    };

    void remember(const QString& deviceId, const QString& requestId, Connection connection,
                  qint64 lifetimeMs)
    {
        m_deviceId = deviceId;
        m_requestId = requestId;
        m_connection = std::move(connection);
        m_deadline = QDeadlineTimer(lifetimeMs, Qt::PreciseTimer);
    }

    Connection take(const QString& deviceId, const QString& requestId)
    {
        if (requestId.isEmpty() || m_requestId != requestId ||
            m_deviceId != deviceId || m_deadline.hasExpired()) {
            return {};
        }
        auto connection = std::move(m_connection);
        clear();
        return connection;
    }

    void clear() { *this = {}; }

    void clearIfCurrent(const QString& requestId)
    {
        if (m_requestId == requestId) clear();
    }

private:
    QString m_deviceId;
    QString m_requestId;
    Connection m_connection;
    QDeadlineTimer m_deadline;
};

} // namespace quickdesk
#endif
