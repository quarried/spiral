#include "gtk.hpp"

using namespace desktop;

int main(int argc, char **argv) {
    auto *app = gtk_application_new(appId, G_APPLICATION_HANDLES_OPEN);
    g_signal_connect(app, "activate", G_CALLBACK(+[](GtkApplication *app, gpointer) { present(app); }), nullptr);
    g_signal_connect(app, "open",
                     G_CALLBACK(+[](GtkApplication *app, GFile **files, int count, const char *, gpointer) {
                         auto &ui = present(app);
                         if (count == 0) return;
                         char *path = g_file_get_path(files[0]);
                         if (path)
                             ui.beginScan(path);
                         else
                             ui.setStatus("Choose a local folder to scan.");
                         g_free(path);
                     }),
                     nullptr);
    const char *choose[] = {"<Primary>o", nullptr};
    const char *up[] = {"<Alt>Up", nullptr};
    const char *full[] = {"<Primary><Shift>r", nullptr};
    gtk_application_set_accels_for_action(app, "win.full", full);
    const char *refresh[] = {"<Primary>r", "F5", nullptr};
    const char *trash[] = {"<Primary>Delete", nullptr};
    const char *cancel[] = {"Escape", nullptr};
    const char *find[] = {"<Primary>f", nullptr};
    const char *copy[] = {"<Primary><Shift>c", nullptr};
    gtk_application_set_accels_for_action(app, "win.find", find);
    gtk_application_set_accels_for_action(app, "win.copy", copy);
    const char *preferences[] = {"<Primary>comma", nullptr};
    gtk_application_set_accels_for_action(app, "win.choose", choose);
    gtk_application_set_accels_for_action(app, "win.up", up);
    gtk_application_set_accels_for_action(app, "win.refresh", refresh);
    gtk_application_set_accels_for_action(app, "win.trash", trash);
    gtk_application_set_accels_for_action(app, "win.cancel", cancel);
    gtk_application_set_accels_for_action(app, "win.preferences", preferences);
    for (size_t i = 0; i < std::size(palettes); ++i) {
        auto key = "<Primary>" + std::to_string(i + 1);
        const char *accels[] = {key.c_str(), nullptr};
        auto action = std::string("win.overlay::") + palettes[i].key;
        gtk_application_set_accels_for_action(app, action.c_str(), accels);
    }
    const int status = g_application_run(G_APPLICATION(app), argc, argv);
    g_object_unref(app);
    return status;
}
