#include <QCoreApplication>
#include <QDateTime>
#include <QEventLoop>
#include <QTimer>
#include <QUrl>
#include <QDebug>
#include <iostream>

#include "../src/web/spatial_focus_navigator.h"
#include "../src/web/web_input_controller.h"
#include "../src/web/web_scroll_controller.h"
#include "../src/web/web_back_controller.h"
#include "../src/web/web_site_rules.h"

// =============================================================================
// Aetheris 观澜 · Loran - 网页运行时核心算法单元测试
// =============================================================================
// 覆盖：
//   1. 空间焦点选择（方向锥、几何距离、重叠、视口外降级、稳定性）
//   2. 输入控制器（Shell 快捷键穿透、长按重复、摇杆死区与迟滞、编辑态放行）
//   3. 滚动策略（只驱动单个容器、加速度与封顶、方向键 / 摇杆速度差异）
//   4. 返回优先级状态机（输入法 → 临时界面 → 历史 → 网页返回 → 二次确认退出）
//   5. 站点规则（默认值、域名后缀、通配符、路径前缀、配置损坏回退）
//
// 该测试不依赖 QtWebEngine 与图形环境，可在 CI 中稳定运行。
// =============================================================================

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, label)                                                     \
    do {                                                                       \
        if (cond) { ++g_pass; std::cout << "  [PASS] " << label << std::endl; } \
        else { ++g_fail; std::cerr << "  [FAIL] " << label                     \
                                   << "  (line " << __LINE__ << ")" << std::endl; } \
    } while (0)

static void pump(int ms)
{
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}

static WebFocusCandidate makeCandidate(const QString &id, qreal x, qreal y,
                                       qreal w = 200, qreal h = 120, int order = 0)
{
    WebFocusCandidate candidate;
    candidate.id = id;
    candidate.rect = QRectF(x, y, w, h);
    candidate.order = order;
    return candidate;
}

