/*
 * Scribe Desktop — Orb Hybrid Mode Linux Shell (GTK3 + WebKit2GTK 4.1)
 *
 * Uses the exact same GTK3 RGBA visual + WebKit2GTK 4.1 hardware-accelerated
 * pipeline as Orb so Hyprland applies native Kawase blur with zero tile flicker,
 * and syncs system Light/Dark mode live via XDG Desktop Portal
 * (org.freedesktop.appearance / color-scheme), matching Orb's host_theme.c.
 */
#define _POSIX_C_SOURCE 200809L
#include <gtk/gtk.h>
#include <gio/gio.h>
#include <webkit2/webkit2.h>
#include <gdk/gdkkeysyms.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    GtkWidget *win;
    GtkWidget *webview;
    char daemon_url[256];
    gboolean is_dark;
    gboolean page_loaded;
} ScribeShell;

static gboolean unwrap_u32(GVariant *v, guint32 *out) {
    GVariant *cur = g_variant_ref(v);
    for (int depth = 0; depth < 4 && g_variant_is_of_type(cur, G_VARIANT_TYPE_VARIANT); depth++) {
        GVariant *inner = g_variant_get_variant(cur);
        g_variant_unref(cur);
        cur = inner;
    }
    gboolean ok = g_variant_is_of_type(cur, G_VARIANT_TYPE_UINT32);
    if (ok) *out = g_variant_get_uint32(cur);
    g_variant_unref(cur);
    return ok;
}

static gboolean name_is_dark(const char *s) {
    if (!s || !*s) return FALSE;
    gchar *lc = g_ascii_strdown(s, -1);
    gboolean dark = strstr(lc, ":dark") != NULL || g_str_has_suffix(lc, "-dark");
    g_free(lc);
    return dark;
}

static gboolean ini_prefers_dark(const char *path) {
    GKeyFile *kf = g_key_file_new();
    gboolean dark = FALSE;
    if (g_key_file_load_from_file(kf, path, G_KEY_FILE_NONE, NULL)) {
        GError *err = NULL;
        gboolean pref = g_key_file_get_boolean(kf, "Settings", "gtk-application-prefer-dark-theme", &err);
        if (!err) dark = pref;
        else {
            g_clear_error(&err);
            gchar *theme = g_key_file_get_string(kf, "Settings", "gtk-theme-name", NULL);
            dark = name_is_dark(theme);
            g_free(theme);
        }
    }
    g_key_file_free(kf);
    return dark;
}

static gboolean fallback_dark(void) {
    const char *gtk_theme = getenv("GTK_THEME");
    if (gtk_theme && *gtk_theme) return name_is_dark(gtk_theme);
    const char *cfg = g_get_user_config_dir();
    if (!cfg || !*cfg) return FALSE;
    static const char *const files[] = {"gtk-4.0/settings.ini", "gtk-3.0/settings.ini"};
    for (size_t i = 0; i < G_N_ELEMENTS(files); i++) {
        gchar *p = g_build_filename(cfg, files[i], NULL);
        gboolean dark = ini_prefers_dark(p);
        g_free(p);
        if (dark) return TRUE;
    }
    return FALSE;
}

static void apply_theme(ScribeShell *s, gboolean dark) {
    if (!s) return;
    s->is_dark = dark;
    GtkSettings *gtk_settings = gtk_settings_get_default();
    if (gtk_settings) {
        g_object_set(gtk_settings, "gtk-application-prefer-dark-theme", dark, NULL);
    }
    if (s->webview) {
        WebKitUserContentManager *ucm = webkit_web_view_get_user_content_manager(WEBKIT_WEB_VIEW(s->webview));
        if (ucm) {
            webkit_user_content_manager_remove_all_scripts(ucm);
            const char *init_js = dark
                ? "window.__SCRIBE_SYSTEM_THEME__='dark';document.documentElement.dataset.theme='dark';"
                : "window.__SCRIBE_SYSTEM_THEME__='light';document.documentElement.dataset.theme='light';";
            WebKitUserScript *script = webkit_user_script_new(
                init_js,
                WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
                NULL, NULL
            );
            webkit_user_content_manager_add_script(ucm, script);
            webkit_user_script_unref(script);
        }
        if (s->page_loaded) {
            const char *js = dark
                ? "window.__SCRIBE_SYSTEM_THEME__='dark';document.documentElement.dataset.theme='dark';window.__SCRIBE_SET_THEME__&&window.__SCRIBE_SET_THEME__('dark');"
                : "window.__SCRIBE_SYSTEM_THEME__='light';document.documentElement.dataset.theme='light';window.__SCRIBE_SET_THEME__&&window.__SCRIBE_SET_THEME__('light');";
            webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(s->webview), js, -1, NULL, NULL, NULL, NULL, NULL);
        }
    }
}

