#!/usr/bin/env python3
"""Compile and run selected production C++ bodies with deterministic Qt/IPC fakes.

This is a lifecycle behavior contract test, not a substitute for a Qt build or
live process/host regression. No application process or cloud connection runs.
"""
from pathlib import Path
import argparse
import subprocess
import tempfile

BASE = Path(__file__).resolve().parent


def repository_root():
    """Locate a checkout when installed at test/session-lifecycle/."""
    target = Path('QuickDesk/src/controller/MainController.cpp')
    for directory in (BASE, *BASE.parents):
        if (directory / target).is_file():
            return directory
    return None


def function(source: str, signature: str) -> str:
    start = source.index(signature)
    brace = source.index('{', start)
    depth = 0
    quote = None
    comment = None
    escaped = False
    i = brace
    while i < len(source):
        c = source[i]
        n = source[i + 1:i + 2]
        if comment == '//':
            if c == '\n':
                comment = None
        elif comment == '/*':
            if c == '*' and n == '/':
                comment = None
                i += 1
        elif quote:
            if escaped:
                escaped = False
            elif c == '\\':
                escaped = True
            elif c == quote:
                quote = None
        elif c == '/' and n in ('/', '*'):
            comment = c + n
            i += 1
        elif c in ('"', "'"):
            quote = c
        elif c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return source[start:i + 1]
        i += 1
    raise ValueError(f'unterminated function: {signature}')


