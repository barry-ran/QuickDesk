// Copyright 2026 QuickDesk Authors
#include "AccessPolicy.h"
#include "AccessVault.h"
#include <QtTest>
using namespace quickdesk::access;

class AccessTest : public QObject {
    Q_OBJECT
private slots:
    void noDowngrade()
    {
        for (int status : {0, 400, 401, 403, 409, 410, 429, 500, 503}) {
            QCOMPARE(support(status, {}), Support::Unknown);
        }
        for (int status : {404, 405, 501}) {
            QCOMPARE(support(status, {}), Support::Legacy);
        }
        QJsonObject caps{{"version", 2}, {"online", true}, {"host_supported", false}};
        QCOMPARE(support(200, caps), Support::Restricted);
        caps["access_code_enabled"] = true;
        QCOMPARE(support(200, caps), Support::Restricted);
        caps["legacy_host"] = true;
        QCOMPARE(support(200, caps), Support::Legacy);
        caps["host_supported"] = true;
        QCOMPARE(support(200, caps), Support::Ready);
        caps["online"] = false;
        QCOMPARE(support(200, caps), Support::Offline);
    }
    void proofAndRoles()
    {
        QJsonObject grant{{"session_code", "QDI1-01234567890123456789012345"},
                          {"invite_role", "view"}, {"signal_token", "local-fake"}};
        QVERIFY(validGrant(grant, "view"));
        QVERIFY(!validGrant(grant, "control"));
        grant["signal_token"] = "";
        QVERIFY(!validGrant(grant, "view"));
        QVERIFY(canGrant("control", "file"));
        QVERIFY(!canGrant("view", "file"));
        QVERIFY(!canGrant("file", "control"));
        QVERIFY(!canGrant("control", "unknown"));
    }
    void input()
    {
        QVERIFY(validDevice("123456789"));
        QVERIFY(!validDevice("../.."));
        QVERIFY(validPassword("sample-long-1"));
        QVERIFY(!validPassword("short1"));
        QVERIFY(!validPassword(QString(80, 'x') + "3"));
        QVERIFY(!validPassword("QDI1-fake-example-1"));
    }
    void scopes()
    {
        const QString a = vaultKey("a", 1, "123456789");
        QVERIFY(!a.contains("123456789"));
        QVERIFY(a != vaultKey("b", 1, "123456789"));
        QVERIFY(a != vaultKey("a", 2, "123456789"));
        QVERIFY(a != vaultKey("a", 1, "123456780"));
    }
};

QTEST_GUILESS_MAIN(AccessTest)
#include "access_test.moc"
