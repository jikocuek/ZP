package com.grimfox.zperf;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;
import android.view.animation.LinearInterpolator;

/** Loader halus: dua busur berputar berlawanan + titik tengah berdenyut. */
public class LoaderView extends View {
    private final Paint arc = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint dot = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF box = new RectF();
    private ValueAnimator anim;
    private float t;

    public LoaderView(Context c) {
        super(c);
        arc.setStyle(Paint.Style.STROKE);
        arc.setStrokeCap(Paint.Cap.ROUND);
        dot.setStyle(Paint.Style.FILL);
        dot.setColor(Color.parseColor("#22D3EE"));
    }

    @Override
    protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        anim = ValueAnimator.ofFloat(0f, 1f);
        anim.setDuration(1400);
        anim.setRepeatCount(ValueAnimator.INFINITE);
        anim.setInterpolator(new LinearInterpolator());
        anim.addUpdateListener(a -> {
            t = (float) a.getAnimatedValue();
            invalidate();
        });
        anim.start();
    }

    @Override
    protected void onDetachedFromWindow() {
        if (anim != null) anim.cancel();
        super.onDetachedFromWindow();
    }

    @Override
    protected void onDraw(Canvas c) {
        float cx = getWidth() / 2f, cy = getHeight() / 2f;
        float r = Math.min(cx, cy) * 0.86f;
        float sw = r * 0.12f;
        arc.setStrokeWidth(sw);

        box.set(cx - r, cy - r, cx + r, cy + r);
        arc.setColor(Color.parseColor("#22D3EE"));
        c.drawArc(box, t * 360f, 100f + 60f * (float) Math.sin(t * 2 * Math.PI), false, arc);

        float r2 = r * 0.68f;
        box.set(cx - r2, cy - r2, cx + r2, cy + r2);
        arc.setColor(Color.parseColor("#6366F1"));
        c.drawArc(box, -t * 540f, 80f, false, arc);

        float pulse = 0.5f + 0.5f * (float) Math.sin(t * 2 * Math.PI);
        dot.setAlpha((int) (110 + 145 * pulse));
        c.drawCircle(cx, cy, r * (0.16f + 0.08f * pulse), dot);
    }
}
