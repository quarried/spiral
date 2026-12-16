#pragma once
#include "listing.hpp"

#include <gtk/gtk.h>

#include <algorithm>
#include <cerrno>
#include <ctime>
#include <exception>
#include <iterator>
#include <limits>
#include <string_view>
#include <thread>
#include <utility>

namespace desktop {
using namespace spiral;

struct SpiralRow {
    GObject parent;
    guint index;
    GtkListItem *bound;
    GHashTable *visibleRows;
};
struct SpiralRows {
    GObject parent;
    guint count;
    GHashTable *visibleRows;
};
constexpr const char *appId = "io.spiral.DiskUsage";
std::string displayPath(const char *path);
std::string displaySize(uint64_t bytes);
Settings loadSettings();
struct ScanJob {
    std::string path, error;
    Progress progress;
    ViewState view;
    std::shared_ptr<Scan> result;
    std::atomic<bool> done{false};
    bool afterTrash = false;
};

struct ScanCompletion {
    GWeakRef window;
    std::shared_ptr<ScanJob> job;
};

struct TrashReceipt {
    std::string path, original, info;
    uint64_t device, parent, inode;
    bool matches() const;
    std::string restore() const;
};

struct TrashJob {
    bool restoring = false;
    std::optional<TrashReceipt> receipt;
    std::string path, error;
    const Directory *owner{};
    const Entry *entry{};
    std::atomic<bool> done{false};
};

struct Window {
    GtkWindow *window;
    GtkWidget *area{}, *sidebar{}, *crumb{}, *summary{}, *selectionLabel{}, *status{}, *stop{}, *empty{},
        *emptyLabel{}, *emptyChoose{};
    GtkFileChooserNative *chooser{};
    GtkWindow *confirmation{}, *preferences{};
    SpiralRows *rows{};
    GtkSingleSelection *rowSelection{};
    GSimpleAction *upAction{}, *refreshAction{}, *openAction{}, *trashAction{}, *cancelAction{}, *chooseAction{},
        *overlayAction{}, *preferencesAction{};
    std::shared_ptr<Scan> data;
    std::shared_ptr<ScanJob> scanJob;
    std::shared_ptr<TrashJob> trashJob;
    std::optional<TrashReceipt> undo;
    GtkWidget *undoButton{};
    GSimpleAction *undoAction{};
    const Directory *current{}, *selectedOwner{}, *layoutOwner{};
    const Entry *selected{};
    std::vector<Tile> tiles;
    HitIndex hitIndex;
    Settings settings = loadSettings();
    std::shared_ptr<std::atomic<bool>> logEnabled = std::make_shared<std::atomic<bool>>(settings.logging);
    Overlay overlay = settings.overlay;
    int layoutWidth = 0, layoutHeight = 0;
    guint timer = 0;
    bool syncing = false;
    Listing listing;
    std::string lastSearch, retryPath;
    ViewState retryView;
    const FileType *highlight = nullptr;
    GtkWidget *search{}, *listSummary{}, *panelButtons[3]{};
    GSimpleAction *copyAction{}, *containerAction{}, *findAction{}, *fullAction{};
    guint resultTimer = 0;
    void rebuildList();
    void resetList();
    void refreshRows();
    void bindRow(GtkListItem *item);
    void chooseRow(guint index);
    void showContainer();
    void copyPath();

    explicit Window(GtkWindow *window) : window(window) { build(); }
    ~Window() {
        if (timer) g_source_remove(timer);
        if (resultTimer) g_source_remove(resultTimer);
        stopScan("Window closed");
        if (chooser) {
            g_signal_handlers_disconnect_by_data(chooser, this);
            gtk_native_dialog_destroy(GTK_NATIVE_DIALOG(chooser));
            g_object_unref(chooser);
        }
    }

    void build();
    void choose();
    void showPreferences();
    void setOverlay(Overlay mode);
    void launch(const std::string &path);
    void beginScan(std::string path, bool reuse = true);
    bool poll();
    void installScan(std::shared_ptr<Scan> result, const ViewState &restore);
    void showFolder(const Directory *dir);
    void updateRows(size_t count);
    void select(const Directory *owner, const Entry *entry);
    void updateActions();
    void setStatus(const std::string &message) {
        gtk_label_set_text(GTK_LABEL(status), message.c_str());
        gtk_widget_set_tooltip_text(status, message.empty() ? nullptr : message.c_str());
        gtk_widget_set_visible(status, !message.empty());
    }
    void cancelScan();
    void stopScan(const char *reason);
    void log(const std::string &event, const std::string &detail) const {
        logEvent(settings.logging, event, detail);
    }
    void up();
    void open();
    void confirmTrash();
    void beginTrash(bool restoring = false);
    void ensureLayout(int width, int height);
    void draw(cairo_t *cr, int width, int height);
    void showProgress() {
        if (!timer)
            timer = g_timeout_add(
                120,
                +[](gpointer ptr) -> gboolean {
                    auto &self = *static_cast<Window *>(ptr);
                    if (self.poll()) return G_SOURCE_CONTINUE;
                    self.timer = 0;
                    return G_SOURCE_REMOVE;
                },
                this);
    }
};

Window &present(GtkApplication *app);
}