static void testSpatialNavigator()
{
    std::cout << "\n== 1. 空间焦点导航 (SpatialFocusNavigator) ==" << std::endl;

    QVector<WebFocusCandidate> grid;
    grid << makeCandidate("a", 100, 100, 200, 120, 0)
         << makeCandidate("b", 400, 100, 200, 120, 1)
         << makeCandidate("c", 700, 100, 200, 120, 2)
         << makeCandidate("d", 100, 300, 200, 120, 3)
         << makeCandidate("e", 400, 300, 200, 120, 4)
         << makeCandidate("f", 700, 300, 200, 120, 5);

    const QRectF viewport(0, 0, 1920, 1080);
    const auto origin = [&grid](const QString &id) {
        for (const auto &c : grid) if (c.id == id) return c.rect;
        return QRectF();
    };

    auto select = [&](const QString &from, SpatialFocusNavigator::Direction direction,
                      bool allowOffscreen = true) {
        return SpatialFocusNavigator::choose(grid, origin(from), viewport, direction, allowOffscreen);
    };

    auto idAt = [&grid](const SpatialFocusNavigator::Selection &selection) {
        return selection.index >= 0 ? grid.at(selection.index).id : QString();
    };

    CHECK(idAt(select("e", SpatialFocusNavigator::Right)) == "f", "按右从 e 选中同行右侧 f");
    CHECK(idAt(select("e", SpatialFocusNavigator::Left)) == "d", "按左从 e 选中同行左侧 d");
    CHECK(idAt(select("e", SpatialFocusNavigator::Up)) == "b", "按上从 e 选中同列上方 b");
    CHECK(idAt(select("a", SpatialFocusNavigator::Right)) == "b", "按右从 a 跳过空列选中 b");
    CHECK(idAt(select("c", SpatialFocusNavigator::Down)) == "f", "按下从 c 选中同列下方 f");

    // 方向锥：从 e 按下没有同列目标，不得跳到右下角无关元素
    QVector<WebFocusCandidate> withFar = grid;
    withFar << makeCandidate("far", 1500, 950, 200, 120, 6);
    const auto downFromE = SpatialFocusNavigator::choose(withFar, origin("e"), viewport,
                                                         SpatialFocusNavigator::Down);
    CHECK(downFromE.index < 0, "方向锥拒绝与方向无关的远处元素");

    // 视口外目标：允许作为滚动目标，但标记 offscreen
    QVector<WebFocusCandidate> belowViewport;
    belowViewport << makeCandidate("top", 100, 100)
                  << makeCandidate("deep", 100, 1180);
    const auto deep = SpatialFocusNavigator::choose(belowViewport, QRectF(100, 100, 200, 120),
                                                    viewport, SpatialFocusNavigator::Down, true);
    CHECK(deep.index == 1 && deep.offscreen, "视口下方目标被选中并标记 offscreen");
    const auto deepDisabled = SpatialFocusNavigator::choose(belowViewport,
                                                            QRectF(100, 100, 200, 120),
                                                            viewport,
                                                            SpatialFocusNavigator::Down, false);
    CHECK(deepDisabled.index < 0, "禁用 offscreen 时不会选中视口外目标");

    // 包裹容器不得成为下一目标
    QVector<WebFocusCandidate> withWrapper;
    withWrapper << makeCandidate("wrapper", 0, 0, 1920, 1080, 0)
                << makeCandidate("inner", 400, 600, 200, 120, 1);
    const auto wrapped = SpatialFocusNavigator::choose(withWrapper, QRectF(400, 300, 200, 120),
                                                       viewport, SpatialFocusNavigator::Down);
    CHECK(wrapped.index == 1, "跳过包住当前焦点的外层容器");

    // 隐藏 / 禁用候选
    QVector<WebFocusCandidate> filtered;
    WebFocusCandidate hidden = makeCandidate("hidden", 400, 400);
    hidden.visible = false;
    WebFocusCandidate disabled = makeCandidate("disabled", 400, 420);
    disabled.enabled = false;
    filtered << makeCandidate("origin", 100, 100) << hidden << disabled
             << makeCandidate("valid", 100, 420);
    const auto filteredResult = SpatialFocusNavigator::choose(filtered, QRectF(100, 100, 200, 120),
                                                              viewport, SpatialFocusNavigator::Down);
    CHECK(filteredResult.index == 3, "过滤隐藏与禁用元素");

    // 初始焦点：取最靠近视口中心的候选
    const auto initial = SpatialFocusNavigator::chooseInitial(grid, viewport);
    CHECK(initial.index >= 0 && grid.at(initial.index).id == "f", "初始焦点落在视口中心附近的 f");

    // 同分稳定性：两次选择结果一致
    const auto first = select("b", SpatialFocusNavigator::Right);
    const auto second = select("b", SpatialFocusNavigator::Right);
    CHECK(first.index == second.index, "同分选择结果稳定（无焦点抖动）");
}

