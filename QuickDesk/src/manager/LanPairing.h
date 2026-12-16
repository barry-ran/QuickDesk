// Copyright 2026 QuickDesk Authors
#pragma once

#include <QByteArray>
#include <QString>

namespace quickdesk::lan {

// Ephemeral private keys never leave CNG / Security.framework.
class PairKey final {
public:
    PairKey();
    ~PairKey();
    Q_DISABLE_COPY(PairKey)

    QString publicKey() const { return m_public; }
    QByteArray agree(const QString& peer) const;

private:
    void* m_key = nullptr;
    QString m_public;
};

bool validRole(const QString& role);
bool validDuration(int days);
bool hexString(const QString& value, int length);
QString commitment(const QString& device, const QString& nonce, const QString& clientPublic,
                   const QString& clientNonce, const QString& role, int days);

// A fresh object represents one preflight only. The approved role, duration,
// both public keys and both nonces are covered by the confirmation proofs.
class Proofs final {
public:
    bool exchange(const QByteArray& shared, const QString& committed,
                  const QString& serverPublic, const QString& serverNonce);
    bool reconnect(const QString& secret, const QString& device, const QString& nonce,
                   const QString& id, const QString& clientNonce, const QString& role);
    QString value(const QString& label) const;
    bool verify(const QString& label, const QString& received) const;
    QString code() const;
    QString sas() const;

private:
    QByteArray m_key;
    QByteArray m_transcript;
    bool m_pairing = false;
};

} // namespace quickdesk::lan
