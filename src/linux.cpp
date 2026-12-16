#include "gtk.hpp"

namespace desktop {
void Window::setOverlay(Overlay mode) {
    if (mode == overlay) return;
    overlay = mode;
    const auto *key = palette(mode).key;
    log("overlay-changed", key);
    g_simple_action_set_state(overlayAction, g_variant_new_string(key));
    gtk_widget_queue_draw(area);
    gtk_widget_trigger_tooltip_query(area);
    if (current) {
        g_hash_table_foreach(
            rows->visibleRows,
            +[](gpointer, gpointer value, gpointer context) {
                auto *row = static_cast<SpiralRow *>(value);
                if (row->bound) static_cast<Window *>(context)->bindRow(row->bound);
            },
            this);
        if (!highlight) select(selectedOwner, selected);
    }
}

void Window::beginScan(std::string path, bool reuse) {
    if (trashJob || confirmation || preferences) return;
    if (data && path != data->path) undo.reset();
    stopScan("Superseded");
    auto job = std::make_shared<ScanJob>();
    job->path = std::move(path);
    job->afterTrash = !reuse;
    if (data && job->path == data->path)
        job->view = ViewState(*data, *current, {selectedOwner, selected});
    else if (retryPath == job->path)
        job->view = retryView;
    retryPath = job->path;
    retryView = job->view;
    auto previous = std::move(data);
    if (previous) showFolder(nullptr);
    scanJob = job;
    const std::string activity = reuse ? "Scanning " : "Moved to Trash. Updating linked files in ";
    setStatus(activity + displayPath(job->path.c_str()) + "…");
    if (!data) {
        gtk_widget_set_visible(selectionLabel, FALSE);
        const auto location = displayPath(job->path.c_str());
        gtk_label_set_text(GTK_LABEL(crumb), location.c_str());
        gtk_widget_set_tooltip_text(crumb, location.c_str());
        gtk_label_set_text(GTK_LABEL(emptyLabel), "Scanning folder…");
        gtk_widget_set_visible(emptyChoose, FALSE);
    }
    updateActions();
    const auto event = previous && !job->view.rootPath.empty() ? "reindex" : "scan";
    log(std::string(event) + "-started", "");
    auto *completion = new ScanCompletion{{}, job};
    g_weak_ref_init(&completion->window, G_OBJECT(window));
    try {
        std::thread([job, previous = std::move(previous), workers = settings.workers, logEnabled = logEnabled,
                     event, completion]() mutable {
            const auto started = g_get_monotonic_time();
            try {
                if (previous && !job->view.rootPath.empty())
                    job->result = reindex(std::move(previous), job->progress, workers);
                else {
                    previous.reset();
                    job->result = scan(job->path, job->progress, workers);
                }
            } catch (const std::exception &e) {
                job->error = e.what();
            }
            if (!job->progress.cancel.load(std::memory_order_relaxed)) {
                const auto &reason = job->result ? job->result->error : job->error;
                const auto stage = job->result && reason.empty() ? "-completed" : "-error";
                logEvent(logEnabled->load(std::memory_order_relaxed), std::string(event) + stage,
                         std::to_string(job->progress.entries.load(std::memory_order_relaxed)) + " items · " +
                             std::to_string(job->progress.skipped.load(std::memory_order_relaxed)) +
                             " skipped · " + std::to_string((g_get_monotonic_time() - started) / 1000) + " ms" +
                             (job->result && !job->result->strategy.empty() ? " · " + job->result->strategy : ""));
            }
            job->done.store(true, std::memory_order_release);
            g_idle_add(
                +[](gpointer p) -> gboolean {
                    std::unique_ptr<ScanCompletion> completion(static_cast<ScanCompletion *>(p));
                    auto *window = g_weak_ref_get(&completion->window);
                    g_weak_ref_clear(&completion->window);
                    if (window) {
                        auto *self = static_cast<Window *>(g_object_get_data(G_OBJECT(window), "spiral-state"));
                        if (self && self->scanJob == completion->job) self->poll();
                        g_object_unref(window);
                    }
                    return G_SOURCE_REMOVE;
                },
                completion);
        }).detach();
    } catch (const std::exception &e) {
        g_weak_ref_clear(&completion->window);
        delete completion;
        job->error = e.what();
        log(std::string(event) + "-error", "");
        job->done.store(true, std::memory_order_release);
    }
    showProgress();
}

void Window::stopScan(const char *reason) {
    if (!scanJob) return;
    scanJob->progress.cancel.store(true, std::memory_order_relaxed);
    log("scan-canceled", reason);
    scanJob.reset();
}

void Window::cancelScan() {
    if (!scanJob) return;
    stopScan("User canceled");
    setStatus("Scan canceled. Rescan to retry.");
    if (!data) showFolder(nullptr);
    updateActions();
}

bool Window::poll() {
    if (trashJob && trashJob->done.load(std::memory_order_acquire)) {
        auto job = std::exchange(trashJob, nullptr);
        if (job->restoring) {
            if (job->error.empty()) {
                undo.reset();
                data->needsFullScan = true;
                beginScan(data->path);
            } else {
                setStatus("Could not restore item. " + job->error);
                updateActions();
            }
            return bool(scanJob);
        }
        if (job->error.empty()) {
            undo = std::move(job->receipt);
            select(nullptr, nullptr);
            tiles.clear();
            const bool linked = containsLinks(*job->entry);
            listing.clear();
            if (linked) {
                data->needsFullScan = true;
                beginScan(data->path, false);
            } else {
                auto removed = removeEntry(*const_cast<Directory *>(job->owner), job->entry);
                if (removed) {
                    auto *thread = g_thread_try_new(
                        "release-folder",
                        +[](gpointer p) -> gpointer {
                            delete static_cast<Directory *>(p);
                            return nullptr;
                        },
                        removed.get(), nullptr);
                    if (thread) {
                        removed.release();
                        g_thread_unref(thread);
                    }
                }
                showFolder(current);
                setStatus("Moved to Trash.");
            }
        } else {
            setStatus("Could not move to Trash. " + job->error);
            updateActions();
        }
    }
    if (!scanJob) return static_cast<bool>(trashJob);
    if (!scanJob->done.load(std::memory_order_acquire)) {
        const auto entries = scanJob->progress.entries.load(std::memory_order_relaxed);
        const std::string activity =
            scanJob->afterTrash ? "Moved to Trash. Updating linked files in " : "Scanning ";
        setStatus(activity + displayPath(scanJob->path.c_str()) + " · " + std::to_string(entries) + " items");
        return true;
    }
    auto job = std::exchange(scanJob, nullptr);
    if (job->result && job->result->error.empty()) {
        installScan(std::move(job->result), job->view);
    } else {
        const auto &reason = job->result ? job->result->error : job->error;
        const auto error = reason.empty() ? std::string() : " " + displayPath(reason.c_str());
        setStatus("Could not scan " + displayPath(job->path.c_str()) + "." + error);
        if (!data) showFolder(nullptr);
        updateActions();
    }
    return false;
}

void Window::installScan(std::shared_ptr<Scan> result, const ViewState &restore) {
    retryPath.clear();
    retryView = {};
    if (!restore.sameRoot(*result)) resetList();
    data = std::move(result);
    showFolder(restore.folder(*data));
    auto item = restore.selection(*data);
    if (item.entry) select(item.owner, item.entry);
    setStatus(data->skipped ? std::to_string(data->skipped) + " items skipped during scan." : "");
}

void Window::showFolder(const Directory *dir) {
    current = dir;
    layoutOwner = nullptr;
    tiles.clear();
    const auto location = dir ? displayPath(pathOf(*data, *dir).c_str()) : "Spiral";
    gtk_label_set_text(GTK_LABEL(crumb), location.c_str());
    gtk_widget_set_tooltip_text(crumb, dir ? location.c_str() : nullptr);
    const auto count = dir ? dir->items.size() : 0;
    const auto caption = dir ? displaySize(dir->bytes) + " · " + std::to_string(dir->descendants) +
                                   (dir->descendants == 1 ? " item" : " items")
                             : "";
    gtk_label_set_text(GTK_LABEL(summary), caption.c_str());
    gtk_widget_set_visible(sidebar, count != 0);
    selected = nullptr;
    selectedOwner = nullptr;
    rebuildList();
    gtk_widget_set_visible(empty, !dir || !dir->bytes);
    if (!dir || !dir->bytes) {
        const auto *caption = !dir ? "Choose a folder to scan"
                              : dir->unread
                                  ? "Could not read this folder"
                                  : (count ? "No allocated space in this folder" : "This folder is empty");
        gtk_label_set_text(GTK_LABEL(emptyLabel), caption);
        gtk_widget_set_visible(emptyChoose, !dir);
    }
    select(nullptr, nullptr);
    gtk_widget_queue_draw(area);
}

void Window::resetList() {
    syncing = true;
    gtk_editable_set_text(GTK_EDITABLE(search), "");
    gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(panelButtons[0]), TRUE);
    syncing = false;
}

