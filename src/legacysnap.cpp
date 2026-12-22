/*
    Kara Legacy Snap: draws the snap preview under the dragged window.

    KWin puts its preview window (outline) in a layer above all normal
    windows: while dragging toward an edge, the preview covers the dragged
    window. This effect only changes the PAINTING ORDER: when the dragged
    window's turn comes, it paints the preview first, then the window.
    When the preview's own turn comes later, it is skipped.

    Restore size: when a dragged window is dropped into a KWin zone (half,
    quarter, maximize), KWin remembers the size the window had when the drag
    STARTED, to give it back when the window leaves the zone. If the size
    changed during the drag (a window taken out of a third gets its original
    size back), that memory is wrong. The effect replaces it with the size the
    window had during the drag, so KWin restores the right size later.

    SPDX-License-Identifier: GPL-2.0-or-later
*/

#include <effect/effect.h>
#include <effect/effecthandler.h>
#include <effect/effectwindow.h>
#include <outline.h>
#include <window.h>
#include <workspace.h>

#include <QHash>
#include <QVariant>
#include <QWindow>

#include <algorithm>

namespace KWin
{

class LegacySnapEffect : public Effect
{
    Q_OBJECT

public:
    LegacySnapEffect()
    {
        connect(effects, &EffectsHandler::windowAdded, this, &LegacySnapEffect::slotWindowAdded);
        connect(workspace()->outline(), &Outline::activeChanged, this, &LegacySnapEffect::slotOutlineActiveChanged);
        connect(effects, &EffectsHandler::windowClosed, this, &LegacySnapEffect::slotWindowGone);
        connect(effects, &EffectsHandler::windowDeleted, this, &LegacySnapEffect::slotWindowGone);
        for (EffectWindow *w : effects->stackingOrder()) {
            slotWindowAdded(w);
        }
    }

    static bool supported()
    {
        return effects->isOpenGLCompositing();
    }

    bool isActive() const override
    {
        return m_preview != nullptr;
    }

    int requestedEffectChainPosition() const override
    {
        // Early in the chain: the following effects still apply to the
        // preview and to the window.
        return 5;
    }

    bool paintScreen(const RenderTarget &renderTarget, const RenderViewport &viewport, int mask, const Region &deviceRegion, LogicalOutput *screen) override
    {
        // Each screen is painted separately: reset on every pass.
        m_paintedEarly = false;
        m_screenRegion = deviceRegion;
        return effects->paintScreen(renderTarget, viewport, mask, deviceRegion, screen);
    }

    void prePaintWindow(RenderView *view, EffectWindow *w, WindowPrePaintData &data) override
    {
        // While the dropped window is hidden (see hiddenUntilPlaced), KWin
        // must still paint what it covers: it is declared non-opaque then.
        if (m_preview && w == m_parent && hiddenUntilPlaced(w)) {
            data.setTranslucent();
        }
        effects->prePaintWindow(view, w, data);
    }

    bool paintWindow(const RenderTarget &renderTarget, const RenderViewport &viewport, EffectWindow *w, int mask, const Region &deviceRegion, WindowPaintData &data) override
    {
        if (!m_preview || m_preview->isDeleted()) {
            return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
        }

        if (w == m_preview) {
            if (m_paintedEarly) {
                return true; // already painted under the dragged window
            }
            return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
        }

        // "Parent" window: the one being dragged. It is remembered after the
        // drop: the preview stays below it while the application resizes
        // (the preview shows around it, never the wallpaper), then during
        // its fade-out.
        if (w->isUserMove()) {
            m_parent = w;
        }

        // Dropped on a third: hidden until it has the size of the third
        const bool hidden = (w == m_parent) && hiddenUntilPlaced(w);

        if (w == m_parent && !m_paintedEarly) {
            // 1) the preview, with the rest of the effect chain
            WindowPaintData previewData;
            previewData.setOpacity(m_preview->opacity()); // follows the QML fade
            const int previewMask = PAINT_WINDOW_TRANSLUCENT;
            m_paintedEarly = effects->paintWindow(renderTarget, viewport, m_preview, previewMask, m_screenRegion, previewData);
        }

        if (hidden) {
            return true; // the preview shows the zone meanwhile
        }

        // 2) the window itself, on top
        return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
    }

private:
    // Access to KWin's (protected) quick-tile/maximize state of a window
    struct WindowAccess : Window {
        using Window::electricBorderMode;
        using Window::isElectricBorderMaximizing;
        using Window::setElectricBorderMode;
        using Window::interactiveMoveOffset;
    };

