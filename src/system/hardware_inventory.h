#pragma once

#include <QString>
#include <QStringList>
#include <QVariantMap>
#include <QList>

// =============================================================================
// Aetheris 观澜 · Loran - 硬件与驱动清单 (HardwareInventory)
// =============================================================================
// 全部数据来自 Linux 真实接口：PCI/USB sysfs、DRM、/proc/modules、modinfo、
// lspci/lsusb、DMI 与内核版本。没有真实数据时返回空/unknown，不伪造。
// 该模块用于系统硬件只读检测与驱动包信息采集
// 使用，避免 UI 与服务端各自实现一套硬件判定。
// =============================================================================

namespace Aetheris {
namespace SystemAdmin {

struct DriverOption {
    QString package;
    QString label;
    QString reason;
    QString risk;          // low / medium / high
    bool installed = false;
    bool recommended = false;

    QVariantMap toMap() const;
};

struct HardwareDevice {
    QString id;            // pci-0000:00:02.0 / usb-1-1 / cpu-0 / drm-card0
    QString name;
    QString type;          // cpu / gpu / audio / network / bluetooth / storage / usb / display / other
    QString bus;           // pci / usb / platform / cpu
    QString address;
    QString vendor;
    QString vendorId;
    QString deviceId;
    QString pciClass;
    QString driver;        // kernel driver name (sysfs driver symlink)
    QString module;
    QString moduleVersion;
    QString modulePath;
    QString moduleVermagic;
    QString status;        // ok / default / missing / not_loaded / error / virtual / unsupported
    QString statusLabel;
    QString acceleration;  // hardware / software / unknown
    QString platform;      // virtualbox / kvm / vmware / none ...
    bool virtualDevice = false;
    bool moduleLoaded = false;
    bool needsReboot = false;
    bool recommendedReboot = false;
    QString details;
    QStringList recommendedPackages;
    QList<DriverOption> options;

    QVariantMap toMap() const;
};

struct InventorySnapshot {
    QString platform;
    QString productName;
    QString kernel;
    QString secureBoot;    // enabled / disabled / unknown
    bool dkmsAvailable = false;
    bool pacmanAvailable = false;
    QList<HardwareDevice> devices;
    QVariantList toVariantList() const;
};

// 真实检测。expensive=true 时会额外调用 lspci/lsusb/modinfo；
// 调用方应缓存结果，不要在每次属性读取时重复扫描。
InventorySnapshot collectInventory();

QString detectVirtualPlatform();
QString secureBootState();
QStringList installedPackages();
bool packageInstalled(const QString &package);

// 驱动包白名单：daemon 只接受这里存在的包名，QML 不能自行构造。
QStringList allowedDriverPackages();
bool isAllowedDriverPackage(const QString &package);

// 模块操作安全边界：不允许卸载存储/输入/网络等可能导致系统失联的模块。
bool isProtectedModule(const QString &module);

QString moduleVersion(const QString &module);
bool moduleIsLoaded(const QString &module);

// 从 sysfs 直接读取单个设备（供 daemon 校验设备仍然存在）。
bool devicePresent(const QString &deviceId, HardwareDevice *out = nullptr);

} // namespace SystemAdmin
} // namespace Aetheris