void Window::rebuildList() {
    if (resultTimer) {
        g_source_remove(resultTimer);
        resultTimer = 0;
    }
    highlight = nullptr;
    auto mode = Panel::Folder;
    for (int i = 0; i < 3; ++i)
        if (gtk_toggle_button_get_active(GTK_TOGGLE_BUTTON(panelButtons[i]))) mode = static_cast<Panel>(i);
    lastSearch = gtk_editable_get_text(GTK_EDITABLE(search));
    listing.begin(current, mode, lastSearch);
    refreshRows();
    if (listing.busy())
        resultTimer = g_timeout_add(
            25,
            +[](gpointer p) -> gboolean {
                auto &self = *static_cast<Window *>(p);
                if (!self.listing.finish()) return G_SOURCE_CONTINUE;
                self.resultTimer = 0;
                self.refreshRows();
                if (self.selected) self.select(self.selectedOwner, self.selected);
                return G_SOURCE_REMOVE;
            },
            this);
}

void Window::refreshRows() {
    updateRows(listing.size());
    std::string caption;
    if (!listing.error().empty())
        caption = listing.error();
    else if (listing.busy())
        caption = "Searching…";
    else if (!listing.size())
        caption = "No matches";
    else if (listing.panel == Panel::Types)
        caption = std::to_string(listing.size()) + " types · " + std::to_string(listing.count()) + " files";
    else if (listing.size() < listing.count())
        caption = "Largest " + std::to_string(listing.size()) + " of " + std::to_string(listing.count());
    else {
        caption = std::to_string(listing.size()) + (listing.size() == 1 ? " item" : " items");
        if (data && data->capacity) caption += " · " + displaySize(data->available) + " free";
    }
    gtk_label_set_text(GTK_LABEL(listSummary), caption.c_str());
    gtk_widget_set_tooltip_text(listSummary, data && data->capacity
                                                 ? (displaySize(data->available) + " available on a " +
                                                    displaySize(data->capacity) + " volume at the last scan.")
                                                       .c_str()
                                                 : nullptr);
}

