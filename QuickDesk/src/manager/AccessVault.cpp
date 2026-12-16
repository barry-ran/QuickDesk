// Copyright 2026 QuickDesk Authors
#include "AccessVault.h"
#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QMutex>
#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <wincred.h>
#elif defined(Q_OS_MACOS)
#include <Security/Security.h>
#endif

namespace quickdesk::access {
namespace {
QMutex vaultLock;
#if defined(Q_OS_MACOS)
struct KeychainItem {
    explicit KeychainItem(const QString& key)
    {
        query = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks,
                                           &kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(query, kSecAttrService, CFSTR("org.quickdesk.trusted-device"));
        auto account = key.toCFString();
        CFDictionarySetValue(query, kSecAttrAccount, account);
        CFRelease(account);
    }
    ~KeychainItem() { CFRelease(query); }
    Q_DISABLE_COPY(KeychainItem)
    CFMutableDictionaryRef query;
};
#endif
} // namespace

QString vaultKey(const QString& server, uint account, const QString& device)
{
    const auto data = QJsonDocument(QJsonArray{server, QString::number(account), device})
                          .toJson(QJsonDocument::Compact);
    return QStringLiteral("QuickDesk/Access/") +
           QString::fromLatin1(QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex());
}

QJsonObject readTrust(const QString& key)
{
    QMutexLocker locker(&vaultLock);
    QByteArray bytes;
#if defined(Q_OS_WIN)
    PCREDENTIALW entry = nullptr;
    if (CredReadW(reinterpret_cast<LPCWSTR>(key.utf16()), CRED_TYPE_GENERIC, 0, &entry)) {
        bytes = QByteArray(reinterpret_cast<const char*>(entry->CredentialBlob), entry->CredentialBlobSize);
        CredFree(entry);
    }
#elif defined(Q_OS_MACOS)
    KeychainItem item(key);
    CFDictionarySetValue(item.query, kSecReturnData, kCFBooleanTrue);
    CFTypeRef result = nullptr;
    if (SecItemCopyMatching(item.query, &result) == errSecSuccess && result) {
        bytes = QByteArray::fromCFData(static_cast<CFDataRef>(result));
        CFRelease(result);
    }
#endif
    return QJsonDocument::fromJson(bytes).object();
}

bool writeTrust(const QString& key, const QJsonObject& credential)
{
    if (credential.value("secret").toString().isEmpty() || credential.value("id").toString().isEmpty()) {
        return false;
    }
    QMutexLocker locker(&vaultLock);
    auto bytes = QJsonDocument(credential).toJson(QJsonDocument::Compact);
#if defined(Q_OS_WIN)
    auto target = key;
    CREDENTIALW entry{};
    entry.Type = CRED_TYPE_GENERIC;
    entry.TargetName = reinterpret_cast<LPWSTR>(target.data());
    entry.CredentialBlob = reinterpret_cast<LPBYTE>(bytes.data());
    entry.CredentialBlobSize = DWORD(bytes.size());
    entry.Persist = CRED_PERSIST_LOCAL_MACHINE;
    return CredWriteW(&entry, 0);
#elif defined(Q_OS_MACOS)
    KeychainItem item(key);
    auto data = bytes.toCFData();
    auto values = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks,
                                             &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(values, kSecValueData, data);
    OSStatus status = SecItemUpdate(item.query, values);
    if (status == errSecItemNotFound) {
        CFDictionarySetValue(item.query, kSecValueData, data);
        status = SecItemAdd(item.query, nullptr);
    }
    CFRelease(values);
    CFRelease(data);
    return status == errSecSuccess;
#else
    return false;
#endif
}

bool forgetTrust(const QString& key)
{
    QMutexLocker locker(&vaultLock);
#if defined(Q_OS_WIN)
    return CredDeleteW(reinterpret_cast<LPCWSTR>(key.utf16()), CRED_TYPE_GENERIC, 0) ||
           GetLastError() == ERROR_NOT_FOUND;
#elif defined(Q_OS_MACOS)
    KeychainItem item(key);
    const OSStatus result = SecItemDelete(item.query);
    return result == errSecSuccess || result == errSecItemNotFound;
#else
    return false;
#endif
}

} // namespace quickdesk::access
