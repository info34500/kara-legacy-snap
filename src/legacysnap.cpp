/*
    Kara Legacy Snap: draws the snap preview under the dragged window.

    KWin puts its preview window (outline) in a layer above all normal
    windows: while dragging toward an edge, the preview covers the dragged
    window. This effect only changes the PAINTING ORDER: when the dragged
    window's turn comes, it paints the preview first, then the window.
    When the preview's own turn comes later, it is skipped.

    SPDX-License-Identifier: GPL-2.0-or-later
*/

#include <effect/effect.h>
#include <effect/effecthandler.h>
#include <effect/effectwindow.h>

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
    void slotWindowAdded(EffectWindow *w)
    {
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
};

KWIN_EFFECT_FACTORY_SUPPORTED(LegacySnapEffect, "metadata.json", return LegacySnapEffect::supported();)

} // namespace KWin

#include "legacysnap.moc"
