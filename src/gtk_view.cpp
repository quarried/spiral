#include "gtk.hpp"

namespace desktop {
using SpiralRowClass = GObjectClass;
G_DEFINE_TYPE(SpiralRow, spiral_row, G_TYPE_OBJECT)
void spiral_row_class_init(SpiralRowClass *klass) {
    klass->finalize = [](GObject *object) {
        auto *row = reinterpret_cast<SpiralRow *>(object);
        auto *key = GUINT_TO_POINTER(row->index);
        if (g_hash_table_lookup(row->visibleRows, key) == row) g_hash_table_remove(row->visibleRows, key);
        g_hash_table_unref(row->visibleRows);
        G_OBJECT_CLASS(spiral_row_parent_class)->finalize(object);
    };
}
void spiral_row_init(SpiralRow *) {}

using SpiralRowsClass = GObjectClass;
void rowsInterface(GListModelInterface *interface) {
    interface->get_item_type = [](GListModel *) { return spiral_row_get_type(); };
    interface->get_n_items = [](GListModel *model) { return reinterpret_cast<SpiralRows *>(model)->count; };
    interface->get_item = [](GListModel *model, guint index) -> gpointer {
        auto *rows = reinterpret_cast<SpiralRows *>(model);
        if (index >= rows->count) return nullptr;
        auto *key = GUINT_TO_POINTER(index);
        if (auto *existing = g_hash_table_lookup(rows->visibleRows, key)) return g_object_ref(existing);
        auto *row = reinterpret_cast<SpiralRow *>(g_object_new(spiral_row_get_type(), nullptr));
        row->index = index;
        row->visibleRows = g_hash_table_ref(rows->visibleRows);
        g_hash_table_insert(rows->visibleRows, key, row);
        return row;
    };
}
G_DEFINE_TYPE_WITH_CODE(SpiralRows, spiral_rows, G_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(G_TYPE_LIST_MODEL, rowsInterface))
void spiral_rows_class_init(SpiralRowsClass *klass) {
    klass->finalize = [](GObject *object) {
        g_hash_table_unref(reinterpret_cast<SpiralRows *>(object)->visibleRows);
        G_OBJECT_CLASS(spiral_rows_parent_class)->finalize(object);
    };
}
void spiral_rows_init(SpiralRows *rows) {
    rows->visibleRows = g_hash_table_new(g_direct_hash, g_direct_equal);
}

std::string displayPath(const char *path) {
    char *display = g_filename_display_name(path);
    std::string result(display);
    g_free(display);
    return result;
}

std::string displaySize(uint64_t bytes) {
    char *display = g_format_size_full(bytes, G_FORMAT_SIZE_IEC_UNITS);
    std::string result(display);
    g_free(display);
    return result;
}

constexpr unsigned workerCounts[] = {0, 1, 2, 4, 8, 16};
constexpr const char *workerNames[] = {"Automatic", "1", "2", "4", "8", "16", nullptr};
Overlay paletteForKey(const char *key) {
    for (size_t i = 0; i < std::size(palettes); ++i)
        if (g_strcmp0(key, palettes[i].key) == 0) return static_cast<Overlay>(i);
    return Overlay::Kind;
}

GtkWidget *paletteButton() {
    auto *button = gtk_menu_button_new();
    gtk_widget_set_tooltip_text(button, "Choose a color palette (Ctrl+1–6)");
    gtk_accessible_update_property(GTK_ACCESSIBLE(button), GTK_ACCESSIBLE_PROPERTY_LABEL, "Color By", -1);
    auto *icon = gtk_drawing_area_new();
    gtk_widget_set_size_request(icon, 16, 16);
    gtk_drawing_area_set_draw_func(
        GTK_DRAWING_AREA(icon),
        +[](GtkDrawingArea *area, cairo_t *cr, int w, int h, gpointer) {
            GdkRGBA ink;
            gtk_style_context_get_color(gtk_widget_get_style_context(GTK_WIDGET(area)), &ink);
            gdk_cairo_set_source_rgba(cr, &ink);
            cairo_translate(cr, (w - 16) * .5, (h - 16) * .5);
            cairo_set_line_width(cr, 1.45);
            cairo_move_to(cr, 8, 1);
            cairo_curve_to(cr, 12, 1, 15, 3.5, 15, 7);
            cairo_curve_to(cr, 15, 11, 9, 8, 10, 12);
            cairo_curve_to(cr, 11, 17, 1, 15, 1, 8);
            cairo_curve_to(cr, 1, 4, 4, 1, 8, 1);
            cairo_stroke(cr);
            for (auto dot : {std::pair{4., 8.}, {5.7, 5.}, {9., 4.}, {12., 6.}}) {
                cairo_arc(cr, dot.first, dot.second, 1, 0, 2 * G_PI);
                cairo_fill(cr);
            }
        },
        nullptr, nullptr);
    gtk_menu_button_set_child(GTK_MENU_BUTTON(button), icon);
    auto *menu = g_menu_new();
    for (const auto &p : palettes) g_menu_append(menu, p.title, (std::string("win.overlay::") + p.key).c_str());
    gtk_menu_button_set_menu_model(GTK_MENU_BUTTON(button), G_MENU_MODEL(menu));
    g_object_unref(menu);
    return button;
}

std::string settingsDirectory() {
    return std::string(g_get_user_config_dir()) + "/spiral";
}

Settings loadSettings() {
    Settings settings;
    auto *file = g_key_file_new();
    const auto path = settingsDirectory() + "/settings.ini";
    if (g_key_file_load_from_file(file, path.c_str(), G_KEY_FILE_NONE, nullptr)) {
        const auto workers = g_key_file_get_uint64(file, "Indexing", "workers", nullptr);
        for (const auto count : workerCounts)
            if (count == workers) settings.workers = count;
        char *overlay = g_key_file_get_string(file, "Appearance", "overlay", nullptr);
        settings.overlay = paletteForKey(overlay);
        g_free(overlay);
        GError *error = nullptr;
        const bool logging = g_key_file_get_boolean(file, "Logging", "enabled", &error);
        if (!error) settings.logging = logging;
        g_clear_error(&error);
    }
    g_key_file_unref(file);
    return settings;
}

std::string saveSettings(const Settings &settings) {
    const auto directory = settingsDirectory();
    if (g_mkdir_with_parents(directory.c_str(), 0700) != 0) return g_strerror(errno);
    auto *file = g_key_file_new();
    g_key_file_set_uint64(file, "Indexing", "workers", settings.workers);
    g_key_file_set_string(file, "Appearance", "overlay", palette(settings.overlay).key);
    g_key_file_set_boolean(file, "Logging", "enabled", settings.logging);
    GError *error = nullptr;
    g_key_file_save_to_file(file, (directory + "/settings.ini").c_str(), &error);
    g_key_file_unref(file);
    std::string message = error ? error->message : "";
    g_clear_error(&error);
    return message;
}

GtkWidget *label(const char *caption, const char *style = nullptr) {
    auto *widget = gtk_label_new(caption);
    gtk_label_set_xalign(GTK_LABEL(widget), 0);
    if (style) gtk_widget_add_css_class(widget, style);
    return widget;
}

GtkWidget *toolbarButton(const char *icon, const char *hint, const char *action) {
    auto *button = gtk_button_new_from_icon_name(icon);
    gtk_widget_set_tooltip_text(button, hint);
    gtk_actionable_set_action_name(GTK_ACTIONABLE(button), action);
    return button;
}

GtkWidget *textButton(const char *caption, const char *action) {
    auto *button = gtk_button_new_with_label(caption);
    gtk_actionable_set_action_name(GTK_ACTIONABLE(button), action);
    return button;
}

void margins(GtkWidget *widget, int side, int vertical) {
    gtk_widget_set_margin_start(widget, side);
    gtk_widget_set_margin_end(widget, side);
    gtk_widget_set_margin_top(widget, vertical);
    gtk_widget_set_margin_bottom(widget, vertical);
}

void Window::build() {
    gtk_window_set_title(window, "Spiral");
    gtk_window_set_icon_name(window, appId);
    gtk_window_set_default_size(window, 1100, 700);

    const auto action = [this](const char *name, auto callback) {
        auto *act = g_simple_action_new(name, nullptr);
        g_signal_connect(act, "activate", G_CALLBACK(callback), this);
        g_action_map_add_action(G_ACTION_MAP(window), G_ACTION(act));
        g_object_unref(act);
        return act;
    };
    chooseAction =
        action("choose", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->choose(); });
    upAction = action("up", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->up(); });
    refreshAction = action(
        "refresh", +[](GSimpleAction *, GVariant *, gpointer p) {
            auto &self = *static_cast<Window *>(p);
            if (self.data)
                self.beginScan(self.data->path);
            else if (!self.retryPath.empty())
                self.beginScan(self.retryPath);
        });
    fullAction = action(
        "full", +[](GSimpleAction *, GVariant *, gpointer p) {
            auto &self = *static_cast<Window *>(p);
            if (!self.data) return;
            self.data->needsFullScan = true;
            self.beginScan(self.data->path);
        });
    openAction =
        action("open", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->open(); });
    findAction = action(
        "find",
        +[](GSimpleAction *, GVariant *, gpointer p) { gtk_widget_grab_focus(static_cast<Window *>(p)->search); });
    copyAction =
        action("copy", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->copyPath(); });
    containerAction = action(
        "container", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->showContainer(); });
    undoAction = action(
        "undo", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->beginTrash(true); });
    trashAction = action(
        "trash", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->confirmTrash(); });
    cancelAction =
        action("cancel", +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->cancelScan(); });
    preferencesAction = action(
        "preferences",
        +[](GSimpleAction *, GVariant *, gpointer p) { static_cast<Window *>(p)->showPreferences(); });
    action(
        "about", +[](GSimpleAction *, GVariant *, gpointer p) {
            auto *about = GTK_WINDOW(gtk_window_new());
            gtk_window_set_transient_for(about, static_cast<Window *>(p)->window);
            gtk_window_set_modal(about, TRUE);
            gtk_window_set_destroy_with_parent(about, TRUE);
            gtk_window_set_resizable(about, FALSE);
            auto *header = gtk_header_bar_new();
            gtk_header_bar_set_title_widget(GTK_HEADER_BAR(header), label(""));
            gtk_window_set_titlebar(about, header);
            gtk_window_set_title(about, "About Spiral");
            auto *body = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12);
            margins(body, 54, 32);
            auto *icon = gtk_image_new_from_icon_name(appId);
            if (!gtk_icon_theme_has_icon(gtk_icon_theme_get_for_display(gtk_widget_get_display(body)), appId))
                gtk_image_set_from_icon_name(GTK_IMAGE(icon), "drive-harddisk-symbolic");
            gtk_image_set_pixel_size(GTK_IMAGE(icon), 80);
            gtk_box_append(GTK_BOX(body), icon);
            gtk_box_append(GTK_BOX(body), label("Analyze disk space", "title-3"));
            gtk_window_set_child(about, body);
            gtk_window_present(about);
        });
    action(
        "log", +[](GSimpleAction *, GVariant *, gpointer p) {
            auto &self = *static_cast<Window *>(p);
            const auto path = logPath();
            if (g_file_test(path.c_str(), G_FILE_TEST_IS_REGULAR))
                self.launch(path);
            else
                self.setStatus("No activity log yet.");
        });
    overlayAction =
        g_simple_action_new_stateful("overlay", G_VARIANT_TYPE_STRING, g_variant_new_string(palette(overlay).key));
    g_signal_connect(overlayAction, "activate", G_CALLBACK(+[](GSimpleAction *, GVariant *target, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         self.setOverlay(paletteForKey(g_variant_get_string(target, nullptr)));
                     }),
                     this);
    g_action_map_add_action(G_ACTION_MAP(window), G_ACTION(overlayAction));
    g_object_unref(overlayAction);

    auto *header = gtk_header_bar_new();
    gtk_window_set_titlebar(window, header);
    gtk_header_bar_pack_start(GTK_HEADER_BAR(header),
                              toolbarButton("folder-open-symbolic", "Choose Folder", "win.choose"));
    gtk_header_bar_pack_start(GTK_HEADER_BAR(header), toolbarButton("go-up-symbolic", "Parent Folder", "win.up"));
    gtk_header_bar_pack_start(GTK_HEADER_BAR(header),
                              toolbarButton("view-refresh-symbolic", "Rescan", "win.refresh"));

    auto *preferencesMenu = g_menu_new();
    g_menu_append(preferencesMenu, "Full Rescan", "win.full");
    g_menu_append(preferencesMenu, "Find…", "win.find");
    g_menu_append(preferencesMenu, "Copy Path", "win.copy");
    g_menu_append(preferencesMenu, "Show Containing Folder", "win.container");
    g_menu_append(preferencesMenu, "Undo Move to Trash", "win.undo");
    g_menu_append(preferencesMenu, "Preferences…", "win.preferences");
    g_menu_append(preferencesMenu, "Open Log", "win.log");
    g_menu_append(preferencesMenu, "About Spiral", "win.about");
    auto *menuButton = gtk_menu_button_new();
    gtk_menu_button_set_icon_name(GTK_MENU_BUTTON(menuButton), "open-menu-symbolic");
    gtk_widget_set_tooltip_text(menuButton, "Spiral Menu");
    gtk_menu_button_set_menu_model(GTK_MENU_BUTTON(menuButton), G_MENU_MODEL(preferencesMenu));
    g_object_unref(preferencesMenu);
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header), menuButton);
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header),
                            toolbarButton("user-trash-symbolic", "Move selected item to Trash", "win.trash"));
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header),
                            toolbarButton("document-open-symbolic", "Open selection", "win.open"));
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header), paletteButton());
    stop = toolbarButton("process-stop-symbolic", "Stop scan (Escape)", "win.cancel");
    gtk_header_bar_pack_end(GTK_HEADER_BAR(header), stop);

    auto *body = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_window_set_child(window, body);
    auto *pathBar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12);
    margins(pathBar, 16, 9);
    crumb = label("Spiral");
    gtk_label_set_max_width_chars(GTK_LABEL(crumb), 40);
    gtk_label_set_ellipsize(GTK_LABEL(crumb), PANGO_ELLIPSIZE_MIDDLE);
    gtk_widget_set_hexpand(crumb, TRUE);
    summary = label("", "dim-label");
    gtk_box_append(GTK_BOX(pathBar), crumb);
    gtk_box_append(GTK_BOX(pathBar), summary);
    gtk_header_bar_set_title_widget(GTK_HEADER_BAR(header), pathBar);

    auto *split = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL);
    gtk_widget_set_vexpand(split, TRUE);
    gtk_box_append(GTK_BOX(body), split);
    auto *map = gtk_overlay_new();
    gtk_paned_set_end_child(GTK_PANED(split), map);
    gtk_paned_set_resize_start_child(GTK_PANED(split), FALSE);
    gtk_paned_set_shrink_start_child(GTK_PANED(split), FALSE);
    gtk_paned_set_resize_end_child(GTK_PANED(split), TRUE);
    gtk_paned_set_shrink_end_child(GTK_PANED(split), FALSE);

    area = gtk_drawing_area_new();
    margins(area, 6, 5);
    gtk_widget_set_size_request(area, 240, 260);
    gtk_widget_set_focusable(area, TRUE);
    gtk_widget_set_has_tooltip(area, TRUE);
    gtk_overlay_set_child(GTK_OVERLAY(map), area);
    gtk_drawing_area_set_draw_func(
        GTK_DRAWING_AREA(area),
        +[](GtkDrawingArea *, cairo_t *cr, int width, int height, gpointer p) {
            static_cast<Window *>(p)->draw(cr, width, height);
        },
        this, nullptr);
    auto *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), GDK_BUTTON_PRIMARY);
    g_signal_connect(click, "pressed",
                     G_CALLBACK(+[](GtkGestureClick *, int count, double x, double y, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         gtk_widget_grab_focus(self.area);
                         if (self.confirmation || self.trashJob) return;
                         self.ensureLayout(gtk_widget_get_width(self.area), gtk_widget_get_height(self.area));
                         const auto *tile = self.hitIndex.at(self.tiles, x, y);
                         const bool item = tile && tile->entry;
                         self.select(item ? tile->owner : nullptr, item ? tile->entry : nullptr);
                         if (count == 2 && tile && !item) {
                             self.resetList();
                             self.showFolder(tile->owner);
                         } else if (count == 2)
                             self.open();
                     }),
                     this);
    gtk_widget_add_controller(area, GTK_EVENT_CONTROLLER(click));
    auto *keys = gtk_event_controller_key_new();
    g_signal_connect(
        keys, "key-pressed",
        G_CALLBACK(+[](GtkEventControllerKey *, guint key, guint, GdkModifierType, gpointer p) -> gboolean {
            auto &self = *static_cast<Window *>(p);
            if (key == GDK_KEY_Return || key == GDK_KEY_KP_Enter) {
                self.open();
                return TRUE;
            }
            return FALSE;
        }),
        this);
    gtk_widget_add_controller(area, keys);
    g_signal_connect(
        area, "query-tooltip",
        G_CALLBACK(+[](GtkWidget *widget, int x, int y, gboolean keyboard, GtkTooltip *tip,
                       gpointer p) -> gboolean {
            auto &self = *static_cast<Window *>(p);
            if (!self.data) return FALSE;
            self.ensureLayout(gtk_widget_get_width(widget), gtk_widget_get_height(widget));
            const auto *tile = keyboard ? nullptr : self.hitIndex.at(self.tiles, x, y);
            const auto *owner = keyboard ? self.selectedOwner : (tile ? tile->owner : nullptr);
            const auto *entry = keyboard ? self.selected : (tile ? tile->entry : nullptr);
            if (!entry) {
                if (!tile) return FALSE;
                auto group = std::to_string(tile->count) + " small items · " + displaySize(tile->bytes()) +
                             "\nDouble-click to browse these items.";
                gtk_tooltip_set_text(tip, group.c_str());
                return TRUE;
            }
            const std::string hint =
                displayPath(pathOf(*self.data, *owner, entry).c_str()) + "\n" + displaySize(entry->bytes) + " · " +
                displayPath(overlayHint(*owner, *entry, self.overlay, std::time(nullptr), self.current).c_str()) +
                (entry->linked ? "\nAllocation shared with other hard links" : "");
            gtk_tooltip_set_text(tip, hint.c_str());
            return TRUE;
        }),
        this);

    empty = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12);
    gtk_widget_set_halign(empty, GTK_ALIGN_CENTER);
    gtk_widget_set_valign(empty, GTK_ALIGN_CENTER);
    auto *disk = gtk_image_new_from_icon_name("drive-harddisk-symbolic");
    gtk_image_set_pixel_size(GTK_IMAGE(disk), 44);
    gtk_widget_add_css_class(disk, "dim-label");
    emptyLabel = label("Choose a folder to scan", "title-2");
    emptyChoose = textButton("Choose Folder", "win.choose");
    gtk_widget_add_css_class(emptyChoose, "suggested-action");
    gtk_widget_set_halign(emptyChoose, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(empty), disk);
    gtk_box_append(GTK_BOX(empty), emptyLabel);
    gtk_box_append(GTK_BOX(empty), emptyChoose);
    gtk_overlay_add_overlay(GTK_OVERLAY(map), empty);

    sidebar = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8);
    auto *scroll = gtk_scrolled_window_new();
    gtk_widget_set_vexpand(scroll, TRUE);
    search = gtk_search_entry_new();
    g_object_set(search, "placeholder-text", "Search files and folders", nullptr);
    gtk_widget_set_tooltip_text(search, searchHint);
    margins(search, 10, 0);
    gtk_widget_set_margin_top(search, 10);
    g_signal_connect(search, "search-changed", G_CALLBACK(+[](GtkSearchEntry *, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         if (self.syncing || self.confirmation || self.trashJob || !self.current) return;
                         const auto *text = gtk_editable_get_text(GTK_EDITABLE(self.search));
                         if (self.lastSearch == text) return;
                         self.select(nullptr, nullptr);
                         self.rebuildList();
                     }),
                     this);
    gtk_box_append(GTK_BOX(sidebar), search);
    auto *switches = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    margins(switches, 10, 0);
    gtk_box_set_homogeneous(GTK_BOX(switches), TRUE);
    gtk_widget_add_css_class(switches, "linked");
    const char *names[] = {"Folder", "Largest", "Types"};
    const char *hints[] = {"Contents of this folder", "Largest files including all subfolders",
                           "Select an extension to highlight files. Double-click to browse them."};
    for (int i = 0; i < 3; ++i) {
        auto *button = panelButtons[i] = gtk_toggle_button_new_with_label(names[i]);
        gtk_widget_set_tooltip_text(button, hints[i]);
        if (i)
            gtk_toggle_button_set_group(GTK_TOGGLE_BUTTON(button), GTK_TOGGLE_BUTTON(panelButtons[0]));
        else
            gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(button), TRUE);
        gtk_box_append(GTK_BOX(switches), button);
        g_signal_connect(button, "toggled", G_CALLBACK(+[](GtkToggleButton *btn, gpointer p) {
                             auto &self = *static_cast<Window *>(p);
                             if (self.syncing || !gtk_toggle_button_get_active(btn)) return;
                             self.select(nullptr, nullptr);
                             self.rebuildList();
                         }),
                         this);
    }
    gtk_box_append(GTK_BOX(sidebar), switches);
    gtk_box_append(GTK_BOX(sidebar), scroll);
    listSummary = label("", "dim-label");
    gtk_label_set_xalign(GTK_LABEL(listSummary), .5);
    gtk_label_set_ellipsize(GTK_LABEL(listSummary), PANGO_ELLIPSIZE_END);
    gtk_widget_set_margin_bottom(listSummary, 8);
    gtk_box_append(GTK_BOX(sidebar), listSummary);
    gtk_widget_set_size_request(sidebar, 270, -1);
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
    gtk_paned_set_start_child(GTK_PANED(split), sidebar);
    gtk_paned_set_position(GTK_PANED(split), 310);
    gtk_widget_set_visible(sidebar, FALSE);
    rows = reinterpret_cast<SpiralRows *>(g_object_new(spiral_rows_get_type(), nullptr));
    rowSelection = gtk_single_selection_new(G_LIST_MODEL(rows));
    gtk_single_selection_set_autoselect(rowSelection, FALSE);
    gtk_single_selection_set_can_unselect(rowSelection, TRUE);
    g_signal_connect(rowSelection, "notify::selected",
                     G_CALLBACK(+[](GtkSingleSelection *model, GParamSpec *, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         if (self.syncing || !self.current || self.trashJob || self.confirmation) return;
                         const auto index = gtk_single_selection_get_selected(model);
                         self.chooseRow(index);
                     }),
                     this);
    auto *factory = gtk_signal_list_item_factory_new();
    g_signal_connect(factory, "setup", G_CALLBACK(+[](GtkSignalListItemFactory *, GtkListItem *item, gpointer) {
                         auto *line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
                         margins(line, 8, 3);
                         auto *icon = gtk_drawing_area_new();
                         gtk_widget_set_size_request(icon, 16, 18);
                         gtk_drawing_area_set_draw_func(
                             GTK_DRAWING_AREA(icon),
                             +[](GtkDrawingArea *widget, cairo_t *cr, int, int, gpointer) {
                                 auto ink = GPOINTER_TO_UINT(g_object_get_data(G_OBJECT(widget), "ink"));
                                 cairo_set_source_rgb(cr, ((ink >> 16) & 255) / 255., ((ink >> 8) & 255) / 255.,
                                                      (ink & 255) / 255.);
                                 if (g_object_get_data(G_OBJECT(widget), "folder")) {
                                     cairo_rectangle(cr, 1, 3, 6, 3);
                                     cairo_rectangle(cr, 1, 5, 14, 10);
                                 } else {
                                     cairo_arc(cr, 8, 9, 5, 0, 2 * G_PI);
                                 }
                                 cairo_fill(cr);
                             },
                             nullptr, nullptr);
                         auto *name = label("");
                         auto *size = label("", "dim-label");
                         auto *ratio = label("", "dim-label");
                         gtk_label_set_width_chars(GTK_LABEL(ratio), 5);
                         gtk_label_set_xalign(GTK_LABEL(ratio), 1);
                         gtk_label_set_ellipsize(GTK_LABEL(name), PANGO_ELLIPSIZE_MIDDLE);
                         gtk_widget_set_hexpand(name, TRUE);
                         gtk_box_append(GTK_BOX(line), icon);
                         gtk_box_append(GTK_BOX(line), name);
                         gtk_box_append(GTK_BOX(line), size);
                         gtk_box_append(GTK_BOX(line), ratio);
                         gtk_list_item_set_child(item, line);
                     }),
                     nullptr);
    g_signal_connect(factory, "bind", G_CALLBACK(+[](GtkListItemFactory *, GtkListItem *item, gpointer p) {
                         static_cast<Window *>(p)->bindRow(item);
                     }),
                     this);
    g_signal_connect(factory, "unbind", G_CALLBACK(+[](GtkListItemFactory *, GtkListItem *item, gpointer) {
                         auto *row = reinterpret_cast<SpiralRow *>(gtk_list_item_get_item(item));
                         if (row && row->bound == item) row->bound = nullptr;
                     }),
                     nullptr);
    auto *list = gtk_list_view_new(GTK_SELECTION_MODEL(rowSelection), factory);
    gtk_widget_add_css_class(list, "spiral-list");
    auto *style = gtk_css_provider_new();
    gtk_css_provider_load_from_data(
        style,
        "listview.spiral-list {background-color:transparent; padding:0 5px;}"
        "listview.spiral-list row {border-radius:6px; margin:1px 0; padding:0;}"
        "listview.spiral-list row:hover:not(:selected) {background:alpha(currentColor,.07);}",
        -1);
    auto *display = gtk_widget_get_display(list);
    if (!g_object_get_data(G_OBJECT(display), "spiral-style")) {
        gtk_style_context_add_provider_for_display(display, GTK_STYLE_PROVIDER(style),
                                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_set_data(G_OBJECT(display), "spiral-style", style);
    }
    g_object_unref(style);
    g_signal_connect(list, "activate", G_CALLBACK(+[](GtkListView *, guint index, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         if (!self.current || index >= self.listing.size() || self.trashJob || self.confirmation)
                             return;
                         self.chooseRow(index);
                         self.open();
                     }),
                     this);
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), list);
    for (auto *surface : {list, area}) {
        auto *keys = gtk_event_controller_key_new();
        g_signal_connect(keys, "key-pressed",
                         G_CALLBACK(+[](GtkEventControllerKey *, guint key, guint, GdkModifierType mods,
                                        gpointer p) -> gboolean {
                             if (key != GDK_KEY_Delete || (mods & gtk_accelerator_get_default_mod_mask()))
                                 return FALSE;
                             static_cast<Window *>(p)->confirmTrash();
                             return TRUE;
                         }),
                         this);
        gtk_widget_add_controller(surface, GTK_EVENT_CONTROLLER(keys));
    }

    auto *footer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
    margins(footer, 12, 6);
    auto *details = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2);
    gtk_widget_set_hexpand(details, TRUE);
    gtk_widget_set_valign(details, GTK_ALIGN_CENTER);
    selectionLabel = label("", "dim-label");
    gtk_label_set_ellipsize(GTK_LABEL(selectionLabel), PANGO_ELLIPSIZE_MIDDLE);
    status = label("");
    gtk_label_set_ellipsize(GTK_LABEL(status), PANGO_ELLIPSIZE_END);
    gtk_box_append(GTK_BOX(details), selectionLabel);
    gtk_box_append(GTK_BOX(details), status);
    gtk_box_append(GTK_BOX(footer), details);
    undoButton = gtk_button_new_with_label("Undo");
    gtk_actionable_set_action_name(GTK_ACTIONABLE(undoButton), "win.undo");
    gtk_widget_set_tooltip_text(undoButton, "Restore the last item moved to Trash");
    gtk_widget_add_css_class(undoButton, "flat");
    gtk_box_append(GTK_BOX(footer), undoButton);
    gtk_widget_set_size_request(footer, -1, 22);
    gtk_box_append(GTK_BOX(body), footer);
    setStatus("");
    select(nullptr, nullptr);
}

