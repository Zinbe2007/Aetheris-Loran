cmake_minimum_required(VERSION 3.16)

project(AetherisLoran VERSION 1.0.0 LANGUAGES C CXX)
set(AETHERIS_VERSION_STRING "1.0.0" CACHE STRING "Full release version string")

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# 未显式指定时使用可发布构建；开发仍可 -DCMAKE_BUILD_TYPE=Debug 覆盖。
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE RelWithDebInfo CACHE STRING "Build type" FORCE)
endif()

find_package(Qt6 6.4 REQUIRED COMPONENTS Quick Qml Core Gui DBus Network Concurrent OpenGL Test)

# ------------------------------------------------------------------------------
# 凭据安全存储：WebDAV 等密文存储依赖 libsodium。
# ------------------------------------------------------------------------------
find_package(PkgConfig REQUIRED)
pkg_check_modules(SODIUM REQUIRED IMPORTED_TARGET libsodium)
message(STATUS "Aetheris credential security: libsodium ${SODIUM_VERSION}")

# ------------------------------------------------------------------------------
# Wayland Layer-Shell 底部操作提示栏 & foreign-toplevel 窗口监听
# ------------------------------------------------------------------------------
find_package(LayerShellQt QUIET)
pkg_check_modules(WAYLAND_CLIENT QUIET IMPORTED_TARGET wayland-client)
find_program(WAYLAND_SCANNER_BIN wayland-scanner)
set(AETHERIS_HAVE_FOREIGN_TOPLEVEL OFF)
set(AETHERIS_FOREIGN_TOPLEVEL_SOURCES "")
if(WAYLAND_CLIENT_FOUND AND WAYLAND_SCANNER_BIN)
    set(AETHERIS_FTL_XML "${CMAKE_CURRENT_SOURCE_DIR}/src/wayland/wlr-foreign-toplevel-management-unstable-v1.xml")
    if(EXISTS "${AETHERIS_FTL_XML}")
        set(AETHERIS_FTL_HEADER "${CMAKE_CURRENT_BINARY_DIR}/wlr-foreign-toplevel-management-unstable-v1-client-protocol.h")
        set(AETHERIS_FTL_CODE "${CMAKE_CURRENT_BINARY_DIR}/wlr-foreign-toplevel-management-unstable-v1-protocol.c")
        add_custom_command(
            OUTPUT "${AETHERIS_FTL_HEADER}" "${AETHERIS_FTL_CODE}"
            COMMAND "${WAYLAND_SCANNER_BIN}" client-header "${AETHERIS_FTL_XML}" "${AETHERIS_FTL_HEADER}"
            COMMAND "${WAYLAND_SCANNER_BIN}" private-code "${AETHERIS_FTL_XML}" "${AETHERIS_FTL_CODE}"
            DEPENDS "${AETHERIS_FTL_XML}"
            VERBATIM
        )
        set(AETHERIS_FOREIGN_TOPLEVEL_SOURCES
            src/wayland/toplevel_watcher.h
            src/wayland/toplevel_watcher.cpp
            "${AETHERIS_FTL_HEADER}"
            "${AETHERIS_FTL_CODE}"
        )
        set(AETHERIS_HAVE_FOREIGN_TOPLEVEL ON)
        message(STATUS "Aetheris Wayland foreign-toplevel watcher: ENABLED")
    endif()
endif()
if(NOT AETHERIS_HAVE_FOREIGN_TOPLEVEL)
    message(STATUS "Aetheris Wayland foreign-toplevel watcher: DISABLED (fallback to AppManager)")
endif()
if(LayerShellQt_FOUND)
    message(STATUS "Aetheris LayerShellQt action hint bar: ENABLED")
else()
    message(STATUS "Aetheris LayerShellQt action hint bar: DISABLED (in-window fallback)")
endif()

# ------------------------------------------------------------------------------
# 嵌入式 WebView 运行时（Qt WebEngine）为可选组件：
#   缺少 WebEngine 时项目仍可完整构建，只是不提供内置网页浏览视图。
#   启用方式：安装 qt6-webengine-dev / qml6-module-qtwebengine / qml6-module-qtwebchannel
# ------------------------------------------------------------------------------
option(AETHERIS_ENABLE_WEBENGINE "Build the embedded WebView runtime (Qt WebEngine)" ON)
set(AETHERIS_HAVE_WEBENGINE OFF)
if(AETHERIS_ENABLE_WEBENGINE)
    find_package(Qt6WebEngineQuick 6.4 QUIET)
    find_package(Qt6WebChannel 6.4 QUIET)
    if(Qt6WebEngineQuick_FOUND AND Qt6WebChannel_FOUND)
        set(AETHERIS_HAVE_WEBENGINE ON)
    endif()
endif()
if(AETHERIS_HAVE_WEBENGINE)
    message(STATUS "Aetheris WebView runtime: ENABLED (Qt WebEngine)")
else()
    message(STATUS "Aetheris WebView runtime: DISABLED (install qt6-webengine-dev to enable)")
endif()

# ------------------------------------------------------------------------------
# 首页影院预览视频（QtMultimedia）为可选运行时组件：
#   缺少 Qt6::Multimedia 时 Shell 仍可启动，首页视频层静默降级为静态渐变。
#   打包时通过 DEB Depends/Recommends 声明 qml6-module-qtmultimedia。
# ------------------------------------------------------------------------------
find_package(Qt6Multimedia 6.4 QUIET)
if(Qt6Multimedia_FOUND)
    message(STATUS "Aetheris cinematic video surface: ENABLED (Qt6 Multimedia)")
else()
    message(STATUS "Aetheris cinematic video surface: DISABLED (install qt6-multimedia-dev / qml6-module-qtmultimedia)")
