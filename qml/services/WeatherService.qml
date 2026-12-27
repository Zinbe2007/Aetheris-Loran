pragma Singleton
import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 天气服务 (WeatherService)
// =============================================================================
// 真实性约定：
// - 未配置 AETHERIS_WEATHER_LAT / AETHERIS_WEATHER_LON 时，不显示任何天气文案；
// - 配置后通过 Open-Meteo 公共 API 获取真实当前天气；
// - 网络失败时保留最近一次成功缓存，并明确标注数据时间/错误；
// - 不做任何硬编码天气文案或默认温度。
// =============================================================================

QtObject {
    id: service

    // 注意：QML 的 Number("") === 0。main.cpp 用空环境变量注入时，
// 旧写法会把“未配置”误判为赤道/本初子午线 (0,0) 并真的去请求天气。
    // 必须把空串、null 与未定义统一视为未配置。
    function coordinateValue(value) {
        if (value === undefined || value === null) return NaN
        var text = String(value).trim()
        if (text === "") return NaN
        var v = Number(text)
        return isFinite(v) ? v : NaN
    }
    readonly property real latitude: (typeof WeatherLatitude !== "undefined")
                                     ? coordinateValue(WeatherLatitude) : NaN
    readonly property real longitude: (typeof WeatherLongitude !== "undefined")
                                      ? coordinateValue(WeatherLongitude) : NaN
    readonly property string locationName: (typeof WeatherLocationName !== "undefined"
                                            && String(WeatherLocationName).length > 0)
                                           ? String(WeatherLocationName) : ""

    readonly property bool configured: isFinite(latitude) && isFinite(longitude)
    property string displayText: ""
    property string detailText: ""
    property string lastUpdated: ""
    property bool loading: false
    property int state: FeatureStatus.uninitialized

    property int taskId: -1
    property var _request: null
    property var _timer: Timer {
        interval: 30 * 60 * 1000
        repeat: true
        running: service.configured
        onTriggered: service.refresh()
    }

    Component.onCompleted: {
        if (!service.configured) {
            service.state = FeatureStatus.unavailable
            service.displayText = ""
            service.detailText = "天气未配置（需要 AETHERIS_WEATHER_LAT / LON）"
            FeatureStatus.set("weather", FeatureStatus.unavailable, service.detailText)
            return
        }
        service.loadCache()
        service.refresh()
    }

    function cacheKey() { return "weather.cache.v1" }

    function loadCache() {
        if (typeof NativeSystemService === "undefined" || !NativeSystemService)
            return
        var raw = NativeSystemService.getSetting(cacheKey(), "")
        if (!raw) return
        try {
            var cached = JSON.parse(String(raw))
            if (cached && cached.text) {
                service.displayText = String(cached.text)
                service.lastUpdated = String(cached.updated || "")
                service.detailText = "缓存数据 " + service.lastUpdated
                service.state = FeatureStatus.available
                FeatureStatus.set("weather", FeatureStatus.available, service.detailText)
            }
        } catch (e) {}
    }

    function saveCache(text) {
        if (typeof NativeSystemService === "undefined" || !NativeSystemService)
            return
        NativeSystemService.saveSetting(cacheKey(), JSON.stringify({
            text: text,
            updated: service.lastUpdated
        }))
    }

    function weatherText(code) {
        if (code === 0) return "晴"
        if (code === 1 || code === 2) return "少云"
        if (code === 3) return "阴"
        if (code === 45 || code === 48) return "雾"
        if (code >= 51 && code <= 57) return "毛毛雨"
        if (code >= 61 && code <= 67) return "雨"
        if (code >= 71 && code <= 77) return "雪"
        if (code >= 80 && code <= 82) return "阵雨"
        if (code >= 85 && code <= 86) return "阵雪"
        if (code >= 95) return "雷暴"
        return "未知天气"
    }

    function refresh() {
        if (!service.configured) {
            service.state = FeatureStatus.unavailable
            service.displayText = ""
            service.detailText = "天气未配置"
            FeatureStatus.set("weather", FeatureStatus.unavailable, service.detailText)
            return
        }
        if (service.loading)
            return
        service.loading = true
        service.state = FeatureStatus.busy
        FeatureStatus.set("weather", FeatureStatus.busy, "正在获取天气...")
        service.taskId = TaskManager.begin("weather.refresh", "天气更新", 15000)

        var url = "https://api.open-meteo.com/v1/forecast?latitude=" + service.latitude
                + "&longitude=" + service.longitude
                + "&current=temperature_2m,weather_code&timezone=auto"
        var req = new XMLHttpRequest()
        service._request = req
        TaskManager.registerCancel(service.taskId, function() {
            try { req.abort() } catch (e) {}
            service.loading = false
            service.taskId = -1
        })
        req.onreadystatechange = function() {
            if (req.readyState !== XMLHttpRequest.DONE)
                return
            service.loading = false
            if (req.status !== 200) {
                service.state = service.displayText.length > 0 ? FeatureStatus.available : FeatureStatus.unavailable
                service.detailText = "天气请求失败（HTTP " + req.status + "）"
                FeatureStatus.set("weather", service.state, service.detailText)
                if (service.taskId >= 0) {
                    TaskManager.fail(service.taskId, service.detailText)
                    service.taskId = -1
                }
                return
            }
            try {
                var data = JSON.parse(req.responseText)
                var current = data.current || {}
                var temp = Number(current.temperature_2m)
                var code = Number(current.weather_code)
                if (!isFinite(temp) || !isFinite(code))
                    throw new Error("invalid weather payload")
                var prefix = service.locationName.length > 0 ? service.locationName + " " : ""
                service.displayText = prefix + service.weatherText(code) + " " + Math.round(temp) + "°C"
                service.lastUpdated = Qt.formatDateTime(new Date(), "yyyy-MM-dd hh:mm")
                service.detailText = "更新于 " + service.lastUpdated
                service.state = FeatureStatus.available
                FeatureStatus.set("weather", FeatureStatus.available, service.detailText)
                service.saveCache(service.displayText)
                if (service.taskId >= 0) {
                    TaskManager.finish(service.taskId, service.detailText)
                    service.taskId = -1
                }
            } catch (e) {
                service.state = service.displayText.length > 0 ? FeatureStatus.available : FeatureStatus.failure
                service.detailText = "天气数据解析失败: " + e.message
                FeatureStatus.set("weather", service.state, service.detailText)
                if (service.taskId >= 0) {
                    TaskManager.fail(service.taskId, service.detailText)
                    service.taskId = -1
                }
            }
        }
        req.open("GET", url)
        req.send()
    }
}