    // Linked resize: which edge of the resized window an edge follows
    enum Edge {
        None,
        Left,
        Right,
        Top,
        Bottom,
    };
    struct Attached {
        Window *window;
        Edge left, right, top, bottom;
    };

    // A window dropped on a third, with the size it had before
    struct ThirdPlacement {
        QRectF third;
        QSizeF original;
    };

    // Drop on a third: KWin hides its outline first, then maximizes the
    // window, and the preview moves it into the third afterwards. X11 apps
    // (VLC, Audacity...) show that maximized step, and KWin's Maximize effect
    // animates it from full screen down to the third. When the outline hides
    // at the end of a drag towards a third, KWin's pending maximize is
    // replaced by "restore", which does nothing: the window goes straight
    // into the third.
    void slotOutlineActiveChanged()
    {
        if (workspace()->outline()->isActive()) {
            republish(); // the preview gets up-to-date lists when it shows
            return;
        }
        if (!m_parent || m_parent->isDeleted()) {
            return;
        }
        Window *win = m_parent->window();
        if (!win || win->isInteractiveMove() || !(win->*(&WindowAccess::isElectricBorderMaximizing))()) {
            return; // still dragging (left the edge), or no pending zone
        }
        const std::optional<ElectricBorderMode> mode = (win->*(&WindowAccess::electricBorderMode))();
        if (!mode) {
            return;
        }
        if (!m_preview || m_preview->isDeleted() || !m_preview->internalWindow()) {
            return;
        }
        const QRectF third = m_preview->internalWindow()->property("hideWindowRect").toRectF();
        if (third.isEmpty()) {
            return;
        }
        // KWin's zone (maximize, half, quarter) is replaced by "restore",
        // which does nothing: the preview places the window itself
        (win->*(&WindowAccess::setElectricBorderMode))(ElectricBorderMode(MaximizeRestore));
        m_dropped = win; // hidden until it is in its third

        // Left or right third: other windows may fill the rest of the screen
        // next to it. Any custom placement is linked: a shared edge follows.
        const RectF area = workspace()->clientArea(MaximizeArea, win);
        const bool fullHeight = qAbs(third.y() - area.y()) <= 3 && qAbs(third.height() - area.height()) <= 3;
        const bool thirdWidth = qAbs(third.width() - area.width() / 3) <= 3;
        const bool atSide = qAbs(third.x() - area.x()) <= 3 || qAbs(third.right() - area.right()) <= 3;
        m_linked.insert(win, fullHeight && thirdWidth && atSide);

        // Remember the size the window had while dragged (its original size),
        // to give it back when it is dragged out of the third. Kept per
        // window, for the whole session.
        const QSizeF original = m_moveSize.value(win, win->moveResizeGeometry().size());
        if (original.isEmpty() || (qAbs(original.width() - third.width()) < 1 && qAbs(original.height() - third.height()) < 1)) {
            m_thirds.remove(win);
            return;
        }
        m_thirds.insert(win, ThirdPlacement{third, original});
    }