endif()

qt_standard_project_setup()

qt_add_executable(appAetherisLoran
    main.cpp
    src/cli_test_runner.h
    src/cli_test_runner.cpp
    src/security/webengine_sandbox_guard.h
    src/security/webengine_sandbox_guard.cpp
    src/app_manager.h
    src/app_manager.cpp
    src/gamepad_manager.h
    src/gamepad_manager.cpp
    src/input_mode_controller.h
    src/input_mode_controller.cpp
    ${AETHERIS_FOREIGN_TOPLEVEL_SOURCES}
    src/system_service.h
    src/system_service.cpp
    src/system/package_manager.h
    src/system/package_manager.cpp
    src/system/hardware_inventory.h
    src/system/hardware_inventory.cpp
    src/system/system_admin_ops.h
    src/system/system_admin_ops.cpp
    src/system/system_admin_service.h
    src/system/system_admin_service.cpp
    src/system/update_service.h
    src/system/update_service.cpp
    src/system/system_info_client.h
    src/system/system_info_client.cpp
    src/system_apps_bridge.h
    src/system_apps_bridge.cpp
    src/input/fcitx5_input_engine.h
    src/input/fcitx5_input_engine.cpp
    src/media/mpv_backend.h
    src/media/mpv_backend.cpp
    src/media/media_scanner.h
    src/media/media_scanner.cpp
    src/media/media_scraper.h
    src/media/media_scraper.cpp
    src/media/thumbnail_generator.h
    src/media/thumbnail_generator.cpp
    src/media/media_player_controller.h
    src/media/media_player_controller.cpp
    src/media/mpv_video_item.h
    src/media/mpv_video_item.cpp
    src/media/media_engine.h
    src/media/media_engine.cpp
    src/media/music_player_controller.h
    src/media/music_player_controller.cpp
    src/media/media_provider.h
    src/media/media_provider.cpp
    src/media/system_media_orchestrator.h
    src/media/system_media_orchestrator.cpp
    src/media/builtin_media_providers.h
    src/media/builtin_media_providers.cpp
    src/media/mpris_media_provider.h
    src/media/mpris_media_provider.cpp
    src/web/spatial_focus_navigator.h
    src/web/spatial_focus_navigator.cpp
    src/web/web_input_controller.h
    src/web/web_input_controller.cpp
    src/web/web_scroll_controller.h
    src/web/web_scroll_controller.cpp
    src/web/web_back_controller.h
    src/web/web_back_controller.cpp
    src/web/web_site_rules.h
    src/web/web_site_rules.cpp
    src/web/web_page_bridge.h
    src/web/web_page_bridge.cpp
    src/web/web_input_router.h
    src/web/web_input_router.cpp
    src/browser/browser_store.h
    src/browser/browser_store.cpp
    src/browser/browser_tabs_model.h
    src/browser/browser_tabs_model.cpp
    src/browser/browser_service.h
    src/browser/browser_service.cpp
    src/browser/browser_pointer_controller.h
    src/browser/browser_pointer_controller.cpp
    src/terminal/terminal_bridge.h
    src/terminal/terminal_bridge.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
    src/webdav/webdav_client.h
    src/webdav/webdav_client.cpp
    src/webdav/webdav_service.h
    src/webdav/webdav_service.cpp
    src/licenses/license_registry.h
    src/licenses/license_registry.cpp
)

# QML 单例必须显式声明，否则 qt_add_qml_module 生成的 qmldir 会把它们当作普通类型。
set_source_files_properties(
    qml/services/NotificationCenter.qml
    qml/services/FeatureStatus.qml
    qml/services/WeatherService.qml
    qml/services/TaskManager.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)

