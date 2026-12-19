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
#include <QWindow>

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
        if (workspace()->outline()->isActive() || !m_parent || m_parent->isDeleted()) {
            return;
        }
        Window *win = m_parent->window();
        if (!win || win->isInteractiveMove() || !(win->*(&WindowAccess::isElectricBorderMaximizing))()) {
            return; // still dragging (left the edge), or no pending zone
        }
        const std::optional<ElectricBorderMode> mode = (win->*(&WindowAccess::electricBorderMode))();
        if (!mode || !std::holds_alternative<MaximizeMode>(*mode) || std::get<MaximizeMode>(*mode) == MaximizeRestore) {
            return;
        }
        if (!m_preview || m_preview->isDeleted() || !m_preview->internalWindow()) {
            return;
        }
        if (m_preview->internalWindow()->property("hideWindowRect").toRectF().isEmpty()) {
            return; // not a third: a real maximize
        }
        (win->*(&WindowAccess::setElectricBorderMode))(ElectricBorderMode(MaximizeRestore));
    }

    // After a drop on a third, the preview window publishes the third in
    // "hideWindowRect". KWin first maximizes the window, then the preview
    // moves it into the third: the window is not painted until it is there,
    // so the maximized step never shows.
    bool hiddenUntilPlaced(EffectWindow *w) const
    {
        if (w->isUserMove() || !m_preview || m_preview->isDeleted()) {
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
        connect(win, &Window::interactiveMoveResizeStepped, this, [this, win](const RectF &geometry) {
            if (win->isInteractiveMove()) {
                m_moveSize.insert(win, geometry.size());
            }
        });
        // Emitted at the very end of the drop, after KWin has tiled or
        // maximized the window and stored its restore geometry
        connect(win, &Window::interactiveMoveResizeFinished, this, [this, win]() {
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
        }
    }

    void slotWindowGone(EffectWindow *w)
    {
        m_moveSize.remove(w->window());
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
};

KWIN_EFFECT_FACTORY_SUPPORTED(LegacySnapEffect, "metadata.json", return LegacySnapEffect::supported();)

} // namespace KWin

#include "legacysnap.moc"
