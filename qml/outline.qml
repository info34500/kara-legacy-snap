/*
    Kara Legacy Snap: custom snap (tiling) preview for KWin 6.
    Based on the original by Martin Gräßlin / Kai Uwe Broulik.

    Architecture
    ------------
    KWin hides AND DESTROYS the root window of this file as soon as the
    preview should disappear (OutlineVisual::hide), so no exit animation is
    possible there. Here the root window stays empty and invisible; the
    preview is drawn in a second window ("preview"), created without a
    parent, which KWin leaves alone. This makes it possible to:
      - keep the preview after the drop, until the window has taken the size
        of the zone (otherwise the wallpaper shows for an instant);
      - slide the preview from one zone to another (quarter, half,
        maximized).

    The "preview" window covers the whole screen and is never resized
    (resizing a window on every animation frame makes it stutter and
    briefly squares its rounded corners). Only the rectangle inside it moves.

    The "preview" window carries the outlinePreview property, which the C++
    effect "Kara Legacy Snap" uses to recognize it and draw it under the
    dragged window.

    Original: /usr/share/kwin/outline/plasma/outline.qml
    To go back to the original: delete this file, then log out and back in.

    SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
*/
import QtQuick
import QtQuick.Window as QuickWindow
import org.kde.kwin
import org.kde.kirigami as Kirigami