static void testInputController()
{
    std::cout << "\n== 2. 统一输入控制器 (WebInputController) ==" << std::endl;

    WebInputController controller;
    QVector<QPair<int, bool>> navigations;
    int backCount = 0;
    int confirmCount = 0;
    QObject::connect(&controller, &WebInputController::navigation,
                     [&navigations](int direction, bool repeat, qreal, qint64, int) {
                         navigations.append(qMakePair(direction, repeat));
                     });
    QObject::connect(&controller, &WebInputController::backRequested,
                     [&backCount](int) { ++backCount; });
    QObject::connect(&controller, &WebInputController::confirmed,
                     [&confirmCount](bool, int) { ++confirmCount; });

    CHECK(controller.routeKey(Qt::Key_Up, Qt::NoModifier, false) == WebInputController::Pass,
          "未激活时不消费任何按键");

    controller.setActive(true);
    CHECK(controller.isActive(), "输入控制器已激活");

    // Shell 安全快捷键必须穿透
    CHECK(controller.routeKey(Qt::Key_Q, Qt::ControlModifier, false) == WebInputController::Pass,
          "Ctrl+Q 始终交给 Shell");
    CHECK(controller.routeKey(Qt::Key_F12, Qt::NoModifier, false) == WebInputController::Pass,
          "F12 系统菜单键交给 Shell");
    CHECK(controller.routeKey(Qt::Key_VolumeUp, Qt::NoModifier, false) == WebInputController::Pass,
          "音量键交给 Shell");

    // 方向键：首次按下消费并产生一次导航
    navigations.clear();
    CHECK(controller.routeKey(Qt::Key_Up, Qt::NoModifier, false) == WebInputController::Consume,
          "方向键被网页输入层消费");
    CHECK(navigations.size() == 1 && navigations.first().first == WebInputController::Up,
          "产生一次向上导航");

    // Qt 自动重复不再额外触发（由控制器统一节拍）
    controller.routeKey(Qt::Key_Up, Qt::NoModifier, true);
    CHECK(navigations.size() == 1, "忽略系统自动重复，避免双重触发");

    // 释放
    CHECK(controller.releaseAction("up"), "按键释放被正确识别");
    CHECK(!controller.releaseAction("up"), "重复释放不产生副作用");

    // 长按重复
    controller.setRepeatDelay(120);
    controller.setRepeatInterval(40);
    navigations.clear();
    controller.pressAction("down", WebInputController::Remote);
    pump(420);
    CHECK(navigations.size() >= 3, "长按期间持续重复触发");
    CHECK(navigations.size() > 1 && navigations.last().second, "重复事件带有 repeat 标记");
    controller.releaseAction("down");
    const int afterRelease = navigations.size();
    pump(160);
    CHECK(navigations.size() == afterRelease, "释放后立即停止重复");

    // 编辑态：方向键放行，返回键仍归系统
    controller.setEditing(true);
    CHECK(controller.routeKey(Qt::Key_Up, Qt::NoModifier, false) == WebInputController::Pass,
          "编辑态方向键交给网页原生处理");
    backCount = 0;
    CHECK(controller.routeKey(Qt::Key_Escape, Qt::NoModifier, false) == WebInputController::Consume,
          "编辑态返回键仍由系统返回链处理");
    CHECK(backCount == 1, "编辑态返回键产生一次返回请求");
    controller.setEditing(false);

    // 网页自身拥有返回语义（原生 select / 富文本）：返回键先交还网页一次
    controller.setPageOwnsBack(true);
    CHECK(controller.routeKey(Qt::Key_Escape, Qt::NoModifier, false)
          == WebInputController::PassThenProbe,
          "网页拥有返回语义时 Escape 先交给网页处理");
    controller.setPageOwnsBack(false);

    // 站点规则为 native：方向键放行，返回键仍受控
    controller.setNavigationEnabled(false);
    CHECK(controller.routeKey(Qt::Key_Right, Qt::NoModifier, false) == WebInputController::Pass,
          "原生导航模式下方向键交给 Chromium");
    CHECK(controller.routeKey(Qt::Key_Escape, Qt::NoModifier, false) == WebInputController::Consume,
          "原生导航模式下返回键仍由 Shell 管理");
    controller.setNavigationEnabled(true);

    // 摇杆死区与迟滞
    navigations.clear();
    controller.setStickAxis(0.12, 0.05);
    CHECK(navigations.isEmpty(), "摇杆低于死区不产生导航");

    controller.setStickAxis(0.65, 0.0);
    CHECK(navigations.size() == 1, "摇杆越过死区触发一次导航");

    controller.setStickAxis(0.34, 0.0);
    CHECK(navigations.size() == 1, "摇杆回落到迟滞区间内不重复触发");

    controller.setStickAxis(0.05, 0.0);
    controller.setStickAxis(0.65, 0.0);
    CHECK(navigations.size() == 2, "摇杆回中后再次推动才重新触发");
    controller.setStickAxis(0.0, 0.0);

    // 确认键与不重复
    confirmCount = 0;
    CHECK(controller.routeKey(Qt::Key_Return, Qt::NoModifier, false) == WebInputController::Consume,
          "确认键被消费");
    CHECK(confirmCount == 1, "确认键只触发一次");
    controller.releaseAction("confirm");
}