    // Windows placed by the preview (in a third, or filling the space next to
    // one) that are against the left or right screen edge or in the middle
    // (centre third), full height and
    // visible, for the preview: the next snap may fill the rest of the screen
    // next to them. Windows stacked against the same edge (top and bottom of
    // the 2/3) count as one when together they cover the full height;
    // they are also listed one by one, for the height of the free one.
    void publishSideWindows(const Window *dragged)
    {
        QVariantList list;
        QVariantList parts;
        const auto entryFor = [](const RectF &g, bool left, const RectF &area) {
            QVariantMap entry;
            entry[QStringLiteral("x")] = g.x();
            entry[QStringLiteral("y")] = g.y();
            entry[QStringLiteral("width")] = g.width();
            entry[QStringLiteral("height")] = g.height();
            entry[QStringLiteral("left")] = left;
            entry[QStringLiteral("areaX")] = area.x();
            entry[QStringLiteral("areaY")] = area.y();
            entry[QStringLiteral("areaWidth")] = area.width();
            entry[QStringLiteral("areaHeight")] = area.height();
            return entry;
        };
        struct Stack {
            RectF area;
            bool left;
            QList<RectF> parts;
        };
        QList<Stack> stacks;
        // From bottom to top: the last entries are the windows on top
        const QList<Window *> stacking = workspace()->stackingOrder();
        for (Window *w : stacking) {
            if (!m_linked.contains(w)) {
                continue;
            }
            if (w == dragged || w->isMinimized() || !w->isOnCurrentDesktop() || !w->isOnCurrentActivity()) {
                continue;
            }
            const RectF area = workspace()->clientArea(MaximizeArea, w);
            const RectF g = w->frameGeometry();
            // Some apps (terminals, VLC...) round their size: a window in a
            // third may stop a few pixels short of the bottom or right edge
            const bool fullHeight = qAbs(g.y() - area.y()) <= 8 && g.bottom() >= area.bottom() - 48;
            const bool left = qAbs(g.x() - area.x()) <= 8;
            const bool right = !left && g.right() >= area.right() - 48;
            if (left == right) {
                // Neither side: a third in the middle of the screen
                if (fullHeight) {
                    QVariantMap entry = entryFor(g, false, area);
                    entry[QStringLiteral("middle")] = true;
                    list.append(entry);
                }
                continue;
            }
            if (fullHeight) {
                list.append(entryFor(g, left, area));
                // It hides the stacked windows below it on that side
                stacks.removeIf([&](const Stack &other) {
                    return other.left == left && other.area == area;
                });
                continue;
            }
            auto stack = std::find_if(stacks.begin(), stacks.end(), [&](const Stack &other) {
                return other.left == left && other.area == area;
            });
            if (stack == stacks.end()) {
                stack = stacks.insert(stacks.end(), Stack{area, left, {}});
            }
            stack->parts.append(g);
        }
        for (Stack &stack : stacks) {
            for (const RectF &g : std::as_const(stack.parts)) {
                parts.append(entryFor(g, stack.left, stack.area));
            }
            std::sort(stack.parts.begin(), stack.parts.end(), [](const RectF &a, const RectF &b) {
                return a.y() < b.y();
            });
            const RectF &area = stack.area;
            qreal covered = area.y(); // covered from the top down to here
            qreal x0 = area.right();
            qreal x1 = area.x();
            for (const RectF &g : std::as_const(stack.parts)) {
                if (g.y() > covered + 48) {
                    break; // a hole
                }
                covered = qMax(covered, g.bottom());
                x0 = qMin(x0, g.x());
                x1 = qMax(x1, g.right());
            }
            if (covered >= area.bottom() - 48) {
                list.append(entryFor(RectF(x0, area.y(), x1 - x0, area.height()), stack.left, area));
            }
        }
        m_sideWindows = list;
        m_partWindows = parts;

        // Screens with a window in one of KWin's halves or quarters: no
        // thirds are offered there
        QVariantList tiled;
        const QList<Window *> windows = workspace()->windows();
        for (Window *w : windows) {
            if (w == dragged || !w->isNormalWindow() || w->isMinimized() || w->isDeleted()
                || !w->isOnCurrentDesktop() || !w->isOnCurrentActivity()) {
                continue;
            }
            const QuickTileMode tileMode = w->requestedQuickTileMode();
            if (tileMode == QuickTileMode(QuickTileFlag::None) || (tileMode & QuickTileFlag::Custom)) {
                continue;
            }
            const RectF area = workspace()->clientArea(MaximizeArea, w);
            QVariantMap entry;
            entry[QStringLiteral("areaX")] = area.x();
            entry[QStringLiteral("areaY")] = area.y();
            entry[QStringLiteral("areaWidth")] = area.width();
            entry[QStringLiteral("areaHeight")] = area.height();
            tiled.append(entry);
        }
        m_tiledScreens = tiled;
        applySideWindows();
    }