void Window::choose() {
    if (chooser || confirmation || preferences || trashJob) return;
    chooser = gtk_file_chooser_native_new("Choose a Folder", window, GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER, "Scan",
                                          "Cancel");
    gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(chooser), TRUE);
    if (current) {
        auto *folder = g_file_new_for_path(pathOf(*data, *current).c_str());
        gtk_file_chooser_set_current_folder(GTK_FILE_CHOOSER(chooser), folder, nullptr);
        g_object_unref(folder);
    }
    g_signal_connect(chooser, "response", G_CALLBACK(+[](GtkNativeDialog *dialog, int response, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         if (response == GTK_RESPONSE_ACCEPT) {
                             auto *folder = gtk_file_chooser_get_file(GTK_FILE_CHOOSER(dialog));
                             char *path = folder ? g_file_get_path(folder) : nullptr;
                             if (path)
                                 self.beginScan(path);
                             else {
                                 self.log("scan-rejected", "Folder was not local");
                                 self.setStatus("Choose a local folder to scan.");
                             }
                             g_free(path);
                             if (folder) g_object_unref(folder);
                         } else
                             self.log("folder-picker-canceled", "");
                         self.chooser = nullptr;
                         gtk_native_dialog_destroy(dialog);
                         g_object_unref(dialog);
                     }),
                     this);
    gtk_native_dialog_show(GTK_NATIVE_DIALOG(chooser));
}

