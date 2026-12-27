import QtQuick
import "../qml/services"

// 天气未配置守卫：空字符串/空白/null 不能被当成 0,0 坐标。
Window {
    id: test
    visible: true
    width: 1
    height: 1

    Component.onCompleted: Qt.callLater(test.run)

    function run() {
        var bad = []

        if (!isNaN(WeatherService.coordinateValue("")))
            bad.push("空字符串被当作坐标 0")
        if (!isNaN(WeatherService.coordinateValue("   ")))
            bad.push("空白字符串被当作坐标 0")
        if (!isNaN(WeatherService.coordinateValue(null)))
            bad.push("null 被当作坐标 0")
        if (!isNaN(WeatherService.coordinateValue(undefined)))
            bad.push("undefined 被当作坐标 0")
        if (WeatherService.coordinateValue("39.9042") !== 39.9042)
            bad.push("合法纬度解析失败")
        if (!isNaN(WeatherService.coordinateValue("abc")))
            bad.push("非法字符串未回退为 NaN")

        // 本测试进程没有注入 WeatherLatitude/Longitude。
        if (WeatherService.configured)
            bad.push("未配置坐标却报告 configured=true")
        if (WeatherService.displayText !== "")
            bad.push("未配置坐标却显示天气文案: " + WeatherService.displayText)

        if (bad.length > 0) {
            console.log("[WEATHER-TEST] FAIL: " + bad.join("; "))
            Qt.exit(1)
            return
        }
        console.log("[WEATHER-TEST] PASS: 未配置天气不会伪造坐标/文案")
        Qt.exit(0)
    }
}