    // Lists sent again (a window was tiled or untiled by KWin, the preview
    // shows), without the window being dragged
    void republish()
    {
        Window *dragged = nullptr;
        if (m_parent && !m_parent->isDeleted() && m_parent->window() && m_parent->window()->isInteractiveMove()) {
            dragged = m_parent->window();
        }
        publishSideWindows(dragged);
    }

    void applySideWindows()
    {
        if (!m_preview || m_preview->isDeleted()) {
            return;
        }
        if (QWindow *internal = m_preview->internalWindow()) {
            internal->setProperty("partWindows", m_partWindows); // before sideWindows, which updates the zone
            internal->setProperty("sideWindows", m_sideWindows);
            internal->setProperty("tiledScreens", m_tiledScreens);
        }
    }

    // Start of a resize of a linked window: find the edges of the other
    // linked windows that are attached to one of its edges, either facing it
    // (side by side, or one above the other) or aligned with it (same line)
    void startLinkedResize(Window *win)
    {
        m_resizing = nullptr;
        m_attached.clear();
        if (!m_linked.contains(win)) {
            return;
        }
        const RectF g = win->moveResizeGeometry();
        const auto near = [](qreal a, qreal b) {
            return qAbs(a - b) <= 8;
        };
        for (auto it = m_linked.constBegin(); it != m_linked.constEnd(); ++it) {
            Window *w = it.key();
            if (w == win || w->isMinimized() || !w->isOnCurrentDesktop() || !w->isOnCurrentActivity()) {
                continue;
            }
            const RectF o = w->frameGeometry();
            const bool overlapY = o.y() < g.bottom() - 1 && o.bottom() > g.y() + 1;
            const bool overlapX = o.x() < g.right() - 1 && o.right() > g.x() + 1;
            const bool stacked = overlapX && (near(o.y(), g.bottom()) || near(o.bottom(), g.y()));
            const bool besides = overlapY && (near(o.x(), g.right()) || near(o.right(), g.x()));
            Attached at{w, None, None, None, None};
            if (overlapY && near(o.x(), g.right())) {
                at.left = Right;
            } else if (stacked && near(o.x(), g.x())) {
                at.left = Left;
            }
            if (overlapY && near(o.right(), g.x())) {
                at.right = Left;
            } else if (stacked && near(o.right(), g.right())) {
                at.right = Right;
            }
            if (overlapX && near(o.y(), g.bottom())) {
                at.top = Bottom;
            } else if (besides && near(o.y(), g.y())) {
                at.top = Top;
            }
            if (overlapX && near(o.bottom(), g.y())) {
                at.bottom = Top;
            } else if (besides && near(o.bottom(), g.bottom())) {
                at.bottom = Bottom;
            }
            if (at.left != None || at.right != None || at.top != None || at.bottom != None) {
                m_attached.append(at);
            }
        }
        if (!m_attached.isEmpty()) {
            m_resizing = win;
        }
    }

    static qreal edgeOf(const RectF &g, Edge e)
    {
        switch (e) {
        case Left:
            return g.x();
        case Right:
            return g.right();
        case Top:
            return g.y();
        case Bottom:
            return g.bottom();
        default:
            return 0;
        }
    }