void Window::showPreferences() {
    if (preferences || confirmation || trashJob) return;
    auto *dialog =
        gtk_dialog_new_with_buttons("Spiral Preferences", window,
                                    static_cast<GtkDialogFlags>(GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT),
                                    "Cancel", GTK_RESPONSE_CANCEL, "Save", GTK_RESPONSE_ACCEPT, nullptr);
    gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT);
    auto *grid = gtk_grid_new();
    margins(grid, 18, 16);
    gtk_grid_set_column_spacing(GTK_GRID(grid), 24);
    gtk_grid_set_row_spacing(GTK_GRID(grid), 12);
    auto *workers = gtk_drop_down_new_from_strings(workerNames);
    const char *names[std::size(palettes) + 1]{};
    for (size_t i = 0; i < std::size(palettes); ++i) names[i] = palettes[i].title;
    auto *overlay = gtk_drop_down_new_from_strings(names);
    auto *logging = gtk_switch_new();
    const auto workerIndex =
        std::find(std::begin(workerCounts), std::end(workerCounts), settings.workers) - std::begin(workerCounts);
    gtk_drop_down_set_selected(GTK_DROP_DOWN(workers), static_cast<guint>(workerIndex));
    gtk_drop_down_set_selected(GTK_DROP_DOWN(overlay), static_cast<guint>(settings.overlay));
    gtk_switch_set_active(GTK_SWITCH(logging), settings.logging);
    const auto attach = [grid](const char *name, GtkWidget *control, int row) {
        auto *caption = label(name);
        gtk_label_set_mnemonic_widget(GTK_LABEL(caption), control);
        gtk_widget_set_halign(control, GTK_ALIGN_END);
        gtk_grid_attach(GTK_GRID(grid), caption, 0, row, 1, 1);
        gtk_grid_attach(GTK_GRID(grid), control, 1, row, 1, 1);
    };
    attach("Indexing Workers", workers, 0);
    attach("Default Palette", overlay, 1);
    attach("Activity Logging", logging, 2);
    gtk_widget_set_tooltip_text(workers, "Indexing worker changes apply to the next scan.");
    gtk_widget_set_tooltip_text(logging, "Record local activity and timings without file names or paths.");
    gtk_box_append(GTK_BOX(gtk_dialog_get_content_area(GTK_DIALOG(dialog))), grid);
    g_object_set_data(G_OBJECT(dialog), "spiral-workers", workers);
    g_object_set_data(G_OBJECT(dialog), "spiral-overlay", overlay);
    g_object_set_data(G_OBJECT(dialog), "spiral-logging", logging);
    g_signal_connect(dialog, "response", G_CALLBACK(+[](GtkDialog *dialog, int response, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         if (response == GTK_RESPONSE_ACCEPT) {
                             auto *workers = GTK_DROP_DOWN(g_object_get_data(G_OBJECT(dialog), "spiral-workers"));
                             auto *overlay = GTK_DROP_DOWN(g_object_get_data(G_OBJECT(dialog), "spiral-overlay"));
                             auto *logging = GTK_SWITCH(g_object_get_data(G_OBJECT(dialog), "spiral-logging"));
                             const auto workerIndex = gtk_drop_down_get_selected(workers);
                             const auto defaultIndex = gtk_drop_down_get_selected(overlay);
                             Settings updated = self.settings;
                             if (workerIndex < G_N_ELEMENTS(workerCounts))
                                 updated.workers = workerCounts[workerIndex];
                             if (defaultIndex < std::size(palettes))
                                 updated.overlay = static_cast<Overlay>(defaultIndex);
                             updated.logging = gtk_switch_get_active(logging);
                             const auto error = saveSettings(updated);
                             if (error.empty()) {
                                 const bool applyOverlay = updated.overlay != self.settings.overlay;

                                 self.settings = updated;
                                 self.logEnabled->store(updated.logging, std::memory_order_relaxed);
                                 logEvent(updated.logging, "settings-saved",
                                          "workers=" + std::to_string(updated.workers) +
                                              " overlay=" + palette(updated.overlay).key +
                                              " logging=" + (updated.logging ? "on" : "off"));
                                 if (applyOverlay) self.setOverlay(updated.overlay);
                             } else {
                                 self.log("settings-error", "");
                                 self.setStatus("Could not save preferences. " + error);
                             }
                         }
                         self.preferences = nullptr;
                         gtk_window_destroy(GTK_WINDOW(dialog));
                         self.updateActions();
                     }),
                     this);
    preferences = GTK_WINDOW(dialog);
    updateActions();
    gtk_window_present(preferences);
}