QuickWindow.Window {
    id: root

    // --- Settings ------------------------------------------------------------
    readonly property color fillColor: Qt.rgba(0.36, 0.36, 0.36, 1.0)    // gray, opaque
    //                                         ↑ brightness (0 = black, 1 = white)   ↑ opacity
    readonly property bool useAccentColor: true  // true = the theme's accent color instead of fillColor
    readonly property real accentOpacity: 1.0    // opacity of the accent color (1 = opaque)
    readonly property bool useThemeColor: false  // true = the color scheme's background (light or dark) instead of fillColor
    readonly property real themeOpacity: 1.0     // opacity of the color scheme color (useAccentColor takes priority)
    readonly property real highlight: 0          // top highlight (0 = none); such a faint gradient shows horizontal bands
    readonly property real borderWidth: 1        // border width in px (0 = none)
    readonly property color borderColor: Qt.rgba(1, 1, 1, 0.35) // border color: translucent white

    readonly property int moveDuration: 280      // ms; lower = faster
    readonly property int moveEasing: Easing.OutQuart  // fast start, soft landing
    readonly property int fadeInDuration: 180    // ms
    readonly property int fadeOutDuration: 220   // ms
    readonly property int graceDelay: 90         // ms to wait before the fade-out
    readonly property int resizeTimeout: 350     // max ms to wait for the window to resize
    readonly property int margin: 8              // px gap from the screen edges
    readonly property real cornerRadius: 12      // px; 0 = square corners
    // Thirds on the top edge: reaching the edge always offers the whole
    // screen; sliding along it (slideDistance) offers the third under the
    // cursor: left, centre or right, also over a placed window; coming from
    // a top quarter along the edge, at once. Next to the
    // placed windows, the sides and corners offer the free space between them
    // (2/3 next to a third, or its top or bottom half in the corners; a third
    // is never cut). Their own side offers their zone, not KWin's halves and
    // quarters. With a window in a KWin half or quarter, the top edge only
    // maximizes. Dragging the window out of a third gives it back its
    // original size.
    readonly property bool enableThirds: true
    readonly property bool enableFill: true       // next to a window in a side third, fill the rest of the screen
    readonly property real sideThirdZone: 1 / 3   // width of each side part of the edge (fraction)
    readonly property int slideDistance: 100      // px along the top edge before the thirds are offered
    // -------------------------------------------------------------------------

    // Colors of the active color scheme (System Settings → Colors); they follow
    // changes made in System Settings
    Kirigami.Theme.colorSet: Kirigami.Theme.Window
    Kirigami.Theme.inherit: false
    readonly property color accent: Kirigami.Theme.highlightColor
    readonly property color themeBackground: Kirigami.Theme.backgroundColor
    // Color actually used
    readonly property color previewColor: useAccentColor
        ? Qt.rgba(accent.r, accent.g, accent.b, accentOpacity)
        : useThemeColor
            ? Qt.rgba(themeBackground.r, themeBackground.g, themeBackground.b, themeOpacity)
            : fillColor

    // Root window: controlled (and destroyed) by KWin, never shown.
    flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint
    color: "transparent"
    visible: false
    width: 1
    height: 1

    property var preview: null

    property bool animationEnabled: false
    property real fade: 0

    // Animated geometry of the preview
    property real gx: 0
    property real gy: 0
    property real gw: 1
    property real gh: 1

    // After the drop: the window we wait for to resize, and the target zone
    property var watched: null
    property rect zone: Qt.rect(0, 0, 0, 0)

    // Thirds. KWin only knows halves, quarters and maximize: when it offers
    // "maximize" (top edge), the preview may show a third instead; after the
    // drop (KWin maximizes the window), the window is moved into that third.
    property bool topEdge: false                 // KWin offers "maximize" right now
    property rect maxArea: Qt.rect(0, 0, 0, 0)   // the usable area of that screen
    property bool thirdMode: false               // a third is offered right now
    property bool slid: false                    // the cursor slid along the top edge since it got there
    property real arrivalX: 0                    // where the cursor reached the top edge
    property bool topQuarter: false              // KWin offers a top quarter (top corner)
    property rect quarterZone: Qt.rect(0, 0, 0, 0) // that quarter
    property real quarterTime: 0                 // when it was last offered (ms)
    property int thirdIndex: 1                   // 0 = left, 1 = centre, 2 = right
    property bool thirdPending: false            // dropped on a third, window not placed yet
    property rect pendingThird: Qt.rect(0, 0, 0, 0)
    property int thirdAttempts: 0

    // Filling: next to a window placed in a left or right third, or filling
    // the space next to one, and still against that screen edge (listed by
    // the C++ effect in preview.sideWindows), the opposite half or quarters
    // offer the rest of the screen, against it.
    property rect liveTarget: Qt.rect(0, 0, 0, 0)  // custom zone offered right now (third or fill)

    function previewShown() {
        return preview !== null && preview.visible;
    }

    function sameRect(a, b) {
        return Math.abs(a.x - b.x) <= 2 && Math.abs(a.y - b.y) <= 2
            && Math.abs(a.width - b.width) <= 2 && Math.abs(a.height - b.height) <= 2;
    }


    function thirdRect(i) {
        const a = maxArea;
        const w = Math.round(a.width / 3);
        const x = a.x + i * w;
        const width = (i === 2) ? a.width - 2 * w : w;
        return Qt.rect(x, a.y, width, a.height);
    }

    // KWin's "maximize" zone: the cursor is on the top edge, away from the
    // left and right edges (where KWin offers halves and quarters)
    function isMaximizeZone(g) {
        const c = Workspace.cursorPos;
        if (g.width <= 0 || c.y > g.y + 6 || c.x < g.x || c.x > g.x + g.width) {
            return false;
        }
        // KWin's top quarters start at the top edge too, with the cursor
        // anywhere in the corner: the maximize zone covers the whole screen,
        // a quarter only half of it
        const screen = Workspace.screenAt ? Workspace.screenAt(c) : null;
        if (screen && screen.geometry && screen.geometry.height > 0) {
            return g.width > screen.geometry.width * 0.75 && g.height > screen.geometry.height * 0.75;
        }
        return c.x > g.x + 20 && c.x < g.x + g.width - 20;
    }

    // One of KWin's top quarters: at the top of the screen, half its width
    // and height
    function isTopQuarter(g) {
        if (g.width <= 0) {
            return false;
        }
        const c = Workspace.cursorPos;
        const screen = Workspace.screenAt ? Workspace.screenAt(c) : null;
        if (screen && screen.geometry && screen.geometry.height > 0) {
            const sg = screen.geometry;
            return Math.abs(g.y - sg.y) <= 3 && g.width < sg.width * 0.75 && g.height < sg.height * 0.75;
        }
        return c.y <= g.y + 6;
    }

    // Part of the top edge under the cursor: 0 = left, 1 = middle, 2 = right
    function edgePart() {
        const a = maxArea;
        const x = Workspace.cursorPos.x - a.x;
        if (x < a.width * sideThirdZone) {
            return 0;
        }
        if (x > a.width * (1 - sideThirdZone)) {
            return 2;
        }
        return 1;
    }

    // Zone offered on the top edge: the whole screen where the cursor gets
    // there; once it has slid along the edge, the third under it (left,
    // centre or right), even over a placed window. Leaving the edge gives the
    // whole screen back.
    function updateEdgeThird() {
        if (!slid && Math.abs(Workspace.cursorPos.x - arrivalX) >= slideDistance) {
            slid = true;
        }
        thirdMode = slid;
        thirdIndex = edgePart();
        // The third under the cursor, with its boundaries moved to the placed
        // windows (edgeThirdRect)
        const x = Workspace.cursorPos.x;
        const left = edgeThirdRect(0);
        const centre = edgeThirdRect(1);
        if (thirdIndex === 1 && x < left.x + left.width) {
            thirdIndex = 0;
        } else if (thirdIndex === 0 && x >= centre.x) {
            thirdIndex = 1;
        } else if (thirdIndex === 2 && x < centre.x + centre.width) {
            thirdIndex = 1;
        } else if (thirdIndex === 1 && x >= centre.x + centre.width) {
            thirdIndex = 2;
        }
    }

    // Called for each new zone offered by KWin during a drag
    function updateMode(g) {
        if (!enableThirds || thirdsBlocked()) {
            // No thirds (a window is in a KWin half or quarter): the top edge
            // maximizes
            topEdge = false;
            thirdMode = false;
            slid = false;
            updateLiveTarget();
            return;
        }
        const wasTop = topEdge;
        const c = Workspace.cursorPos;
        const q = quarterZone;
        // Leaving a top quarter along the top edge: KWin offers maximize while
        // the cursor is still near the screen side, where isMaximizeZone()
        // does not see the top edge yet. It is the top edge already.
        // KWin may hide its outline for a moment between the two zones: the
        // quarter counts if it was offered just before
        const recentQuarter = topQuarter || Date.now() - quarterTime < 800;
        const fromTopQuarter = recentQuarter && c.y <= g.y + 6 && Math.abs(g.y - q.y) <= 3
            && g.width >= q.width * 2 - 3 && c.x >= q.x - 60 && c.x <= q.x + q.width + 60;
        topEdge = isMaximizeZone(g) || fromTopQuarter;
        // KWin's top quarter shown, reached along the top edge or the side
        topQuarter = !topEdge && isTopQuarter(g);
        if (topQuarter) {
            quarterZone = Qt.rect(g.x, g.y, g.width, g.height);
            quarterTime = Date.now();
        } else if (topEdge) {
            quarterTime = 0; // used
        }
        if (!topEdge) {
            thirdMode = false;
            slid = false;
        } else {
            if (!wasTop) {
                arrivalX = c.x;
                // Coming from a top quarter along the edge: already a slide,
                // the thirds are offered at once
                slid = fromTopQuarter;
            }
            maxArea = g;
            updateEdgeThird();
        }
        updateLiveTarget();
    }

    // Top or bottom part of a side (KWin's quarter g) next to a window already
    // placed in the other part (preview.partWindows, the topmost last): up to
    // the edge of that window, even resized. With only a window in the same
    // part, its own zone. null if there is none.
    function splitHeight(g, a, onLeft) {
        const list = preview ? preview.partWindows : null;
        if (!list || g.height > a.height - 3) {
            return null;
        }
        const top = Math.abs(g.y - a.y) <= 3;
        let same = null;
        for (let i = list.length - 1; i >= 0; --i) {
            const e = list[i];
            if (e.left !== onLeft || Math.abs(e.areaX - a.x) > 3 || Math.abs(e.areaY - a.y) > 3) {
                continue;
            }
            const inSame = (Math.abs(e.y - a.y) <= 8) === top;
            if (inSame && same) {
                continue;
            }
            // Horizontal edge of that window, inside the screen
            const edge = (inSame === top) ? e.y + e.height : e.y;
            const height = top ? edge - a.y : a.y + a.height - edge;
            if (height < 100) {
                continue;
            }
            const zone = { y: top ? a.y : edge, height: height };
            if (!inSame) {
                return zone;
            }
            same = zone;
        }
        return same;
    }

    // Zone offered instead of KWin's half or quarter g on a screen with
    // windows placed (preview.sideWindows: full height, against the left or
    // right edge, or in the middle; preview.partWindows: in the top or bottom
    // part of a side); null if it does not apply. Each side
    // offers its own zone if a window is placed against it, otherwise the
    // free space up to the placed windows. The corners offer the top or
    // bottom half of a zone wider than half the screen, and the whole height
    // of a narrower one (a third is never cut).
    function fillRect(g) {
        const sides = preview && preview.sideWindows ? preview.sideWindows : [];
        const parts = preview && preview.partWindows ? preview.partWindows : [];
        const list = sides.concat(parts);
        if (!enableFill || list.length === 0 || g.width <= 0) {
            return null;
        }
        const c = Workspace.cursorPos;
        let a = null;
        const wins = [];
        for (let i = 0; i < list.length; ++i) {
            const e = list[i];
            if (c.x < e.areaX || c.x >= e.areaX + e.areaWidth || c.y < e.areaY || c.y >= e.areaY + e.areaHeight) {
                continue; // another screen
            }
            a = Qt.rect(e.areaX, e.areaY, e.areaWidth, e.areaHeight);
            wins.push(e);
        }
        if (!a) {
            return null;
        }
        const near = function (u, v) { return Math.abs(u - v) <= 3; };
        const onLeft = near(g.x, a.x) && g.x + g.width < a.x + a.width - 3;
        const onRight = near(g.x + g.width, a.x + a.width) && g.x > a.x + 3;
        if (!onLeft && !onRight) {
            return null; // maximize
        }
        let x0 = a.x;
        let x1 = a.x + a.width;
        if (onLeft) {
            const own = wins.filter(function (e) { return e.left; });
            x1 = own.length > 0 ? Math.max.apply(null, own.map(function (e) { return e.x + e.width; }))
                                : Math.min.apply(null, wins.map(function (e) { return e.x; }));
        } else {
            const own = wins.filter(function (e) { return !e.left && !e.middle; });
            x0 = own.length > 0 ? Math.min.apply(null, own.map(function (e) { return e.x; }))
                                : Math.max.apply(null, wins.map(function (e) { return e.x + e.width; }));
        }
        const width = x1 - x0;
        if (width < 100) {
            return null;
        }
        const split = splitHeight(g, a, onLeft);
        if (split) {
            return Qt.rect(x0, split.y, width, split.height);
        }
        const wide = width >= a.width / 2 - 3;
        return wide ? Qt.rect(x0, g.y, width, g.height) : Qt.rect(x0, a.y, width, a.height);
    }

    // Third i of the top edge, following the placed windows: each inner
    // boundary of the equal thirds snaps to the nearest edge of a window
    // placed full height (preview.sideWindows) within a sixth of the screen,
    // so the free space left by a resized window is filled exactly
    function edgeThirdRect(i) {
        const r = thirdRect(i);
        const a = maxArea;
        const list = preview ? preview.sideWindows : null;
        if (!enableFill || !list || list.length === 0) {
            return r;
        }
        const edges = [];
        for (let k = 0; k < list.length; ++k) {
            const e = list[k];
            if (Math.abs(e.areaX - a.x) > 3 || Math.abs(e.areaY - a.y) > 3) {
                continue; // another screen
            }
            edges.push(e.x, e.x + e.width);
        }
        const snap = function (b) {
            let best = b;
            let dist = a.width / 6;
            for (let k = 0; k < edges.length; ++k) {
                const d = Math.abs(edges[k] - b);
                if (edges[k] > a.x + 3 && edges[k] < a.x + a.width - 3 && d < dist) {
                    dist = d;
                    best = edges[k];
                }
            }
            return best;
        };
        const x0 = (i === 0) ? a.x : snap(r.x);
        const x1 = (i === 2) ? a.x + a.width : snap(r.x + r.width);
        return (x1 - x0 >= 100) ? Qt.rect(x0, a.y, x1 - x0, a.height) : r;
    }

    function updateLiveTarget() {
        let r = null;
        if (thirdMode) {
            r = edgeThirdRect(thirdIndex);
        } else if (outline.active && !isMaximizeZone(outline.geometry)) {
            r = fillRect(outline.geometry); // half or quarter next to placed windows
        }
        liveTarget = r ? r : Qt.rect(0, 0, 0, 0);
    }

    // A window is in one of KWin's halves or quarters on the screen under the
    // cursor (listed by the C++ effect in preview.tiledScreens): no thirds
    function thirdsBlocked() {
        const list = preview ? preview.tiledScreens : null;
        if (!list) {
            return false;
        }
        const c = Workspace.cursorPos;
        for (let i = 0; i < list.length; ++i) {
            const e = list[i];
            if (c.x >= e.areaX && c.x < e.areaX + e.areaWidth && c.y >= e.areaY && c.y < e.areaY + e.areaHeight) {
                return true;
            }
        }
        return false;
    }

    function resetThirds() {
        liveTarget = Qt.rect(0, 0, 0, 0);
        topEdge = false;
        thirdMode = false;
        slid = false;
    }

    // Target zone shrunk by the margin
    function target() {
        const r = (liveTarget.width > 0) ? liveTarget : outline.geometry;
        const m = Math.min(margin, r.width / 4, r.height / 4);
        return Qt.rect(r.x + m, r.y + m, r.width - 2 * m, r.height - 2 * m);
    }

    function moveTo(r) {
        gx = r.x; gy = r.y; gw = r.width; gh = r.height;
    }

    function jumpTo(r) {
        animationEnabled = false;
        moveTo(r);
        animationEnabled = true;
    }

    function activate() {
        stopWaiting();
        if (!preview) {
            return;
        }
        updateMode(outline.geometry);
        if (hideSequence.running || preview.visible) {
            // Zone change: the preview slides from where it is to the new
            // zone
            hideSequence.stop();
            animationEnabled = true;
            moveTo(target());
        } else {
            const parent = outline.visualParentGeometry;
            if (parent.width > 0 && parent.height > 0) {
                jumpTo(parent);           // starts from the dragged window…
                preview.visible = true;
                moveTo(target());         // …and opens toward the target zone
            } else {
                jumpTo(target());
                preview.visible = true;
            }
        }
        fadeOut.stop();
        fadeIn.from = fade;
        fadeIn.restart();
    }

    function deactivate() {
        fadeIn.stop();
        if (liveTarget.width > 0) {
            // Possibly a drop on a third or a fill zone: decided in decideHide()
            pendingThird = liveTarget;
            thirdPending = true;
            thirdAttempts = 0;
            zone = pendingThird;
        } else {
            zone = outline.geometry;
        }
        thirdMode = false;
        slid = false;
        topEdge = false; // the next drag reaches the edge anew
        topQuarter = false;
        liveTarget = Qt.rect(0, 0, 0, 0);
        // Let KWin finish handling the drop before deciding
        Qt.callLater(decideHide);
    }

    function matchesZone(g) {
        return Math.abs(g.x - zone.x) <= 4 && Math.abs(g.y - zone.y) <= 4
            && Math.abs(g.width - zone.width) <= 4 && Math.abs(g.height - zone.height) <= 4;
    }

    // Window dropped but not resized yet: the preview stays visible until the
    // window has taken the size of the zone.
    function decideHide() {
        if (outline.active || !previewShown()) {
            return;
        }
        let wait = false;
        try {
            const w = Workspace.activeWindow;
            if (thirdPending) {
                if (w && w.move === false) {
                    placeInThird(w);      // dropped on a third
                } else {
                    thirdPending = false; // still dragging: the cursor only left the edge
                    zone = outline.geometry;
                }
            }
            if (w && w.move === false && !matchesZone(w.frameGeometry)) {
                watched = w;
                wait = true;
            }
        } catch (e) {
            console.warn("outline: cannot track the window:", e);
        }
        if (wait) {
            resizeTimer.restart();
        } else {
            hideSequence.restart();
        }
    }

    // KWin maximizes the window on the drop: un-maximize it straight into the
    // third (the "restore" geometry), and set its geometry in case it did not
    // move there.
    function placeInThird(w) {
        thirdAttempts++;
        try {
            w.setMaximize(false, false, pendingThird);
            if (!sameRect(w.frameGeometry, pendingThird)) {
                w.frameGeometry = pendingThird;
            }
        } catch (e) {
            console.warn("outline: cannot place the window in a third:", e);
            thirdPending = false;
        }
    }

    function stopWaiting() {
        watched = null;
        resizeTimer.stop();
        thirdPending = false;
    }

    function resizeDone() {
        stopWaiting();
        hideSequence.restart();
    }

    Component.onCompleted: {
        // No parent: when KWin destroys the root window, the preview survives.
        preview = previewComponent.createObject(null);
        if (outline.active) {
            activate();
        }
    }

    Connections {
        target: outline
        function onActiveChanged() {
            if (outline.active) {
                root.activate();
            } else {
                root.deactivate();
            }
        }
        function onGeometryChanged() {
            if (outline.active && root.previewShown()) {
                root.updateMode(outline.geometry);
                root.moveTo(root.target());
            }
        }
    }

    // While a third is offered, the preview follows the cursor along the edge
    Connections {
        target: Workspace
        function onCursorPosChanged() {
            if (!root.topEdge && root.enableThirds && outline.active && root.previewShown()
                && root.isMaximizeZone(outline.geometry)) {
                // The cursor got to the top edge without a zone change (KWin
                // already offered maximize near the screen side)
                root.updateMode(outline.geometry);
                root.moveTo(root.target());
                return;
            }
            if (root.topEdge && root.enableThirds && outline.active && root.previewShown()) {
                // A copy: reading a rect property gives a live reference
                const t = root.liveTarget;
                const was = Qt.rect(t.x, t.y, t.width, t.height);
                root.updateEdgeThird();
                root.updateLiveTarget();
                if (!root.sameRect(was, root.liveTarget)) {
                    root.moveTo(root.target());
                }
            }
        }
    }

    Connections {
        target: root.watched
        ignoreUnknownSignals: true
        function onFrameGeometryChanged() {
            if (!root.watched) {
                return;
            }
            const g = root.watched.frameGeometry;
            if (root.matchesZone(g)) {
                root.resizeDone();
            } else if (root.thirdPending && root.thirdAttempts < 3 && root.sameRect(g, root.maxArea)) {
                // KWin maximized the window after our first attempt: try again
                root.placeInThird(root.watched);
            }
        }
    }

    // Safety net: in case the window never takes exactly the size of the zone
    Timer {
        id: resizeTimer
        interval: root.resizeTimeout
        onTriggered: {
            // Trace for tuning: the window did not take the size of the zone
            if (root.watched) {
                const g = root.watched.frameGeometry;
                console.warn("outline: wait timed out, window", g.x, g.y, g.width, g.height,
                             "zone", root.zone.x, root.zone.y, root.zone.width, root.zone.height);
            }
            root.resizeDone();
        }
    }

    Behavior on gx { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gy { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gw { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gh { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }

    NumberAnimation {
        id: fadeIn
        target: root
        property: "fade"
        to: 1
        duration: root.fadeInDuration
        easing.type: Easing.OutCubic
    }

    SequentialAnimation {
        id: hideSequence
        PauseAnimation { duration: root.graceDelay }
        NumberAnimation {
            id: fadeOut
            target: root
            property: "fade"
            to: 0
            duration: root.fadeOutDuration
            easing.type: Easing.InCubic
        }
        ScriptAction {
            script: {
                if (root.preview) {
                    root.preview.visible = false;
                }
                root.animationEnabled = false;
                root.resetThirds();
            }
        }
    }

    Component {
        id: previewComponent

        QuickWindow.Window {
            id: previewWindow

            // Recognized by the C++ effect "Kara Legacy Snap"
            property bool outlinePreview: true

            // On a drop on a third, KWin first maximizes the window (before
            // the preview is even told about the drop), then the preview
            // moves it into the third. The C++ effect does not paint the
            // dropped window until it has the size of this rect, so the
            // maximized step never shows (X11 apps, like VLC, showed it).
            // Set as soon as a third is shown, while dragging.
            property rect hideWindowRect: root.thirdPending ? root.pendingThird : root.liveTarget

            // Placed windows against a side edge, set by the C++ effect at the
            // start of each drag: [{x, y, width, height, left, areaX, ...}]
            property var sideWindows: []
            // Screens with a window in one of KWin's halves or quarters (no
            // thirds there), set by the C++ effect too: [{areaX, ...}]
            property var tiledScreens: []
            // Windows placed in the top or bottom part of a side
            property var partWindows: []
            onTiledScreensChanged: {
                if (outline.active && root.previewShown()) {
                    root.updateMode(outline.geometry);
                    root.moveTo(root.target());
                }
            }
            onPartWindowsChanged: {
                if (outline.active && root.previewShown()) {
                    root.updateMode(outline.geometry);
                    root.moveTo(root.target());
                }
            }
            // The lists may arrive after the preview has shown (it can be
            // created at the start of a drag): the zone is decided again
            onSideWindowsChanged: {
                if (outline.active && root.previewShown()) {
                    root.updateMode(outline.geometry);
                    root.moveTo(root.target());
                }
            }

            // The whole screen (all screens), fixed: never resized
            readonly property rect area: Workspace.virtualScreenGeometry

            // Transparent to input: it covers the whole screen
            flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint | Qt.WindowTransparentForInput
            color: "transparent"
            opacity: root.fade
            visible: false

            x: area.x
            y: area.y
            width: Math.max(1, area.width)
            height: Math.max(1, area.height)

            // Only this rectangle moves
            Item {
                id: panel
                x: root.gx - previewWindow.area.x
                y: root.gy - previewWindow.area.y
                width: Math.max(1, root.gw)
                height: Math.max(1, root.gh)
                opacity: root.fade

                // Background
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    color: root.previewColor
                }

                // Faint highlight at the top
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    visible: root.highlight > 0
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, root.highlight) }
                        GradientStop { position: 0.4; color: "transparent" }
                    }
                }

                // Border, above the background and the highlight
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    visible: root.borderWidth > 0
                    color: "transparent"
                    border.width: root.borderWidth
                    border.color: root.borderColor
                }
            }
        }
    }
}