static void on_portal_setting_changed(GDBusConnection *conn, const gchar *sender, const gchar *path,
                                      const gchar *iface, const gchar *sig, GVariant *params, gpointer ud) {
    (void)conn; (void)sender; (void)path; (void)iface; (void)sig;
    ScribeShell *s = (ScribeShell *)ud;
    const gchar *ns = NULL, *key = NULL;
    GVariant *val = NULL;
    g_variant_get(params, "(&s&sv)", &ns, &key, &val);
    guint32 scheme = 0;
    if (!strcmp(ns, "org.freedesktop.appearance") && !strcmp(key, "color-scheme") && unwrap_u32(val, &scheme)) {
        apply_theme(s, scheme == 1 ? TRUE : (scheme == 2 ? FALSE : fallback_dark()));
    }
    g_variant_unref(val);
}

static void on_portal_read_done(GObject *src, GAsyncResult *ar, gpointer ud) {
    ScribeShell *s = (ScribeShell *)ud;
    GVariant *res = g_dbus_connection_call_finish(G_DBUS_CONNECTION(src), ar, NULL);
    if (res) {
        GVariant *outer = NULL;
        g_variant_get(res, "(v)", &outer);
        guint32 scheme = 0;
        if (outer && unwrap_u32(outer, &scheme) && (scheme == 1 || scheme == 2)) {
            apply_theme(s, scheme == 1);
        }
        if (outer) g_variant_unref(outer);
        g_variant_unref(res);
    }
}

