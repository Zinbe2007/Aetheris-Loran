#include <QCoreApplication>
#include <QTemporaryDir>
#include <QVariantList>
#include <QVariantMap>
#include <QDebug>
#include <iostream>

#include "../src/browser/browser_store.h"
#include "../src/browser/browser_tabs_model.h"

// =============================================================================
// Aetheris Browser - 数据层与标签模型单元测试
// =============================================================================
// 覆盖：用户目录隔离、历史去重、收藏、最近关闭标签、设置持久化、会话恢复、
//       标签创建/激活/关闭/隐私集合隔离。不依赖 WebEngine 与图形环境。
// =============================================================================

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, label)                                                       \
    do {                                                                         \
        if (cond) { ++g_pass; std::cout << "  [PASS] " << label << std::endl; }   \
        else { ++g_fail; std::cerr << "  [FAIL] " << label                        \
                                   << "  (line " << __LINE__ << ")" << std::endl; } \
    } while (0)

static QVariantMap findUrl(const QVariantList &list, const QString &url)
{
    for (const QVariant &item : list) {
        const QVariantMap map = item.toMap();
        if (map.value(QStringLiteral("url")).toString() == url)
            return map;
    }
    return {};
}

static void testStoreUserIsolation()
{
    std::cout << "\n== 1. 用户数据目录隔离 (BrowserStore) ==" << std::endl;
    BrowserStore store;
    store.setUser(QStringLiteral("user_admin"));
    CHECK(store.rootPath().contains(QStringLiteral("user_admin")),
          "管理员使用独立 profile 目录");
    store.clearAll();

    store.recordVisit(QStringLiteral("https://example.com/a"),
                      QStringLiteral("Example A"), QString());
    store.recordVisit(QStringLiteral("https://example.com/b"),
                      QStringLiteral("Example B"), QString());
    CHECK(store.history().size() == 2, "历史记录写入两个站点");

    store.recordVisit(QStringLiteral("https://example.com/a"),
                      QStringLiteral("Example A Updated"), QString());
    CHECK(store.history().size() == 2, "同一 URL 不重复写入历史");
    const QVariantMap first = store.history().first().toMap();
    CHECK(first.value(QStringLiteral("url")).toString() == QStringLiteral("https://example.com/a"),
          "重复访问的 URL 置顶");
    CHECK(first.value(QStringLiteral("title")).toString() == QStringLiteral("Example A Updated"),
          "历史标题更新为最新标题");
    CHECK(first.value(QStringLiteral("visitCount")).toInt() == 2, "访问次数累计");

    store.setUser(QStringLiteral("user_kids"));
    CHECK(store.history().isEmpty(), "切换用户后历史完全隔离");
    CHECK(store.rootPath().contains(QStringLiteral("user_kids")),
          "儿童用户使用独立 profile 目录");
    store.recordVisit(QStringLiteral("https://kids.example.com"),
                      QStringLiteral("Kids"), QString());
    CHECK(store.history().size() == 1, "儿童用户写入自己的历史");

    store.setUser(QStringLiteral("user_admin"));
    CHECK(store.history().size() == 2, "切回管理员后恢复原历史");
    CHECK(store.history().first().toMap().value(QStringLiteral("url")).toString()
          == QStringLiteral("https://example.com/a"), "管理员历史未被儿童数据污染");

    CHECK(store.isBookmarked(QStringLiteral("https://example.com/a")) == false,
          "未收藏站点返回 false");
    CHECK(store.addBookmark(QStringLiteral("Example A"),
                            QStringLiteral("https://example.com/a"), QString()) == true,
          "添加收藏成功");
    CHECK(store.isBookmarked(QStringLiteral("https://example.com/a")) == true,
          "收藏状态可查询");
    CHECK(store.addBookmark(QStringLiteral("Duplicate"),
                            QStringLiteral("https://example.com/a"), QString()) == false,
          "重复收藏被拒绝");
    CHECK(store.toggleBookmark(QStringLiteral("Example A"),
                               QStringLiteral("https://example.com/a"), QString()) == false,
          "再次切换收藏为移除");
    CHECK(store.bookmarks().isEmpty(), "收藏移除后列表为空");

    store.pushClosedTab(QStringLiteral("https://example.com/c"), QStringLiteral("Closed C"));
    CHECK(store.closedTabs().size() == 1, "最近关闭标签写入");
    const QVariantMap closed = store.takeClosedTab();
    CHECK(closed.value(QStringLiteral("url")).toString() == QStringLiteral("https://example.com/c"),
          "恢复最近关闭标签返回正确 URL");
    CHECK(store.closedTabs().isEmpty(), "恢复后列表出栈");

    store.setSetting(QStringLiteral("desktopUserAgent"), false);
    CHECK(store.setting(QStringLiteral("desktopUserAgent"), true).toBool() == false,
          "设置项覆盖默认值");
    CHECK(store.setting(QStringLiteral("not-exist"), 42).toInt() == 42,
          "未知设置返回调用方默认值");

    QVariantList sessionTabs;
    sessionTabs.append(QVariantMap {
        { QStringLiteral("url"), QStringLiteral("https://example.com/a") },
        { QStringLiteral("title"), QStringLiteral("Example A") }
    });
    store.saveSession(sessionTabs, 0);
    store.setUser(QStringLiteral("user_secondary"));
    store.setUser(QStringLiteral("user_admin"));
    CHECK(store.session().value(QStringLiteral("tabs")).toList().size() == 1,
          "会话在用户切换后仍可从磁盘恢复");
    CHECK(store.setting(QStringLiteral("desktopUserAgent"), true).toBool() == false,
          "设置持久化到该用户目录");
    CHECK(qFuzzyCompare(store.setting(QStringLiteral("defaultZoom"), 0.0).toDouble(), 1.5),
          "大屏默认缩放为 150% (1.5)");
    CHECK(store.quickLinks().size() >= 1, "默认起始页快捷站点非空");
    CHECK(store.addQuickLink(QStringLiteral("Example Custom"), QStringLiteral("https://custom.example")),
          "起始页添加快捷站点成功");
    CHECK(store.addQuickLink(QStringLiteral("Duplicate"), QStringLiteral("https://custom.example")) == false,
          "重复快捷站点被拒绝");
    CHECK(store.removeQuickLink(QStringLiteral("https://custom.example")),
          "起始页移除快捷站点成功");
}

