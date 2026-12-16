#include "gtk.hpp"
using namespace desktop;
#include <cassert>
#include <filesystem>
#include <fstream>

namespace fs = std::filesystem;

template <class F> void waitFor(F ready) {
    auto deadline = g_get_monotonic_time() + 10 * G_USEC_PER_SEC;
    while (!ready()) {
        assert(g_get_monotonic_time() < deadline);
        g_main_context_iteration(nullptr, FALSE);
        g_usleep(1000);
    }
}

int main() {
    auto pattern = (fs::temp_directory_path() / "spiral-gtk.XXXXXX").string();
    auto *dir = mkdtemp(pattern.data());
    assert(dir);
    auto home = fs::canonical(dir);
    auto fixture = home / "Studio";
    auto target = fixture / "Reports";
    fs::create_directories(target);
    std::ofstream(target / "Report.txt") << "report";
    std::ofstream(fixture / "Note.txt") << "note";
    for (auto *key : {"HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"})
        g_setenv(key, home.c_str(), TRUE);
    auto *app = gtk_application_new("io.spiral.Test", G_APPLICATION_NON_UNIQUE);
    assert(g_application_register(G_APPLICATION(app), nullptr, nullptr));
    auto &ui = present(app);
    ui.beginScan(fixture);
    ui.cancelScan();
    assert(!ui.scanJob && !ui.data);
    ui.beginScan(fixture);
    waitFor([&] { return !ui.scanJob; });
    assert(ui.data && ui.current->descendants == 3);
    for (size_t i = 0; i < std::size(palettes); ++i) {
        assert(gtk_widget_activate_action(GTK_WIDGET(ui.window), "win.overlay", "s", palettes[i].key));
        assert(ui.overlay == static_cast<Overlay>(i));
        assert(g_str_equal(gtk_label_get_text(GTK_LABEL(ui.selectionLabel)), palettes[i].title));
        ui.showPreferences();
        auto *options = GTK_DROP_DOWN(g_object_get_data(G_OBJECT(ui.preferences), "spiral-overlay"));
        gtk_drop_down_set_selected(options, i);
        gtk_dialog_response(GTK_DIALOG(ui.preferences), GTK_RESPONSE_ACCEPT);
        assert(loadSettings().overlay == ui.overlay);
    }
    gtk_editable_set_text(GTK_EDITABLE(ui.search), "Report");
    gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(ui.panelButtons[2]), TRUE);
    waitFor([&] { return !ui.listing.busy(); });
    assert(ui.listing.size() == 1 && ui.listing.type(0)->count == 1);
    gtk_single_selection_set_selected(ui.rowSelection, 0);
    assert(ui.highlight);
    auto *row = g_list_model_get_item(G_LIST_MODEL(ui.rows), 0);
    ui.setOverlay(Overlay::LastUsed);
    auto *same = g_list_model_get_item(G_LIST_MODEL(ui.rows), 0);
    assert(row == same && ui.highlight);
    g_object_unref(row);
    g_object_unref(same);
    ui.open();
    waitFor([&] { return !ui.listing.busy(); });
    assert(ui.listing.size() == 1);
    ui.chooseRow(0);
    ui.open();
    assert(ui.current->parent && ui.selected);
    ui.beginScan(fixture);
    ui.cancelScan();
    assert(g_action_get_enabled(G_ACTION(ui.refreshAction)));
    assert(gtk_widget_activate_action(GTK_WIDGET(ui.window), "win.refresh", nullptr));
    waitFor([&] { return !ui.scanJob; });
    assert(ui.current->parent && ui.selected);
    ui.up();
    assert(ui.selected && pathOf(*ui.data, *ui.selectedOwner, ui.selected) == target);
    ui.confirmTrash();
    assert(ui.confirmation);
    gtk_dialog_response(GTK_DIALOG(ui.confirmation), GTK_RESPONSE_CANCEL);
    assert(!ui.confirmation && fs::exists(target));
    ui.confirmTrash();
    gtk_dialog_response(GTK_DIALOG(ui.confirmation), GTK_RESPONSE_ACCEPT);
    waitFor([&] { return !ui.trashJob; });
    assert(ui.current->descendants == 1 && !fs::exists(target));
    assert(fs::exists(home / "Trash/files/Reports/Report.txt"));
    assert(ui.undo && g_action_get_enabled(G_ACTION(ui.undoAction)));
    fs::create_directory(target);
    assert(gtk_widget_activate_action(GTK_WIDGET(ui.window), "win.undo", nullptr));
    waitFor([&] { return !ui.trashJob; });
    assert(ui.undo && fs::is_empty(target) && fs::exists(home / "Trash/files/Reports/Report.txt"));
    fs::remove(target);
    assert(gtk_widget_activate_action(GTK_WIDGET(ui.window), "win.undo", nullptr));
    waitFor([&] { return !ui.trashJob && !ui.scanJob; });
    assert(!ui.undo && fs::exists(target / "Report.txt") && ui.current->descendants == 3);
    assert(!fs::exists(home / "Trash/info/Reports.trashinfo"));
    assert(gtk_widget_activate_action(GTK_WIDGET(ui.window), "win.about", nullptr));
    auto *windows = gtk_window_get_toplevels();
    bool found = false;
    for (guint i = 0; i < g_list_model_get_n_items(windows); ++i) {
        auto *w = GTK_WINDOW(g_list_model_get_item(windows, i));
        if (g_strcmp0(gtk_window_get_title(w), "About Spiral") == 0) {
            auto *caption = gtk_widget_get_last_child(gtk_window_get_child(w));
            assert(g_str_equal(gtk_label_get_text(GTK_LABEL(caption)), "Analyze disk space"));
            found = true;
            gtk_window_destroy(w);
        }
        g_object_unref(w);
    }
    assert(found);
    gtk_window_destroy(ui.window);
    g_object_unref(app);
    fs::remove_all(home);
    puts("GTK tests passed");
}
