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
    readonly property color borderColor: "white" // border color

    readonly property int moveDuration: 280      // ms; lower = faster
    readonly property int moveEasing: Easing.OutQuart  // fast start, soft landing
    readonly property int fadeInDuration: 180    // ms
    readonly property int fadeOutDuration: 220   // ms
    readonly property int graceDelay: 90         // ms to wait before the fade-out
    readonly property int resizeTimeout: 350     // max ms to wait for the window to resize
    readonly property int margin: 8              // px gap from the screen edges
    readonly property real cornerRadius: 12      // px; 0 = square corners
    // Thirds on the top edge: the left and right parts of the edge offer the
    // left and right thirds, the middle maximizes. Next to a placed window,
    // the free side part offers the rest of the screen (2/3 next to a third).
    // Dragging the window out of a third gives it back its original size.
    readonly property bool enableThirds: true
    readonly property bool enableFill: true       // next to a window in a side third, fill the rest of the screen
    readonly property real sideThirdZone: 1 / 3   // width of each side part of the edge (fraction)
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
    property bool edgeFill: false                // the top edge offers the rest of the screen
    property rect maxArea: Qt.rect(0, 0, 0, 0)   // the usable area of that screen
    property bool thirdMode: false               // a third is offered right now
    property int thirdIndex: 1                   // 0 = left, 2 = right
    property bool thirdPending: false            // dropped on a third, window not placed yet
    property rect pendingThird: Qt.rect(0, 0, 0, 0)
    property int thirdAttempts: 0

    // Filling: next to a window placed in a left or right third, or filling
    // the space next to one, and still against that screen edge (listed by
    // the C++ effect in preview.sideWindows), the opposite half or quarters
    // and the maximize zone offer the rest of the screen, against it.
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
        return g.width > 0 && c.y <= g.y + 6 && c.x > g.x + 20 && c.x < g.x + g.width - 20;
    }

    // Part of the top edge under the cursor: 0 = left, 1 = middle, 2 = right
    // Next to a placed window on one side, the edge is cut from that side:
    // its third (0 to 1/3), the whole screen (1/3 to 1/2), the rest of the
    // screen (from 1/2)
    function edgePart() {
        const a = maxArea;
        const x = (Workspace.cursorPos.x - a.x) / a.width;
        let left = sideThirdZone;          // end of part 0
        let right = 1 - sideThirdZone;     // start of part 2
        if (sideWindowHere()) {
            const takenLeft = partOccupied(0);
            const takenRight = partOccupied(2);
            if (takenLeft && !takenRight) {
                left = 1 / 3;
                right = 1 / 2;
            } else if (takenRight && !takenLeft) {
                left = 1 / 2;
                right = 2 / 3;
            } else {
                left = 1 / 3;
                right = 2 / 3;
            }
        }
        if (x < left) {
            return 0;
        }
        if (x > right) {
            return 2;
        }
        return 1;
    }

    // A placed window against a side edge on the screen under the cursor
    function sideWindowHere() {
        const list = preview ? preview.sideWindows : null;
        if (!enableFill || !list) {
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

    // The third of this part of the top edge is taken by a placed window
    function partOccupied(part) {
        const list = preview ? preview.sideWindows : null;
        if (!list) {
            return false;
        }
        const t = thirdRect(part);
        const middle = t.x + t.width / 2;
        for (let i = 0; i < list.length; ++i) {
            const e = list[i];
            if (Math.abs(e.areaX - maxArea.x) <= 1 && Math.abs(e.areaWidth - maxArea.width) <= 1
                && middle > e.x && middle < e.x + e.width) {
                return true;
            }
        }
        return false;
    }

    // Zone offered on the top edge, from the cursor position: the whole
    // screen in the middle; on a side part, its third, or next to a placed
    // window, the rest of the screen when that third is free (2/3 next to a
    // third) and the third itself, over that window, when it is taken
    function updateEdgeThird() {
        const part = edgePart();
        edgeFill = part !== 1 && sideWindowHere() && !partOccupied(part);
        thirdMode = part !== 1 && !edgeFill;
        if (thirdMode) {
            thirdIndex = part;
        }
    }

    // Called for each new zone offered by KWin during a drag
    function updateMode(g) {
        if (!enableThirds || thirdsBlocked()) {
            // No thirds: the top edge maximizes, as KWin does
            topEdge = false;
            thirdMode = false;
            edgeFill = false;
            updateLiveTarget();
            return;
        }
        topEdge = isMaximizeZone(g);
        if (!topEdge) {
            thirdMode = false;
            edgeFill = false;
        } else {
            maxArea = g;
            updateEdgeThird();
        }
        updateLiveTarget();
    }

    // The rest of the screen next to the windows in a left or right third,
    // for KWin's zone g; null if it does not apply
    function fillRect(g) {
        const list = preview ? preview.sideWindows : null;
        if (!enableFill || !list || list.length === 0 || g.width <= 0) {
            return null;
        }
        const c = Workspace.cursorPos;
        let area = null;
        let left = null;   // right edge of the window in the left third
        let right = null;  // left edge of the window in the right third
        for (let i = 0; i < list.length; ++i) {
            const e = list[i];
            if (c.x < e.areaX || c.x >= e.areaX + e.areaWidth || c.y < e.areaY || c.y >= e.areaY + e.areaHeight) {
                continue; // another screen
            }
            area = Qt.rect(e.areaX, e.areaY, e.areaWidth, e.areaHeight);
            if (e.left) {
                left = (left === null) ? e.x + e.width : Math.max(left, e.x + e.width);
            } else {
                right = (right === null) ? e.x : Math.min(right, e.x);
            }
        }
        if (!area) {
            return null;
        }
        const a = area;
        const near = function (u, v) { return Math.abs(u - v) <= 3; };
        let r = null;
        if (near(g.x, a.x) && near(g.y, a.y) && near(g.width, a.width) && near(g.height, a.height)) {
            // maximize: between the windows in the side thirds
            const x0 = (left === null) ? a.x : left;
            const x1 = (right === null) ? a.x + a.width : right;
            r = Qt.rect(x0, a.y, x1 - x0, a.height);
        } else if (left !== null && right === null && near(g.x + g.width, a.x + a.width) && g.x > a.x + 3) {
            r = Qt.rect(left, g.y, a.x + a.width - left, g.height);   // right half or quarter
        } else if (right !== null && left === null && near(g.x, a.x) && g.x + g.width < a.x + a.width - 3) {
            r = Qt.rect(a.x, g.y, right - a.x, g.height);             // left half or quarter
        }
        return (r && r.width >= 100) ? r : null;
    }

    function updateLiveTarget() {
        let r = null;
        if (thirdMode) {
            r = thirdRect(thirdIndex);
        } else if (edgeFill) {
            r = fillRect(maxArea);          // the rest of the screen
        } else if (outline.active && !topEdge) {
            r = fillRect(outline.geometry); // half or quarter next to a placed window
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
        edgeFill = false;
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
            onTiledScreensChanged: {
                if (outline.active && root.previewShown()) {
                    root.updateMode(outline.geometry);
                    root.moveTo(root.target());
                }
            }
            onSideWindowsChanged: {
                if (outline.active && root.previewShown()) {
                    root.updateLiveTarget();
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