void Window::chooseRow(guint index) {
    if (auto *type = listing.type(index)) {
        selected = nullptr;
        selectedOwner = nullptr;
        highlight = type;
        const auto text = (type->suffix.empty() ? "No extension" : "." + displayPath(type->suffix.c_str())) +
                          " · " + std::to_string(type->count) + " files · " + displaySize(type->bytes);
        gtk_label_set_text(GTK_LABEL(selectionLabel), text.c_str());
        gtk_widget_set_tooltip_text(selectionLabel, nullptr);
        gtk_widget_set_visible(selectionLabel, TRUE);
        updateActions();
        gtk_widget_queue_draw(area);
    } else {
        auto item = listing.at(index);
        select(item.owner, item.entry);
    }
}

void Window::updateRows(size_t count) {
    syncing = true;
    gtk_single_selection_set_selected(rowSelection, GTK_INVALID_LIST_POSITION);
    const auto previous = rows->count;
    rows->count = static_cast<guint>(std::min<size_t>(count, std::numeric_limits<guint>::max()));
    g_hash_table_remove_all(rows->visibleRows);
    if (previous || rows->count) g_list_model_items_changed(G_LIST_MODEL(rows), 0, previous, rows->count);
    syncing = false;
}

void Window::select(const Directory *owner, const Entry *entry) {
    bool repaint = selected != entry || highlight;
    highlight = nullptr;
    selectedOwner = owner;
    selected = entry;
    guint index = GTK_INVALID_LIST_POSITION;
    auto row = listing.indexOf(entry, owner);
    if (row < listing.size()) index = static_cast<guint>(row);
    syncing = true;
    gtk_single_selection_set_selected(rowSelection, index);
    syncing = false;
    const auto location = entry ? displayPath(pathOf(*data, *owner, entry).c_str()) : std::string();
    const auto details =
        entry ? location + " · " +
                    displayPath(overlayHint(*owner, *entry, overlay, std::time(nullptr), current).c_str()) +
                    " · " + displaySize(entry->bytes)
              : std::string(palette(overlay).title);
    gtk_label_set_text(GTK_LABEL(selectionLabel), details.c_str());
    gtk_widget_set_tooltip_text(selectionLabel, entry ? location.c_str() : palette(overlay).help);
    gtk_widget_set_visible(selectionLabel, entry || (current && !scanJob));
    updateActions();
    if (repaint) gtk_widget_queue_draw(area);
}

