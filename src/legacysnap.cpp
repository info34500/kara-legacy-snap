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
#include <window.h>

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

        if (w == m_parent && !m_paintedEarly) {
            // 1) the preview, with the rest of the effect chain
            WindowPaintData previewData;
            previewData.setOpacity(m_preview->opacity()); // follows the QML fade
            const int previewMask = PAINT_WINDOW_TRANSLUCENT;
            m_paintedEarly = effects->paintWindow(renderTarget, viewport, m_preview, previewMask, m_screenRegion, previewData);
        }

        // 2) the window itself, on top
        return effects->paintWindow(renderTarget, viewport, w, mask, deviceRegion, data);
    }

private:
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