    // The attached edges follow the resized window
    void linkedResizeStep(Window *win, const RectF &geometry)
    {
        if (win != m_resizing) {
            return;
        }
        for (const Attached &at : std::as_const(m_attached)) {
            const RectF o = at.window->moveResizeGeometry();
            const QSizeF minSize = at.window->minSize();
            const qreal minW = qMax<qreal>(minSize.width(), 50);
            const qreal minH = qMax<qreal>(minSize.height(), 50);
            qreal x0 = o.x(), x1 = o.right(), y0 = o.y(), y1 = o.bottom();
            if (at.left != None) {
                x0 = qMin(edgeOf(geometry, at.left), x1 - minW);
            }
            if (at.right != None) {
                x1 = qMax(edgeOf(geometry, at.right), x0 + minW);
            }
            if (at.top != None) {
                y0 = qMin(edgeOf(geometry, at.top), y1 - minH);
            }
            if (at.bottom != None) {
                y1 = qMax(edgeOf(geometry, at.bottom), y0 + minH);
            }
            if (qAbs(x0 - o.x()) >= 1 || qAbs(x1 - o.right()) >= 1 || qAbs(y0 - o.y()) >= 1 || qAbs(y1 - o.bottom()) >= 1) {
                at.window->moveResize(RectF(x0, y0, x1 - x0, y1 - y0));
            }
        }
    }

    void forgetLinked(Window *win)
    {
        m_linked.remove(win);
        m_attached.removeIf([win](const Attached &at) {
            return at.window == win;
        });
        if (m_resizing == win) {
            m_resizing = nullptr;
        }
    }

    // Gives the dragged window this size, with the cursor at the same
    // relative spot
    static void restoreSize(Window *win, const QSizeF &size)
    {
        const QPointF anchor = win->interactiveMoveResizeAnchor();
        const QPointF offset = (win->*(&WindowAccess::interactiveMoveOffset))();
        win->moveResize(RectF(anchor.x() - size.width() * offset.x(), anchor.y() - size.height() * offset.y(),
                              size.width(), size.height()));
    }

    // Start of a drag or resize of a window placed in a third
    void thirdWindowGrabbed(Window *win)
    {
        const auto it = m_thirds.constFind(win);
        if (it == m_thirds.constEnd()) {
            return;
        }
        if (!win->isInteractiveMove()) {
            return; // resized by hand (or by a linked window): still placed
        }
        const ThirdPlacement placement = it.value();
        m_thirds.erase(it);
        if (win->requestedMaximizeMode() != MaximizeRestore || win->requestedTile()) {
            return; // maximized or tiled by KWin since: KWin restores it
        }
        // Dragged out of its zone, even resized by hand since: original size
        restoreSize(win, placement.original);
    }

    // After a drop on a third, the preview window publishes the third in
    // "hideWindowRect". KWin first maximizes the window, then the preview
    // moves it into the third: the window is not painted until it is there,
    // so the maximized step never shows.
    bool hiddenUntilPlaced(EffectWindow *w) const
    {
        if (!m_dropped || w->window() != m_dropped || w->isUserMove() || !m_preview || m_preview->isDeleted()) {
            return false;
        }
        const QWindow *internal = m_preview->internalWindow();
        if (!internal) {
            return false;
        }
        const QRectF target = internal->property("hideWindowRect").toRectF();
        if (target.isEmpty()) {
            return false;
        }
        const RectF g = w->frameGeometry();
        const bool placed = qAbs(g.x() - target.x()) <= 8 && qAbs(g.y() - target.y()) <= 8
            && qAbs(g.width() - target.width()) <= 48 && qAbs(g.height() - target.height()) <= 48;
        return !placed;
    }

