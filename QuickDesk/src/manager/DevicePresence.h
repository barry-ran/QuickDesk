// Copyright 2026 QuickDesk Authors
#pragma once

#include <utility>

#include <QJsonArray>
#include <QJsonObject>
#include <QVariantList>

namespace quickdesk {

// HTTP lists have no server_rev. A local revision also fences equal-revision
// WebSocket snapshots, account switches and explicit HOST_OFFLINE responses.
class DevicePresence {
public:
    static constexpr qint64 openIntervalMs = 30000;
    static constexpr qint64 refreshIntervalMs = 60000;
    static constexpr qint64 trayIntervalMs = 90000;
    static constexpr qint64 staleIntervalMs = 120000;

    quint64 revision() const { return m_revision; }

    void reset()
    {
        ++m_revision;
        m_lastUpdate = -1;
        m_lastAttempt = -1;
        m_unknown = false;
    }

    bool due(qint64 now, qint64 interval) const
    {
        return m_lastUpdate < 0 || now - m_lastUpdate >= interval;
    }

    bool pollDue(qint64 now, bool viewsVisible) const
    {
        if (viewsVisible) {
            return due(now, refreshIntervalMs);
        }
        // Keep a tray session fresh without retrying on every timer tick during an outage.
        return due(now, trayIntervalMs) &&
               (m_lastAttempt < 0 || now - m_lastAttempt >= openIntervalMs);
    }

    void requestStarted(qint64 now) { m_lastAttempt = now; }

    void changed() { ++m_revision; }

    void confirmed(qint64 now)
    {
        changed();
        m_lastUpdate = now;
        m_unknown = false;
    }

    bool expire(qint64 now)
    {
        if (m_unknown || !due(now, staleIntervalMs)) {
            return false;
        }
        m_unknown = true;
        return true;
    }

    bool unknown() const { return m_unknown; }

    QVariantList visibleRows(const QVariantList& rows) const
    {
        if (!m_unknown) {
            return rows;
        }
        QVariantList result;
        result.reserve(rows.size());
        for (const auto& value : rows) {
            auto row = value.toMap();
            row.remove("online");
            row.remove("logged_in");
            row["presence_unknown"] = true;
            result.append(row);
        }
        return result;
    }

    bool applyList(quint64 requestRevision, const QJsonValue& items, qint64 now,
                   QVariantList& rows)
    {
        if (requestRevision != m_revision || !items.isArray()) {
            return false;
        }
        QVariantList next;
        const auto devices = items.toArray();
        next.reserve(devices.size());
        for (const auto& item : devices) {
            const auto obj = item.toObject();
            if (obj["device_id"].toString().isEmpty() || !obj["online"].isBool() ||
                !obj["logged_in"].isBool()) {
                return false;
            }
            next.append(obj.toVariantMap());
        }
        const bool notify = m_unknown || next != rows;
        rows = std::move(next);
        confirmed(now);
        return notify;
    }

    bool markOffline(const QString& id, quint64 attemptRevision, QVariantList& rows)
    {
        if (attemptRevision != m_revision) {
            return false;
        }
        for (auto& item : rows) {
            auto row = item.toMap();
            if (row.value("device_id").toString() == id) {
                row["online"] = false;
                row["logged_in"] = false;
                item = row;
                changed();
                return true;
            }
        }
        return false;
    }

private:
    quint64 m_revision = 1;
    qint64 m_lastUpdate = -1;
    qint64 m_lastAttempt = -1;
    bool m_unknown = false;
};

} // namespace quickdesk