static void testTabsModel()
{
    std::cout << "\n== 2. 标签页状态模型 (BrowserTabsModel) ==" << std::endl;
    BrowserTabsModel model;
    CHECK(model.count() == 0, "初始没有标签");
    CHECK(model.activeTabId() == -1, "初始没有激活标签");

    const int a = model.addTab(QStringLiteral("https://a.example"));
    const int b = model.addTab(QStringLiteral("https://b.example"));
    const int c = model.addTab(QStringLiteral("https://c.example"));
    CHECK(model.count() == 3, "创建三个标签");
    CHECK(model.activeTabId() == c, "最后创建的标签激活");

    model.activateTab(a);
    CHECK(model.activeTabId() == a, "切换到第一个标签");
    CHECK(model.activeIndex() == 0, "激活索引正确");

    model.updateTab(a, QStringLiteral("A title"), QStringLiteral("https://a.example/page"),
                    QStringLiteral("https://a.example/favicon.ico"),
                    true, false, false, 100);
    const auto *tab = model.tabById(a);
    CHECK(tab && tab->title == QStringLiteral("A title"), "标题状态回写");
    CHECK(tab && tab->canGoBack == true, "后退状态回写");
    CHECK(tab && tab->url == QStringLiteral("https://a.example/page"), "URL 状态回写");

    model.removeTab(a);
    CHECK(model.count() == 2, "关闭标签后数量减少");
    CHECK(model.activeTabId() == b, "关闭激活标签后自动切换到相邻标签");
    CHECK(model.tabById(a) == nullptr, "关闭的标签从模型移除");

    model.requestLoad(b, QStringLiteral("https://b.example/next"));
    const auto *bTab = model.tabById(b);
    CHECK(bTab && bTab->initialUrl == QStringLiteral("https://b.example/next"),
          "导航请求写入 initialUrl");
    CHECK(bTab && bTab->loadSerial == 2, "导航请求递增 loadSerial 触发 QML 加载");

    model.setTabError(b, QStringLiteral("render process gone"), true);
    model.updateTab(b, QString(), QString(), QString(), false, false, false, 0);
    const auto *errorTab = model.tabById(b);
    CHECK(errorTab && errorTab->crashed, "普通状态回写不会误清除崩溃状态");
    CHECK(errorTab && errorTab->errorText == QStringLiteral("render process gone"),
          "普通状态回写不会误清除错误文本");
    model.clearTabError(b);
    const auto *clearedTab = model.tabById(b);
    CHECK(clearedTab && !clearedTab->crashed && clearedTab->errorText.isEmpty(),
          "成功加载后可显式清除错误状态");

    model.setPrivateMode(true);
    CHECK(model.count() == 0, "隐私集合初始为空");
    const int p = model.addTab(QStringLiteral("https://private.example"));
    CHECK(model.privateMode() == true, "隐私模式标记生效");
    CHECK(model.count() == 1, "隐私标签写入隐私集合");

    model.discardPrivateTabs();
    CHECK(model.count() == 0, "退出隐私模式清空隐私标签");
    model.setPrivateMode(false);
    CHECK(model.count() == 2, "普通标签集合保持不变");
    CHECK(model.tabById(p) == nullptr, "隐私标签不会泄漏到普通集合");

    QVariantList state;
    state.append(QVariantMap {
        { QStringLiteral("url"), QStringLiteral("https://restore.example") },
        { QStringLiteral("title"), QStringLiteral("Restored") }
    });
    model.importState(state, 0);
    CHECK(model.count() == 1, "会话导入恢复标签");
    CHECK(model.activeTabId() >= 0, "会话导入后激活标签");
}

int main(int argc, char *argv[])
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QTemporaryDir temp;
    qputenv("AETHERIS_BROWSER_DATA_DIR", temp.path().toUtf8());
    QCoreApplication app(argc, argv);

    std::cout << "=================================================================" << std::endl;
    std::cout << "   Aetheris Browser - 数据层 / 标签模型单元核验套件              " << std::endl;
    std::cout << "=================================================================" << std::endl;

    testStoreUserIsolation();
    testTabsModel();

    std::cout << "\n-----------------------------------------------------------------" << std::endl;
    std::cout << "  通过: " << g_pass << "   失败: " << g_fail << std::endl;
    std::cout << "-----------------------------------------------------------------" << std::endl;
    return g_fail == 0 ? 0 : 1;
}