#include "hardware_inventory.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>
#include <QSet>
#include <QStandardPaths>
#include <QThread>
#include <QHash>
#include <QSysInfo>
#include <QDebug>

#include <sys/utsname.h>

namespace Aetheris {
namespace SystemAdmin {
namespace {

QString readText(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return {};
    return QString::fromUtf8(file.readAll()).trimmed();
}

QString readLinkName(const QString &path)
{
    const QFileInfo info(path);
    if (!info.exists())
        return {};
    const QString target = info.symLinkTarget();
    return target.isEmpty() ? QString() : QFileInfo(target).fileName();
}

QString runTool(const QString &program, const QStringList &arguments, int timeoutMs = 2500)
{
    const QString path = QStandardPaths::findExecutable(program);
    if (path.isEmpty())
        return {};
    QProcess process;
    process.setProgram(path);
    process.setArguments(arguments);
    process.start();
    if (!process.waitForFinished(timeoutMs)) {
        process.kill();
        process.waitForFinished(500);
        return {};
    }
    return QString::fromUtf8(process.readAllStandardOutput()).trimmed();
}

QStringList runToolLines(const QString &program, const QStringList &arguments, int timeoutMs = 2500)
{
    const QString output = runTool(program, arguments, timeoutMs);
    if (output.isEmpty())
        return {};
    return output.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
}

QSet<QString> loadedModules()
{
    QSet<QString> result;
    QFile file(QStringLiteral("/proc/modules"));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return result;
    const QList<QByteArray> lines = file.readAll().split('\n');
    for (const QByteArray &line : lines) {
        const int space = line.indexOf(' ');
        if (space > 0)
            result.insert(QString::fromLatin1(line.left(space)));
    }
    return result;
}

QString pciClassName(const QString &classCode)
{
    const int code = classCode.toInt(nullptr, 16);
    switch (code >> 16) {
    case 0x03: return QStringLiteral("显示控制器");
    case 0x04: return QStringLiteral("多媒体控制器");
    case 0x02: return QStringLiteral("网络控制器");
    case 0x01: return QStringLiteral("存储控制器");
    case 0x0c: return (code >> 8) == 0x0c03 ? QStringLiteral("USB 控制器")
                                             : QStringLiteral("串行总线控制器");
    case 0x06: return QStringLiteral("桥接设备");
    default: return QStringLiteral("PCI 设备");
    }
}

QString deviceTypeForClass(const QString &classCode, const QString &name)
{
    const int code = classCode.toInt(nullptr, 16);
    switch (code >> 16) {
    case 0x03: return QStringLiteral("gpu");
    case 0x04: return QStringLiteral("audio");
    case 0x02: return QStringLiteral("network");
    case 0x01: return QStringLiteral("storage");
    case 0x0c:
        if ((code >> 8) == 0x0c03)
            return QStringLiteral("usb");
        if (name.contains(QStringLiteral("Bluetooth"), Qt::CaseInsensitive))
            return QStringLiteral("bluetooth");
        return QStringLiteral("other");
    case 0x06:
        return name.contains(QStringLiteral("ISA")) ? QStringLiteral("other")
                                                    : QStringLiteral("other");
    default: return QStringLiteral("other");
    }
}

bool isVirtualPciVendor(const QString &vendorId)
{
    static const QSet<QString> vendors{
        QStringLiteral("80ee"), // VirtualBox
        QStringLiteral("1af4"), // virtio
        QStringLiteral("1b36"), // QEMU
        QStringLiteral("15ad"), // VMware
        QStringLiteral("1414"), // Microsoft Hyper-V
        QStringLiteral("1234"), // Bochs/QEMU
        QStringLiteral("1d0f")  // Amazon
    };
    return vendors.contains(vendorId.toLower());
}

QString accelerationForGpu(const QString &driver, bool hasRenderNode)
{
    const QString d = driver.toLower();
    if (d == QStringLiteral("simpledrm") || d == QStringLiteral("efifb")
        || d == QStringLiteral("vesafb") || d.isEmpty())
        return hasRenderNode ? QStringLiteral("unknown") : QStringLiteral("software");
    // 虚拟 GPU 的 3D 能力取决于 VM 设置（3D 加速开关、virgl/venus 等），
    // 不能仅凭驱动已绑定就宣称“硬件加速”。这里如实标记为虚拟显示。
    if (d == QStringLiteral("virtio_gpu") || d == QStringLiteral("vboxvideo")
        || d == QStringLiteral("vmwgfx") || d == QStringLiteral("qxl"))
        return QStringLiteral("virtual");
    if (d == QStringLiteral("i915") || d == QStringLiteral("xe")
        || d == QStringLiteral("amdgpu") || d == QStringLiteral("radeon")
        || d == QStringLiteral("nouveau") || d == QStringLiteral("nvidia")
        || d == QStringLiteral("nvidia_drm"))
        return QStringLiteral("hardware");
    return hasRenderNode ? QStringLiteral("unknown") : QStringLiteral("software");
}

void addOption(HardwareDevice &device, const QString &package, const QString &label,
               const QString &reason, const QString &risk, bool recommended,
               const QStringList &installed)
{
    if (package.isEmpty())
        return;
    DriverOption option;
    option.package = package;
    option.label = label;
    option.reason = reason;
    option.risk = risk;
    option.installed = installed.contains(package);
    option.recommended = recommended && !option.installed;
    if (!option.installed && option.recommended && !device.recommendedPackages.contains(package))
        device.recommendedPackages.append(package);
    device.options.append(option);
}

QString statusLabelFor(const QString &status)
{
    if (status == QStringLiteral("ok")) return QStringLiteral("运行正常");
    if (status == QStringLiteral("default")) return QStringLiteral("系统默认驱动");
    if (status == QStringLiteral("missing")) return QStringLiteral("缺少驱动");
    if (status == QStringLiteral("not_loaded")) return QStringLiteral("驱动未加载");
    if (status == QStringLiteral("error")) return QStringLiteral("驱动异常");
    if (status == QStringLiteral("virtual")) return QStringLiteral("虚拟硬件");
    return QStringLiteral("无法识别");
}

QStringList packageList(bool refresh = false)
{
    static QStringList cache;
    static bool loaded = false;
    if (loaded && !refresh)
        return cache;
    loaded = true;
    const QString pacman = QStandardPaths::findExecutable(QStringLiteral("pacman"));
    if (!pacman.isEmpty()) {
        const QString output = runTool(QStringLiteral("pacman"), {QStringLiteral("-Qq")}, 6000);
        cache = output.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    } else {
        const QString dpkg = QStandardPaths::findExecutable(QStringLiteral("dpkg-query"));
        if (!dpkg.isEmpty()) {
            const QString output = runTool(dpkg,
                {QStringLiteral("-W"), QStringLiteral("-f=${Package}\n")}, 6000);
            cache = output.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        }
    }
    return cache;
}

struct PciNameEntry {
    QString name;
};

QHash<QString, PciNameEntry> lspciNames()
{
    QHash<QString, PciNameEntry> result;
    const QStringList lines = runToolLines(QStringLiteral("lspci"),
                                           {QStringLiteral("-D"), QStringLiteral("-nn")}, 2500);
    const QRegularExpression re(
        QStringLiteral(R"(^([0-9a-fA-F:.]+)\s+.+?:\s*(.+?)\s*\[([0-9a-fA-F]{4}):([0-9a-fA-F]{4})\])"));
    for (const QString &line : lines) {
        const QRegularExpressionMatch match = re.match(line);
        if (!match.hasMatch())
            continue;
        result.insert(match.captured(1).toLower(),
                      PciNameEntry{match.captured(2).trimmed()});
    }
    return result;
}

QString cpuModel()
{
    QFile file(QStringLiteral("/proc/cpuinfo"));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return QStringLiteral("未知处理器");
    const QString content = QString::fromUtf8(file.readAll());
    const QRegularExpression re(QStringLiteral(R"(model name\s*:\s*(.+))"));
    const QRegularExpressionMatch match = re.match(content);
    return match.hasMatch() ? match.captured(1).trimmed() : QStringLiteral("未知处理器");
}

QString dmi(const QString &name)
{
    return readText(QStringLiteral("/sys/class/dmi/id/") + name);
}

bool hasRenderNode()
{
    QDir dri(QStringLiteral("/dev/dri"));
    if (!dri.exists())
        return false;
    const QStringList nodes = dri.entryList({QStringLiteral("renderD*")}, QDir::System | QDir::Files);
    return !nodes.isEmpty();
}

QList<HardwareDevice> collectPciDevices(const QHash<QString, PciNameEntry> &names,
                                        const QSet<QString> &loaded,
                                        const QStringList &installed,
                                        const QString &platform,
                                        bool renderNode)
{
    QList<HardwareDevice> devices;
    QDir dir(QStringLiteral("/sys/bus/pci/devices"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &entry : entries) {
        const QString base = dir.filePath(entry);
        const QString vendorHex = readText(base + QStringLiteral("/vendor"));
        const QString deviceHex = readText(base + QStringLiteral("/device"));
        const QString classCode = readText(base + QStringLiteral("/class"));
        if (vendorHex.isEmpty() || deviceHex.isEmpty())
            continue;
        QString vendorId = vendorHex;
        vendorId.remove(QStringLiteral("0x"));
        QString deviceId = deviceHex;
        deviceId.remove(QStringLiteral("0x"));
        QString classNumber = classCode;
        classNumber.remove(QStringLiteral("0x"));

        HardwareDevice dev;
        dev.id = QStringLiteral("pci-") + entry;
        dev.bus = QStringLiteral("pci");
        dev.address = entry;
        dev.vendorId = vendorId.toLower();
        dev.deviceId = deviceId.toLower();
        dev.pciClass = classNumber.toLower();
        const QString name = names.value(entry.toLower()).name;
        dev.name = name.isEmpty()
            ? QStringLiteral("%1 %2").arg(pciClassName(classNumber), dev.address)
            : name;
        dev.vendor = name.section(QLatin1Char(' '), 0, 0);
        dev.type = deviceTypeForClass(classNumber, dev.name);
        dev.driver = readLinkName(base + QStringLiteral("/driver"));
        dev.module = dev.driver;
        dev.platform = platform;
        dev.virtualDevice = isVirtualPciVendor(dev.vendorId);
        if (dev.virtualDevice)
            dev.platform = platform == QStringLiteral("none") ? QStringLiteral("virtual")
                                                              : platform;
        dev.details = QStringLiteral("PCI %1 · %2:%3 · class %4")
                          .arg(dev.address, dev.vendorId, dev.deviceId, dev.pciClass);

        if (dev.type == QStringLiteral("gpu")) {
            dev.acceleration = accelerationForGpu(dev.driver, renderNode);
            if (readText(base + QStringLiteral("/boot_vga")) == QStringLiteral("1"))
                dev.details += QStringLiteral(" · 主显示设备");
        } else {
            dev.acceleration = QStringLiteral("unknown");
        }

        // 桥接设备通常不需要驱动，不应被误报为“缺少驱动”。
        const int classGroup = classNumber.toInt(nullptr, 16) >> 16;
        if (classGroup == 0x06 || classGroup == 0x0b || classGroup == 0x05) {
            dev.status = QStringLiteral("unsupported");
        } else if (dev.virtualDevice) {
            dev.status = dev.driver.isEmpty() ? QStringLiteral("virtual") : QStringLiteral("virtual");
        } else if (dev.driver.isEmpty()) {
            dev.status = QStringLiteral("missing");
        } else if (loaded.contains(dev.driver)) {
            dev.status = QStringLiteral("ok");
        } else {
            dev.status = QStringLiteral("default");
        }
        if (dev.type == QStringLiteral("gpu") && dev.acceleration == QStringLiteral("software")
            && dev.status == QStringLiteral("ok")) {
            dev.status = QStringLiteral("error");
        }
        dev.statusLabel = statusLabelFor(dev.status);

        // ---------------- 真实驱动建议（仅按检测到的硬件给出） ----------------
        const QString vid = dev.vendorId;
        if (dev.type == QStringLiteral("gpu")) {
            // VirtualBox 的 VMSVGA 使用 VMware SVGA II 的 vendor id (15ad)，
            // 但 Guest 工具必须是 VirtualBox Guest Additions，不能推荐 open-vm-tools。
            if (dev.platform == QStringLiteral("virtualbox")
                || vid == QStringLiteral("80ee")) {
                addOption(dev, QStringLiteral("virtualbox-guest-utils"),
                          QStringLiteral("VirtualBox Guest Additions"),
                          QStringLiteral("提供 vboxguest/vboxsf/vboxvideo、自动分辨率与鼠标集成"),
                          QStringLiteral("low"), true, installed);
            } else if (vid == QStringLiteral("8086")) {
                addOption(dev, QStringLiteral("mesa"), QStringLiteral("Mesa 图形驱动"),
                          QStringLiteral("Intel 核显 OpenGL/Vulkan 基础，缺失会退回软件渲染"),
                          QStringLiteral("low"), true, installed);
                addOption(dev, QStringLiteral("vulkan-intel"), QStringLiteral("Intel Vulkan"),
                          QStringLiteral("支持 Vulkan 的应用与浏览器合成"),
                          QStringLiteral("low"), true, installed);
                addOption(dev, QStringLiteral("intel-media-driver"), QStringLiteral("Intel 媒体硬解"),
                          QStringLiteral("第 8 代及更新核显的 VA-API 硬件解码"),
                          QStringLiteral("low"), false, installed);
            } else if (vid == QStringLiteral("1002")) {
                addOption(dev, QStringLiteral("mesa"), QStringLiteral("Mesa 图形驱动"),
                          QStringLiteral("AMD GPU OpenGL 基础"), QStringLiteral("low"), true, installed);
                addOption(dev, QStringLiteral("vulkan-radeon"), QStringLiteral("AMD Vulkan"),
                          QStringLiteral("RADV Vulkan 驱动"), QStringLiteral("low"), true, installed);
                addOption(dev, QStringLiteral("libva-mesa-driver"), QStringLiteral("AMD 媒体硬解"),
                          QStringLiteral("VA-API 硬件解码"), QStringLiteral("low"), false, installed);
            } else if (vid == QStringLiteral("10de")) {
                addOption(dev, QStringLiteral("nvidia-open-dkms"),
                          QStringLiteral("NVIDIA 开源内核模块"),
                          QStringLiteral("Turing 及更新显卡；自动适配当前内核"),
                          QStringLiteral("high"), true, installed);
                addOption(dev, QStringLiteral("nvidia-dkms"),
                          QStringLiteral("NVIDIA 专有内核模块"),
                          QStringLiteral("适用于较旧显卡或其他内核组合；与开源模块二选一"),
                          QStringLiteral("high"), false, installed);
                addOption(dev, QStringLiteral("nvidia-utils"), QStringLiteral("NVIDIA 用户态组件"),
                          QStringLiteral("OpenGL/Vulkan 与显示会话所需用户态库"),
                          QStringLiteral("high"), true, installed);
            } else if (vid == QStringLiteral("15ad")) {
                addOption(dev, QStringLiteral("open-vm-tools"),
                          QStringLiteral("VMware Guest Tools"),
                          QStringLiteral("提供分辨率自适应、剪贴板与时间同步"),
                          QStringLiteral("low"), true, installed);
            } else if (vid == QStringLiteral("1af4") || vid == QStringLiteral("1b36")) {
                if (dev.deviceId == QStringLiteral("0100"))
                    addOption(dev, QStringLiteral("spice-vdagent"),
                              QStringLiteral("SPICE 代理"),
                              QStringLiteral("QXL 显示下的剪贴板与自适应分辨率"),
                              QStringLiteral("low"), true, installed);
            }
        } else if (dev.type == QStringLiteral("audio")) {
            if (vid == QStringLiteral("8086")) {
                addOption(dev, QStringLiteral("sof-firmware"), QStringLiteral("Intel SOF 固件"),
                          QStringLiteral("部分 Intel 笔记本/迷你主机内置音频需要"),
                          QStringLiteral("low"), false, installed);
                addOption(dev, QStringLiteral("alsa-ucm-conf"), QStringLiteral("ALSA UCM 配置"),
                          QStringLiteral("HDMI/模拟输出的设备描述与路由"),
                          QStringLiteral("low"), true, installed);
            }
        } else if (dev.type == QStringLiteral("network")) {
            if (dev.driver.isEmpty()) {
                addOption(dev, QStringLiteral("linux-firmware"), QStringLiteral("Linux 固件包"),
                          QStringLiteral("网卡驱动存在但缺少固件时安装；安装后需重新加载模块"),
                          QStringLiteral("low"), true, installed);
            }
        } else if (dev.type == QStringLiteral("usb")) {
            if (dev.virtualDevice) {
                addOption(dev, QStringLiteral("virtualbox-guest-utils"),
                          QStringLiteral("VirtualBox Guest Additions"),
                          QStringLiteral("虚拟 USB 与鼠标集成"), QStringLiteral("low"), true, installed);
            }
        }

        // 模块版本 / 是否已加载
        if (!dev.module.isEmpty()) {
            dev.moduleLoaded = loaded.contains(dev.module);
            if (!dev.moduleLoaded) {
                // 驱动已绑定但模块不在 /proc/modules，说明是内核内建驱动。
                dev.details += QStringLiteral(" · 内核内建");
            } else {
                dev.moduleVersion = moduleVersion(dev.module);
                dev.modulePath = runTool(QStringLiteral("modinfo"),
                                         {QStringLiteral("-F"), QStringLiteral("filename"),
                                          dev.module}, 1200);
                dev.moduleVermagic = runTool(QStringLiteral("modinfo"),
                                             {QStringLiteral("-F"), QStringLiteral("vermagic"),
                                              dev.module}, 1200);
            }
        }
        devices.append(dev);
    }
    return devices;
}

QList<HardwareDevice> collectUsbDevices(const QSet<QString> &loaded,
                                        const QStringList &installed,
                                        const QString &platform,
                                        bool renderNode)
{
    Q_UNUSED(loaded)
    Q_UNUSED(installed)
    Q_UNUSED(platform)
    Q_UNUSED(renderNode)
    QList<HardwareDevice> devices;
    QDir dir(QStringLiteral("/sys/bus/usb/devices"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &entry : entries) {
        const QString base = dir.filePath(entry);
        const QString vendorId = readText(base + QStringLiteral("/idVendor"));
        const QString productId = readText(base + QStringLiteral("/idProduct"));
        if (vendorId.isEmpty() || productId.isEmpty())
            continue;
        HardwareDevice dev;
        dev.id = QStringLiteral("usb-") + entry;
        dev.bus = QStringLiteral("usb");
        dev.address = entry;
        dev.vendorId = vendorId.toLower();
        dev.deviceId = productId.toLower();
        dev.name = readText(base + QStringLiteral("/product"));
        if (dev.name.isEmpty())
            dev.name = QStringLiteral("USB 设备 %1").arg(entry);
        dev.vendor = readText(base + QStringLiteral("/manufacturer"));
        dev.type = QStringLiteral("usb");
        dev.driver = readLinkName(base + QStringLiteral("/driver"));
        if (dev.driver.isEmpty()) {
            // USB 驱动通常绑定在接口上。
            QDir interfaces(base);
            const QStringList ifaces = interfaces.entryList({QStringLiteral(":1.*")},
                                                            QDir::Dirs | QDir::NoDotAndDotDot);
            for (const QString &iface : ifaces) {
                const QString driver = readLinkName(base + QLatin1Char('/') + iface
                                                    + QStringLiteral("/driver"));
                if (!driver.isEmpty()) {
                    dev.driver = driver;
                    break;
                }
            }
        }
        dev.module = dev.driver;
        dev.moduleLoaded = !dev.driver.isEmpty();
        dev.status = dev.driver.isEmpty() ? QStringLiteral("unsupported") : QStringLiteral("ok");
        dev.statusLabel = statusLabelFor(dev.status);
        dev.acceleration = QStringLiteral("unknown");
        dev.details = QStringLiteral("USB %1 · %2:%3").arg(dev.address, dev.vendorId, dev.deviceId);
        devices.append(dev);
    }
    return devices;
}

QList<HardwareDevice> collectAudioDevices(const QSet<QString> &loaded,
                                          const QStringList &installed,
                                          const QString &platform)
{
    Q_UNUSED(platform)
    QList<HardwareDevice> devices;
    QDir dir(QStringLiteral("/sys/class/sound"));
    const QStringList cards = dir.entryList({QStringLiteral("card[0-9]*")},
                                            QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &card : cards) {
        const QString base = dir.filePath(card);
        HardwareDevice dev;
        dev.id = QStringLiteral("sound-") + card;
        dev.bus = QStringLiteral("platform");
        dev.address = card;
        dev.name = readText(base + QStringLiteral("/id"));
        if (dev.name.isEmpty())
            dev.name = card;
        dev.type = QStringLiteral("audio");
        dev.driver = readLinkName(base + QStringLiteral("/device/driver"));
        dev.module = dev.driver;
        dev.moduleLoaded = loaded.contains(dev.driver);
        dev.status = dev.driver.isEmpty() ? QStringLiteral("missing") : QStringLiteral("ok");
        dev.statusLabel = statusLabelFor(dev.status);
        dev.acceleration = QStringLiteral("unknown");
        dev.details = QStringLiteral("ALSA %1 · driver %2")
                          .arg(card, dev.driver.isEmpty() ? QStringLiteral("none") : dev.driver);
        if (dev.driver == QStringLiteral("snd_hda_intel")
            || dev.driver == QStringLiteral("snd_sof_pci_intel")) {
            addOption(dev, QStringLiteral("alsa-ucm-conf"), QStringLiteral("ALSA UCM 配置"),
                      QStringLiteral("HDMI/模拟输出的设备描述与路由"),
                      QStringLiteral("low"), true, installed);
        }
        devices.append(dev);
    }
    return devices;
}

QList<HardwareDevice> collectNetworkDevices(const QSet<QString> &loaded,
                                            const QStringList &installed,
                                            const QString &platform)
{
    Q_UNUSED(platform)
    QList<HardwareDevice> devices;
    QDir dir(QStringLiteral("/sys/class/net"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &entry : entries) {
        if (entry == QStringLiteral("lo"))
            continue;
        const QString base = dir.filePath(entry);
        if (!QFileInfo::exists(base + QStringLiteral("/device")))
            continue; // 虚拟网桥 / veth / docker，不当作物理驱动问题。
        HardwareDevice dev;
        dev.id = QStringLiteral("net-") + entry;
        dev.bus = QStringLiteral("platform");
        dev.address = entry;
        dev.name = entry;
        dev.type = QStringLiteral("network");
        dev.driver = readLinkName(base + QStringLiteral("/device/driver"));
        dev.module = dev.driver;
        dev.moduleLoaded = loaded.contains(dev.driver);
        const bool wireless = QFileInfo::exists(base + QStringLiteral("/wireless"));
        dev.details = QStringLiteral("网络接口 %1 · %2")
                          .arg(entry, wireless ? QStringLiteral("无线") : QStringLiteral("有线"));
        dev.status = dev.driver.isEmpty() ? QStringLiteral("missing") : QStringLiteral("ok");
        dev.statusLabel = statusLabelFor(dev.status);
        dev.acceleration = QStringLiteral("unknown");
        if (!dev.driver.isEmpty())
            dev.vendor = readText(base + QStringLiteral("/device/vendor"));
        if (dev.driver.isEmpty()) {
            addOption(dev, QStringLiteral("linux-firmware"), QStringLiteral("Linux 固件包"),
                      QStringLiteral("缺少网卡驱动/固件；先确认硬件 ID 再安装"),
                      QStringLiteral("medium"), true, installed);
        }
        devices.append(dev);
    }
    return devices;
}

QList<HardwareDevice> collectBluetoothDevices(const QSet<QString> &loaded,
                                              const QStringList &installed)
{
    QList<HardwareDevice> devices;
    QDir dir(QStringLiteral("/sys/class/bluetooth"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &entry : entries) {
        HardwareDevice dev;
        dev.id = QStringLiteral("bt-") + entry;
        dev.bus = QStringLiteral("usb");
        dev.address = entry;
        dev.name = QStringLiteral("蓝牙控制器 %1").arg(entry);
        dev.type = QStringLiteral("bluetooth");
        dev.driver = readLinkName(dir.filePath(entry) + QStringLiteral("/device/driver"));
        dev.module = dev.driver;
        dev.moduleLoaded = loaded.contains(dev.driver);
        dev.status = dev.driver.isEmpty() ? QStringLiteral("missing") : QStringLiteral("ok");
        dev.statusLabel = statusLabelFor(dev.status);
        dev.acceleration = QStringLiteral("unknown");
        dev.details = QStringLiteral("BlueZ %1 · driver %2")
                          .arg(entry, dev.driver.isEmpty() ? QStringLiteral("none") : dev.driver);
        if (dev.driver.isEmpty())
            addOption(dev, QStringLiteral("bluez"), QStringLiteral("BlueZ"),
                      QStringLiteral("蓝牙协议栈；确认适配器已启用"), QStringLiteral("low"), true, installed);
        devices.append(dev);
    }
    return devices;
}

} // namespace

QVariantMap DriverOption::toMap() const
{
    return {
        {QStringLiteral("package"), package},
        {QStringLiteral("label"), label},
        {QStringLiteral("reason"), reason},
        {QStringLiteral("risk"), risk},
        {QStringLiteral("installed"), installed},
        {QStringLiteral("recommended"), recommended}
    };
}

QVariantMap HardwareDevice::toMap() const
{
    QVariantList optionList;
    for (const DriverOption &option : options)
        optionList.append(option.toMap());
    return {
        {QStringLiteral("id"), id},
        {QStringLiteral("name"), name},
        {QStringLiteral("type"), type},
        {QStringLiteral("bus"), bus},
        {QStringLiteral("address"), address},
        {QStringLiteral("vendor"), vendor},
        {QStringLiteral("vendorId"), vendorId},
        {QStringLiteral("deviceId"), deviceId},
        {QStringLiteral("pciClass"), pciClass},
        {QStringLiteral("driver"), driver},
        {QStringLiteral("module"), module},
        {QStringLiteral("moduleVersion"), moduleVersion},
        {QStringLiteral("modulePath"), modulePath},
        {QStringLiteral("moduleVermagic"), moduleVermagic},
        {QStringLiteral("status"), status},
        {QStringLiteral("statusLabel"), statusLabel},
        {QStringLiteral("acceleration"), acceleration},
        {QStringLiteral("platform"), platform},
        {QStringLiteral("virtual"), virtualDevice},
        {QStringLiteral("moduleLoaded"), moduleLoaded},
        {QStringLiteral("needsReboot"), needsReboot},
        {QStringLiteral("details"), details},
        {QStringLiteral("recommendedPackages"), recommendedPackages},
        {QStringLiteral("options"), optionList}
    };
}

QVariantList InventorySnapshot::toVariantList() const
{
    QVariantList list;
    for (const HardwareDevice &device : devices)
        list.append(device.toMap());
    return list;
}

QString detectVirtualPlatform()
{
    QString virt = runTool(QStringLiteral("systemd-detect-virt"), {}, 1500);
    if (!virt.isEmpty() && virt != QStringLiteral("none")) {
        if (virt.contains(QStringLiteral("oracle")))
            return QStringLiteral("virtualbox");
        if (virt.contains(QStringLiteral("kvm")) || virt.contains(QStringLiteral("qemu")))
            return QStringLiteral("kvm");
        if (virt.contains(QStringLiteral("vmware")))
            return QStringLiteral("vmware");
        if (virt.contains(QStringLiteral("microsoft")))
            return QStringLiteral("hyperv");
        return virt;
    }
    const QString product = dmi(QStringLiteral("product_name"));
    const QString sysVendor = dmi(QStringLiteral("sys_vendor"));
    const QString combined = (product + QLatin1Char(' ') + sysVendor).toLower();
    if (combined.contains(QStringLiteral("virtualbox")))
        return QStringLiteral("virtualbox");
    if (combined.contains(QStringLiteral("vmware")))
        return QStringLiteral("vmware");
    if (combined.contains(QStringLiteral("kvm")) || combined.contains(QStringLiteral("qemu")))
        return QStringLiteral("kvm");
    if (combined.contains(QStringLiteral("hyper-v")))
        return QStringLiteral("hyperv");
    const QString cpuinfo = readText(QStringLiteral("/proc/cpuinfo")).toLower();
    if (cpuinfo.contains(QStringLiteral("hypervisor")))
        return QStringLiteral("virtual");
    return QStringLiteral("none");
}

QString secureBootState()
{
    const QByteArray path =
        QByteArrayLiteral("/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c");
    QFile file(QString::fromLatin1(path));
    if (file.open(QIODevice::ReadOnly)) {
        const QByteArray data = file.readAll();
        if (data.size() >= 5)
            return data.at(4) == char(1) ? QStringLiteral("enabled")
                                         : QStringLiteral("disabled");
    }
    if (!QFileInfo::exists(QStringLiteral("/sys/firmware/efi")))
        return QStringLiteral("unsupported");
    const QString output = runTool(QStringLiteral("bootctl"),
                                   {QStringLiteral("status")}, 1500);
    if (output.contains(QStringLiteral("Secure Boot: enabled"), Qt::CaseInsensitive))
        return QStringLiteral("enabled");
    if (output.contains(QStringLiteral("Secure Boot: disabled"), Qt::CaseInsensitive))
        return QStringLiteral("disabled");
    return QStringLiteral("unknown");
}

QStringList installedPackages()
{
    return packageList();
}

bool packageInstalled(const QString &package)
{
    if (package.isEmpty())
        return false;
    return packageList().contains(package);
}

QString moduleVersion(const QString &module)
{
    if (module.isEmpty())
        return {};
    static QHash<QString, QString> cache;
    if (cache.contains(module))
        return cache.value(module);
    const QString version = runTool(QStringLiteral("modinfo"),
                                    {QStringLiteral("-F"), QStringLiteral("version"), module}, 1200);
    cache.insert(module, version);
    return version;
}

bool moduleIsLoaded(const QString &module)
{
    static QSet<QString> cache;
    static bool loaded = false;
    if (!loaded) {
        cache = loadedModules();
        loaded = true;
    }
    return cache.contains(module);
}

InventorySnapshot collectInventory()
{
    InventorySnapshot snapshot;
    snapshot.platform = detectVirtualPlatform();
    snapshot.productName = dmi(QStringLiteral("product_name"));
    struct utsname info {};
    if (::uname(&info) == 0)
        snapshot.kernel = QString::fromUtf8(info.release);
    snapshot.secureBoot = secureBootState();
    snapshot.dkmsAvailable = !QStandardPaths::findExecutable(QStringLiteral("dkms")).isEmpty();
    snapshot.pacmanAvailable = !QStandardPaths::findExecutable(QStringLiteral("pacman")).isEmpty();

    const QStringList installed = packageList(true);
    const QSet<QString> modules = loadedModules();
    const bool renderNode = hasRenderNode();

    HardwareDevice cpu;
    cpu.id = QStringLiteral("cpu-0");
    cpu.name = cpuModel();
    cpu.type = QStringLiteral("cpu");
    cpu.bus = QStringLiteral("platform");
    cpu.status = QStringLiteral("ok");
    cpu.statusLabel = statusLabelFor(cpu.status);
    cpu.acceleration = QStringLiteral("unknown");
    cpu.platform = snapshot.platform;
    cpu.details = QStringLiteral("%1 线程 · %2")
                      .arg(QThread::idealThreadCount())
                      .arg(snapshot.kernel);
    snapshot.devices.append(cpu);

    const QHash<QString, PciNameEntry> names = lspciNames();
    snapshot.devices.append(collectPciDevices(names, modules, installed,
                                              snapshot.platform, renderNode));
    snapshot.devices.append(collectUsbDevices(modules, installed, snapshot.platform, renderNode));
    snapshot.devices.append(collectAudioDevices(modules, installed, snapshot.platform));
    snapshot.devices.append(collectNetworkDevices(modules, installed, snapshot.platform));
    snapshot.devices.append(collectBluetoothDevices(modules, installed));

    return snapshot;
}

QStringList allowedDriverPackages()
{
    return {
        QStringLiteral("mesa"),
        QStringLiteral("vulkan-intel"),
        QStringLiteral("vulkan-radeon"),
        QStringLiteral("intel-media-driver"),
        QStringLiteral("libva-mesa-driver"),
        QStringLiteral("nvidia-open-dkms"),
        QStringLiteral("nvidia-dkms"),
        QStringLiteral("nvidia-utils"),
        QStringLiteral("virtualbox-guest-utils"),
        QStringLiteral("virtualbox-guest-utils-nox"),
        QStringLiteral("open-vm-tools"),
        QStringLiteral("qemu-guest-agent"),
        QStringLiteral("spice-vdagent"),
        QStringLiteral("linux-firmware"),
        QStringLiteral("sof-firmware"),
        QStringLiteral("alsa-ucm-conf"),
        QStringLiteral("bluez"),
        QStringLiteral("dkms")
    };
}

bool isAllowedDriverPackage(const QString &package)
{
    return allowedDriverPackages().contains(package.trimmed());
}

bool isProtectedModule(const QString &module)
{
    static const QSet<QString> protectedModules{
        QStringLiteral("ext4"), QStringLiteral("xfs"), QStringLiteral("btrfs"),
        QStringLiteral("nvme"), QStringLiteral("nvme_core"), QStringLiteral("ahci"),
        QStringLiteral("libahci"), QStringLiteral("sd_mod"), QStringLiteral("usb_storage"),
        QStringLiteral("uas"), QStringLiteral("virtio_blk"), QStringLiteral("virtio_pci"),
        QStringLiteral("virtio_net"), QStringLiteral("virtio_gpu"), QStringLiteral("dm_mod"),
        QStringLiteral("dm_crypt"), QStringLiteral("usbcore"), QStringLiteral("usbhid"),
        QStringLiteral("hid_generic"), QStringLiteral("xhci_hcd"), QStringLiteral("ehci_pci"),
        QStringLiteral("i8042"), QStringLiteral("atkbd"), QStringLiteral("psmouse"),
        QStringLiteral("input"), QStringLiteral("evdev"), QStringLiteral("loop")
    };
    return protectedModules.contains(module);
}

bool devicePresent(const QString &deviceId, HardwareDevice *out)
{
    if (deviceId.isEmpty())
        return false;
    const InventorySnapshot snapshot = collectInventory();
    for (const HardwareDevice &device : snapshot.devices) {
        if (device.id == deviceId) {
            if (out)
                *out = device;
            return true;
        }
    }
    return false;
}

} // namespace SystemAdmin
} // namespace Aetheris