qt_add_qml_module(appAetherisLoran
    URI Aetheris
    VERSION 1.0
    QML_FILES
        Main.qml
        qml/pages/HomeView.qml
        qml/pages/CinematicPreviewHome.qml
        qml/pages/CinematicVideoSurface.qml
        qml/pages/AppDrawerPage.qml
        qml/pages/SettingsPage.qml
        qml/pages/MediaCenterPage.qml
        qml/pages/MusicPage.qml
        qml/pages/FileManagerPage.qml
        qml/pages/TerminalPage.qml
        qml/pages/VideoPlayerPage.qml
        qml/pages/ImageViewerPage.qml
        qml/pages/MpvVideoSurface.qml
        qml/components/TopBar.qml
        qml/components/PageHeader.qml
        qml/components/AppShellScaffold.qml
        qml/components/SidebarNavItem.qml
        qml/components/ActionPillButton.qml
        qml/components/ListRowCard.qml
        qml/components/GridCard.qml
        qml/components/AetherisEmptyState.qml
        qml/components/AetherisModalFrame.qml
        qml/components/PluginExtensionSlot.qml
        qml/components/AppDock.qml
        qml/components/AppTile.qml
        qml/components/TopShelf.qml
        qml/components/MovieCarouselBar.qml
        qml/components/MovieHeroInfo.qml
        qml/components/ToastNotification.qml
        qml/components/VolumeOSD.qml
        qml/components/VolumeOSDWindow.qml
        qml/components/PowerDialog.qml
        qml/components/PowerMenuWindow.qml
        qml/components/TaskSwitcherWindow.qml
        qml/components/TaskSwitcherOverlay.qml
        qml/components/ActionHintBar.qml
        qml/components/ControllerActionBar.qml
        qml/components/ControllerKeyGlyph.qml
        qml/components/ActionBarWindow.qml
        qml/components/PaperBackground.qml
        qml/components/InputModePromptDialog.qml
        qml/components/InputDevicesPanel.qml
        qml/components/InputControlPanel.qml
        qml/components/DriverManagerPanel.qml
        qml/components/RepositoryManagerPanel.qml
        qml/components/LineGlyph.qml
        qml/components/NetworkIcon.qml
        qml/components/AetherisInputPanel.qml
        qml/components/InputCandidateStrip.qml
        qml/components/InputKeyboard.qml
        qml/components/InputKey.qml
        qml/components/AetherisTextField.qml
        qml/components/InputEngineStub.qml
        qml/components/NotificationOverlay.qml
        qml/theme/Theme.qml
        qml/theme/ScaleManager.qml
        qml/models/AppModel.qml
        qml/models/MoviePreviewModel.qml
        qml/services/AppService.qml
        qml/services/GamepadService.qml
        qml/services/FocusManager.qml
        qml/services/InputService.qml
        qml/services/SystemService.qml
        qml/services/ShellInterface.qml
        qml/services/MediaService.qml
        qml/services/MusicService.qml
        qml/services/FileService.qml
        qml/services/NotificationCenter.qml
        qml/services/FeatureStatus.qml
        qml/services/WeatherService.qml
        qml/services/TaskManager.qml
        qml/web/WebFocusRing.qml
        qml/web/WebViewPage.qml
        qml/browser/BrowserTheme.qml
        qml/browser/BrowserKeyHints.qml
        qml/browser/BrowserVirtualCursor.qml
        qml/browser/BrowserToolbar.qml
        qml/browser/BrowserStartPage.qml
        qml/browser/BrowserOverlayMenu.qml
        qml/browser/BrowserTabView.qml
        qml/browser/BrowserTabSwitcher.qml
        qml/browser/BrowserLibraryView.qml
        qml/browser/BrowserSettingsView.qml
        qml/browser/BrowserFindPanel.qml
        qml/browser/BrowserZoomPanel.qml
        qml/browser/BrowserShell.qml
        qml/browser/BrowserPage.qml
        qml/components/WebDavPanel.qml
        qml/components/OpenSourceNoticesPanel.qml
        qml/components/PluginManagerPanel.qml
        qml/components/PluginImportPicker.qml
        qml/components/PluginPreflightDialog.qml
        qml/components/PluginUninstallDialog.qml
        qml/components/PluginSettingsDialog.qml
        qml/components/PluginGlobalSettingsDialog.qml
        qml/components/WallpaperPanel.qml
        qml/components/LocalImagePicker.qml
        qml/components/LocalUpdatePicker.qml
    RESOURCES
        qml/services/qmldir
        qml/components/qmldir
        assets/wallpapers/default_wallpaper.jpg
        assets/icons/media.svg
        assets/icons/apps.svg
        assets/icons/folder.svg
        assets/icons/home.svg
        assets/icons/aetheris.svg
        assets/icons/settings.svg
        assets/icons/browser.svg
        assets/icons/play.svg
        assets/icons/music.svg
        assets/fonts/MaterialIconsRound-Regular.otf
        assets/fonts/MiSans-Regular.ttf
        assets/fonts/MiSans-Medium.ttf
        assets/fonts/MiSans-Demibold.ttf
        assets/fonts/MiSans-Bold.ttf
        assets/icons/shell/media.svg
        assets/icons/shell/music.svg
        assets/icons/shell/browser.svg
        assets/icons/shell/folder.svg
        assets/icons/shell/apps.svg
        assets/icons/shell/terminal.svg
        licenses/notices.json
        licenses/texts/Aetheris.txt
        licenses/texts/Apache-2.0.txt
        licenses/texts/BSD-3-Clause.txt
        licenses/texts/GPL-2.0.txt
        licenses/texts/GPL-3.0.txt
        licenses/texts/ISC.txt
        licenses/texts/LGPL-2.1.txt
        licenses/texts/LGPL-3.0.txt
        licenses/texts/MIT.txt
        licenses/texts/MIT-OR-Apache-2.0.txt
        licenses/texts/MiSans.txt
        resources/web/aetheris_agent.js
        assets/videos/interstellar_preview.mp4
        assets/videos/wandering_earth_preview.mp4
        assets/videos/oppenheimer_preview.mp4
        assets/videos/dune2_preview.mp4
        assets/videos/edgerunners_preview.mp4
    )

# 首页预览资源是功能的一部分：缺失时直接让配置阶段失败，
# 避免构建出一个“能启动但首页没有视频”的发布包。
foreach(_preview_asset
        assets/videos/interstellar_preview.mp4
        assets/videos/wandering_earth_preview.mp4
        assets/videos/oppenheimer_preview.mp4
        assets/videos/dune2_preview.mp4
        assets/videos/edgerunners_preview.mp4)
    if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/${_preview_asset}")
        message(FATAL_ERROR "Missing required home preview asset: ${_preview_asset}")
    endif()
endforeach()

target_compile_options(appAetherisLoran PRIVATE -Wall -Wextra)

target_link_libraries(appAetherisLoran
    PRIVATE
        Qt6::Quick
        Qt6::Qml
        Qt6::Core
        Qt6::Gui
        Qt6::OpenGL
        Qt6::DBus
        Qt6::Network
        Qt6::Concurrent
        PkgConfig::SODIUM
)

if(AETHERIS_HAVE_WEBENGINE)
    target_link_libraries(appAetherisLoran PRIVATE Qt6::WebEngineQuick Qt6::WebChannel)
    target_compile_definitions(appAetherisLoran PRIVATE AETHERIS_HAVE_WEBENGINE=1)
endif()

if(LayerShellQt_FOUND)
    target_link_libraries(appAetherisLoran PRIVATE LayerShellQt::Interface)
    target_compile_definitions(appAetherisLoran PRIVATE AETHERIS_HAVE_LAYERSHELLQT=1)