void Window::bindRow(GtkListItem *item) {
    auto *row = reinterpret_cast<SpiralRow *>(gtk_list_item_get_item(item));
    row->bound = item;
    if (!current || row->index >= listing.size()) return;
    auto *box = gtk_list_item_get_child(item);
    auto *icon = gtk_widget_get_first_child(box);
    auto *name = gtk_widget_get_next_sibling(icon);
    auto *size = gtk_widget_get_next_sibling(name);
    unsigned ink;
    bool folder = false;
    uint64_t bytes;
    if (auto *type = listing.type(row->index)) {
        const auto title = (type->suffix.empty() ? "No extension" : "." + displayPath(type->suffix.c_str())) +
                           "  ·  " + std::to_string(type->count);
        ink = type->color;
        gtk_label_set_text(GTK_LABEL(name), title.c_str());
        gtk_widget_set_tooltip_text(box, "Double-click to show files with this extension.");
        bytes = type->bytes;
    } else {
        auto itemRef = listing.at(row->index);
        const auto &entry = *itemRef.entry;
        const auto title = displayPath(itemRef.owner->name(entry));
        folder = bool(entry.folder);
        ink = folder && overlay == Overlay::Kind
                  ? 0x3482CD
                  : colorOf(*itemRef.owner, entry, overlay, std::time(nullptr), current);
        gtk_label_set_text(GTK_LABEL(name), title.c_str());
        const auto path = displayPath(pathOf(*data, *itemRef.owner, &entry).c_str());
        const auto hint = overlayHint(*itemRef.owner, entry, overlay, std::time(nullptr), current);
        gtk_widget_set_tooltip_text(box, (path + "\n" + displayPath(hint.c_str())).c_str());
        bytes = entry.bytes;
    }
    g_object_set_data(G_OBJECT(icon), "ink", GUINT_TO_POINTER(ink));
    g_object_set_data(G_OBJECT(icon), "folder", GUINT_TO_POINTER(folder));
    gtk_widget_queue_draw(icon);
    gtk_label_set_text(GTK_LABEL(size), displaySize(bytes).c_str());
    const double pct = current->bytes ? 100. * bytes / current->bytes : 0;
    char ratio[24];
    g_snprintf(ratio, sizeof ratio, "%.0f%%", pct);
    gtk_label_set_text(GTK_LABEL(gtk_widget_get_next_sibling(size)), pct > 0 && pct < 1 ? "<1%" : ratio);
}