static void on_bus_ready(GObject *src, GAsyncResult *ar, gpointer ud) {
    (void)src;
    ScribeShell *s = (ScribeShell *)ud;
    GDBusConnection *bus = g_bus_get_finish(ar, NULL);
    if (!bus) return;
    g_dbus_connection_signal_subscribe(
        bus, "org.freedesktop.portal.Desktop", "org.freedesktop.portal.Settings", "SettingChanged",
        "/org/freedesktop/portal/desktop", "org.freedesktop.appearance",
        G_DBUS_SIGNAL_FLAGS_NONE, on_portal_setting_changed, s, NULL);
    g_dbus_connection_call(
        bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings", "Read",
        g_variant_new("(ss)", "org.freedesktop.appearance", "color-scheme"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 250, NULL, on_portal_read_done, s);
    g_object_unref(bus);
}

static void init_system_theme(ScribeShell *s) {
    const char *override = getenv("SCRIBE_COLOR_SCHEME");
    if (!override || !*override) override = getenv("ORB_COLOR_SCHEME");
    if (override && !g_ascii_strcasecmp(override, "dark")) { apply_theme(s, TRUE); return; }
    if (override && !g_ascii_strcasecmp(override, "light")) { apply_theme(s, FALSE); return; }

    /* Apply local GTK/env fallback immediately (0 ms) and query XDG portal asynchronously. */
    apply_theme(s, fallback_dark());
    g_bus_get(G_BUS_TYPE_SESSION, NULL, on_bus_ready, s);
}

static void on_load_changed(WebKitWebView *wv, WebKitLoadEvent event, gpointer ud) {
    (void)wv;
    ScribeShell *s = (ScribeShell *)ud;
    if (event == WEBKIT_LOAD_FINISHED) {
        s->page_loaded = TRUE;
        apply_theme(s, s->is_dark);
    }
}

static void force_webview_redraw(ScribeShell *s) {
    if (!s || !s->webview) return;
    gtk_widget_queue_resize(s->webview);
    gtk_widget_queue_draw(s->webview);
    webkit_web_view_evaluate_javascript(
        WEBKIT_WEB_VIEW(s->webview),
        "window.dispatchEvent(new Event('resize'));",
        -1, NULL, NULL, NULL, NULL, NULL
    );
}

static gboolean on_window_redraw_trigger(GtkWidget *widget, GdkEvent *ev, gpointer ud) {
    (void)widget;
    (void)ev;
    force_webview_redraw((ScribeShell *)ud);
    return FALSE;
}

static void on_web_process_terminated(WebKitWebView *wv, WebKitWebProcessTerminationReason reason, gpointer ud) {
    (void)reason;
    ScribeShell *s = (ScribeShell *)ud;
    s->page_loaded = FALSE;
    webkit_web_view_load_uri(wv, s->daemon_url);
}

static gboolean on_key_press(GtkWidget *widget, GdkEventKey *ev, gpointer ud) {
    (void)widget;
    ScribeShell *s = (ScribeShell *)ud;
    if (!s->webview) return FALSE;
    gboolean mod = (ev->state & (GDK_CONTROL_MASK | GDK_META_MASK | GDK_SUPER_MASK)) != 0;
    gboolean shift = (ev->state & GDK_SHIFT_MASK) != 0;
    if (!mod) return FALSE;
    const char *js = NULL;
    if (ev->keyval == GDK_KEY_n || ev->keyval == GDK_KEY_N) js = "window.__SCRIBE_NEW_NOTE__&&window.__SCRIBE_NEW_NOTE__();";
    else if (ev->keyval == GDK_KEY_r || ev->keyval == GDK_KEY_R) js = "window.__SCRIBE_NEW_RECORDING__&&window.__SCRIBE_NEW_RECORDING__();";
    else if (ev->keyval == GDK_KEY_k || ev->keyval == GDK_KEY_K) js = "window.__SCRIBE_TOGGLE_COPILOT__&&window.__SCRIBE_TOGGLE_COPILOT__();";
    else if (ev->keyval == GDK_KEY_b || ev->keyval == GDK_KEY_B) js = "window.__SCRIBE_TOGGLE_SIDEBAR__&&window.__SCRIBE_TOGGLE_SIDEBAR__();";
    else if ((ev->keyval == GDK_KEY_f || ev->keyval == GDK_KEY_F) && shift) js = "window.__SCRIBE_OPEN_SEARCH__&&window.__SCRIBE_OPEN_SEARCH__();";
    else if (ev->keyval == GDK_KEY_f || ev->keyval == GDK_KEY_F) js = "window.__SCRIBE_OPEN_SEARCH__&&window.__SCRIBE_OPEN_SEARCH__();";
    else if (ev->keyval == GDK_KEY_slash || ev->keyval == GDK_KEY_KP_Divide) js = "window.__SCRIBE_TOGGLE_MODE__&&window.__SCRIBE_TOGGLE_MODE__();";
    if (js) {
        webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(s->webview), js, -1, NULL, NULL, NULL, NULL, NULL);
        return TRUE;
    }
    return FALSE;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--self-test") == 0) {
            printf("scribe-linux-shell ok\n");
            return 0;
        }
    }
    g_set_prgname("scribe");
    g_set_application_name("Scribe");
    gtk_init(&argc, &argv);

    ScribeShell s;
    memset(&s, 0, sizeof(s));
    const char *url = getenv("SCRIBE_UI_URL");
    snprintf(s.daemon_url, sizeof(s.daemon_url), "%s", url ? url : "http://127.0.0.1:47921/");

    s.win = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(s.win), "Scribe");
    gtk_window_set_default_size(GTK_WINDOW(s.win), 1180, 780);
    g_signal_connect(s.win, "destroy", G_CALLBACK(gtk_main_quit), NULL);

    /* Exact Orb RGBA visual + transparent window CSS for native Hyprland Kawase blur */
    GdkScreen *scr = gtk_widget_get_screen(s.win);
    GdkVisual *rgba = (scr && gdk_screen_is_composited(scr)) ? gdk_screen_get_rgba_visual(scr) : NULL;
    if (rgba) {
        gtk_widget_set_visual(s.win, rgba);
        gtk_widget_set_app_paintable(s.win, TRUE);
        GtkCssProvider *wc = gtk_css_provider_new();
        gtk_css_provider_load_from_data(wc, "window,window.background{background-color:rgba(0,0,0,0);background-image:none;}", -1, NULL);
        gtk_style_context_add_provider_for_screen(scr, GTK_STYLE_PROVIDER(wc), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_unref(wc);
    }

    s.webview = webkit_web_view_new();
    WebKitSettings *wks = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(s.webview));
    webkit_settings_set_hardware_acceleration_policy(wks, WEBKIT_HARDWARE_ACCELERATION_POLICY_ALWAYS);
    init_system_theme(&s);
    const GdkRGBA bg = rgba
        ? (GdkRGBA){ 0, 0, 0, 0 }
        : (s.is_dark ? (GdkRGBA){ 0.078, 0.078, 0.078, 1 } : (GdkRGBA){ 0.961, 0.965, 0.973, 1 });
    webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(s.webview), &bg);
    g_signal_connect(s.webview, "load-changed", G_CALLBACK(on_load_changed), &s);
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(s.webview), s.daemon_url);

    gtk_container_add(GTK_CONTAINER(s.win), s.webview);
    g_signal_connect(s.win, "key-press-event", G_CALLBACK(on_key_press), &s);
    g_signal_connect(s.win, "focus-in-event", G_CALLBACK(on_window_redraw_trigger), &s);
    g_signal_connect(s.win, "configure-event", G_CALLBACK(on_window_redraw_trigger), &s);
    g_signal_connect(s.win, "map-event", G_CALLBACK(on_window_redraw_trigger), &s);
    g_signal_connect(s.win, "window-state-event", G_CALLBACK(on_window_redraw_trigger), &s);
    g_signal_connect(s.webview, "web-process-terminated", G_CALLBACK(on_web_process_terminated), &s);
    gtk_widget_show_all(s.win);
    gtk_main();
    return 0;
}