static void testScrollPolicy()
{
    std::cout << "\n== 3. 滚动策略 (WebScrollController) ==" << std::endl;

    QVector<WebScrollContainer> chain;
    WebScrollContainer inner;
    inner.id = "inner";
    inner.down = 420;
    inner.up = 0;
    inner.depth = 0;
    WebScrollContainer document;
    document.id = "document";
    document.down = 3000;
    document.left = 0;
    document.right = 0;
    document.depth = 1;
    chain << inner << document;

    const auto down = WebScrollController::plan(1, WebScrollController::Remote, 1.0, 0, chain);
    CHECK(down.handled && down.targetId == "inner", "优先滚动最内层容器");
    CHECK(down.dy > 0 && down.dy <= 420, "滚动量不超过容器剩余距离");
    CHECK(down.dx == 0.0, "垂直滚动不影响水平方向");

    const auto up = WebScrollController::plan(0, WebScrollController::Remote, 1.0, 0, chain);
    CHECK(!up.handled && up.atEdge, "内层与文档都无法上滚时标记到达边缘");

    chain[0].down = 0;
    const auto fallback = WebScrollController::plan(1, WebScrollController::Remote, 1.0, 0, chain);
    CHECK(fallback.handled && fallback.targetId == "document",
          "内层到底后交由外层文档继续滚动");

    const qreal baseStep = WebScrollController::stepFor(WebScrollController::Remote, 0, 1.0);
    const qreal heldStep = WebScrollController::stepFor(WebScrollController::Remote, 3000, 1.0);
    const qreal cappedStep = WebScrollController::stepFor(WebScrollController::Remote, 60000, 1.0);
    CHECK(heldStep > baseStep, "长按滚动逐渐加速");
    CHECK(cappedStep <= 280.0 && qAbs(cappedStep - WebScrollController::stepFor(
              WebScrollController::Remote, 30000, 1.0)) < 0.001, "滚动速度存在上限");

    const qreal stickSoft = WebScrollController::stepFor(WebScrollController::Gamepad, 0, 0.35);
    const qreal stickHard = WebScrollController::stepFor(WebScrollController::Gamepad, 0, 1.0);
    CHECK(stickHard > stickSoft, "摇杆力度决定滚动速度");
    CHECK(baseStep > stickSoft, "方向键步进大于轻推摇杆，两者策略不同");

    // 单次输入只驱动一个容器
    int driven = 0;
    if (down.targetId == "inner") ++driven;
    if (down.targetId == "document") ++driven;
    CHECK(driven == 1, "同一次滚动输入只命中一个容器");
}

static void testBackPolicy()
{
    std::cout << "\n== 4. 返回键优先级 (WebBackController) ==" << std::endl;

    WebBackController controller;
    const qint64 now = 100000;

    CHECK(controller.evaluate(true, true, true, true, now) == WebBackController::CloseIme,
          "输入法打开时优先关闭输入法");
    CHECK(controller.evaluate(false, true, true, true, now) == WebBackController::DismissTransient,
          "临时界面打开时优先关闭临时界面");
    CHECK(controller.evaluate(false, false, true, true, now) == WebBackController::GoBack,
          "存在历史时返回上一页");
    CHECK(controller.evaluate(false, false, false, true, now) == WebBackController::PageBack,
          "存在网页内部返回入口时执行网页返回");

    // 网页内部返回只执行一次，紧接着的返回必须升级为系统退出
    controller.reset();
    CHECK(controller.evaluate(false, false, false, true, now) == WebBackController::PageBack,
          "网页内部返回入口被执行");
    CHECK(controller.evaluate(false, false, false, true, now + 200) == WebBackController::ArmExit,
          "短时间内再次返回升级为待退出，不会困在网页内部返回");
    CHECK(controller.evaluate(false, false, false, true, now + 400) == WebBackController::Exit,
          "再次确认后退出网页");
    CHECK(controller.evaluate(false, false, false, true, now + 5000) == WebBackController::PageBack,
          "间隔足够久后网页内部返回重新可用");

    controller.reset();
    CHECK(controller.evaluate(false, false, false, false, now) == WebBackController::ArmExit,
          "无可返回内容时第一次进入待退出状态");
    CHECK(controller.exitArmed(), "待退出状态已标记");
    CHECK(controller.evaluate(false, false, false, false, now + 800) == WebBackController::Exit,
          "窗口期内再次返回则退出网页");
    CHECK(!controller.exitArmed(), "退出后清除待退出状态");

    CHECK(controller.evaluate(false, false, false, false, now + 10000) == WebBackController::ArmExit,
          "超时后重新进入待退出状态，不会误退出");
    CHECK(controller.evaluate(false, false, true, false, now + 11000) == WebBackController::GoBack,
          "真实返回动作清除待退出状态");

    // 浏览器模式：arm() 只进入待退出状态，不能在同一个按键内立即退出。
    controller.reset();
    controller.arm();
    CHECK(controller.exitArmed(), "显式 arm() 进入待退出状态");
    const qint64 wallNow = QDateTime::currentMSecsSinceEpoch();
    CHECK(controller.evaluate(false, false, false, false, wallNow) == WebBackController::Exit,
          "arm() 后的下一次返回才执行退出");
    controller.reset();
}