void Window::ensureLayout(int width, int height) {
    if (current == layoutOwner && layoutWidth == width && layoutHeight == height) return;
    layoutOwner = current;
    layoutWidth = width;
    layoutHeight = height;
    tiles.clear();
    const Rect bounds{4, 4, static_cast<double>(std::max(0, width - 8)),
                      static_cast<double>(std::max(0, height - 8))};
    if (current && current->bytes && width > 12 && height > 12) {
        tiles = layout(*current, bounds);
    }
    hitIndex.build(tiles, bounds);
}

void color(cairo_t *cr, unsigned rgb, double alpha = 1) {
    cairo_set_source_rgba(cr, ((rgb >> 16) & 255) / 255.0, ((rgb >> 8) & 255) / 255.0, (rgb & 255) / 255.0, alpha);
}

void Window::draw(cairo_t *cr, int width, int height) {
    ensureLayout(width, height);
    if (tiles.empty()) return;
    const double radius = 10;
    cairo_new_sub_path(cr);
    cairo_arc(cr, width - radius, radius, radius, -G_PI_2, 0);
    cairo_arc(cr, width - radius, height - radius, radius, 0, G_PI_2);
    cairo_arc(cr, radius, height - radius, radius, G_PI_2, G_PI);
    cairo_arc(cr, radius, radius, radius, G_PI, G_PI + G_PI_2);
    cairo_close_path(cr);
    cairo_clip(cr);
    color(cr, 0x15232E);
    cairo_paint(cr);
    auto *title = pango_cairo_create_layout(cr);
    pango_layout_set_single_paragraph_mode(title, TRUE);
    pango_layout_set_ellipsize(title, PANGO_ELLIPSIZE_END);
    auto *font = pango_font_description_from_string("Sans Medium 9");
    pango_layout_set_font_description(title, font);
    pango_font_description_free(font);
    const int64_t now = std::time(nullptr);
    const Tile *active = nullptr;
    for (const auto &tile : tiles) {
        const auto [x, y, w, h] = tile.rect;
        if (w < 1.3 || h < 1.3) continue;
        const bool dim = highlight && tile.entry && !tile.entry->folder &&
                         !listing.matches(*highlight, *tile.owner, *tile.entry);
        color(cr, tile.entry ? colorOf(*tile.owner, *tile.entry, overlay, now, current) : 0x516371, dim ? .28 : 1);
        cairo_rectangle(cr, x + .65, y + .65, w - 1.3, h - 1.3);
        cairo_fill(cr);
        if (!tile.entry) continue;
        if (w >= 51 && h >= 20 && (tile.header || !tile.entry->folder)) {
            const auto text = displayPath(tile.owner->name(*tile.entry));
            pango_layout_set_text(title, text.c_str(), -1);
            pango_layout_set_width(title, static_cast<int>((w - 12) * PANGO_SCALE));
            cairo_move_to(cr, x + 6, y + 2);
            color(cr, 0xFFFFFF, dim ? .28 : 1);
            pango_cairo_show_layout(cr, title);
            if (!tile.entry->folder && w >= 70 && h >= 40) {
                const auto size = displaySize(tile.entry->bytes);
                pango_layout_set_text(title, size.c_str(), -1);
                cairo_move_to(cr, x + 6, y + 19);
                color(cr, 0xFFFFFF, dim ? .25 : .82);
                pango_cairo_show_layout(cr, title);
            }
        }
        if (tile.owner == selectedOwner && tile.entry == selected) active = &tile;
    }
    g_object_unref(title);
    if (active && active->rect.w > 2 && active->rect.h > 2) {
        const auto [x, y, w, h] = active->rect;
        cairo_rectangle(cr, x + 1, y + 1, w - 2, h - 2);
        cairo_set_line_width(cr, 2);
        color(cr, 0xFFFFFF);
        cairo_stroke(cr);
    }
}

}