endif()

if(AETHERIS_HAVE_FOREIGN_TOPLEVEL)
    target_include_directories(appAetherisLoran PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
    target_link_libraries(appAetherisLoran PRIVATE PkgConfig::WAYLAND_CLIENT)
    target_compile_definitions(appAetherisLoran PRIVATE AETHERIS_HAVE_FOREIGN_TOPLEVEL=1)
endif()

if(Qt6Multimedia_FOUND)
    target_link_libraries(appAetherisLoran PRIVATE Qt6::Multimedia)
    target_compile_definitions(appAetherisLoran PRIVATE AETHERIS_HAVE_MULTIMEDIA=1)
endif()

option(AETHERIS_ENABLE_RUST_SYSTEM_INFO "Install the Rust system information service" OFF)
set(AETHERIS_SYSTEM_INFO_BINARY "" CACHE FILEPATH "Release aetheris-system-info binary built with Cargo")
set(AETHERIS_MUSIC_SERVICE_BINARY "" CACHE FILEPATH "Release aetheris-music-service binary built with Cargo")
set(AETHERIS_PLUGIN_HOST_BINARY "" CACHE FILEPATH "Release aetheris-plugin-host binary built with Cargo")
set(AETHERIS_PLATFORM_PROBE_BINARY "" CACHE FILEPATH "Release aetheris-platform-probe binary built with Cargo")
set(AETHERIS_INPUT_DAEMON_BINARY "" CACHE FILEPATH "Release aetheris-input-daemon binary built with Cargo")
set(AETHERIS_TERMINAL_DAEMON_BINARY "" CACHE FILEPATH "Release aetheris-terminal-daemon binary built with Cargo")
set(AETHERIS_UPDATE_BINARY "" CACHE FILEPATH "Release aetheris-update binary built with Cargo")
set(AETHERIS_HELLO_PLUGIN_BINARY "" CACHE FILEPATH "Release aetheris-hello-plugin binary built with Cargo")

# ------------------------------------------------------------------------------
# 网页运行时核心算法单元测试（不依赖 WebEngine，可在任意环境运行）
# ------------------------------------------------------------------------------
add_executable(test_web_navigation_engine
    tests/test_web_navigation_engine.cpp
    src/web/spatial_focus_navigator.h
    src/web/spatial_focus_navigator.cpp
    src/web/web_input_controller.h
    src/web/web_input_controller.cpp
    src/web/web_scroll_controller.h
    src/web/web_scroll_controller.cpp
    src/web/web_back_controller.h
    src/web/web_back_controller.cpp
    src/web/web_site_rules.h
    src/web/web_site_rules.cpp
)

target_link_libraries(test_web_navigation_engine
    PRIVATE
        Qt6::Core
        Qt6::Gui
)

# ------------------------------------------------------------------------------
# Aetheris Browser 数据层单元测试（用户隔离 / 历史 / 收藏 / 最近关闭 / 标签状态）
# 不依赖 WebEngine，可在无图形环境运行。
# ------------------------------------------------------------------------------
add_executable(test_browser_core
    tests/test_browser_core.cpp
    src/browser/browser_store.h
    src/browser/browser_store.cpp
    src/browser/browser_tabs_model.h
    src/browser/browser_tabs_model.cpp
)

target_link_libraries(test_browser_core PRIVATE Qt6::Core Qt6::Gui)

# ------------------------------------------------------------------------------
# 应用库展示过滤测试：入口白名单/隐藏映射保留
# ------------------------------------------------------------------------------
add_executable(test_app_library
    tests/test_app_library.cpp
    src/app_manager.h
    src/app_manager.cpp
)
target_include_directories(test_app_library PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_app_library PRIVATE Qt6::Core Qt6::Network)

add_executable(test_webdav
    tests/test_webdav.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
    src/webdav/webdav_client.h
    src/webdav/webdav_client.cpp
    src/webdav/webdav_service.h
    src/webdav/webdav_service.cpp
)
target_include_directories(test_webdav PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_webdav PRIVATE Qt6::Core Qt6::Network PkgConfig::SODIUM)

add_executable(test_webdav_recovery
    tests/test_webdav_recovery.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
    src/webdav/webdav_client.h
    src/webdav/webdav_client.cpp
    src/webdav/webdav_service.h
    src/webdav/webdav_service.cpp
)
target_include_directories(test_webdav_recovery PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_webdav_recovery PRIVATE Qt6::Core Qt6::Network Qt6::Test PkgConfig::SODIUM)

add_executable(test_webdav_negative
    tests/test_webdav_negative.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
    src/webdav/webdav_client.h
    src/webdav/webdav_client.cpp
    src/webdav/webdav_service.h
    src/webdav/webdav_service.cpp
)
target_include_directories(test_webdav_negative PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_webdav_negative PRIVATE Qt6::Core Qt6::Network Qt6::Test PkgConfig::SODIUM)

add_executable(test_webdav_seed
    tests/test_webdav_seed.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
)
target_include_directories(test_webdav_seed PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_webdav_seed PRIVATE Qt6::Core PkgConfig::SODIUM)

add_executable(test_webdav_integration
    tests/test_webdav_integration.cpp
    src/webdav/webdav_types.h
    src/webdav/webdav_types.cpp
    src/webdav/webdav_store.h
    src/webdav/webdav_store.cpp
    src/webdav/webdav_client.h
    src/webdav/webdav_client.cpp
    src/webdav/webdav_service.h
    src/webdav/webdav_service.cpp
)
target_include_directories(test_webdav_integration PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_webdav_integration PRIVATE Qt6::Core Qt6::Network Qt6::Test PkgConfig::SODIUM)

add_executable(test_system_service
    tests/test_system_service.cpp
    src/gamepad_manager.h
    src/gamepad_manager.cpp
    src/system_service.h
    src/system_service.cpp
    src/system/package_manager.h
    src/system/package_manager.cpp
)
target_include_directories(test_system_service PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

target_link_libraries(test_system_service
    PRIVATE
        Qt6::Core
        Qt6::Gui
        Qt6::DBus
        Qt6::Network
        PkgConfig::SODIUM
)

# Rust 系统信息客户端：解析/不可用降级始终测试；启用 Rust 安装时追加真实
# 私有 D-Bus 生命周期测试，使用同一个 Release 二进制。
add_executable(test_system_info_client
    tests/test_system_info_client.cpp
    src/system/system_info_client.h
    src/system/system_info_client.cpp
)
target_include_directories(test_system_info_client PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_system_info_client PRIVATE Qt6::Core Qt6::DBus Qt6::Test)
if(AETHERIS_ENABLE_RUST_SYSTEM_INFO)
    target_compile_definitions(test_system_info_client PRIVATE
        AETHERIS_SYSTEM_INFO_TEST_BINARY="${AETHERIS_SYSTEM_INFO_BINARY}")
endif()

add_executable(test_cursor_state_machine
    tests/test_cursor_state_machine.cpp
    src/app_manager.h
    src/app_manager.cpp
    src/gamepad_manager.h
    src/gamepad_manager.cpp
    src/input_mode_controller.h
    src/input_mode_controller.cpp
    ${AETHERIS_FOREIGN_TOPLEVEL_SOURCES}
)
target_include_directories(test_cursor_state_machine PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_BINARY_DIR})
target_link_libraries(test_cursor_state_machine
    PRIVATE
        Qt6::Core
        Qt6::Gui
        Qt6::DBus
        Qt6::Test
)
if(AETHERIS_HAVE_FOREIGN_TOPLEVEL)
    target_link_libraries(test_cursor_state_machine PRIVATE PkgConfig::WAYLAND_CLIENT)
endif()
if(LayerShellQt_FOUND)
    target_compile_definitions(test_cursor_state_machine PRIVATE AETHERIS_HAVE_LAYERSHELLQT)
    target_link_libraries(test_cursor_state_machine PRIVATE LayerShellQt::Interface)
endif()

# ------------------------------------------------------------------------------
# 系统管理单元测试：硬件检测解析 / 驱动白名单 / 软件源配置校验与回滚
# 不访问真实 /etc，不执行 pacman；使用临时目录验证。
# ------------------------------------------------------------------------------
add_executable(test_system_admin
    tests/test_system_admin.cpp
    src/system/hardware_inventory.h
    src/system/hardware_inventory.cpp
    src/system/system_admin_ops.h
    src/system/system_admin_ops.cpp
)
target_include_directories(test_system_admin PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(test_system_admin PRIVATE Qt6::Core Qt6::Network)

# ------------------------------------------------------------------------------
# 系统级媒体调度中心单元测试：注册 / 焦点仲裁 / 抢占记录 / 混音策略 / 退出清理
# 不依赖图形环境与真实音频设备。
# ------------------------------------------------------------------------------
add_executable(test_package_manager
    tests/test_package_manager.cpp
    src/system/package_manager.h
    src/system/package_manager.cpp
)
target_link_libraries(test_package_manager PRIVATE Qt6::Core)

add_executable(test_media_orchestrator
    tests/test_media_orchestrator.cpp
    src/media/media_provider.h
    src/media/media_provider.cpp
    src/media/system_media_orchestrator.h
    src/media/system_media_orchestrator.cpp
)

target_link_libraries(test_media_orchestrator PRIVATE Qt6::Core)

# ==============================================================================
# 安装与 CPack DEB 打包部署配置
# ==============================================================================
include(GNUInstallDirs)

# 发布所需源文件存在性门禁：任何一个缺失都在配置阶段失败，
# 而不是生成一个内容残缺、安装后才崩溃的包。
#
# 注意：这是“安装输入”清单，不是“源码保留”清单。
# 旧 X11 会话/Openbox/systemd unit 的源码仍保留在仓库中，但不再进入安装链路。
set(AETHERIS_REQUIRED_INSTALL_INPUTS
    main.cpp
    CMakeLists.txt
    session/aetheris-loran
    session/aetheris
    session/wayland/aetheris-wayland-session
    session/wayland/aetheris.desktop
    session/wayland/labwc/rc.xml
    session/wayland/fcitx5-profile
    assets/aetheris.desktop
    assets/fonts/MiSans-Regular.ttf
    assets/fonts/MiSans-Medium.ttf
    assets/fonts/MiSans-Demibold.ttf
    assets/fonts/MiSans-Bold.ttf
    assets/fonts/licenses/MiSans-License.txt
    assets/fonts/licenses/Apache-2.0-MaterialIcons.txt
    licenses/notices.json
    licenses/texts/MiSans.txt
    udev/70-aetheris-gamepad.rules
    session/aetheris-device-init
    systemd/aetheris-device-init.service
    systemd/90-aetheris-hardware.preset
    systemd/sddm.service.d/10-aetheris-hardware.conf
    systemd/user/aetheris-plugin-host.service
    systemd/user/aetheris-music-service.service
    resources/web/web_rules.example.json
    packaging/sddm/90-aetheris.conf
    packaging/sddm/themes/aetheris/Main.qml
    packaging/sddm/themes/aetheris/theme.conf
    packaging/sddm/themes/aetheris/background.png
    packaging/arch/aetheris.toml
    packaging/arch/catalog.json
    packaging/arch/sdk/Cargo.toml
    packaging/arch/protocol/Cargo.toml
    examples/hello-plugin/packaging/manifest.toml
)
if(AETHERIS_ENABLE_RUST_SYSTEM_INFO)
    if(NOT AETHERIS_SYSTEM_INFO_BINARY OR NOT EXISTS "${AETHERIS_SYSTEM_INFO_BINARY}")
        message(FATAL_ERROR "AETHERIS_ENABLE_RUST_SYSTEM_INFO requires an existing AETHERIS_SYSTEM_INFO_BINARY")
    endif()
    list(APPEND AETHERIS_REQUIRED_INSTALL_INPUTS
        services/system-info/packaging/systemd/aetheris-system-info.service
        services/system-info/packaging/systemd/90-aetheris-system-info.preset
        services/system-info/packaging/dbus/io.aetheris.SystemInfo1.conf
        services/system-info/packaging/dbus/io.aetheris.SystemInfo1.service
        services/system-info/packaging/sysusers.d/aetheris-system-info.conf
        services/system-info/packaging/config/system-info.toml
        services/system-info/packaging/aetheris-system-info.8
    )
endif()
foreach(_required_input ${AETHERIS_REQUIRED_INSTALL_INPUTS})
    if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/${_required_input}")
        message(FATAL_ERROR "Missing required packaging input: ${_required_input}")
    endif()
endforeach()

# 1. 主程序与 Wayland 会话入口
install(TARGETS appAetherisLoran
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
)

# 应用启动包装器仍保留；旧 X11 会话入口 aetheris-session、Openbox 配置与
# 对应 systemd unit 已从仓库移除，只保留 Wayland 会话与可选 XWayland 兼容代码。
install(PROGRAMS
    session/aetheris-loran
    session/aetheris
    DESTINATION ${CMAKE_INSTALL_BINDIR}
)

install(PROGRAMS
    session/wayland/aetheris-wayland-session
    DESTINATION ${CMAKE_INSTALL_BINDIR}
)

# 网页运行时站点规则示例（用户可复制到 ~/.config/aetheris/web_rules.json）
install(FILES resources/web/web_rules.example.json
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/web
)

# 2. 正式登录会话：只注册 Wayland（不再安装 xsessions/Openbox）
install(FILES session/wayland/aetheris.desktop
    DESTINATION ${CMAKE_INSTALL_DATADIR}/wayland-sessions
)

install(FILES session/wayland/labwc/rc.xml
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/labwc
)

# Fcitx 5 首次 profile 模板：仅当用户没有 profile 时由会话脚本复制，
# 不覆盖用户已有配置。
install(FILES session/wayland/fcitx5-profile
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/fcitx5
    RENAME profile
)

install(FILES assets/aetheris.desktop
    DESTINATION ${CMAKE_INSTALL_DATADIR}/applications
)

# 3. 专属图标资源（项目统一矢量图标 aetheris.svg）
install(FILES assets/icons/aetheris.svg
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps
    RENAME aetheris.svg
)

# 3.1 系统级字体：MiSans 既打包进 QML 资源，也注册到 fontconfig，
# 供 QtWebEngine、SDDM、Fcitx 与外部应用使用。MiSans 不是开源字体，
# 许可与再分发限制见安装的 MiSans-License.txt。
install(FILES
    assets/fonts/MiSans-Regular.ttf
    assets/fonts/MiSans-Medium.ttf
    assets/fonts/MiSans-Demibold.ttf
    assets/fonts/MiSans-Bold.ttf
    DESTINATION ${CMAKE_INSTALL_DATADIR}/fonts/misans
)
install(FILES
    assets/fonts/licenses/MiSans-License.txt
    assets/fonts/licenses/Apache-2.0-MaterialIcons.txt
    DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/aetheris-loran
)
install(FILES assets/fonts/README.md
    DESTINATION ${CMAKE_INSTALL_DATADIR}/doc/aetheris-loran
    RENAME FONTS.md
)
install(FILES licenses/notices.json
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/licenses
)
install(DIRECTORY licenses/texts
    DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/aetheris-loran
)
install(FILES packaging/arch/aetheris.toml DESTINATION /etc/aetheris)
install(FILES packaging/fontconfig/99-aetheris-zh-cn.conf DESTINATION /usr/share/aetheris/fontconfig)
install(FILES packaging/arch/catalog.json DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugins)
if(AETHERIS_MUSIC_SERVICE_BINARY AND EXISTS "${AETHERIS_MUSIC_SERVICE_BINARY}")
    install(PROGRAMS "${AETHERIS_MUSIC_SERVICE_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-music-service)
endif()
if(AETHERIS_PLATFORM_PROBE_BINARY AND EXISTS "${AETHERIS_PLATFORM_PROBE_BINARY}")
    install(PROGRAMS "${AETHERIS_PLATFORM_PROBE_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-platform-probe)
endif()
if(AETHERIS_INPUT_DAEMON_BINARY AND EXISTS "${AETHERIS_INPUT_DAEMON_BINARY}")
    install(PROGRAMS "${AETHERIS_INPUT_DAEMON_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-input-daemon)
endif()
if(AETHERIS_TERMINAL_DAEMON_BINARY AND EXISTS "${AETHERIS_TERMINAL_DAEMON_BINARY}")
    install(PROGRAMS "${AETHERIS_TERMINAL_DAEMON_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-terminal-daemon)
endif()
if(AETHERIS_UPDATE_BINARY AND EXISTS "${AETHERIS_UPDATE_BINARY}")
    install(PROGRAMS "${AETHERIS_UPDATE_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-update)
endif()
install(FILES packaging/polkit/io.aetheris.update.policy
    DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/actions)
if(AETHERIS_PLUGIN_HOST_BINARY AND AETHERIS_HELLO_PLUGIN_BINARY)
    install(PROGRAMS "${AETHERIS_PLUGIN_HOST_BINARY}" DESTINATION ${CMAKE_INSTALL_BINDIR})
    install(PROGRAMS "${AETHERIS_HELLO_PLUGIN_BINARY}"
        DESTINATION ${CMAKE_INSTALL_LIBDIR}/aetheris/plugins/hello-plugin/bin
        RENAME aetheris-hello-plugin)
    install(FILES examples/hello-plugin/packaging/manifest.toml
        DESTINATION ${CMAKE_INSTALL_LIBDIR}/aetheris/plugins/hello-plugin)
endif()
install(FILES packaging/arch/sdk/Cargo.toml DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk)
install(DIRECTORY services/plugin-sdk/src DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk)
install(FILES packaging/arch/protocol/Cargo.toml
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk/plugin-protocol)
install(DIRECTORY services/plugin-protocol/src
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk/plugin-protocol)
install(FILES services/music-provider-api/Cargo.toml
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk/music-provider-api)
install(DIRECTORY services/music-provider-api/src
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris/plugin-sdk/music-provider-api)

# 3.2 用户级守护服务
install(FILES
    systemd/user/aetheris-plugin-host.service
    systemd/user/aetheris-music-service.service
    DESTINATION /usr/lib/systemd/user
)

if(AETHERIS_ENABLE_RUST_SYSTEM_INFO)
    install(PROGRAMS "${AETHERIS_SYSTEM_INFO_BINARY}"
        DESTINATION ${CMAKE_INSTALL_BINDIR}
        RENAME aetheris-system-info
    )
    install(FILES services/system-info/packaging/systemd/aetheris-system-info.service
        DESTINATION /usr/lib/systemd/system
    )
    install(FILES services/system-info/packaging/systemd/90-aetheris-system-info.preset
        DESTINATION /usr/lib/systemd/system-preset
    )
    install(FILES services/system-info/packaging/dbus/io.aetheris.SystemInfo1.conf
        DESTINATION /usr/share/dbus-1/system.d
    )
    install(FILES services/system-info/packaging/dbus/io.aetheris.SystemInfo1.service
        DESTINATION /usr/share/dbus-1/system-services
    )
    install(FILES services/system-info/packaging/sysusers.d/aetheris-system-info.conf
        DESTINATION /usr/lib/sysusers.d
    )
    install(FILES services/system-info/packaging/config/system-info.toml
        DESTINATION /etc/aetheris
    )
    install(FILES services/system-info/packaging/aetheris-system-info.8
        DESTINATION ${CMAKE_INSTALL_MANDIR}/man8
    )
endif()

# 4. Udev 手柄权限规则
# SDDM：品牌化回退登录主题 + 自动登录/Session 策略
install(FILES packaging/sddm/90-aetheris.conf
    DESTINATION /etc/sddm.conf.d
)
install(DIRECTORY packaging/sddm/themes/aetheris
    DESTINATION ${CMAKE_INSTALL_DATADIR}/sddm/themes
)

# 4.1 可逆静默启动管理脚本与 Plymouth 开机主题
install(PROGRAMS packaging/boot/aetheris-silent-boot
    DESTINATION ${CMAKE_INSTALL_LIBDIR}/aetheris
)
install(DIRECTORY packaging/plymouth/themes/aetheris
    DESTINATION ${CMAKE_INSTALL_DATADIR}/plymouth/themes
)

install(PROGRAMS session/aetheris-device-init
    DESTINATION ${CMAKE_INSTALL_LIBDIR}/aetheris
)
install(FILES systemd/aetheris-device-init.service
    DESTINATION /usr/lib/systemd/system
)
install(FILES systemd/90-aetheris-hardware.preset
    DESTINATION /usr/lib/systemd/system-preset
)
install(FILES systemd/sddm.service.d/10-aetheris-hardware.conf
    DESTINATION /usr/lib/systemd/system/sddm.service.d
)

install(FILES udev/70-aetheris-gamepad.rules
    DESTINATION /usr/lib/udev/rules.d
)

# ==============================================================================
# CTest 注册（Phase 4 工程化的第一步）
# 之前测试二进制只能手工逐个运行，CI/回归很容易漏测。这里把纯逻辑/服务
# 单测注册进 CTest；需要真实桌面会话的 Python/Xephyr 套件仍由
# tests/run_all_tests.py 负责。
# ==============================================================================
include(CTest)
if(BUILD_TESTING)
    set(AETHERIS_UNIT_TESTS
        test_web_navigation_engine
        test_browser_core
        test_app_library
        test_system_service
        test_system_info_client
        test_cursor_state_machine
        test_package_manager
        test_media_orchestrator
        test_system_admin
        test_webdav
    )
    foreach(_aetheris_test ${AETHERIS_UNIT_TESTS})
        add_test(NAME ${_aetheris_test} COMMAND $<TARGET_FILE:${_aetheris_test}>)
        set_tests_properties(${_aetheris_test} PROPERTIES
            ENVIRONMENT "QT_ASSUME_STDERR_HAS_CONSOLE=1"
            TIMEOUT 180
        )
    endforeach()
    if(AETHERIS_ENABLE_RUST_SYSTEM_INFO)
        set_tests_properties(test_system_info_client PROPERTIES
            ENVIRONMENT "AETHERIS_SYSTEM_INFO_TEST_BINARY=${AETHERIS_SYSTEM_INFO_BINARY};QT_ASSUME_STDERR_HAS_CONSOLE=1"
            TIMEOUT 60)
    endif()
endif()

# 7. 构建来源与版本戳：发布包可追溯到确切的源码提交。
# 源码 tarball 没有 .git；发布构建通过 -DAETHERIS_GIT_COMMIT=<sha> 注入。
set(AETHERIS_GIT_COMMIT "" CACHE STRING "Override git commit for reproducible source builds")
set(AETHERIS_GIT_DIRTY_VALUE "false")
if(NOT AETHERIS_GIT_COMMIT)
    execute_process(
        COMMAND git rev-parse HEAD
        WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
        OUTPUT_VARIABLE AETHERIS_GIT_COMMIT
        RESULT_VARIABLE AETHERIS_GIT_RESULT
        OUTPUT_STRIP_TRAILING_WHITESPACE
        ERROR_QUIET
    )
    if(NOT AETHERIS_GIT_RESULT EQUAL 0)
        set(AETHERIS_GIT_COMMIT "")
    else()
        execute_process(
            COMMAND git status --porcelain
            WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
            OUTPUT_VARIABLE AETHERIS_GIT_DIRTY
            OUTPUT_STRIP_TRAILING_WHITESPACE
            ERROR_QUIET
        )
        if(AETHERIS_GIT_DIRTY)
            set(AETHERIS_GIT_DIRTY_VALUE "true")
        endif()
    endif()
endif()
if(NOT AETHERIS_GIT_COMMIT)
    set(AETHERIS_GIT_COMMIT "unknown")
endif()
string(TIMESTAMP AETHERIS_BUILD_TIMESTAMP "%Y-%m-%dT%H:%M:%SZ" UTC)
if(Qt6Multimedia_FOUND)
    set(AETHERIS_JSON_MULTIMEDIA "true")
else()
    set(AETHERIS_JSON_MULTIMEDIA "false")
endif()
if(AETHERIS_HAVE_WEBENGINE)
    set(AETHERIS_JSON_WEBENGINE "true")
else()
    set(AETHERIS_JSON_WEBENGINE "false")
endif()
target_compile_definitions(appAetherisLoran PRIVATE
    AETHERIS_VERSION="${AETHERIS_VERSION_STRING}"
    AETHERIS_GIT_COMMIT="${AETHERIS_GIT_COMMIT}"
    AETHERIS_BUILD_TIMESTAMP="${AETHERIS_BUILD_TIMESTAMP}"
)

file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/aetheris-build-info.json"
"{
  \"package\": \"aetheris-loran\",
  \"version\": \"${AETHERIS_VERSION_STRING}\",
  \"git_commit\": \"${AETHERIS_GIT_COMMIT}\",
  \"git_dirty\": ${AETHERIS_GIT_DIRTY_VALUE},
  \"build_timestamp_utc\": \"${AETHERIS_BUILD_TIMESTAMP}\",
  \"qt_multimedia\": ${AETHERIS_JSON_MULTIMEDIA},
  \"qt_webengine\": ${AETHERIS_JSON_WEBENGINE}
}
")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/aetheris-build-info.json"
    DESTINATION ${CMAKE_INSTALL_DATADIR}/aetheris
)

# ==============================================================================
# CPack DEB 规范定义（实验性，默认关闭）
# ------------------------------------------------------------------------------
# Debian 不在 0.9 支持矩阵；该路径不作为 Arch/0.9 Gate。默认不生成 DEB，避免
# 把旧 X11 依赖误带入产品构建。需要对照时显式 -DAETHERIS_ENABLE_DEB_PACKAGING=ON。
# ==============================================================================
option(AETHERIS_ENABLE_DEB_PACKAGING "Build experimental DEB package (not supported for 0.9)" OFF)
if(AETHERIS_ENABLE_DEB_PACKAGING)
set(CPACK_GENERATOR "DEB")
set(CPACK_PACKAGE_NAME "aetheris-loran")
set(CPACK_PACKAGE_VENDOR "Aetheris Team")
set(CPACK_PACKAGE_VERSION "${AETHERIS_VERSION_STRING}")
set(CPACK_PACKAGE_CONTACT "Aetheris Team")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Aetheris 观澜 · 10-Foot 大屏智能终端操作系统 Shell")
set(CPACK_PACKAGE_HOMEPAGE_URL "https://github.com/Zinbe2007/Aetheris-Loran")

set(CPACK_SET_DESTDIR ON)
set(CPACK_DEBIAN_PACKAGE_SECTION "graphics")
set(CPACK_DEBIAN_PACKAGE_PRIORITY "optional")
set(CPACK_DEBIAN_PACKAGE_HOMEPAGE "https://github.com/Zinbe2007/Aetheris-Loran")
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)

# 准确的运行时依赖声明 (Qt6 QML 运行环境, SVG, Wayland 合成器, 音频服务, 网络管理, DBus)
# 不再声明 openbox/wmctrl/xdotool/x11-xserver-utils：Aetheris 核心只用 Wayland。
set(CPACK_DEBIAN_PACKAGE_DEPENDS "qml6-module-qtquick, qml6-module-qtquick-controls, qml6-module-qtquick-layouts, qml6-module-qtqml, qml6-module-qtqml-models, qml6-module-qtmultimedia, libqt6multimedia6, libqt6opengl6, libmpv2, libqt6svg6, wireplumber | pulseaudio-utils, network-manager, dbus, hicolor-icon-theme, fcitx5, fcitx5-chinese-addons, fcitx5-frontend-qt6, fcitx5-frontend-gtk3, qml6-module-qtwebengine, qml6-module-qtwebchannel, libqt6webenginequick6, libqt6webchannel6")

# 可选增强组件：缺失时对应功能明确降级，不影响 Shell 启动。
set(CPACK_DEBIAN_PACKAGE_RECOMMENDS "google-chrome-stable | chromium | chromium-browser, ffmpeg, udisks2, iputils-ping, polkitd")

include(CPack)
endif()