PRELUDE = r'''
#include <algorithm>
#include <cstdint>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>
using quint64 = uint64_t;
using qint64 = int64_t;
struct QString : std::string {
    using std::string::string;
    QString() = default;
    QString(const std::string& value) : std::string(value) {}
    bool isEmpty() const { return empty(); }
    std::string toStdString() const { return *this; }
    QString arg(int) const { return *this; }
};
#define QStringLiteral(x) QString(x)
#define QLatin1String(x) QString(x)
#define emit
#define Q_EMIT
#define Q_UNUSED(x) (void)x
#define LOG_INFO(...) ((void)0)
#define LOG_WARN(...) ((void)0)
struct QJsonObject {};
struct QDateTime { static qint64 currentMSecsSinceEpoch() { return 123; } };
template<class K, class V> struct QHash {
    std::map<K,V> data;
    template<class I> struct Iterator {
        I i;
        const K& key() const { return i->first; }
        auto operator->() const { return &i->second; }
        Iterator& operator++() { ++i; return *this; }
        bool operator!=(const Iterator& other) const { return i != other.i; }
        bool operator==(const Iterator& other) const { return i == other.i; }
    };
    using iterator = Iterator<typename std::map<K,V>::iterator>;
    using const_iterator = Iterator<typename std::map<K,V>::const_iterator>;
    V& operator[](const K& key) { return data[key]; }
    bool isEmpty() const { return data.empty(); }
    bool contains(const K& key) const { return data.count(key); }
    V value(const K& key) const { auto it=data.find(key); return it==data.end() ? V{} : it->second; }
    size_t size() const { return data.size(); }
    void clear() { data.clear(); }
    void remove(const K& key) { data.erase(key); }
    V take(const K& key) { auto it=data.find(key); if(it==data.end()) return V{};
        V value=it->second; data.erase(it); return value; }
    iterator find(const K& key) { return {data.find(key)}; }
    iterator end() { return {data.end()}; }
    const_iterator constFind(const K& key) const { return {data.find(key)}; }
    const_iterator constEnd() const { return {data.end()}; }
    const_iterator cbegin() const { return {data.cbegin()}; }
    const_iterator cend() const { return {data.cend()}; }
};
struct QStringList : std::vector<QString> {
    using std::vector<QString>::vector;
    bool isEmpty() const { return empty(); }
    bool contains(const QString& value) const { return std::find(begin(),end(),value)!=end(); }
    void append(const QString& value) { push_back(value); }
    void removeAll(const QString& value) { erase(std::remove(begin(),end(),value),end()); }
};
struct QMetaObject { struct Connection {}; };
struct QObject {
    std::shared_ptr<bool> life=std::make_shared<bool>(true);
    QObject(QObject* = nullptr) {}
    virtual ~QObject() { *life=false; }
    static void disconnect(QMetaObject::Connection) {}
    void disconnect(QObject*) {}
};
struct Event {
    int when;
    uint64_t sequence;
    std::function<void()> callback;
};
struct Loop {
    static inline int now=0;
    static inline uint64_t sequence=0;
    static inline std::vector<Event> events;
    static void add(int delay, std::function<void()> fn) {
        events.push_back({now+delay, ++sequence, std::move(fn)});
    }
    static void advance(int duration) {
        const int target=now+duration;
        while(true) {
            auto it=std::min_element(events.begin(),events.end(),[](const Event& a,const Event& b) {
                return std::make_pair(a.when,a.sequence)<std::make_pair(b.when,b.sequence);
            });
            if(it==events.end() || it->when>target) break;
            Event event=std::move(*it); events.erase(it); now=event.when; event.callback();
        }
        now=target;
    }
    static void reset() { now=0; sequence=0; events.clear(); }
};
struct QTimer : QObject {
    bool active=false;
    uint64_t generation=0;
    int interval=0;
    std::function<void()> callback;
    void setSingleShot(bool) {}
    bool isActive() const { return active; }
    void stop() { active=false; ++generation; }
    void start(int ms) {
        active=true; interval=ms; const auto ticket=++generation;
        auto weak=std::weak_ptr<bool>(life);
        Loop::add(ms,[this,weak,ticket] {
            auto alive=weak.lock(); if(!alive || !*alive || !active || ticket!=generation) return;
            active=false; if(callback) callback();
        });
    }
    void timeout() {}
    template<class T, class F> static void singleShot(int ms,T* context,F fn) {
        auto weak=std::weak_ptr<bool>(context->life);
        Loop::add(ms,[context,weak,fn] {
            auto alive=weak.lock(); if(!alive || !*alive) return;
            if constexpr(std::is_member_function_pointer_v<F>) (context->*fn)(); else fn();
        });
    }
};
template<class... Args> struct QOverload {
    template<class T> static auto of(void(T::*fn)(Args...)) { return fn; }
};
template<class... Args> QMetaObject::Connection connect(Args&&...) { return {}; }
struct QProcess : QObject {
    enum ProcessState { NotRunning, Starting, Running };
    enum ExitStatus { NormalExit, CrashExit };
    enum ProcessError { FailedToStart };
    ProcessState current=Running;
    int eof=0, terminated=0, killed=0;
    QProcess(QObject* parent=nullptr) : QObject(parent) {}
    ProcessState state() const { return current; }
    void closeWriteChannel() { ++eof; }
    void terminate() { ++terminated; }
    void kill() { ++killed; }
    void finished(int,ExitStatus) {}
    void started() {}
    void errorOccurred(ProcessError) {}
};
struct NativeMessaging {
    bool ready=true;
    bool isReady() const { return ready; }
};
namespace core {
struct LocalConfigCenter {
    static LocalConfigCenter& instance() { static LocalConfigCenter config; return config; }
    QString preferredVideoCodec() { return "test-existing-default"; }
};
}
struct ProcessStatus { enum Status { NotStarted, Starting, Running, Restarting, Failed }; };
struct ServerStatus { enum Status { Disconnected, Connecting, Connected, Reconnecting, Failed }; };
class ProcessManager : public QObject {
public:
    std::unique_ptr<QProcess> m_clientProcess=std::make_unique<QProcess>(this);
    std::unique_ptr<NativeMessaging> m_clientMessaging=std::make_unique<NativeMessaging>();
    bool m_clientAutoRestart=true;
    int m_clientRestartCount=0;
    bool m_clientStoppingIntentionally=false;
    bool m_clientRecycleRequested=false;
    QTimer m_clientRestartTimer;
    ProcessStatus::Status m_clientProcessStatus=ProcessStatus::Running;
    QString m_clientExePath="fake-client";
    QString m_logDir;
    static constexpr int MAX_RESTART_ATTEMPTS=5;
    int starts=0, stopped=0, errors=0, restarting=0, hostStops=0;
    std::function<void()> onStopped;
    ProcessManager() { m_clientRestartTimer.callback=[this] { onClientRestartTimer(); }; }
    bool isClientRunning() const { return m_clientProcess && m_clientProcess->state()==QProcess::Running; }
    ProcessStatus::Status clientProcessStatus() const { return m_clientProcessStatus; }
    NativeMessaging* clientMessaging() const { return m_clientMessaging.get(); }
    void resetClientRetryCount() { m_clientRestartCount=0; }
    void setClientProcessStatus(ProcessStatus::Status status) { m_clientProcessStatus=status; }
    int calculateRestartDelay(int retry) const { return retry*1000; }
    void clientProcessStopped(int) { ++stopped; if(onStopped) onStopped(); }
    void clientProcessError(const QString&) { ++errors; }
    void clientProcessRestarting(int,int) { ++restarting; }
    void onClientProcessStarted() {}
    void onClientProcessErrorOccurred(QProcess::ProcessError) {}
    bool startProcess(QProcess* process,const QString&,const char*,const QString&) {
        ++starts; process->current=QProcess::Starting; return true;
    }
    void stopAllProcesses() { ++hostStops; stopClientProcess(); }
    bool startClientProcess();
    void stopClientProcess();
    bool recycleClientProcess();
    void beginClientStop();
    void onClientProcessFinished(int,QProcess::ExitStatus);
    void onClientRestartTimer();
};
struct ClientManager {
    int count=0, drains=0, connects=0, removals=0, hellos=0;
    bool ready=true, messaging=true;
    QStringList devices;
    std::vector<QString> tokens;
    std::function<void()> onDisconnectAll;
    int connectionCount() const { return count; }
    bool isMessagingReady() const { return ready && messaging; }
    void disconnectAll() { ++drains; if(onDisconnectAll) onDisconnectAll(); }
    void disconnectFromHost(const QString&) { ++removals; }
    bool waitForDisconnectAll(int duration) { Loop::advance(duration); return true; }
    void setMessaging(void* value) { messaging=value; }
    void setIceConfig(const QJsonObject&) {}
    void sendHello(const QString&,const QString&) { ++hellos; }
    QStringList connectedDeviceIds() const { return devices; }
    QString connectToHost(const QString& id,const QString&,const QString& token,const QString&,const QString&) {
        ++connects; tokens.push_back(token); return id;
    }
};
struct CloudDeviceManager {
    struct Fetch { QString device; std::function<void(const QString&)> ok; };
    struct Verify { QString device; std::function<void(const QString&)> ok;
        std::function<void(int,const QString&,const QString&)> fail; };
    struct Refresh { QString device; std::function<void(const QString&)> ok;
        std::function<void(int,const QString&,const QString&)> fail; };
    std::vector<Fetch> fetches;
    std::vector<Verify> verifies;
    std::vector<Refresh> refreshes;
    void fetchDeviceOs(const QString& id,std::function<void(const QString&)> ok) {
        fetches.push_back({id,std::move(ok)});
    }
    void verifyAccessCode(const QString& id,const QString&,std::function<void(const QString&)> ok,
                         std::function<void(int,const QString&,const QString&)> fail) {
        verifies.push_back({id,std::move(ok),std::move(fail)});
    }
    void refreshDeviceAccessCodeNow(const QString& id,std::function<void(const QString&)> ok,
                                   std::function<void(int,const QString&,const QString&)> fail) {
        refreshes.push_back({id,std::move(ok),std::move(fail)});
    }
    void stopSync() {}
};
struct DummyManager {
    void stop() {}
    void disconnectFromServer() {}
    void setMessaging(void*) {}
    QString deviceId() const { return "test-host"; }
    void deviceIdChanged() {}
    QJsonObject getEffectiveIceConfig() { return {}; }
};
using HostManager=DummyManager;
template<class T> struct Pointer {
    T* value;
    T* get() const { return value; }
    T* operator->() const { return value; }
    operator bool() const { return value!=nullptr; }
};
class MainController : public QObject {
public:
    ProcessManager* m_processManager;
    ClientManager* m_clientManager;
    CloudDeviceManager* m_cloudDeviceManager;
    DummyManager dummy;
    Pointer<DummyManager> m_hostManager{&dummy};
    DummyManager* m_turnServerManager=&dummy;
    DummyManager* m_presetManager=&dummy;
    DummyManager* m_wsApiServer=&dummy;
    QTimer* m_hostSignalingWatchdog=nullptr;
    bool m_hostSignalingArmed=false, m_hostSignalingResetSent=false;
    ServerStatus::Status m_clientServerStatus=ServerStatus::Disconnected;
    bool m_isShutdown=false;
    struct ConnectionTrack { qint64 startTimeMs; };
    QHash<QString,ConnectionTrack> m_connectionTracks;
    QHash<QString,int> m_crashRecoveryTries, m_crashRecoveryWaits;
    std::vector<std::pair<QString,QString>> failures;
    int m_crashRecoveryAttempts=0;
'''
POSTLUDE = r'''
    MainController(ProcessManager* process, ClientManager* client, CloudDeviceManager* cloud)
        : m_processManager(process),m_clientManager(client),m_cloudDeviceManager(cloud) {
        m_clientRecycleDrainTimer.callback=[this] { onClientDrainTimeout(); };
        m_clientReadyTimer.callback=[this] { onClientReadyTimeout(); };
        process->onStopped=[this] { onClientProcessStopped(0); };
    }
    void shutdown();
    void disconnectAll();
    void disconnectFromRemoteHost(const QString&);
    void verifyAndConnectToRemoteHost(const QString&,const QString&,const QString&,bool);
    void onClientProcessStopped(int);
    void onClientProcessStarted();
    void runCrashRecovery() {}
    void stopMcpHttpProcess() {}
    void clientServerStatusChanged() {}
    void reportVerifyAccessCodeFailure(const QString& device,int,const QString& code,const QString&) {
        failures.push_back({device,code}); m_sessionIntents.remove(device);
        m_queuedClientConnections.remove(device); m_crashRecoveryQueue.removeAll(device);
    }
    void addIntent(const QString& device,quint64 generation=1) {
        m_sessionIntents[device]={"test-code","wss://test.invalid",generation};
    }
    // Test adapter for the production connection-removed handler, injected below.
    void sessionRemoved(const QString& deviceId);
};
'''
TESTS = r'''
#define CHECK(expr) do { if(!(expr)) throw std::runtime_error(std::string(__func__)+": " #expr); } while(0)
struct Fixture {
    ProcessManager process;
    ClientManager client;
    CloudDeviceManager cloud;
    MainController controller{&process,&client,&cloud};
    Fixture() { controller.m_clientHelloReady=true; controller.m_clientHadSessions=true; }
};
void drain_and_restart_after_ack() {
    Fixture f;
    f.controller.maybeRecycleClientProcess();
    CHECK(f.client.drains==1); CHECK(f.process.m_clientProcess->eof==0);
    CHECK(f.controller.m_clientRecycleDrainTimer.interval==1500);
    f.controller.onClientDrainCompleted();
    CHECK(f.process.m_clientProcess->eof==1);
    CHECK(f.controller.m_clientRecycleState==MainController::ClientRecycleState::Restarting);
    f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(0,QProcess::NormalExit);
    CHECK(!f.process.m_clientProcess); CHECK(f.process.starts==0);
    CHECK(f.process.m_clientRestartTimer.isActive());
    Loop::advance(0); CHECK(f.process.starts==1);
    CHECK(f.process.m_clientProcess->state()==QProcess::Starting);
    CHECK(f.process.hostStops==0); CHECK(f.process.restarting==0);
}
void drain_timeout_keeps_live_client() {
    Fixture f; f.controller.maybeRecycleClientProcess();
    Loop::advance(1500);
    CHECK(f.process.m_clientProcess->eof==0); CHECK(f.process.isClientRunning());
    CHECK(f.controller.m_clientRecycleState==MainController::ClientRecycleState::Idle);
    CHECK(!f.controller.m_clientHadSessions);
    f.controller.onClientDrainCompleted(); Loop::advance(0);
    CHECK(f.client.drains==1); CHECK(f.process.m_clientProcess->eof==0);
}
void every_busy_condition_blocks_recycle() {
    for(int gate=0;gate<10;++gate) {
        Fixture f;
        switch(gate) {
            case 0: f.controller.m_isShutdown=true; break;
            case 1: f.controller.m_clientHadSessions=false; break;
            case 2: f.controller.m_clientHelloReady=false; break;
            case 3: f.controller.m_clientDisconnectAllRequests=1; break;
            case 4: f.controller.addIntent("new"); break;
            case 5: f.controller.m_crashRecoveryQueue.append("recover"); break;
            case 6: f.controller.m_queuedClientConnections["new"]={1,true}; break;
            case 7: f.client.count=1; break;
            case 8: f.client.ready=false; break;
            case 9: f.process.m_clientProcess->current=QProcess::NotRunning; break;
        }
        f.controller.maybeRecycleClientProcess();
        CHECK(f.client.drains==0); CHECK(f.process.m_clientProcess->eof==0);
    }
}
void new_intent_cancels_drain_and_old_ack() {
    Fixture f; f.controller.maybeRecycleClientProcess(); f.controller.addIntent("new");
    CHECK(!f.controller.deferClientConnection("new",1,0,true));
    CHECK(f.controller.m_clientRecycleState==MainController::ClientRecycleState::Idle);
    f.controller.onClientDrainCompleted(); Loop::advance(0);
    CHECK(f.process.m_clientProcess->eof==0); CHECK(f.client.drains==1);
}
void drain_ack_rechecks_all_busy_conditions() {
    for(int gate=0;gate<7;++gate) {
        Fixture f; f.controller.maybeRecycleClientProcess();
        switch(gate) {
            case 0: f.controller.addIntent("new"); break;
            case 1: f.controller.m_crashRecoveryQueue.append("recover"); break;
            case 2: f.controller.m_queuedClientConnections["new"]={1,true}; break;
            case 3: f.client.count=1; break;
            case 4: f.client.ready=false; break;
            case 5: f.controller.m_clientHelloReady=false; break;
            case 6: f.process.m_clientProcess->current=QProcess::NotRunning; break;
        }
        f.controller.onClientDrainCompleted(); CHECK(f.process.m_clientProcess->eof==0);
    }
}
void cancelled_drain_cannot_ack_a_later_drain() {
    Fixture f; f.controller.maybeRecycleClientProcess();
    f.controller.cancelClientRecycleDrain();
    f.controller.maybeRecycleClientProcess(); CHECK(f.client.drains==1);
    f.controller.onClientDrainCompleted(); Loop::advance(0);
    CHECK(f.client.drains==2); CHECK(f.process.m_clientProcess->eof==0);
    f.controller.onClientDrainCompleted(); CHECK(f.process.m_clientProcess->eof==1);
}
void explicit_disconnect_all_cannot_ack_idle_drain() {
    Fixture f; f.controller.maybeRecycleClientProcess();
    f.controller.disconnectAll(); CHECK(f.client.drains==2);
    f.controller.onClientDrainCompleted(); CHECK(f.process.m_clientProcess->eof==0);
    f.controller.onClientDrainCompleted(); Loop::advance(0);
    CHECK(f.client.drains==3); CHECK(f.process.m_clientProcess->eof==0);
    f.controller.onClientDrainCompleted(); CHECK(f.process.m_clientProcess->eof==1);
}
void late_token_reverified_for_new_process() {
    Fixture f; f.controller.addIntent("remote");
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
    CHECK(f.cloud.fetches.size()==1);
    f.cloud.fetches[0].ok("linux"); CHECK(f.cloud.verifies.size()==1);
    ++f.controller.m_clientProcessGeneration; f.controller.m_clientHelloReady=false;
    f.cloud.verifies[0].ok("obsolete-token");
    CHECK(f.client.connects==0); CHECK(f.controller.m_queuedClientConnections.size()==1);
    Loop::advance(0); CHECK(f.cloud.fetches.size()==1);
    f.controller.onClientHelloResponse("new-core"); CHECK(f.cloud.fetches.size()==2);
    f.cloud.fetches[1].ok("linux"); f.cloud.verifies[1].ok("fresh-token");
    CHECK(f.client.connects==1); CHECK(f.client.tokens[0]=="fresh-token");
}
void canceled_intent_never_connects_after_token() {
    Fixture f; f.controller.addIntent("remote");
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
    f.cloud.fetches[0].ok("linux"); f.controller.disconnectFromRemoteHost("remote");
    f.cloud.verifies[0].ok("late-token"); Loop::advance(0);
    CHECK(f.client.connects==0); CHECK(f.controller.m_queuedClientConnections.isEmpty());
}
void old_callback_cannot_reverify_replacement_session() {
    Fixture f; f.controller.addIntent("remote");
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
    f.cloud.fetches[0].ok("linux");
    ++f.controller.m_clientProcessGeneration;
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",false);
    f.cloud.fetches[1].ok("linux"); f.cloud.verifies[1].ok("replacement-token");
    f.client.devices.append("remote"); f.client.count=1;
    CHECK(f.client.connects==1);
    f.cloud.verifies[0].fail(500,"NETWORK_FAILURE","obsolete request failed");
    Loop::advance(0);
    // An erroneous extra reverify is allowed to complete with a transient
    // failure, demonstrating why it must not own the restored session intent.
    if(f.cloud.fetches.size()>2) {
        f.cloud.fetches[2].ok("linux");
        f.cloud.verifies[2].fail(503,"NETWORK_FAILURE","transient fresh request failure");
    }
    CHECK(f.controller.m_sessionIntents.contains("remote"));
    CHECK(f.controller.m_queuedClientConnections.isEmpty());
    CHECK(f.controller.failures.empty());
    CHECK(f.cloud.fetches.size()==2);
}
void all_async_callback_stages_reject_old_process() {
    for(int stage=0;stage<4;++stage) {
        Fixture f; f.controller.addIntent("remote");
        f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
        if(stage>0) f.cloud.fetches[0].ok("linux");
        if(stage>1) f.cloud.verifies[0].fail(403,"INVALID_CODE","test");
        ++f.controller.m_clientProcessGeneration; f.controller.m_clientHelloReady=false;
        if(stage==0) f.cloud.fetches[0].ok("linux");
        if(stage==1) f.cloud.verifies[0].fail(403,"INVALID_CODE","test");
        if(stage==2) f.cloud.refreshes[0].ok("fresh-code");
        if(stage==3) f.cloud.refreshes[0].fail(500,"NETWORK_FAILURE","test");
        CHECK(f.client.connects==0); CHECK(f.controller.failures.empty());
        CHECK(f.controller.m_queuedClientConnections.size()==1);
    }
}
void pending_connect_waits_for_hello_and_times_out() {
    Fixture f; f.controller.m_clientHelloReady=false; f.controller.addIntent("remote");
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
    CHECK(f.cloud.fetches.empty()); CHECK(f.controller.m_clientReadyTimer.interval==10000);
    Loop::advance(9999); CHECK(f.controller.failures.empty());
    Loop::advance(1); CHECK(f.controller.failures.size()==1);
    CHECK(f.controller.failures[0].second=="NOT_READY");
}
void queued_connect_after_restart_uses_current_intent_only() {
    Fixture f; f.controller.m_clientHelloReady=false; f.controller.addIntent("remote",1);
    f.controller.verifyAndConnectToRemoteHost("remote","old-code","wss://test.invalid",true);
    f.controller.addIntent("remote",2);
    f.controller.verifyAndConnectToRemoteHost("remote","new-code","wss://test.invalid",false);
    f.controller.onClientHelloResponse("ready");
    CHECK(f.cloud.fetches.size()==1); CHECK(!f.controller.m_clientReadyTimer.isActive());
    f.cloud.fetches[0].ok("linux"); f.cloud.verifies[0].ok("fresh-token");
    CHECK(f.client.connects==1); CHECK(f.controller.m_clientSessionGenerations.take("remote")==2);
}
void connection_during_recycle_waits_for_replacement_hello() {
    Fixture f; f.controller.maybeRecycleClientProcess(); f.controller.onClientDrainCompleted();
    f.controller.addIntent("remote",2);
    f.controller.verifyAndConnectToRemoteHost("remote","test-code","wss://test.invalid",true);
    CHECK(f.cloud.fetches.empty());
    f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(0,QProcess::NormalExit); Loop::advance(0);
    f.process.m_clientProcess->current=QProcess::Running;
    f.process.m_clientMessaging=std::make_unique<NativeMessaging>();
    f.controller.onClientProcessStarted(); Loop::advance(500);
    CHECK(f.client.hellos==1); CHECK(f.cloud.fetches.empty());
    f.controller.onClientHelloResponse("ready");
    CHECK(f.cloud.fetches.size()==1); CHECK(f.process.starts==1);
    f.cloud.fetches[0].ok("linux"); f.cloud.verifies[0].ok("new-token");
    CHECK(f.client.connects==1); CHECK(f.client.tokens[0]=="new-token");
}
void stale_process_start_timer_cannot_send_hello() {
    Fixture f; f.controller.onClientProcessStarted(); Loop::advance(200);
    f.controller.onClientProcessStopped(9);
    f.controller.onClientProcessStarted(); Loop::advance(300);
    CHECK(f.client.hellos==0);
    Loop::advance(200); CHECK(f.client.hellos==1);
}
void crash_recovery_retains_intent_ownership() {
    Fixture f; f.controller.addIntent("remote",3);
    f.controller.m_clientSessionGenerations["remote"]=3;
    f.client.devices.append("remote"); f.client.count=1;
    f.controller.onClientProcessStopped(9);
    CHECK(f.controller.m_crashRecoveryQueue.contains("remote"));
    f.controller.sessionRemoved("remote");
    CHECK(f.controller.m_sessionIntents.contains("remote"));
    f.controller.m_queuedClientConnections["remote"]={3,false};
    f.client.messaging=true; f.controller.onClientHelloResponse("restarted");
    CHECK(f.cloud.fetches.empty());
}
void old_session_removal_preserves_new_intent() {
    Fixture f; f.controller.addIntent("remote",2);
    f.controller.m_clientSessionGenerations["remote"]=1;
    f.controller.sessionRemoved("remote");
    CHECK(f.controller.m_sessionIntents.contains("remote"));
    f.controller.m_clientSessionGenerations["remote"]=2;
    f.controller.sessionRemoved("remote");
    CHECK(!f.controller.m_sessionIntents.contains("remote"));
}
void shutdown_cancels_restart_before_nested_wait() {
    for(int finished=0;finished<2;++finished) {
        Fixture f; f.controller.maybeRecycleClientProcess(); f.controller.onClientDrainCompleted();
        if(finished) {
            f.process.m_clientProcess->current=QProcess::NotRunning;
            f.process.onClientProcessFinished(0,QProcess::NormalExit);
            CHECK(f.process.m_clientRestartTimer.isActive());
        } else {
            Loop::add(10,[&] {
                f.process.m_clientProcess->current=QProcess::NotRunning;
                f.process.onClientProcessFinished(0,QProcess::NormalExit);
            });
        }
        f.controller.shutdown(); Loop::advance(5000);
        CHECK(f.process.starts==0); CHECK(!f.process.m_clientRestartTimer.isActive());
        CHECK(!f.process.m_clientRecycleRequested); CHECK(f.controller.m_isShutdown);
    }
}
void process_stop_escalation_is_context_bound() {
    Fixture f; f.process.recycleClientProcess();
    CHECK(f.process.m_clientProcess->eof==1);
    Loop::advance(2999); CHECK(f.process.m_clientProcess->terminated==0);
    Loop::advance(1); CHECK(f.process.m_clientProcess->terminated==1);
    Loop::advance(1999); CHECK(f.process.m_clientProcess->killed==0);
    Loop::advance(1); CHECK(f.process.m_clientProcess->killed==1);
    f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(0,QProcess::NormalExit); Loop::advance(0);
    auto* replacement=f.process.m_clientProcess.get();
    Loop::advance(5000); CHECK(replacement->eof==0); CHECK(replacement->killed==0);
}
void explicit_stop_cancels_pending_recycle() {
    Fixture f; f.process.recycleClientProcess(); f.process.stopClientProcess();
    f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(0,QProcess::NormalExit); Loop::advance(0);
    CHECK(f.process.starts==0); CHECK(f.process.clientProcessStatus()==ProcessStatus::NotStarted);
}
void old_escalation_timers_cannot_kill_replacement() {
    Fixture f; f.process.recycleClientProcess(); Loop::advance(500);
    f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(0,QProcess::NormalExit); Loop::advance(0);
    auto* replacement=f.process.m_clientProcess.get();
    Loop::advance(5000); CHECK(replacement->terminated==0); CHECK(replacement->killed==0);
}
void starting_process_is_never_replaced() {
    Fixture f; f.process.m_clientProcess->current=QProcess::Starting;
    auto* process=f.process.m_clientProcess.get();
    CHECK(f.process.startClientProcess()); CHECK(f.process.m_clientProcess.get()==process);
    CHECK(f.process.starts==0);
}
void crash_restart_budget_remains_in_effect() {
    Fixture f; f.process.m_clientProcess->current=QProcess::NotRunning;
    f.process.onClientProcessFinished(9,QProcess::CrashExit);
    CHECK(f.process.restarting==1); CHECK(f.process.m_clientRestartTimer.interval==1000);
    Loop::advance(1000); CHECK(f.process.starts==1);
}
int main() {
    const std::vector<std::pair<const char*,std::function<void()>>> tests={
        {"drain ACK then deferred warm restart",drain_and_restart_after_ack},
        {"unacknowledged drain preserves live client",drain_timeout_keeps_live_client},
        {"all busy/readiness gates",every_busy_condition_blocks_recycle},
        {"new intent cancels drain",new_intent_cancels_drain_and_old_ack},
        {"drain ACK rechecks every busy condition",drain_ack_rechecks_all_busy_conditions},
        {"late canceled ACK cannot acknowledge later drain",cancelled_drain_cannot_ack_a_later_drain},
        {"explicit disconnect ACK accounting",explicit_disconnect_all_cannot_ack_idle_drain},
        {"old process token reverified",late_token_reverified_for_new_process},
        {"canceled intent ignores late token",canceled_intent_never_connects_after_token},
        {"old callback cannot reverify replacement session",old_callback_cannot_reverify_replacement_session},
        {"all asynchronous stages reject old process",all_async_callback_stages_reject_old_process},
        {"queued connect handshake timeout",pending_connect_waits_for_hello_and_times_out},
        {"queued connect uses current generation",queued_connect_after_restart_uses_current_intent_only},
        {"connection during recycle waits for replacement hello",connection_during_recycle_waits_for_replacement_hello},
        {"old process startup timer cannot send hello",stale_process_start_timer_cannot_send_hello},
        {"crash recovery owns queued sessions",crash_recovery_retains_intent_ownership},
        {"old removal preserves newer intent",old_session_removal_preserves_new_intent},
        {"shutdown cancels restart before event pumping",shutdown_cancels_restart_before_nested_wait},
        {"EOF termination escalation and timer context",process_stop_escalation_is_context_bound},
        {"explicit stop cancels recycle",explicit_stop_cancels_pending_recycle},
        {"old escalation timers cannot kill replacement",old_escalation_timers_cannot_kill_replacement},
        {"starting QProcess cannot be replaced",starting_process_is_never_replaced},
        {"existing crash restart budget",crash_restart_budget_remains_in_effect},
    };
    int passed=0;
    for(const auto& test: tests) {
        Loop::reset();
        try { test.second(); ++passed; std::cout<<"PASS "<<test.first<<'\n'; }
        catch(const std::exception& e) { std::cerr<<"FAIL "<<test.first<<": "<<e.what()<<'\n'; return 1; }
    }
    std::cout<<passed<<" lifecycle tests passed\n";
}
'''


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--source-root', type=Path, default=repository_root(),
                        help='QuickDesk checkout (default: inferred from this script location)')
    parser.add_argument('--keep-generated', type=Path)
    args = parser.parse_args()
    src = args.source_root
    if src is None:
        parser.error('cannot find QuickDesk checkout; pass --source-root /path/to/QuickDesk')
    controller = (src / 'QuickDesk/src/controller/MainController.cpp').read_text()
    header = (src / 'QuickDesk/src/controller/MainController.h').read_text()
    process = (src / 'QuickDesk/src/manager/ProcessManager.cpp').read_text()
    fields = header[header.index('    struct SessionIntent {'):header.index('    QHash<QString, int> m_crashRecoveryTries;')]
    # The handler is used verbatim through its lifecycle fragment. Remaining
    # primary-tab UI bookkeeping belongs to a separate view contract.
    removal_start = controller.index('        const quint64 generation = m_clientSessionGenerations.take(deviceId);')
    removal_end = controller.index('        if (deviceId == m_primaryDeviceId)', removal_start)
    removal = 'void MainController::sessionRemoved(const QString& deviceId)\n{\n' + controller[removal_start:removal_end] + '}\n'
    methods = [
        function(controller, signature) for signature in [
            'void MainController::shutdown()',
            'void MainController::cancelClientRecycleDrain()',
            'void MainController::maybeRecycleClientProcess()',
            'void MainController::onClientDrainCompleted()',
            'void MainController::onClientDrainTimeout()',
            'void MainController::onClientHelloResponse(',
            'bool MainController::deferClientConnection(',
            'void MainController::flushQueuedClientConnections()',
            'void MainController::onClientReadyTimeout()',
            'bool MainController::isCurrentSessionIntent(',
            'void MainController::verifyAndConnectToRemoteHost(',
            'void MainController::disconnectAll()',
            'void MainController::disconnectFromRemoteHost(',
            'void MainController::onClientProcessStopped(',
            'void MainController::onClientProcessStarted()',
        ]
    ]
    methods += [function(process, signature) for signature in [
        'bool ProcessManager::startClientProcess()',
        'void ProcessManager::stopClientProcess()',
        'bool ProcessManager::recycleClientProcess()',
        'void ProcessManager::beginClientStop()',
        'void ProcessManager::onClientProcessFinished(',
        'void ProcessManager::onClientRestartTimer()',
    ]]
    generated = PRELUDE + fields + POSTLUDE + '\n'.join(methods) + '\n' + removal + TESTS
    if args.keep_generated:
        args.keep_generated.write_text(generated)
    with tempfile.TemporaryDirectory(prefix='qd-recycle-test-') as temp:
        directory = Path(temp)
        cpp = directory / 'recycle-contract.cpp'
        exe = directory / 'recycle-contract'
        cpp.write_text(generated)
        subprocess.run(['g++', '-std=c++17', '-O0', '-g', '-Wall', '-Wextra',
                        '-Wno-unused-parameter', '-Wno-unused-variable',
                        '-fsanitize=address,undefined', '-fno-omit-frame-pointer',
                        str(cpp), '-o', str(exe)], check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
