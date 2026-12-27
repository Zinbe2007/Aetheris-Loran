#include <QCoreApplication>
#include <QDBusConnection>
#include <QFile>
#include <QProcess>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

#include "../src/system/system_info_client.h"

namespace {
QString validSnapshot()
{
    return QStringLiteral(R"JSON({
      "schema_version": 1,
      "captured_at_unix_ms": 1760000000000,
      "hostname": "arch-vm",
      "kernel_version": "6.12.0-test",
      "os_pretty_name": "Arch Linux",
      "uptime_seconds": 12345.6,
      "logical_cpus": 4,
      "cpu_model": "Test CPU",
      "cpu_model_source": "proc_cpuinfo",
      "memory": {"total_bytes": 1024, "available_bytes": 256, "used_bytes": 768},
      "root_filesystem": {"total_bytes": 4096, "available_bytes": 1024, "used_bytes": 3072},
      "load_average": {"one_minute": 0.1, "five_minutes": 0.2, "fifteen_minutes": 0.3},
      "cpu_usage": null
    })JSON");
}

class TestProcess {
public:
    ~TestProcess()
    {
        if (process.state() != QProcess::NotRunning) {
            process.kill();
            process.waitForFinished(3000);
        }
    }

    bool startService(const QString &address, const QString &config)
    {
#ifdef AETHERIS_SYSTEM_INFO_TEST_BINARY
        process.setProgram(QStringLiteral(AETHERIS_SYSTEM_INFO_TEST_BINARY));
        process.setArguments({QStringLiteral("serve"), QStringLiteral("--bus-address"), address,
                              QStringLiteral("--config"), config});
        process.setProcessChannelMode(QProcess::MergedChannels);
        process.start();
        return process.waitForStarted(3000);
#else
        Q_UNUSED(address);
        Q_UNUSED(config);
        return false;
#endif
    }

    QProcess process;
};
} // namespace

class SystemInfoClientTest : public QObject
{
    Q_OBJECT

private Q_SLOTS:
    void parsesRealContractAndRejectsAbnormalData();
    void unavailableServiceFailsClosed();
    void realServiceRecoversAfterExit();
};

void SystemInfoClientTest::parsesRealContractAndRejectsAbnormalData()
{
    SystemInfoClient::Snapshot snapshot;
    QString error;
    QVERIFY2(SystemInfoClient::parseSnapshot(validSnapshot(), &snapshot, &error), qPrintable(error));
    QCOMPARE(snapshot.osName, QStringLiteral("Arch Linux"));
    QCOMPARE(snapshot.logicalCpus, 4);
    QCOMPARE(snapshot.memory.usedBytes, qint64(768));
    QVERIFY(!snapshot.hasCpuUsage);

    QString invalid = validSnapshot();
    invalid.replace(QStringLiteral("\"used_bytes\": 768"), QStringLiteral("\"used_bytes\": 1"));
    QVERIFY(!SystemInfoClient::parseSnapshot(invalid, &snapshot, &error));
    QVERIFY(error.contains(QStringLiteral("容量")));

    invalid = validSnapshot();
    invalid.replace(QStringLiteral("\"uptime_seconds\": 12345.6"),
                    QStringLiteral("\"uptime_seconds\": -1"));
    QVERIFY(!SystemInfoClient::parseSnapshot(invalid, &snapshot, &error));

    invalid = validSnapshot();
    invalid.replace(QStringLiteral("\"schema_version\": 1"),
                    QStringLiteral("\"schema_version\": 99"));
    QVERIFY(!SystemInfoClient::parseSnapshot(invalid, &snapshot, &error));
    QVERIFY(!SystemInfoClient::parseSnapshot(QStringLiteral("not-json"), &snapshot, &error));
}

void SystemInfoClientTest::unavailableServiceFailsClosed()
{
    const QString name = QStringLiteral("aetheris-system-info-test-%1").arg(QCoreApplication::applicationPid());
    const QDBusConnection connection = QDBusConnection::connectToBus(
        QStringLiteral("unix:path=/tmp/aetheris-missing-%1").arg(name), name);
    SystemInfoClient client(connection, QString());
    client.setActive(true);
    QCOMPARE(client.status(), QStringLiteral("error"));
    QVERIFY(!client.available());
    QVERIFY(!client.loading());
    QCOMPARE(client.memoryTotal(), QStringLiteral("0 B"));
    QCOMPARE(client.osName(), QString());
    QDBusConnection::disconnectFromBus(name);
}

void SystemInfoClientTest::realServiceRecoversAfterExit()
{
#ifndef AETHERIS_SYSTEM_INFO_TEST_BINARY
    QSKIP("AETHERIS_ENABLE_RUST_SYSTEM_INFO=OFF: real service integration runs in product build");
#else
    QTemporaryDir temp;
    QVERIFY(temp.isValid());
    QProcess bus;
    bus.setProgram(QStringLiteral("dbus-daemon"));
    bus.setArguments({QStringLiteral("--session"), QStringLiteral("--nofork"),
                      QStringLiteral("--print-address=1")});
    bus.setProcessChannelMode(QProcess::SeparateChannels);
    bus.start();
    QVERIFY2(bus.waitForStarted(3000), qPrintable(bus.errorString()));
    QVERIFY2(bus.waitForReadyRead(3000), qPrintable(bus.errorString()));
    const QString address = QString::fromUtf8(bus.readAllStandardOutput()).trimmed();
    QVERIFY(!address.isEmpty());

    const QString config = temp.filePath(QStringLiteral("config.toml"));
    QFile configFile(config);
    QVERIFY(configFile.open(QIODevice::WriteOnly));
    configFile.write("cpu_sample_window_ms = 10\n");
    configFile.close();

    TestProcess service;
    QVERIFY(service.startService(address, config));
    const QString connectionName = QStringLiteral("aetheris-system-info-test-%1")
                                       .arg(QCoreApplication::applicationPid());
    const QDBusConnection connection = QDBusConnection::connectToBus(address, connectionName);
    QVERIFY(connection.isConnected());
    SystemInfoClient client(connection, address);
    QSignalSpy changed(&client, &SystemInfoClient::stateChanged);
    client.setActive(true);
    for (int i = 0; i < 160 && !client.available(); ++i)
        QTest::qWait(50);
    QVERIFY2(client.available(), qPrintable(client.errorMessage()
                                           + service.process.readAllStandardOutput()));
    QCOMPARE(client.status(), QStringLiteral("ready"));
    QVERIFY(client.logicalCpus() > 0);
    QVERIFY(!client.kernelVersion().isEmpty());
    QVERIFY(client.memoryTotal() != QStringLiteral("0 B"));

    service.process.kill();
    QVERIFY(service.process.waitForFinished(3000));
    QTRY_VERIFY_WITH_TIMEOUT(!client.available(), 8000);
    QCOMPARE(client.status(), QStringLiteral("error"));

    client.setActive(false);
    TestProcess recovered;
    QVERIFY(recovered.startService(address, config));
    client.setActive(true);
    QTRY_VERIFY_WITH_TIMEOUT(client.available(), 8000);
    QVERIFY(changed.count() >= 4);
    QVERIFY(!client.loading());
    QDBusConnection::disconnectFromBus(connectionName);
    bus.terminate();
    QVERIFY(bus.waitForFinished(3000));
#endif
}

QTEST_GUILESS_MAIN(SystemInfoClientTest)
#include "test_system_info_client.moc"