    // Size of a window while it is being dragged, and fix of KWin's restore
    // size when it is dropped into a zone
    void watchMoves(Window *win)
    {
        connect(win, &Window::quickTileModeChanged, this, &LegacySnapEffect::republish);
        connect(win, &Window::requestedTileChanged, this, &LegacySnapEffect::republish);
        connect(win, &Window::minimizedChanged, this, &LegacySnapEffect::republish);
        connect(win, &Window::interactiveMoveResizeStarted, this, [this, win]() {
            if (win->isInteractiveMove()) {
                // New drag: this is now the dragged window (not the one
                // dropped before, which would be hidden for a frame)
                m_parent = win->effectWindow();
                m_dropped = nullptr;
                forgetLinked(win); // moved: no longer snapped
                publishSideWindows(win);
            } else if (win->isInteractiveResize()) {
                startLinkedResize(win);
            }
            thirdWindowGrabbed(win);
        });
        connect(win, &Window::interactiveMoveResizeStepped, this, [this, win](const RectF &geometry) {
            if (win->isInteractiveMove()) {
                m_moveSize.insert(win, geometry.size());
            } else if (win->isInteractiveResize()) {
                linkedResizeStep(win, geometry);
            }
        });
        // Emitted at the very end of the drop, after KWin has tiled or
        // maximized the window and stored its restore geometry
        connect(win, &Window::interactiveMoveResizeFinished, this, [this, win]() {
            if (win == m_resizing) {
                m_resizing = nullptr;
                m_attached.clear();
            }
            const auto it = m_moveSize.constFind(win);
            if (it == m_moveSize.constEnd()) {
                return;
            }
            const QSizeF size = it.value();
            m_moveSize.erase(it);
            if (!win->requestedTile() && win->requestedMaximizeMode() == MaximizeRestore) {
                return; // dropped outside any zone: nothing to restore later
            }
            RectF restore = win->geometryRestore();
            if (!restore.isValid()) {
                return;
            }
            if (qAbs(restore.width() - size.width()) < 1 && qAbs(restore.height() - size.height()) < 1) {
                return; // already right
            }
            restore.setSize(size);
            win->setGeometryRestore(restore);
        });
    }

    void slotWindowAdded(EffectWindow *w)
    {
        if (Window *win = w->window()) {
            watchMoves(win);
        }
        // The QML draws the preview in an internal window of its own, marked
        // with the "outlinePreview" property (KWin's own preview window,
        // isOutline(), is destroyed every time it is hidden).
        const QWindow *internal = w->internalWindow();
        if (w->isOutline() || (internal && internal->property("outlinePreview").toBool())) {
            m_preview = w;
            applySideWindows();
        }
    }

    void slotWindowGone(EffectWindow *w)
    {
        m_moveSize.remove(w->window());
        m_thirds.remove(w->window());
        forgetLinked(w->window());
        if (w->window() == m_dropped) {
            m_dropped = nullptr;
        }
        if (w == m_preview) {
            // The preview may be recreated (zone change, drop): keep the
            // parent window, otherwise the new preview would be painted over
            // the window that was just dropped.
            m_preview = nullptr;
            m_paintedEarly = false;
        }
        if (w == m_parent) {
            m_parent = nullptr;
        }
    }

    EffectWindow *m_preview = nullptr;
    EffectWindow *m_parent = nullptr;
    bool m_paintedEarly = false;
    Region m_screenRegion;
    QHash<Window *, QSizeF> m_moveSize;
    QHash<Window *, ThirdPlacement> m_thirds;
    Window *m_dropped = nullptr; // last window dropped on a third
    QHash<Window *, bool> m_linked;   // placed by the preview; true = left/right third
    QVariantList m_sideWindows;       // published to the preview
    QVariantList m_partWindows;       // published to the preview: top and bottom windows
    QVariantList m_tiledScreens;      // published to the preview
    Window *m_resizing = nullptr;     // linked window being resized
    QList<Attached> m_attached;       // edges following the resized window
};

KWIN_EFFECT_FACTORY_SUPPORTED(LegacySnapEffect, "metadata.json", return LegacySnapEffect::supported();)

} // namespace KWin

#include "legacysnap.moc"
