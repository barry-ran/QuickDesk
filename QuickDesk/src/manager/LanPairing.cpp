// Copyright 2026 QuickDesk Authors
#include "LanPairing.h"

#include <QCryptographicHash>
#include <QMessageAuthenticationCode>
#include <QStringList>
#include <algorithm>

#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <bcrypt.h>
#elif defined(Q_OS_MACOS)
#include <Security/Security.h>
#endif

namespace quickdesk::lan {
namespace {

QByteArray hmac(const QByteArray& key, const QByteArray& data)
{
    return QMessageAuthenticationCode::hash(data, key, QCryptographicHash::Sha256);
}

#if defined(Q_OS_WIN)
class Provider final {
public:
    Provider()
    {
        if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&handle, BCRYPT_ECDH_P256_ALGORITHM,
                                                       nullptr, 0))) {
            handle = nullptr;
        }
    }
    ~Provider()
    {
        if (handle) {
            BCryptCloseAlgorithmProvider(handle, 0);
        }
    }
    BCRYPT_ALG_HANDLE handle = nullptr;
    Q_DISABLE_COPY(Provider)
};
#elif defined(Q_OS_MACOS)
CFDictionaryRef keyAttributes(bool publicKey)
{
    int bits = 256;
    auto size = CFNumberCreate(nullptr, kCFNumberIntType, &bits);
    const void* names[] = {kSecAttrKeyType, kSecAttrKeySizeInBits, kSecAttrKeyClass};
    const void* values[] = {kSecAttrKeyTypeECSECPrimeRandom, size, kSecAttrKeyClassPublic};
    auto attributes = CFDictionaryCreate(nullptr, names, values, publicKey ? 3 : 2,
                                         &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(size);
    return attributes;
}
#endif

} // namespace

PairKey::PairKey()
{
#if defined(Q_OS_WIN)
    Provider provider;
    if (!provider.handle ||
        !BCRYPT_SUCCESS(BCryptGenerateKeyPair(provider.handle, &m_key, 256, 0)) ||
        !BCRYPT_SUCCESS(BCryptFinalizeKeyPair(m_key, 0))) {
        return;
    }
    QByteArray blob(sizeof(BCRYPT_ECCKEY_BLOB) + 64, Qt::Uninitialized);
    ULONG bytes = 0;
    if (BCRYPT_SUCCESS(BCryptExportKey(m_key, nullptr, BCRYPT_ECCPUBLIC_BLOB,
                                       reinterpret_cast<PUCHAR>(blob.data()), ULONG(blob.size()),
                                       &bytes, 0)) && bytes == ULONG(blob.size())) {
        m_public = "04" + QString::fromLatin1(blob.right(64).toHex());
    }
#elif defined(Q_OS_MACOS)
    const auto attributes = keyAttributes(false);
    m_key = SecKeyCreateRandomKey(attributes, nullptr);
    CFRelease(attributes);
    if (m_key) {
        auto key = SecKeyCopyPublicKey(static_cast<SecKeyRef>(m_key));
        auto bytes = key ? SecKeyCopyExternalRepresentation(key, nullptr) : nullptr;
        if (bytes) {
            m_public = QString::fromLatin1(QByteArray::fromCFData(bytes).toHex());
            CFRelease(bytes);
        }
        if (key) {
            CFRelease(key);
        }
    }
#endif
}

PairKey::~PairKey()
{
    if (!m_key) {
        return;
    }
#if defined(Q_OS_WIN)
    BCryptDestroyKey(m_key);
#elif defined(Q_OS_MACOS)
    CFRelease(m_key);
#endif
}

QByteArray PairKey::agree(const QString& peer) const
{
    if (!m_key || m_public.isEmpty() || !hexString(peer, 130) ||
        !peer.startsWith("04") || peer == m_public) {
        return {};
    }
    QByteArray result;
#if defined(Q_OS_WIN)
    Provider provider;
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDH_PUBLIC_P256_MAGIC, 32};
    QByteArray blob(reinterpret_cast<const char*>(&header), sizeof(header));
    blob += QByteArray::fromHex(peer.mid(2).toLatin1());
    BCRYPT_KEY_HANDLE key = nullptr;
    if (!provider.handle || !BCRYPT_SUCCESS(BCryptImportKeyPair(
            provider.handle, nullptr, BCRYPT_ECCPUBLIC_BLOB, &key,
            reinterpret_cast<PUCHAR>(blob.data()), ULONG(blob.size()), 0))) {
        return {};
    }
    BCRYPT_SECRET_HANDLE shared = nullptr;
    if (BCRYPT_SUCCESS(BCryptSecretAgreement(m_key, key, &shared, 0))) {
        ULONG bytes = 0;
        result.resize(32);
        if (BCRYPT_SUCCESS(BCryptDeriveKey(shared, BCRYPT_KDF_RAW_SECRET, nullptr,
                                           reinterpret_cast<PUCHAR>(result.data()), 32, &bytes, 0))
            && bytes == 32) {
            // CNG returns the raw X coordinate little-endian. X9.63 uses big-endian.
            std::reverse(result.begin(), result.end());
        } else {
            result.clear();
        }
        BCryptDestroySecret(shared);
    }
    BCryptDestroyKey(key);