void Window::updateActions() {
    const bool available = !trashJob && !confirmation && !preferences;
    g_simple_action_set_enabled(chooseAction, available);
    g_simple_action_set_enabled(upAction, available && current && current->parent);
    g_simple_action_set_enabled(refreshAction, available && (data || !retryPath.empty()) && !scanJob);
    g_simple_action_set_enabled(fullAction, available && data && !scanJob);
    g_simple_action_set_enabled(openAction, available && (selected || highlight));
    g_simple_action_set_enabled(containerAction, available && selected && selectedOwner != current);
    g_simple_action_set_enabled(findAction, available && current && !current->items.empty());
    g_simple_action_set_enabled(copyAction, available && current);
    const bool canUndo = data && !scanJob && undo.has_value();
    g_simple_action_set_enabled(undoAction, available && canUndo);
    gtk_widget_set_visible(undoButton, canUndo && !trashJob);
    g_simple_action_set_enabled(trashAction, available && selected && !scanJob);
    g_simple_action_set_enabled(cancelAction, available && scanJob);
    g_simple_action_set_enabled(preferencesAction, available);
    gtk_widget_set_sensitive(sidebar, available);
    gtk_widget_set_visible(stop, static_cast<bool>(scanJob));
}

void Window::up() {
    if (!current || !current->parent) return;
    log("folder-opened", "");
    auto *child = current;
    resetList();
    showFolder(current->parent);
    for (auto &e : current->items)
        if (e.folder.get() == child) {
            select(current, &e);
            break;
        }
}

void Window::copyPath() {
    if (!current) return;
    auto path = displayPath(pathOf(*data, selected ? *selectedOwner : *current, selected).c_str());
    gdk_clipboard_set_text(gtk_widget_get_clipboard(area), path.c_str());
}

void Window::showContainer() {
    if (!selected || !selectedOwner) return;
    auto *entry = selected;
    resetList();
    showFolder(selectedOwner);
    select(current, entry);
}

void Window::open() {
    if (trashJob || confirmation || preferences) return;
    if (highlight) {
        const auto filter = displayPath(listing.drill(*highlight).c_str());
        syncing = true;
        gtk_editable_set_text(GTK_EDITABLE(search), filter.c_str());
        gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(panelButtons[1]), TRUE);
        syncing = false;
        select(nullptr, nullptr);
        rebuildList();
        return;
    }
    if (!selected) return;
    const auto path = pathOf(*data, *selectedOwner, selected);
    if (selected->folder) {
        log("folder-opened", "");
        resetList();
        showFolder(selected->folder.get());
        return;
    }
    if (selectedOwner != current) {
        showContainer();
        return;
    }
    if (!stillMatches(*data, *selectedOwner, *selected)) {
        log("open-rejected", "Changed since scan");
        setStatus("This item changed since the scan. Rescan the folder to update it.");
        return;
    }
    launch(path);
}

void Window::launch(const std::string &path) {
    struct LaunchRequest {
        GWeakRef window;
        std::shared_ptr<std::atomic<bool>> logging;
    };
    auto *file = g_file_new_for_path(path.c_str());
    char *uri = g_file_get_uri(file);
    GdkAppLaunchContext *context = gdk_display_get_app_launch_context(gtk_widget_get_display(area));
    auto *request = new LaunchRequest{{}, logEnabled};
    g_weak_ref_init(&request->window, G_OBJECT(window));
    g_app_info_launch_default_for_uri_async(
        uri, G_APP_LAUNCH_CONTEXT(context), nullptr,
        +[](GObject *, GAsyncResult *result, gpointer p) {
            std::unique_ptr<LaunchRequest> request(static_cast<LaunchRequest *>(p));
            auto *window = g_weak_ref_get(&request->window);
            g_weak_ref_clear(&request->window);
            GError *error = nullptr;
            if (g_app_info_launch_default_for_uri_finish(result, &error)) {
                logEvent(*request->logging, "item-opened", "");
            } else {
                const std::string reason = error ? error->message : "No application could open it.";
                logEvent(*request->logging, "open-error", "");
                if (window) {
                    auto *self = static_cast<Window *>(g_object_get_data(G_OBJECT(window), "spiral-state"));
                    if (self) self->setStatus("Could not open item. " + reason);
                }
            }
            g_clear_error(&error);
            if (window) g_object_unref(window);
        },
        request);
    g_object_unref(context);
    g_free(uri);
    g_object_unref(file);
}

Window &present(GtkApplication *app) {
    auto *window = gtk_application_get_active_window(app);
    while (window && !GTK_IS_APPLICATION_WINDOW(window)) window = gtk_window_get_transient_for(window);
    if (!window) {
        window = GTK_WINDOW(gtk_application_window_new(app));
        g_object_set_data_full(
            G_OBJECT(window), "spiral-state", new Window(window),
            +[](gpointer p) { delete static_cast<Window *>(p); });
    }
    gtk_window_present(window);
    return *static_cast<Window *>(g_object_get_data(G_OBJECT(window), "spiral-state"));
}
}
