package app.localbridge.relay;

import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.accessibility.AccessibilityNodeInfo;

/** Perspective projection of a handset with separate front, back, and edge surfaces. */
final class SetupPhonePreview extends View {
    private static final float HALF_WIDTH = 0.60f;
    private static final float HALF_HEIGHT = 1.23f;
    private static final float HALF_DEPTH = 0.075f;
    private static final float[] FACE = {-60, -123, 60, -123, 60, 123, -60, 123};

    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Matrix transform = new Matrix();
    private final Path edge = new Path();
    private final float[] front = new float[8];
    private final float[] back = new float[8];
    private final int touchSlop;
    private float yaw = 2.64f;
    private float initialYaw;
    private float startX;
    private float startY;
    private boolean dragging;

    SetupPhonePreview(BridgeUi ui) {
        super(ui.activity);
        touchSlop = ViewConfiguration.get(getContext()).getScaledTouchSlop();
        setContentDescription("3D iPhone preview. Tap or drag to rotate.");
        setFocusable(true);
        setOnClickListener(view -> rotate(0.68f));
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        mapFace(-HALF_DEPTH, back);
        mapFace(HALF_DEPTH, front);
        boolean frontVisible = Math.cos(yaw) >= 0;
        drawFace(canvas, frontVisible ? back : front, !frontVisible);
        for (int i = 0; i < FACE.length; i += 2) {
            int next = (i + 2) % FACE.length;
            edge.reset();
            edge.moveTo(back[i], back[i + 1]);
            edge.lineTo(back[next], back[next + 1]);
            edge.lineTo(front[next], front[next + 1]);
            edge.lineTo(front[i], front[i + 1]);
            edge.close();
            paint.setColor(i % 4 == 0 ? Color.rgb(109, 122, 141) : Color.rgb(82, 96, 114));
            canvas.drawPath(edge, paint);
        }
        drawFace(canvas, frontVisible ? front : back, frontVisible);
    }

    private void mapFace(float depth, float[] target) {
        float c = (float) Math.cos(yaw);
        float s = (float) Math.sin(yaw);
        float scale = Math.min(getHeight() * 0.36f, getWidth() * 0.44f);
        for (int i = 0; i < FACE.length; i += 2) {
            float across = Math.copySign(HALF_WIDTH, FACE[i]);
            float vertical = Math.copySign(HALF_HEIGHT, FACE[i + 1]);
            float x = across * c + depth * s;
            float z = depth * c - across * s;
            float y = vertical * 0.985f - z * 0.173f;
            float perspective = scale * 5f / (5f - z * 0.985f - vertical * 0.173f);
            target[i] = getWidth() / 2f + (x + 0.10f * y) * perspective;
            target[i + 1] = getHeight() / 2f + (y - 0.10f * x) * perspective;
        }
    }

    private void drawFace(Canvas canvas, float[] face, boolean isFront) {
        if (!transform.setPolyToPoly(FACE, 0, face, 0, 4)) return;
        int save = canvas.save();
        canvas.concat(transform);
        paint.setColor(Color.rgb(131, 149, 169));
        canvas.drawRoundRect(-60, -123, 60, 123, 15, 15, paint);
        if (isFront) {
            paint.setColor(Color.rgb(24, 33, 43));
            canvas.drawRoundRect(-55, -118, 55, 118, 12, 12, paint);
            paint.setColor(Color.rgb(5, 9, 14));
            canvas.drawRoundRect(-15, -110, 15, -101, 5, 5, paint);
        } else {
            paint.setColor(Color.rgb(165, 181, 198));
            canvas.drawRoundRect(-56, -119, 56, 119, 13, 13, paint);
            paint.setColor(Color.rgb(135, 153, 174));
            canvas.drawRoundRect(5, -111, 48, -54, 10, 10, paint);
            drawLens(canvas, 32, -96);
            drawLens(canvas, 19, -80);
            drawLens(canvas, 34, -68);
        }
        canvas.restoreToCount(save);
    }

    private void drawLens(Canvas canvas, float x, float y) {
        paint.setColor(Color.rgb(49, 61, 76));
        canvas.drawCircle(x, y, 8.2f, paint);
        paint.setColor(Color.rgb(12, 19, 29));
        canvas.drawCircle(x, y, 5.5f, paint);
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN -> {
                initialYaw = yaw;
                startX = event.getX();
                startY = event.getY();
                dragging = false;
            }
            case MotionEvent.ACTION_MOVE -> {
                float dx = event.getX() - startX;
                if (!dragging && Math.abs(dx) > touchSlop && Math.abs(dx) > Math.abs(event.getY() - startY)) {
                    dragging = true;
                    getParent().requestDisallowInterceptTouchEvent(true);
                }
                if (dragging) {
                    yaw = initialYaw + dx / getWidth() * 5f;
                    invalidate();
                }
            }
            case MotionEvent.ACTION_UP -> {
                if (!dragging) performClick();
                dragging = false;
            }
            case MotionEvent.ACTION_CANCEL -> dragging = false;
            default -> { }
        }
        return true;
    }

    @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info) {
        super.onInitializeAccessibilityNodeInfo(info);
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD);
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD);
    }

    @Override public boolean performAccessibilityAction(int action, android.os.Bundle arguments) {
        if (action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD || action == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) {
            rotate(action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD ? 0.68f : -0.68f);
            return true;
        }
        return super.performAccessibilityAction(action, arguments);
    }

    private void rotate(float amount) {
        yaw = (yaw + amount) % ((float) Math.PI * 2f);
        invalidate();
    }
}
