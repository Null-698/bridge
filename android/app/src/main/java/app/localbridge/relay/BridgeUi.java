package app.localbridge.relay;

import android.app.Activity;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RadialGradient;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

final class BridgeUi {
    enum Action { PRIMARY, SECONDARY, QUIET, DESTRUCTIVE }

    final Activity activity;
    final boolean dark;
    final int background;
    final int card;
    final int surface;
    final int text;
    final int muted;
    final int border;
    final int accent;
    final int primary;
    final int violet;
    final int brandTint;
    final int green;
    final int greenTint;
    final int orange;
    final int orangeTint;
    final int red;

    BridgeUi(Activity activity) {
        this.activity = activity;
        dark = (activity.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        background = color(R.color.bridge_background);
        card = color(R.color.bridge_card);
        surface = color(R.color.bridge_surface);
        text = color(R.color.bridge_ink);
        muted = color(R.color.bridge_muted);
        border = color(R.color.bridge_border);
        accent = color(R.color.bridge_action);
        primary = color(R.color.bridge_primary);
        violet = color(R.color.bridge_violet);
        brandTint = color(R.color.bridge_brand_tint);
        green = color(R.color.bridge_green);
        greenTint = color(R.color.bridge_green_tint);
        orange = color(R.color.bridge_orange);
        orangeTint = color(R.color.bridge_orange_tint);
        red = color(R.color.bridge_red);
    }

    int dp(float value) {
        return Math.round(value * activity.getResources().getDisplayMetrics().density);
    }

    private int color(int resource) { return activity.getColor(resource); }

    LinearLayout column() {
        var view = new LinearLayout(activity);
        view.setOrientation(LinearLayout.VERTICAL);
        return view;
    }

    LinearLayout row() {
        var view = new LinearLayout(activity);
        view.setOrientation(LinearLayout.HORIZONTAL);
        view.setGravity(Gravity.CENTER_VERTICAL);
        return view;
    }

    GradientDrawable shape(int fill, float radius) {
        var drawable = new GradientDrawable();
        drawable.setColor(fill);
        drawable.setCornerRadius(dp(radius));
        return drawable;
    }

    GradientDrawable tileShape() {
        var drawable = shape(card, 22);
        drawable.setStroke(dp(1), border);
        return drawable;
    }

    RippleDrawable ripple(GradientDrawable shape, float radius, int color) {
        return new RippleDrawable(ColorStateList.valueOf(alpha(color, 0.14f)), shape, shape(Color.WHITE, radius));
    }

    GradientDrawable brandGradient(float radius) {
        var drawable = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{primary, violet});
        drawable.setCornerRadius(dp(radius));
        return drawable;
    }

    TextView label(CharSequence value, float size, int color, int weight) {
        var view = new TextView(activity);
        view.setText(value);
        view.setTextSize(size);
        view.setTextColor(color);
        view.setTypeface(Typeface.create(Typeface.create("sans-serif", Typeface.NORMAL), weight, false));
        view.setIncludeFontPadding(false);
        view.setLineSpacing(0, 1.10f);
        return view;
    }

    TextView title(CharSequence value, float size) { return label(value, size, text, 700); }
    TextView body(CharSequence value) { return label(value, 15, muted, 400); }

    ImageView icon(int resource, int color) {
        var image = new ImageView(activity);
        image.setImageResource(resource);
        image.setImageTintList(ColorStateList.valueOf(color));
        image.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        return image;
    }

    FrameLayout iconBubble(int resource, int fill, int tint, int size, int glyph) {
        var bubble = new FrameLayout(activity);
        bubble.setBackground(shape(fill, size / 2f));
        bubble.addView(icon(resource, tint), new FrameLayout.LayoutParams(dp(glyph), dp(glyph), Gravity.CENTER));
        return bubble;
    }

    FrameLayout iconButton(int resource, String description, Runnable action) {
        var view = iconBubble(resource, surface, text, 44, 22);
        view.setBackground(ripple(shape(surface, 24), 24, text));
        view.setContentDescription(description);
        view.setFocusable(true);
        view.setOnClickListener(ignored -> action.run());
        return view;
    }

    Button button(String caption, Action action, Runnable callback) {
        var button = new Button(activity);
        button.setAllCaps(false);
        button.setText(caption);
        button.setTextSize(15);
        button.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        button.setLetterSpacing(0);
        button.setIncludeFontPadding(false);
        button.setMinHeight(dp(48));
        button.setMinimumHeight(dp(48));
        button.setMinWidth(0);
        button.setMinimumWidth(0);
        button.setPadding(dp(16), dp(9), dp(16), dp(9));

        int foreground = switch (action) {
            case PRIMARY, DESTRUCTIVE -> Color.WHITE;
            case SECONDARY -> text;
            case QUIET -> accent;
        };
        var background = switch (action) {
            case PRIMARY -> brandGradient(100);
            case SECONDARY -> shape(surface, 100);
            case QUIET -> shape(Color.TRANSPARENT, 100);
            case DESTRUCTIVE -> shape(dark ? 0xffba353d : red, 100);
        };
        button.setTextColor(new ColorStateList(
                new int[][] { new int[] {-android.R.attr.state_enabled}, new int[0] },
                new int[] { alpha(foreground, 0.45f), foreground }));
        button.setBackgroundTintList(null);
        button.setBackground(ripple(background, 100, foreground));
        button.setOnClickListener(ignored -> callback.run());
        return button;
    }

    LinearLayout card(float padding) {
        var result = column();
        result.setBackground(shape(card, 20));
        int inset = dp(padding);
        result.setPadding(inset, inset, inset, inset);
        return result;
    }

    void add(LinearLayout parent, View child, float gap) {
        var layout = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        layout.topMargin = dp(gap);
        parent.addView(child, layout);
    }

    View glow() {
        int tint = color(R.color.bridge_glow);
        var view = new View(activity) {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

            @Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
                if (width <= 0) return;
                paint.setShader(new RadialGradient(width * 0.5f, height * 0.18f, width * 0.75f,
                        alpha(tint, dark ? 0.22f : 0.16f), alpha(tint, 0f), Shader.TileMode.CLAMP));
            }

            @Override protected void onDraw(Canvas canvas) {
                canvas.drawRect(0, 0, getWidth(), getHeight() * 0.6f, paint);
            }
        };
        view.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        return view;
    }

    static int alpha(int color, float fraction) {
        return Color.argb(Math.round(Color.alpha(color) * fraction), Color.red(color), Color.green(color), Color.blue(color));
    }
}