static void testSiteRules()
{
    std::cout << "\n== 5. 站点适配规则 (WebSiteRules) ==" << std::endl;

    QVariantMap document;
    QVariantMap defaults;
    defaults.insert("script", true);
    defaults.insert("navigation", "managed");
    document.insert("default", defaults);

    QVariantList sites;
    QVariantMap nativeSite;
    nativeSite.insert("match", "example.com");
    nativeSite.insert("navigation", "native");
    sites.append(nativeSite);

    QVariantMap strictBank;
    strictBank.insert("match", "*.bank.com");
    strictBank.insert("script", false);
    sites.append(strictBank);

    QVariantMap pathSite;
    pathSite.insert("match", "example.org/portal");
    pathSite.insert("navigation", "off");
    sites.append(pathSite);

    document.insert("sites", sites);

    WebSiteRules rules;
    rules.setRulesForTesting(document);

    CHECK(rules.navigationModeFor(QUrl("https://www.example.com/")) == "native",
          "域名后缀匹配生效");
    CHECK(rules.scriptEnabledFor(QUrl("https://secure.bank.com/login")) == false,
          "通配符子域规则生效");
    CHECK(rules.scriptEnabledFor(QUrl("https://bank.com/login")) == true,
          "通配符规则不匹配裸域名");
    CHECK(rules.navigationModeFor(QUrl("https://example.org/portal/home")) == "off",
          "路径前缀规则生效");
    CHECK(rules.navigationModeFor(QUrl("https://example.org/other")) == "managed",
          "路径不匹配时使用默认规则");
    CHECK(rules.scriptEnabledFor(QUrl("https://unknown.test/")) == true,
          "未知站点使用安全默认值");

    // 损坏配置回退
    QVariantMap broken;
    broken.insert("default", "not-an-object");
    broken.insert("sites", "not-a-list");
    rules.setRulesForTesting(broken);
    CHECK(rules.scriptEnabledFor(QUrl("https://example.com/")) == true,
          "配置损坏时回退内建默认规则");
}

int main(int argc, char *argv[])
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QCoreApplication app(argc, argv);

    std::cout << "=================================================================" << std::endl;
    std::cout << "   Aetheris Loran - Web Runtime 核心算法自动化核验套件           " << std::endl;
    std::cout << "=================================================================" << std::endl;

    testSpatialNavigator();
    testInputController();
    testScrollPolicy();
    testBackPolicy();
    testSiteRules();

    std::cout << "\n-----------------------------------------------------------------" << std::endl;
    std::cout << "  通过: " << g_pass << "   失败: " << g_fail << std::endl;
    std::cout << "-----------------------------------------------------------------" << std::endl;

    return g_fail == 0 ? 0 : 1;
}