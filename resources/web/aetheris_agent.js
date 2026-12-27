/* =============================================================================
 * Aetheris 观澜 · Loran - 网页适配代理 (aetheris_agent.js)
 * =============================================================================
 * 设计约束（与 docs/architecture/WEB_RUNTIME_ARCHITECTURE.md 对齐）：
 *   1. 只做“机制”，不做“决策”：候选元素枚举、焦点落地、滚动执行、状态上报；
 *      方向选择、滚动策略、返回优先级全部由原生模块裁决。
 *   2. 事件驱动，绝不轮询：MutationObserver + focusin/focusout + requestAnimationFrame。
 *   3. 不读取任何输入框内容，只做单向写入（原生输入法 → 网页）。
 *   4. 不修改站点 CSS，不重写事件监听，不阻断原有键盘/鼠标/无障碍行为。
 *   5. 跨域 iframe / 关闭的 Shadow DOM 无法访问时，降级为“容器级”候选。
 * ============================================================================= */

(function () {
    'use strict';

    if (window.__aetheris && window.__aetheris.version >= 1)
        return;

    var VERSION = 1;
    var MAX_CANDIDATES = 400;
    var MAX_SHADOW_HOSTS = 600;
    var REPORT_INTERVAL_MS = 90;

    var FOCUSABLE = [
        'a[href]', 'area[href]', 'button', 'input', 'select', 'textarea', 'summary',
        'iframe', 'video[controls]', 'audio[controls]',
        '[tabindex]', '[contenteditable=""]', '[contenteditable="true"]', '[contenteditable="plaintext-only"]',
        '[role="button"]', '[role="link"]', '[role="menuitem"]', '[role="menuitemcheckbox"]',
        '[role="menuitemradio"]', '[role="tab"]', '[role="checkbox"]', '[role="radio"]',
        '[role="switch"]', '[role="option"]', '[role="combobox"]', '[role="searchbox"]',
        '[role="textbox"]', '[role="slider"]', '[onclick]'
    ].join(',');

    var EDITABLE_TYPES = ['text', 'password', 'search', 'email', 'url', 'tel', 'number',
                          'date', 'datetime-local', 'month', 'week', 'time'];

    var idMap = new Map();
    var elementIds = new WeakMap();
    var nextId = 1;
    var candidates = [];      // 缓存元素引用，只在 DOM 变化时重建
    var dirty = true;
    var bridge = null;
    var channelAttempts = 0;
    var reportQueued = false;
    var reportTimer = null;
    var lastReportAt = 0;
    var editingElement = null;
    var mediaElement = null;
    var destroyed = false;

    // -------------------------------------------------------------------------
    // 工具函数
    // -------------------------------------------------------------------------
    function elementId(el) {
        var id = elementIds.get(el);
        if (!id) {
            id = 'e' + (nextId++);
            elementIds.set(el, id);
            idMap.set(id, el);
        }
        return id;
    }

    function rectOf(el) {
        var r = el.getBoundingClientRect();
        return { x: r.left, y: r.top, w: r.width, h: r.height };
    }

    function isInViewport(r) {
        return r.bottom > 0 && r.top < window.innerHeight
                && r.right > 0 && r.left < window.innerWidth;
    }

    function isDisabled(el) {
        if (el.disabled === true)
            return true;
        if (el.getAttribute && el.getAttribute('aria-disabled') === 'true')
            return true;
        if (el.closest && el.closest('[inert]'))
            return true;
        return false;
    }

    function isVisible(el) {
        if (!el.isConnected)
            return false;
        if (!(el.offsetWidth > 0 || el.offsetHeight > 0 || el.getClientRects().length))
            return false;

        var style = window.getComputedStyle(el);
        if (!style || style.visibility === 'hidden' || style.display === 'none')
            return false;
        if (parseFloat(style.opacity) === 0)
            return false;
        return true;
    }

    function isEditable(el) {
        if (!el || el === document.body)
            return false;
        var tag = el.tagName;
        if (tag === 'TEXTAREA')
            return true;
        if (tag === 'INPUT') {
            var type = (el.getAttribute('type') || 'text').toLowerCase();
            return EDITABLE_TYPES.indexOf(type) !== -1;
        }
        if (el.isContentEditable)
            return true;
        var role = el.getAttribute && el.getAttribute('role');
        return role === 'textbox' || role === 'searchbox';
    }

    function isMaskedField(el) {
        return !!el && el.tagName === 'INPUT'
                && (el.getAttribute('type') || '').toLowerCase() === 'password';
    }

    function scrollExtent(el) {
        var style = window.getComputedStyle(el);
        var overflowY = style.overflowY;
        var overflowX = style.overflowX;
        var result = { up: 0, down: 0, left: 0, right: 0 };

        if (overflowY === 'auto' || overflowY === 'scroll' || overflowY === 'overlay') {
            result.up = Math.max(0, el.scrollTop);
            result.down = Math.max(0, el.scrollHeight - el.clientHeight - el.scrollTop);
        }
        if (overflowX === 'auto' || overflowX === 'scroll' || overflowX === 'overlay') {
            result.left = Math.max(0, el.scrollLeft);
            result.right = Math.max(0, el.scrollWidth - el.clientWidth - el.scrollLeft);
        }
        return result;
    }

    function isScrollable(el) {
        var ext = scrollExtent(el);
        return ext.up + ext.down + ext.left + ext.right > 1;
    }

    // -------------------------------------------------------------------------
    // 候选元素收集（含开放 Shadow DOM；跨域 iframe 作为容器候选）
    // -------------------------------------------------------------------------
    function collectFrom(root, out, depth) {
        if (!root || depth > 6)
            return;

        var nodes;
        try {
            nodes = root.querySelectorAll(FOCUSABLE);
        } catch (e) {
            return;
        }

        for (var i = 0; i < nodes.length && out.length < MAX_CANDIDATES; ++i) {
            var el = nodes[i];
            if (el.tagName === 'IFRAME') {
                // 跨域 iframe 内部不可访问：只把 iframe 本身作为降级候选。
                out.push({ el: el, container: true });
                continue;
            }
            out.push({ el: el, container: false });
        }

        // 开放 Shadow DOM 递归
        var hosts = 0;
        var walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, null);
        var node = walker.currentNode;
        while (node && hosts < MAX_SHADOW_HOSTS && out.length < MAX_CANDIDATES) {
            if (node.shadowRoot)
                collectFrom(node.shadowRoot, out, depth + 1);
            node = walker.nextNode();
            ++hosts;
        }
    }

    function rebuildCandidates() {
        var raw = [];
        collectFrom(document, raw, 0);

        // 相同矩形去重，避免 <a><div role=button> 这类嵌套重复候选。
        var seen = [];
        var result = [];
        for (var i = 0; i < raw.length; ++i) {
            var el = raw[i].el;
            var r = el.getBoundingClientRect();
            if (r.width < 2 || r.height < 2)
                continue;

            var key = Math.round(r.left) + ':' + Math.round(r.top) + ':'
                    + Math.round(r.width) + ':' + Math.round(r.height);
            if (seen.indexOf(key) !== -1)
                continue;
            seen.push(key);
            result.push({ el: el, container: raw[i].container });
        }

        candidates = result;
        dirty = false;
    }

    function markDirty() {
        dirty = true;
        scheduleReport();
    }

    // -------------------------------------------------------------------------
    // 状态上报（事件驱动，节流 90ms）
    // -------------------------------------------------------------------------
    function transientElement() {
        var dialog = document.querySelector('dialog[open]');
        if (dialog && isVisible(dialog))
            return dialog;

        var modal = document.querySelector('[aria-modal="true"]');
        if (modal && isVisible(modal))
            return modal;

        var active = document.activeElement;
        if (active && active !== document.body && active.closest) {
            var popup = active.closest('[role="menu"],[role="listbox"],[role="dialog"],[role="alertdialog"]');
            if (popup && isVisible(popup))
                return popup;
        }
        return null;
    }

    function mediaState() {
        var videos = document.querySelectorAll('video');
        var best = null;
        var bestArea = 0;
        for (var i = 0; i < videos.length; ++i) {
            var v = videos[i];
            var r = v.getBoundingClientRect();
            var area = Math.max(0, r.width) * Math.max(0, r.height);
            if (area > bestArea && isVisible(v)) {
                best = v;
                bestArea = area;
            }
        }
        if (!best)
            return { present: false, mode: false };

        var viewportArea = Math.max(1, window.innerWidth * window.innerHeight);
        mediaElement = best;
        return {
            present: true,
            mode: bestArea > viewportArea * 0.55,
            playing: !best.paused,
            ended: best.ended,
            currentTime: best.currentTime || 0,
            duration: best.duration || 0
        };
    }

    function buildState() {
        var active = document.activeElement;
        var focused = (active && active !== document.body) ? active : null;
        var transient = transientElement();
        var media = mediaState();

        return {
            ok: true,
            url: location.href,
            title: document.title || '',
            focusId: focused ? elementId(focused) : '',
            focusRect: focused ? rectOf(focused) : null,
            editing: isEditable(focused),
            masked: isMaskedField(focused),
            activeTag: focused ? focused.tagName : '',
            activeType: focused && focused.getAttribute ? (focused.getAttribute('type') || '') : '',
            select: !!focused && focused.tagName === 'SELECT',
            transient: !!transient,
            transientTag: transient ? transient.tagName : '',
            pageBack: !!findPageBack(),
            media: media,
            candidates: candidates.length,
            scrollY: window.scrollY,
            viewport: { w: window.innerWidth, h: window.innerHeight }
        };
    }

    function sendReport() {
        if (!bridge || destroyed)
            return;
        lastReportAt = Date.now();
        try {
            bridge.reportState(JSON.stringify(buildState()));
        } catch (e) {
            // 通道断开时静默降级，绝不影响页面自身运行
        }
    }

    function scheduleReport() {
        if (destroyed || reportQueued)
            return;
        reportQueued = true;

        var elapsed = Date.now() - lastReportAt;
        var delay = elapsed >= REPORT_INTERVAL_MS ? 0 : (REPORT_INTERVAL_MS - elapsed);
        if (reportTimer)
            clearTimeout(reportTimer);
        reportTimer = setTimeout(function () {
            reportQueued = false;
            reportTimer = null;
            if (document.visibilityState === 'visible')
                sendReport();
        }, delay);
    }

    // -------------------------------------------------------------------------
    // 公共 API
    // -------------------------------------------------------------------------
    function snapshot() {
        if (dirty)
            rebuildCandidates();

        var list = [];
        var seen = {};
        for (var i = 0; i < candidates.length; ++i) {
            var entry = candidates[i];
            var el = entry.el;
            if (!el.isConnected || !isVisible(el) || isDisabled(el))
                continue;

            var id = elementId(el);
            if (seen[id])
                continue;
            seen[id] = true;

            var r = el.getBoundingClientRect();
            list.push({
                id: id,
                x: r.left,
                y: r.top,
                w: r.width,
                h: r.height,
                visible: true,
                enabled: true,
                inViewport: isInViewport(r),
                container: entry.container,
                order: i
            });
        }

        var state = buildState();
        state.focusId = state.focusId || '';
        state.candidatesList = list;
        state.scrollChain = scrollChain();
        return JSON.stringify(state);
    }

    function scrollChain() {
        var chain = [];
        var depth = 0;
        var active = document.activeElement;
        var anchor = (active && active !== document.body) ? active : null;

        if (!anchor) {
            try {
                anchor = document.elementFromPoint(window.innerWidth / 2, window.innerHeight / 2);
            } catch (e) {
                anchor = null;
            }
        }

        var node = anchor;
        while (node && node.nodeType === 1 && node !== document.body
                && node !== document.documentElement) {
            if (isScrollable(node)) {
                var ext = scrollExtent(node);
                chain.push({ id: elementId(node), up: ext.up, down: ext.down,
                             left: ext.left, right: ext.right, depth: depth++ });
            }
            node = node.parentElement;
        }

        var doc = document.documentElement;
        chain.push({
            id: 'document',
            up: Math.max(0, window.scrollY),
            down: Math.max(0, doc.scrollHeight - window.innerHeight - window.scrollY),
            left: Math.max(0, window.scrollX),
            right: Math.max(0, doc.scrollWidth - window.innerWidth - window.scrollX),
            depth: depth
        });
        return chain;
    }

    function focusById(id, scrollIntoView) {
        var el = idMap.get(id);
        if (!el || !el.isConnected)
            return JSON.stringify({ ok: false });

        try {
            el.focus({ preventScroll: true });
        } catch (e) {
            try { el.focus(); } catch (e2) { return JSON.stringify({ ok: false }); }
        }

        if (scrollIntoView !== false) {
            try {
                el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'auto' });
            } catch (e3) {
                /* 老引擎忽略 */
            }
        }

        return JSON.stringify({
            ok: true,
            id: id,
            rect: rectOf(el),
            inViewport: isInViewport(el.getBoundingClientRect()),
            editing: isEditable(el),
            masked: isMaskedField(el)
        });
    }

    function focusPoint(x, y) {
        var el = document.elementFromPoint(x, y);
        if (!el)
            return '';
        return elementId(el);
    }

    function scrollTarget(targetId, dx, dy) {
        var moved = false;
        var el = (targetId && targetId !== 'document') ? idMap.get(targetId) : null;

        if (el && el.isConnected) {
            var beforeTop = el.scrollTop;
            var beforeLeft = el.scrollLeft;
            try { el.scrollBy({ left: dx, top: dy, behavior: 'auto' }); }
            catch (e) { el.scrollLeft += dx; el.scrollTop += dy; }
            moved = Math.abs(el.scrollTop - beforeTop) > 0.5
                    || Math.abs(el.scrollLeft - beforeLeft) > 0.5;
        } else {
            var beforeY = window.scrollY;
            var beforeX = window.scrollX;
            try { window.scrollBy({ left: dx, top: dy, behavior: 'auto' }); }
            catch (e2) { window.scrollBy(dx, dy); }
            moved = Math.abs(window.scrollY - beforeY) > 0.5
                    || Math.abs(window.scrollX - beforeX) > 0.5;
        }

        if (moved)
            scheduleReport();

        return JSON.stringify({ ok: true, moved: moved, chain: scrollChain() });
    }

    function findCloseButton(root) {
        var selectors = ['[aria-label="Close"]', '[aria-label="关闭"]', '.close', '.modal-close',
                         '[data-dismiss="modal"]', 'button[title="Close"]'];
        for (var i = 0; i < selectors.length; ++i) {
            var el = root.querySelector(selectors[i]);
            if (el && isVisible(el))
                return el;
        }
        return null;
    }

    function dismissTransient() {
        var transient = transientElement();
        if (!transient)
            return JSON.stringify({ dismissed: false });

        var closer = findCloseButton(transient);
        if (closer) {
            closer.click();
            scheduleReport();
            return JSON.stringify({ dismissed: true, method: 'close-button' });
        }

        try {
            transient.dispatchEvent(new KeyboardEvent('keydown', {
                key: 'Escape', code: 'Escape', keyCode: 27, which: 27,
                bubbles: true, cancelable: true
            }));
        } catch (e) { /* ignore */ }

        if (transient.tagName === 'DIALOG' && typeof transient.close === 'function') {
            try { transient.close(); } catch (e2) { /* ignore */ }
        }

        scheduleReport();
        return JSON.stringify({ dismissed: true, method: 'escape' });
    }

    function activate() {
        var el = document.activeElement;
        if (!el || el === document.body)
            return JSON.stringify({ kind: 'none' });

        if (isEditable(el)) {
            editingElement = el;
            return JSON.stringify({
                kind: 'text',
                id: elementId(el),
                tag: el.tagName,
                masked: isMaskedField(el),
                maxLength: (typeof el.maxLength === 'number' && el.maxLength > 0) ? el.maxLength : -1,
                inputMode: el.getAttribute ? (el.getAttribute('inputmode') || '') : ''
            });
        }

        if (el.tagName === 'SELECT') {
            return JSON.stringify({ kind: 'select', id: elementId(el) });
        }

        try {
            if (typeof el.click === 'function') {
                el.click();
                scheduleReport();
                return JSON.stringify({ kind: 'click', id: elementId(el) });
            }
        } catch (e) { /* ignore */ }

        return JSON.stringify({ kind: 'none' });
    }

    // 单向写入：原生输入法文本 → 网页控件。绝不读取控件内容。
    function setText(value, cursor, commit) {
        var el = editingElement;
        if (!el || !el.isConnected)
            el = document.activeElement;
        if (!el)
            return JSON.stringify({ ok: false });

        var text = String(value == null ? '' : value);

        try {
            if (el.isContentEditable) {
                el.textContent = text;
            } else if (el.tagName === 'TEXTAREA'
                       || (el.tagName === 'INPUT' && el.type !== 'file')) {
                var proto = el.tagName === 'TEXTAREA'
                        ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                var descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
                if (descriptor && descriptor.set)
                    descriptor.set.call(el, text);   // 兼容 React 等受控组件
                else
                    el.value = text;
            } else {
                return JSON.stringify({ ok: false });
            }

            if (typeof cursor === 'number' && !el.isContentEditable) {
                try { el.setSelectionRange(cursor, cursor); } catch (e) { /* ignore */ }
            }

            el.dispatchEvent(new Event('input', { bubbles: true }));
            if (commit)
                el.dispatchEvent(new Event('change', { bubbles: true }));
        } catch (e2) {
            return JSON.stringify({ ok: false });
        }

        return JSON.stringify({ ok: true });
    }

    function findPageBack() {
        // 仅在网页存在“明确的返回入口”时才认定可返回，避免误触发无关链接。
        var selectors = ['[data-aetheris-back]', 'a[rel="back"]', '[aria-label="Back"]',
                         '[aria-label="返回"]', '[title="返回"]',
                         '[data-testid="back"]', '[class~="back-button"]'];
        for (var i = 0; i < selectors.length; ++i) {
            var el = document.querySelector(selectors[i]);
            if (el && isVisible(el) && !isDisabled(el))
                return { el: el, selector: selectors[i] };
        }
        return null;
    }

    function pageBack() {
        var found = findPageBack();
        if (!found)
            return JSON.stringify({ handled: false });
        try { found.el.click(); } catch (e) { /* ignore */ }
        scheduleReport();
        return JSON.stringify({ handled: true, method: found.selector });
    }

    function mediaAction(action) {
        var video = mediaElement && mediaElement.isConnected ? mediaElement : null;
        if (!video) {
            var all = document.querySelectorAll('video,audio');
            video = all.length ? all[0] : null;
        }

        var keys = {
            playpause: 'MediaPlayPause',
            stop: 'MediaStop',
            next: 'MediaTrackNext',
            prev: 'MediaTrackPrevious'
        };

        if (video) {
            try {
                if (action === 'playpause') {
                    if (video.paused)
                        video.play().catch(function () {});
                    else
                        video.pause();
                } else if (action === 'stop') {
                    video.pause();
                    video.currentTime = 0;
                }
            } catch (e) { /* ignore */ }
        }

        // 同时派发媒体键事件，交给站点自己的播放器快捷键处理。
        try {
            document.dispatchEvent(new KeyboardEvent('keydown', {
                key: keys[action] || action, code: keys[action] || action,
                bubbles: true, cancelable: true
            }));
        } catch (e2) { /* ignore */ }

        return JSON.stringify({ handled: !!video, playing: video ? !video.paused : false });
    }

    function seek(delta) {
        var video = mediaElement && mediaElement.isConnected ? mediaElement : null;
        if (!video)
            return JSON.stringify({ handled: false });
        try {
            video.currentTime = Math.max(0, Math.min(video.duration || 1e9,
                                                   (video.currentTime || 0) + delta));
        } catch (e) {
            return JSON.stringify({ handled: false });
        }
        return JSON.stringify({ handled: true, currentTime: video.currentTime });
    }

    function installChannel() {
        if (bridge || destroyed)
            return;

        if (typeof QWebChannel === 'undefined' || typeof qt === 'undefined'
                || !qt.webChannelTransport) {
            if (++channelAttempts < 40)
                window.requestAnimationFrame(installChannel);
            return;
        }

        try {
            new QWebChannel(qt.webChannelTransport, function (channel) {
                bridge = channel.objects.aetheris || null;
                if (bridge)
                    scheduleReport();
            });
        } catch (e) {
            if (++channelAttempts < 40)
                window.requestAnimationFrame(installChannel);
        }
    }

    // -------------------------------------------------------------------------
    // 激活：站点规则允许时由原生侧显式调用。
    // 未激活前不遍历 DOM、不注册任何监听，实现“可禁用”的页面适配。
    // -------------------------------------------------------------------------
    var started = false;
    var observer = null;

    function start() {
        if (started || destroyed)
            return started;
        started = true;

        document.addEventListener('focusin', function () { scheduleReport(); }, true);
        document.addEventListener('focusout', function () { scheduleReport(); }, true);
        document.addEventListener('scroll', function () { scheduleReport(); },
                                 { capture: true, passive: true });
        window.addEventListener('resize', markDirty, { passive: true });
        window.addEventListener('pageshow', markDirty, { passive: true });

        if (typeof MutationObserver !== 'undefined') {
            observer = new MutationObserver(function (records) {
                for (var i = 0; i < records.length; ++i) {
                    if (records[i].type === 'attributes') {
                        var name = records[i].attributeName;
                        if (name === 'class' || name === 'style' || name === 'hidden'
                                || name === 'aria-hidden' || name === 'disabled') {
                            markDirty();
                            return;
                        }
                    }
                }
                markDirty();
            });
            observer.observe(document.documentElement, {
                childList: true, subtree: true,
                attributes: true,
                attributeFilter: ['class', 'style', 'hidden', 'aria-hidden', 'disabled']
            });
        }

        installChannel();
        window.requestAnimationFrame(function () { scheduleReport(); });
        return true;
    }

    function isStarted() {
        return started;
    }

    // 页面卸载时断开，避免原生侧持有失效引用
    window.addEventListener('pagehide', function () { destroyed = true; });

    window.__aetheris = {
        version: VERSION,
        start: start,
        isStarted: isStarted,
        snapshot: snapshot,
        focus: focusById,
        focusPoint: focusPoint,
        scroll: scrollTarget,
        dismiss: dismissTransient,
        activate: activate,
        setText: setText,
        pageBack: pageBack,
        media: mediaAction,
        seek: seek,
        scrollChain: function () { return JSON.stringify(scrollChain()); },
        state: function () { return JSON.stringify(buildState()); },
        markDirty: markDirty,
        hasFocus: function () { return !!(document.activeElement && document.activeElement !== document.body); },
        hasPageBack: function () { return !!findPageBack(); }
    };

})();