#elif defined(Q_OS_MACOS)
    auto blob = QByteArray::fromHex(peer.toLatin1()).toCFData();
    auto attributes = keyAttributes(true);
    auto key = SecKeyCreateWithData(blob, attributes, nullptr);
    CFRelease(attributes);
    CFRelease(blob);
    if (key) {
        auto parameters = CFDictionaryCreate(nullptr, nullptr, nullptr, 0, nullptr, nullptr);
        auto shared = SecKeyCopyKeyExchangeResult(static_cast<SecKeyRef>(m_key),
                                                 kSecKeyAlgorithmECDHKeyExchangeStandard,
                                                 key, parameters, nullptr);
        if (shared) {
            result = QByteArray::fromCFData(shared);
            CFRelease(shared);
        }
        CFRelease(parameters);
        CFRelease(key);
    }
#endif
    if (result.size() != 32 || result == QByteArray(32, '\0')) {
        return {};
    }
    return result;
}

bool validRole(const QString& role)
{
    return role == "view" || role == "file" || role == "control";
}

bool validDuration(int days)
{
    return days == 0 || days == 1 || days == 7 || days == 30;
}

bool hexString(const QString& value, int length)
{
    return value.size() == length && std::all_of(value.cbegin(), value.cend(), [](QChar c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
    });
}

QString commitment(const QString& device, const QString& nonce, const QString& clientPublic,
                   const QString& clientNonce, const QString& role, int days)
{
    return QStringList{"QD-LAN-PAIR/1", device, nonce, clientPublic, clientNonce,
                       role, QString::number(days)}.join('\n');
}

bool Proofs::exchange(const QByteArray& shared, const QString& committed,
                      const QString& serverPublic, const QString& serverNonce)
{
    if (shared.size() != 32 || !hexString(serverPublic, 130) || !hexString(serverNonce, 32)) {
        return false;
    }
    m_pairing = true;
    m_transcript = (committed + '\n' + serverPublic + '\n' + serverNonce).toUtf8();
    m_key = hmac(QCryptographicHash::hash(m_transcript, QCryptographicHash::Sha256), shared);
    return true;
}

bool Proofs::reconnect(const QString& secret, const QString& device, const QString& nonce,
                       const QString& id, const QString& clientNonce, const QString& role)
{
    if (!hexString(secret, 64) || !hexString(nonce, 32) || !hexString(id, 32) ||
        !hexString(clientNonce, 32) || !validRole(role)) {
        return false;
    }
    m_pairing = false;
    m_key = QByteArray::fromHex(secret.toLatin1());
    m_transcript = QStringList{"QD-LAN-TRUST/1", device, nonce, id, clientNonce, role}
                       .join('\n').toUtf8();
    return true;
}

QString Proofs::value(const QString& label) const
{
    if (m_key.isEmpty()) {
        return {};
    }
    auto data = label.toUtf8() + '\n' + m_transcript;
    if (m_pairing) {
        data.append('\x01');
    }
    return QString::fromLatin1(hmac(m_key, data).toHex());
}

bool Proofs::verify(const QString& label, const QString& received) const
{
    const auto expected = value(label);
    if (expected.size() != 64 || received.size() != expected.size()) {
        return false;
    }
    unsigned difference = 0;
    for (qsizetype i = 0; i < expected.size(); ++i) {
        difference |= expected.at(i).unicode() ^ received.at(i).unicode();
    }
    return difference == 0;
}

QString Proofs::code() const
{
    return "QDL1-" + value("session").left(32);
}

QString Proofs::sas() const
{
    return value("sas").left(10).toUpper();
}

} // namespace quickdesk::lan
